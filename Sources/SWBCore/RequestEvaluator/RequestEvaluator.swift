//===----------------------------------------------------------------------===//
//
// This source file is part of the Swift open source project
//
// Copyright (c) 2026 Apple Inc. and the Swift project authors
// Licensed under Apache License v2.0 with Runtime Library Exception
//
// See http://swift.org/LICENSE.txt for license information
// See http://swift.org/CONTRIBUTORS.txt for the list of Swift project authors
//
//===----------------------------------------------------------------------===//

public import SWBUtil
import Synchronization

public final class RequestEvaluator: Sendable {
    public let fs: any FSProxy
    let caches: [any RequestCache]
    let observer: (any RequestEvaluationObserver)?
    private let nextEvaluationID = Atomic<UInt64>(0)
    private let nextScopeID = Atomic<UInt64>(0)

    public init(fs: any FSProxy = localFS, requestTypes: [any EvaluatorRequest.Type], observer: (any RequestEvaluationObserver)? = nil) {
        self.fs = fs
        self.caches = [InMemoryRequestCache(requestTypes: requestTypes)]
        self.observer = observer
    }

    public func makeScope(observer: (any RequestEvaluationObserver)? = nil) -> RequestEvaluationScope {
        let id = ScopeID(rawValue: nextScopeID.wrappingAdd(1, ordering: .relaxed).newValue)
        return RequestEvaluationScope(evaluator: self, id: id, observers: [self.observer, observer].compactMap { $0 })
    }

    fileprivate func makeEvaluationID() -> EvaluationID {
        EvaluationID(rawValue: nextEvaluationID.wrappingAdd(1, ordering: .relaxed).newValue)
    }
}

public struct RequestCycleError: Error, CustomStringConvertible, Hashable, Sendable {
    public let cycle: [String]

    public var description: String {
        "cycle in request dependencies: \(cycle.joined(separator: " -> "))"
    }
}

/// A scope is used to evaluate a set of requests in a context where it's assumed the inputs aren't changing.
public final class RequestEvaluationScope: Sendable {
    public let evaluator: RequestEvaluator
    public let id: ScopeID
    let tracer: RequestEvaluationTracer

    private enum EntryState {
        case inFlight(EvaluationID, [CheckedContinuation<WaitOutcome, Never>])
        case finished(Result<EvaluationRecord, any Error>)
    }

    private enum WaitOutcome: Sendable {
        case finished(Result<EvaluationRecord, any Error>)
        case retry
    }

    private struct State {
        var entries: [AnyRequestKey: EntryState] = [:]
        // Maps a request to the requests which must be evaluated before it can continue.
        var blockedOn: [AnyRequestKey: [AnyRequestKey: Int]] = [:]

        mutating func addEdge(from waiter: AnyRequestKey, to key: AnyRequestKey) {
            blockedOn[waiter, default: [:]][key, default: 0] += 1
        }

        mutating func removeEdge(from waiter: AnyRequestKey, to key: AnyRequestKey) {
            guard let count = blockedOn[waiter]?[key] else {
                return
            }
            if count > 1 {
                blockedOn[waiter]![key] = count - 1
            } else {
                blockedOn[waiter]!.removeValue(forKey: key)
                if blockedOn[waiter]!.isEmpty {
                    blockedOn.removeValue(forKey: waiter)
                }
            }
        }

        /// Find a path of blocked-by relationships from `start` to any element of `targets`, if there is one.
        func blockedPath(from start: AnyRequestKey, toAnyOf targets: Set<AnyRequestKey>) -> [AnyRequestKey]? {
            var predecessor: [AnyRequestKey: AnyRequestKey] = [:]
            var visited: Set<AnyRequestKey> = [start]
            var worklist = [start]
            while let node = worklist.popLast() {
                for next in (blockedOn[node] ?? [:]).keys {
                    guard visited.insert(next).inserted else {
                        continue
                    }
                    predecessor[next] = node
                    if targets.contains(next) {
                        var path = [next]
                        var current = next
                        while let previous = predecessor[current] {
                            path.append(previous)
                            current = previous
                        }
                        return path.reversed()
                    }
                    worklist.append(next)
                }
            }
            return nil
        }
    }

