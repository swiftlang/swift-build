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

import SWBUtil
import Synchronization

public protocol RequestEvaluationObserver: Sendable {
    func handle(_ event: RequestEvaluationEvent)
}

public struct EvaluationID: Hashable, Sendable, CustomStringConvertible {
    public let rawValue: UInt64

    public var description: String {
        "#\(rawValue)"
    }
}

public struct ScopeID: Hashable, Sendable, CustomStringConvertible {
    public let rawValue: UInt64

    public var description: String {
        "scope \(rawValue)"
    }
}

public struct RequestEvaluationEvent: Sendable {
    public let scope: ScopeID
    public let kind: Kind

    public enum Kind: Sendable {
        case requested(AnyRequestKey, requester: EvaluationID?, resolution: Resolution)
        case validationStarted(EvaluationID)
        case validationFinished(EvaluationID, result: Validation)
        case bodyStarted(EvaluationID)
        case bodyFinished(EvaluationID)
        case logMessage(EvaluationID, String)
        case finished(EvaluationID)
    }

    public enum Resolution: Hashable, Sendable {
        case reused(succeeded: Bool)
        case joined(EvaluationID)
        case evaluating(EvaluationID)
        case cycle(RequestCycleError)
    }

    public enum Validation: Hashable, Sendable {
        case valid
        case dependencyChanged(AnyRequestKey)
        case dependencyFailed(AnyRequestKey)
    }
}

struct RequestEvaluationTracer: Sendable {
    let scope: ScopeID
    let observers: [any RequestEvaluationObserver]

    var isEnabled: Bool {
        !observers.isEmpty
    }

    func emit(_ kind: @autoclosure () -> RequestEvaluationEvent.Kind) {
        guard isEnabled else {
            return
        }
        let event = RequestEvaluationEvent(scope: scope, kind: kind())
        for observer in observers {
            observer.handle(event)
        }
    }
}

package final class RecordingRequestEvaluationObserver: RequestEvaluationObserver {
    private let recorded = SWBMutex<[RequestEvaluationEvent]>([])

    package init() {
    }

    package func handle(_ event: RequestEvaluationEvent) {
        recorded.withLock { $0.append(event) }
    }

    package var events: [RequestEvaluationEvent] {
        recorded.withLock { $0 }
    }

    package func resolutions(of key: AnyRequestKey) -> [RequestEvaluationEvent.Resolution] {
        events.compactMap { event in
            guard case let .requested(requestedKey, _, resolution) = event.kind, requestedKey == key else {
                return nil
            }
            return resolution
        }
    }

    package func evaluations(of key: AnyRequestKey) -> [EvaluationID] {
        resolutions(of: key).compactMap { resolution in
            guard case let .evaluating(id) = resolution else {
                return nil
            }
            return id
        }
    }

    package func key(of id: EvaluationID) -> AnyRequestKey? {
        for event in events {
            if case let .requested(key, _, .evaluating(evaluation)) = event.kind, evaluation == id {
                return key
            }
        }
        return nil
    }

    package func requester(of id: EvaluationID) -> EvaluationID? {
        for event in events {
            if case let .requested(_, requester, .evaluating(evaluation)) = event.kind, evaluation == id {
                return requester
            }
        }
        return nil
    }

    package func bodyRuns(of key: AnyRequestKey) -> Int {
        let ids = Set(evaluations(of: key))
        return events.count { event in
            guard case let .bodyStarted(id) = event.kind else {
                return false
            }
            return ids.contains(id)
        }
    }

    package func validations(of key: AnyRequestKey) -> [RequestEvaluationEvent.Validation] {
        let ids = Set(evaluations(of: key))
        return events.compactMap { event in
            guard case let .validationFinished(id, result) = event.kind, ids.contains(id) else {
                return nil
            }
            return result
        }
    }

    package func invalidations(of key: AnyRequestKey) -> [RequestEvaluationEvent.Validation] {
        validations(of: key).filter { $0 != .valid }
    }

    package func logMessages(of key: AnyRequestKey) -> [String] {
        let ids = Set(evaluations(of: key))
        return events.compactMap { event in
            guard case let .logMessage(id, message) = event.kind, ids.contains(id) else {
                return nil
            }
            return message
        }
    }
}

extension RecordingRequestEvaluationObserver {
    package func resolutions(of request: some EvaluatorRequest) -> [RequestEvaluationEvent.Resolution] { resolutions(of: AnyRequestKey(request)) }
    package func resolutions(of input: some Input) -> [RequestEvaluationEvent.Resolution] { resolutions(of: AnyRequestKey(input)) }
    package func evaluations(of request: some EvaluatorRequest) -> [EvaluationID] { evaluations(of: AnyRequestKey(request)) }
    package func evaluations(of input: some Input) -> [EvaluationID] { evaluations(of: AnyRequestKey(input)) }
    package func bodyRuns(of request: some EvaluatorRequest) -> Int { bodyRuns(of: AnyRequestKey(request)) }
    package func bodyRuns(of input: some Input) -> Int { bodyRuns(of: AnyRequestKey(input)) }
    package func validations(of request: some EvaluatorRequest) -> [RequestEvaluationEvent.Validation] { validations(of: AnyRequestKey(request)) }
    package func invalidations(of request: some EvaluatorRequest) -> [RequestEvaluationEvent.Validation] { invalidations(of: AnyRequestKey(request)) }
    package func logMessages(of request: some EvaluatorRequest) -> [String] { logMessages(of: AnyRequestKey(request)) }
    package func logMessages(of input: some Input) -> [String] { logMessages(of: AnyRequestKey(input)) }
}
