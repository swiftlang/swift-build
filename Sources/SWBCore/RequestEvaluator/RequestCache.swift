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

public struct RequestCachePolicy: Hashable, Sendable {
    public enum Retention: Hashable, Sendable {
        case scope
        case evaluator
    }

    public var retention: Retention

    public var timeToLive: Duration?
    public var maximumCount: Int?
    public var evictsUnderMemoryPressure: Bool

    public init(retention: Retention = .evaluator, timeToLive: Duration? = nil, maximumCount: Int? = nil, evictsUnderMemoryPressure: Bool = false) {
        self.retention = retention
        self.timeToLive = timeToLive
        self.maximumCount = maximumCount
        self.evictsUnderMemoryPressure = evictsUnderMemoryPressure
    }

    public static let `default` = RequestCachePolicy()
}

package protocol RequestCache: Sendable {
    func lookup(_ key: AnyRequestKey, verifier: RequestDependencyVerifier) async throws -> RequestCacheLookup
    func store(_ record: EvaluationRecord)
}

package enum RequestCacheLookup: Sendable {
    case hit(EvaluationRecord)
    case miss(stale: EvaluationRecord?)
}

package struct RequestDependencyVerifier: Sendable {
    let scope: RequestEvaluationScope
    let evaluation: EvaluationID

    package func currentValues(of dependencies: [AnyRequestKey]) async throws -> [DependencyValue] {
        try await scope.currentValues(of: dependencies)
    }

    package func validate(_ record: EvaluationRecord) async throws -> RequestEvaluationEvent.Validation {
        scope.tracer.emit(.validationStarted(evaluation))
        let result = try await firstInvalidation(of: record) ?? .valid
        scope.tracer.emit(.validationFinished(evaluation, result: result))
        return result
    }

    private func firstInvalidation(of record: EvaluationRecord) async throws -> RequestEvaluationEvent.Validation? {
        for step in record.steps {
            let current = try await currentValues(of: step.dependencies)
            for ((dependency, recorded), value) in zip(step.dependenciesWithFingerprints, current) {
                switch value {
                case .failed:
                    return .dependencyFailed(dependency)
                case let .value(fingerprint) where fingerprint != recorded:
                    return .dependencyChanged(dependency)
                case .value:
                    continue
                }
            }
        }
        return nil
    }
}

package final class InMemoryRequestCache: RequestCache {
    package typealias Instant = SuspendingClock.Instant

    private struct PerRequestCache: Sendable {
        let cache: HeavyCache<AnyRequestKey, EvaluationRecord>

        init(policy: RequestCachePolicy) {
            cache = HeavyCache<AnyRequestKey, EvaluationRecord>(
                maximumSize: policy.maximumCount,
                timeToLive: policy.timeToLive,
                evictionPolicy: policy.evictsUnderMemoryPressure ? .default(totalCostLimit: nil) : .never
            )
        }

        func get(_ key: AnyRequestKey) -> EvaluationRecord? {
            return cache[key]
        }

        func set(_ key: AnyRequestKey, _ record: EvaluationRecord?) {
            cache[key] = record
        }
    }

    private let perRequestCaches: [ObjectIdentifier: PerRequestCache]

    package init(requestTypes: [any EvaluatorRequest.Type]) {
        var perRequestCaches: [ObjectIdentifier: PerRequestCache] = [:]
        for requestType in requestTypes where requestType.cachePolicy.retention != .scope {
            perRequestCaches[ObjectIdentifier(requestType)] = PerRequestCache(policy: requestType.cachePolicy)
        }
        self.perRequestCaches = perRequestCaches
    }

    private func perRequestCache(for key: AnyRequestKey) -> PerRequestCache? {
        if key.isInput || key.cachePolicy.retention == .scope {
            return nil
        }
        guard let perRequestCache = perRequestCaches[key.requestType] else {
            preconditionFailure("request type of \(key) was not registered with the evaluator")
        }
        return perRequestCache
    }

    package func lookup(_ key: AnyRequestKey, verifier: RequestDependencyVerifier) async throws -> RequestCacheLookup {
        guard let record = perRequestCache(for: key)?.get(key) else {
            return .miss(stale: nil)
        }
        return try await verifier.validate(record) == .valid ? .hit(record) : .miss(stale: record)
    }

    package func store(_ record: EvaluationRecord) {
        perRequestCache(for: record.key)?.set(record.key, record.stability == .scope ? nil : record)
    }
}