    private let state = SWBMutex(State())

    init(evaluator: RequestEvaluator, id: ScopeID, observers: [any RequestEvaluationObserver]) {
        self.evaluator = evaluator
        self.id = id
        self.tracer = RequestEvaluationTracer(scope: id, observers: observers)
    }

    /// Evaluates a request in this scope and returns the result.
    public func evaluate<R: EvaluatorRequest>(_ request: R) async throws -> R.Value {
        try await record(for: AnyRequestKey(request)).value as! R.Value
    }

    /// Tracks an in-flight request.
    private struct ActiveRequest: Hashable, Sendable {
        let scope: ObjectIdentifier
        let key: AnyRequestKey
        let evaluation: EvaluationID
    }

    @TaskLocal private static var activeRequests: [ActiveRequest] = []

    private var activeRequestsInScope: [ActiveRequest] {
        let identifier = ObjectIdentifier(self)
        return Self.activeRequests.filter { $0.scope == identifier }
    }

    /// Evaluates a request in this scope and returns the result, and information about its inputs.
    func record(for key: AnyRequestKey) async throws -> EvaluationRecord {
        let active = activeRequestsInScope
        let stack = active.map(\.key)
        let requester = active.last?.evaluation

        // Diagnose cycles.
        if let index = stack.firstIndex(of: key) {
            let error = RequestCycleError(cycle: (stack[index...] + [key]).map(\.description))
            tracer.emit(.requested(key, requester: requester, resolution: .cycle(error)))
            throw error
        }
        let waiter = stack.last

        // Determine if we've already evaluated this request or are in the process of evaluating it.
        enum Action {
            case reuseExistingResult(Result<EvaluationRecord, any Error>)
            case waitForInflightComputation(EvaluationID)
            case computeResult(EvaluationID)
            case diagnoseCycle([AnyRequestKey])
        }
        let action: Action = state.withLock { state in
            switch state.entries[key] {
            case let .finished(result)?:
                return .reuseExistingResult(result)
            case let .inFlight(evaluation, _)?:
                if let path = state.blockedPath(from: key, toAnyOf: Set(stack)) {
                    return .diagnoseCycle(path)
                }
                if let waiter {
                    state.addEdge(from: waiter, to: key)
                }
                return .waitForInflightComputation(evaluation)
            case nil:
                let evaluation = evaluator.makeEvaluationID()
                state.entries[key] = .inFlight(evaluation, [])
                if let waiter {
                    state.addEdge(from: waiter, to: key)
                }
                return .computeResult(evaluation)
            }
        }

        switch action {
        case let .reuseExistingResult(result):
            tracer.emit(.requested(key, requester: requester, resolution: .reused(succeeded: (try? result.get()) != nil)))
            return try result.get()

        case let .diagnoseCycle(path):
            let start = stack.firstIndex(of: path.last!)!
            let error = RequestCycleError(cycle: (stack[start...] + path).map(\.description))
            tracer.emit(.requested(key, requester: requester, resolution: .cycle(error)))
            throw error

        case let .waitForInflightComputation(evaluation):
            tracer.emit(.requested(key, requester: requester, resolution: .joined(evaluation)))
            defer {
                if let waiter {
                    state.withLock { $0.removeEdge(from: waiter, to: key) }
                }
            }
            let outcome: WaitOutcome = await withCheckedContinuation { continuation in
                state.withLock { state in
                    switch state.entries[key] {
                    case .inFlight(let evaluation, var waiters)?:
                        waiters.append(continuation)
                        state.entries[key] = .inFlight(evaluation, waiters)
                    case let .finished(result)?:
                        continuation.resume(returning: .finished(result))
                    case nil:
                        continuation.resume(returning: .retry)
                    }
                }
            }
            switch outcome {
            case let .finished(result):
                return try result.get()
            case .retry:
                return try await record(for: key)
            }

        case let .computeResult(evaluation):
            tracer.emit(.requested(key, requester: requester, resolution: .evaluating(evaluation)))
            defer {
                if let waiter {
                    state.withLock { $0.removeEdge(from: waiter, to: key) }
                }
            }
            let result = await Result {
                try await Self.$activeRequests.withValue(Self.activeRequests + [ActiveRequest(scope: ObjectIdentifier(self), key: key, evaluation: evaluation)]) {
                    try await compute(key, evaluation: evaluation)
                }
            }
            let isCancelled: Bool
            if case .failure(let error) = result, error is CancellationError {
                isCancelled = true
            } else {
                isCancelled = false
            }
            let waiters: [CheckedContinuation<WaitOutcome, Never>] = state.withLock { state in
                guard case let .inFlight(_, waiters)? = state.entries[key] else {
                    preconditionFailure("unexpected state for in-flight request \(key)")
                }
                state.entries[key] = isCancelled ? nil : .finished(result)
                return waiters
            }
            tracer.emit(.finished(evaluation))
            for waiter in waiters {
                waiter.resume(returning: isCancelled ? .retry : .finished(result))
            }
            return try result.get()
        }
    }

