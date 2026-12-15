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

import Testing
import SWBCore
import SWBUtil
import Synchronization

struct Body<Value: Sendable>: Hashable, Sendable {
    let run: @Sendable (RequestEvaluationContext) async throws -> Value

    static func == (lhs: Body, rhs: Body) -> Bool {
        true
    }

    func hash(into hasher: inout Hasher) {
    }
}

protocol NamedRequest: EvaluatorRequest, CustomStringConvertible {
    var name: String { get }
    var body: Body<Value> { get }
}

extension NamedRequest {
    func evaluate(_ context: RequestEvaluationContext) async throws -> Value {
        try await body.run(context)
    }

    var description: String {
        name
    }
}

struct Computation: NamedRequest {
    typealias Value = Int
    let name: String
    let body: Body<Int>

    init(_ name: String, _ body: @escaping @Sendable (RequestEvaluationContext) async throws -> Int) {
        self.name = name
        self.body = Body(run: body)
    }
}

struct ScopedComputation: NamedRequest {
    static var cachePolicy: RequestCachePolicy {
        RequestCachePolicy(retention: .scope)
    }

    typealias Value = Int
    let name: String
    let body: Body<Int>

    init(_ name: String, _ body: @escaping @Sendable (RequestEvaluationContext) async throws -> Int) {
        self.name = name
        self.body = Body(run: body)
    }
}

struct BoundedComputation: NamedRequest {
    static var cachePolicy: RequestCachePolicy {
        RequestCachePolicy(maximumCount: 1)
    }

    typealias Value = Int
    let name: String
    let body: Body<Int>

    init(_ name: String, _ body: @escaping @Sendable (RequestEvaluationContext) async throws -> Int) {
        self.name = name
        self.body = Body(run: body)
    }
}

struct Opaque: Sendable {
    let value: Int
}

struct OpaqueComputation: NamedRequest {
    typealias Value = Opaque
    let name: String
    let body: Body<Opaque>

    init(_ name: String, _ body: @escaping @Sendable (RequestEvaluationContext) async throws -> Opaque) {
        self.name = name
        self.body = Body(run: body)
    }
}

final class Source: Hashable, Sendable {
    let name: String
    private let storage: SWBMutex<Int>

    init(_ value: Int, name: String = "source") {
        self.name = name
        storage = SWBMutex(value)
    }

    var value: Int {
        get { storage.withLock { $0 } }
        set { storage.withLock { $0 = newValue } }
    }

    static func == (lhs: Source, rhs: Source) -> Bool {
        lhs === rhs
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(ObjectIdentifier(self))
    }
}

struct SourceInput: Input, CustomStringConvertible {
    let source: Source

    func ingest(_ context: InputContext) -> Int {
        source.value
    }

    var description: String {
        source.name
    }
}

struct AsyncInput: Input, CustomStringConvertible {
    let name: String
    let ingest: @Sendable () async -> Int

    init(_ name: String, _ ingest: @escaping @Sendable () async -> Int) {
        self.name = name
        self.ingest = ingest
    }

    func ingest(_ context: InputContext) async -> Int {
        await ingest()
    }

    static func == (lhs: AsyncInput, rhs: AsyncInput) -> Bool {
        lhs.name == rhs.name
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(name)
    }

    var description: String {
        name
    }
}

struct TestError: Error, Equatable {
    let message: String
}

final class Counter: Sendable {
    private let count = SWBMutex(0)

    @discardableResult
    func increment() -> Int {
        count.withLock { count in
            count += 1
            return count
        }
    }

    var value: Int {
        count.withLock { $0 }
    }
}

final class EventSignal: RequestEvaluationObserver {
    private let predicate: @Sendable (RequestEvaluationEvent) -> Bool
    private let condition = WaitCondition()

    init(_ predicate: @escaping @Sendable (RequestEvaluationEvent) -> Bool) {
        self.predicate = predicate
    }

    func handle(_ event: RequestEvaluationEvent) {
        if predicate(event) {
            condition.signal()
        }
    }

    func wait() async {
        await condition.wait()
    }

    static func join() -> EventSignal {
        EventSignal { event in
            if case .requested(_, _, .joined) = event.kind {
                return true
            }
            return false
        }
    }
}

let allRequestTypes: [any EvaluatorRequest.Type] = [Computation.self, BoundedComputation.self, OpaqueComputation.self]

func makeEvaluator(fs: any FSProxy = PseudoFS()) -> (RequestEvaluator, RecordingRequestEvaluationObserver) {
    let trace = RecordingRequestEvaluationObserver()
    return (RequestEvaluator(fs: fs, requestTypes: allRequestTypes, observer: trace), trace)
}

func checkEvaluationInvariants(_ events: [RequestEvaluationEvent], sourceLocation: SourceLocation = #_sourceLocation) {
    enum Phase {
        case running
        case validating
        case body
        case finished
    }
    var phases: [EvaluationID: Phase] = [:]

    func expectPhase(_ id: EvaluationID, in expected: [Phase], for event: RequestEvaluationEvent.Kind) {
        #expect(phases[id].map { expected.contains($0) } == true, "unexpected \(event) for \(id) in phase \(String(describing: phases[id]))", sourceLocation: sourceLocation)
    }

    for event in events {
        switch event.kind {
        case let .requested(_, requester, resolution):
            if let requester {
                expectPhase(requester, in: [.validating, .body], for: event.kind)
            }
            if case let .evaluating(id) = resolution {
                #expect(phases[id] == nil, "\(id) started more than once", sourceLocation: sourceLocation)
                phases[id] = .running
            }
        case let .validationStarted(id):
            expectPhase(id, in: [.running], for: event.kind)
            phases[id] = .validating
        case let .validationFinished(id, _):
            expectPhase(id, in: [.validating], for: event.kind)
            phases[id] = .running
        case let .bodyStarted(id):
            expectPhase(id, in: [.running], for: event.kind)
            phases[id] = .body
        case let .bodyFinished(id):
            expectPhase(id, in: [.body], for: event.kind)
            phases[id] = .running
        case let .logMessage(id, _):
            expectPhase(id, in: [.body], for: event.kind)
        case let .finished(id):
            expectPhase(id, in: [.running, .validating], for: event.kind)
            phases[id] = .finished
        }
    }
    for (id, phase) in phases {
        #expect(phase == .finished, "\(id) never finished", sourceLocation: sourceLocation)
    }
}