    private func compute(_ key: AnyRequestKey, evaluation: EvaluationID) async throws -> EvaluationRecord {
        if case let .input(input) = key.base {
            tracer.emit(.bodyStarted(evaluation))
            defer { tracer.emit(.bodyFinished(evaluation)) }
            return try await input.ingestRecord(key: key, context: InputContext(scope: self, evaluation: evaluation))
        }

        let verifier = RequestDependencyVerifier(scope: self, evaluation: evaluation)
        let caches = key.cachePolicy.retention == .scope ? [] : self.evaluator.caches

        // Check for a cached result.
        var stale: EvaluationRecord?
        for (index, cache) in caches.enumerated() {
            switch try await cache.lookup(key, verifier: verifier) {
            case let .hit(record):
                for earlierCache in caches[..<index] {
                    earlierCache.store(record)
                }
                return record
            case let .miss(staleRecord):
                stale = stale ?? staleRecord
            }
        }

        // Otherwise, compute a new result and cache it.
        let recorder = TraceRecorder()
        let value: any Sendable
        switch key.base {
        case let .request(request):
            tracer.emit(.bodyStarted(evaluation))
            defer { tracer.emit(.bodyFinished(evaluation)) }
            value = try await request.evaluate(RequestEvaluationContext(scope: self, recorder: recorder, evaluation: evaluation))
        case .input:
            preconditionFailure("inputs should not be cached")
        }
        let (steps, observedStability) = recorder.finish()

        let record: EvaluationRecord
        let valueFingerprint: Fingerprint
        if let stale, valuesAreEqual(stale.value, value) {
            valueFingerprint = stale.valueFingerprint
        } else {
            valueFingerprint = .unique()
        }
        record = EvaluationRecord(key: key, value: value, valueFingerprint: valueFingerprint, steps: steps, stability: max(observedStability, .process))

        for cache in caches {
            cache.store(record)
        }

        return record
    }

    func currentValues(of dependencies: [AnyRequestKey]) async throws -> [DependencyValue] {
        if dependencies.count == 1 {
            return [try await currentValue(of: dependencies[0])]
        }
        return try await withThrowingTaskGroup(of: (Int, DependencyValue).self) { group in
            for (index, dependency) in dependencies.enumerated() {
                group.addTask {
                    (index, try await self.currentValue(of: dependency))
                }
            }
            var results = [DependencyValue?](repeating: nil, count: dependencies.count)
            for try await (index, value) in group {
                results[index] = value
            }
            return results.map { $0! }
        }
    }

    private func currentValue(of dependency: AnyRequestKey) async throws -> DependencyValue {
        do {
            return .value(try await record(for: dependency).valueFingerprint)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return .failed
        }
    }
}

package enum DependencyValue: Hashable, Sendable {
    case value(Fingerprint)
    case failed
}

final class TraceRecorder: Sendable {
    private struct State {
        var steps: [TraceStep] = []
        var stability = ResultStability.persistent
    }

    private let state = SWBMutex(State())

    func record(_ step: TraceStep, stability: ResultStability) {
        state.withLock { state in
            state.steps.append(step)
            state.stability = max(state.stability, stability)
        }
    }

    func finish() -> ([TraceStep], ResultStability) {
        state.withLock { ($0.steps, $0.stability) }
    }
}

private func valuesAreEqual(_ lhs: any Sendable, _ rhs: any Sendable) -> Bool {
    guard let lhs = lhs as? any Equatable else {
        return false
    }
    return lhs._isEqual(toAny: rhs)
}

extension Equatable {
    fileprivate func _isEqual(toAny other: Any) -> Bool {
        guard let other = other as? Self else {
            return false
        }
        return self == other
    }
}

package struct Fingerprint: Hashable, Sendable, CustomStringConvertible {
    package let bytes: ByteString

    package init(bytes: ByteString) {
        self.bytes = bytes
    }

    package static func value(_ serializedValue: ByteString) -> Fingerprint {
        let context = SHA256Context()
        context.add(string: "value")
        context.add(bytes: [0])
        context.add(bytes: serializedValue.bytes)
        return Fingerprint(bytes: context.signature)
    }

    private static let uniqueFingerprintCounter = Atomic<UInt64>(0)
    package static func unique() -> Fingerprint {
        let value = uniqueFingerprintCounter.wrappingAdd(1, ordering: .relaxed).newValue
        return Fingerprint(bytes: ByteString(encodingAsUTF8: "unique-\(value)"))
    }

    package var description: String {
        bytes.asString
    }
}

package struct TraceStep: Sendable {
    package let dependenciesWithFingerprints: [(AnyRequestKey, Fingerprint)]

    package var dependencies: [AnyRequestKey] {
        dependenciesWithFingerprints.map(\.0)
    }

    package init(dependenciesWithFingerprints: [(AnyRequestKey, Fingerprint)]) {
        self.dependenciesWithFingerprints = dependenciesWithFingerprints
    }
}

package enum ResultStability: Int, Comparable, Sendable {
    case persistent
    case process
    case scope

    package static func < (lhs: ResultStability, rhs: ResultStability) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

package final class EvaluationRecord: Sendable {
    // The type erased request and resulting value.
    package let key: AnyRequestKey
    package let value: any Sendable
    /// The value's fingerprint recorded by dependents
    package let valueFingerprint: Fingerprint
    /// The dependencies of this value.
    package let steps: [TraceStep]
    package let stability: ResultStability

    package init(key: AnyRequestKey, value: any Sendable, valueFingerprint: Fingerprint, steps: [TraceStep], stability: ResultStability) {
        self.key = key
        self.value = value
        self.valueFingerprint = valueFingerprint
        self.steps = steps
        self.stability = stability
    }
}

public struct InputContext: Sendable {
    public let fileSystem: any FSProxy
    private let scope: RequestEvaluationScope
    private let evaluation: EvaluationID

    init(scope: RequestEvaluationScope, evaluation: EvaluationID) {
        self.fileSystem = scope.evaluator.fs
        self.scope = scope
        self.evaluation = evaluation
    }

    public func trace(_ message: @autoclosure () -> String) {
        scope.tracer.emit(.logMessage(evaluation, message()))
    }
}

public struct RequestEvaluationContext: Sendable {
    let scope: RequestEvaluationScope
    let recorder: TraceRecorder
    let evaluation: EvaluationID

    init(scope: RequestEvaluationScope, recorder: TraceRecorder, evaluation: EvaluationID) {
        self.scope = scope
        self.recorder = recorder
        self.evaluation = evaluation
    }

    public func trace(_ message: @autoclosure () -> String) {
        scope.tracer.emit(.logMessage(evaluation, message()))
    }

    public func request<R: EvaluatorRequest>(_ request: R) async throws -> R.Value {
        let key = AnyRequestKey(request)
        let result = await Result { try await scope.record(for: key) }
        recordStep(keys: [key], results: [result])
        return try result.get().value as! R.Value
    }

    public func request<R: Input>(_ request: R) async throws -> R.Value {
        let key = AnyRequestKey(request)
        let result = await Result { try await scope.record(for: key) }
        recordStep(keys: [key], results: [result])
        return try result.get().value as! R.Value
    }

    public func request<R: EvaluatorRequest>(all requests: [R]) async throws -> [R.Value] {
        try await values(of: requests.map { AnyRequestKey($0) }).map { $0 as! R.Value }
    }

    public func request<R: Input>(all inputs: [R]) async throws -> [R.Value] {
        try await values(of: inputs.map { AnyRequestKey($0) }).map { $0 as! R.Value }
    }

    private func values(of keys: [AnyRequestKey]) async throws -> [any Sendable] {
        guard !keys.isEmpty else {
            return []
        }
        let results = await withTaskGroup(of: (Int, Result<EvaluationRecord, any Error>).self) { group in
            for (index, key) in keys.enumerated() {
                group.addTask {
                    (index, await Result { try await scope.record(for: key) })
                }
            }
            var results = [Result<EvaluationRecord, any Error>?](repeating: nil, count: keys.count)
            for await (index, result) in group {
                results[index] = result
            }
            return results.map { $0! }
        }
        recordStep(keys: keys, results: results)
        return try results.map { try $0.get().value }
    }

    private func recordStep(keys: [AnyRequestKey], results: [Result<EvaluationRecord, any Error>]) {
        var fingerprints: [Fingerprint] = []
        var stability = ResultStability.persistent
        for result in results {
            switch result {
            case let .success(record):
                fingerprints.append(record.valueFingerprint)
                stability = max(stability, record.stability)
            case .failure:
                fingerprints.append(.unique())
                stability = .scope
            }
        }
        recorder.record(TraceStep(dependenciesWithFingerprints: Array(zip(keys, fingerprints))), stability: stability)
    }
}

public protocol EvaluatorRequest: Hashable, Sendable {
    associatedtype Value: Sendable

    static var cachePolicy: RequestCachePolicy { get }

    func evaluate(_ context: RequestEvaluationContext) async throws -> Value
}

extension EvaluatorRequest {
    public static var cachePolicy: RequestCachePolicy {
        .default
    }
}


public protocol Input: Hashable, Sendable {
    associatedtype Value: Serializable & Sendable
    func ingest(_ context: InputContext) async throws -> Value
}

extension Input {
    fileprivate func ingestRecord(key: AnyRequestKey, context: InputContext) async throws -> EvaluationRecord {
        let value = try await ingest(context)
        let serializer = MsgPackSerializer()
        serializer.serialize(value)
        return EvaluationRecord(key: key, value: value, valueFingerprint: .value(serializer.byteString), steps: [], stability: .process)
    }
}

public struct AnyRequestKey: Hashable, Sendable, CustomStringConvertible {
    public enum Base: Sendable {
        case request(any EvaluatorRequest)
        case input(any Input)
    }

    public let base: Base

    public init<R: EvaluatorRequest>(_ request: R) {
        self.base = .request(request)
    }

    public init<I: Input>(_ input: I) {
        self.base = .input(input)
    }

    public var isInput: Bool {
        if case .input = base {
            return true
        }
        return false
    }

    package var requestType: ObjectIdentifier {
        ObjectIdentifier(type(of: erased))
    }

    package var cachePolicy: RequestCachePolicy {
        switch base {
        case let .request(request):
            return type(of: request).cachePolicy
        case .input:
            return .init(retention: .scope)
        }
    }

    private var erased: any Hashable & Sendable {
        switch base {
        case let .request(request):
            return request
        case let .input(input):
            return input
        }
    }

    public static func == (lhs: AnyRequestKey, rhs: AnyRequestKey) -> Bool {
        isEqual(lhs.erased, rhs.erased)
    }

    public func hash(into hasher: inout Hasher) {
        let erased = self.erased
        hasher.combine(ObjectIdentifier(type(of: erased)))
        erased.hash(into: &hasher)
    }

    public var description: String {
        "(\(erased))"
    }
}

private func isEqual<T: Hashable>(_ lhs: T, _ rhs: any Hashable) -> Bool {
    guard let rhs = rhs as? T else {
        return false
    }
    return lhs == rhs
}
