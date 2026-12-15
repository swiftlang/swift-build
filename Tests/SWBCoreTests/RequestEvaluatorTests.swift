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

@Suite
fileprivate struct RequestEvaluatorTests {
    @Test func evaluatesRequest() async throws {
        let (evaluator, trace) = makeEvaluator()
        let answer = Computation("answer") { _ in 42 }
        #expect(try await evaluator.makeScope().evaluate(answer) == 42)
        #expect(trace.bodyRuns(of: answer) == 1)
    }

    @Test func evaluatesDependencies() async throws {
        let (evaluator, trace) = makeEvaluator()
        let a = Computation("a") { _ in 2 }
        let b = Computation("b") { _ in 3 }
        let product = Computation("product") { context in
            try await context.request(a) * context.request(b)
        }
        #expect(try await evaluator.makeScope().evaluate(product) == 6)
        #expect(trace.bodyRuns(of: a) == 1)
        #expect(trace.bodyRuns(of: b) == 1)
        #expect(trace.bodyRuns(of: product) == 1)
    }

    @Test func distinctRequestsAreEvaluatedSeparately() async throws {
        let (evaluator, trace) = makeEvaluator()
        let one = Computation("one") { _ in 1 }
        let two = Computation("two") { _ in 2 }
        let scope = evaluator.makeScope()
        #expect(try await scope.evaluate(one) == 1)
        #expect(try await scope.evaluate(two) == 2)
        #expect(trace.bodyRuns(of: one) == 1)
        #expect(trace.bodyRuns(of: two) == 1)
    }

    @Test func requestIsEvaluatedOncePerScope() async throws {
        let (evaluator, trace) = makeEvaluator()
        let request = Computation("request") { _ in 1 }
        let scope = evaluator.makeScope()
        #expect(try await scope.evaluate(request) == 1)
        #expect(try await scope.evaluate(request) == 1)
        #expect(trace.bodyRuns(of: request) == 1)
        let id = try #require(trace.evaluations(of: request).only)
        #expect(trace.resolutions(of: request) == [.evaluating(id), .reused(succeeded: true)])
    }

    @Test func sharedDependencyIsEvaluatedOnce() async throws {
        let (evaluator, trace) = makeEvaluator()
        let shared = Computation("shared") { _ in 10 }
        let left = Computation("left") { try await $0.request(shared) + 1 }
        let right = Computation("right") { try await $0.request(shared) + 2 }
        let root = Computation("root") { context in
            try await context.request(left) + context.request(right)
        }
        #expect(try await evaluator.makeScope().evaluate(root) == 23)
        #expect(trace.bodyRuns(of: shared) == 1)
    }

    @Test func concurrentEvaluationsShareOneComputation() async throws {
        let (evaluator, trace) = makeEvaluator()
        let started = WaitCondition()
        let proceed = WaitCondition()
        let request = Computation("slow") { _ in
            started.signal()
            await proceed.wait()
            return 7
        }
        let joined = EventSignal.join()
        let scope = evaluator.makeScope(observer: joined)
        async let first = scope.evaluate(request)
        await started.wait()
        async let second = scope.evaluate(request)
        await joined.wait()
        proceed.signal()
        #expect(try await [first, second] == [7, 7])
        #expect(trace.bodyRuns(of: request) == 1)
        let id = try #require(trace.evaluations(of: request).only)
        #expect(trace.resolutions(of: request) == [.evaluating(id), .joined(id)])
    }

    @Test func inputIsIngestedOncePerScope() async throws {
        let (evaluator, trace) = makeEvaluator()
        let source = Source(5)
        let input = SourceInput(source: source)
        let left = Computation("left") { try await $0.request(input) }
        let right = Computation("right") { try await $0.request(input) * 2 }

        let scope = evaluator.makeScope()
        #expect(try await scope.evaluate(left) == 5)
        #expect(try await scope.evaluate(right) == 10)
        #expect(trace.bodyRuns(of: input) == 1)

        let nextScope = evaluator.makeScope()
        #expect(try await nextScope.evaluate(left) == 5)
        #expect(try await nextScope.evaluate(right) == 10)
        #expect(trace.bodyRuns(of: input) == 2)
        #expect(trace.bodyRuns(of: left) == 1)
        #expect(trace.bodyRuns(of: right) == 1)
    }

    @Test func resultWithoutDependenciesIsReusedAcrossScopes() async throws {
        let (evaluator, trace) = makeEvaluator()
        let request = Computation("constant") { _ in 3 }
        #expect(try await evaluator.makeScope().evaluate(request) == 3)
        #expect(try await evaluator.makeScope().evaluate(request) == 3)
        #expect(trace.bodyRuns(of: request) == 1)
        #expect(trace.validations(of: request) == [.valid])
    }

    @Test func resultIsReusedWhenInputsAreUnchanged() async throws {
        let (evaluator, trace) = makeEvaluator()
        let source = Source(1)
        let reader = Computation("reader") { try await $0.request(SourceInput(source: source)) }
        let dependent = Computation("dependent") { try await $0.request(reader) + 100 }
        #expect(try await evaluator.makeScope().evaluate(dependent) == 101)
        #expect(try await evaluator.makeScope().evaluate(dependent) == 101)
        #expect(trace.bodyRuns(of: reader) == 1)
        #expect(trace.bodyRuns(of: dependent) == 1)
        #expect(trace.validations(of: dependent) == [.valid])
        #expect(trace.validations(of: reader) == [.valid])
    }

    @Test func changedInputInvalidatesDependents() async throws {
        let (evaluator, trace) = makeEvaluator()
        let source = Source(1)
        let input = SourceInput(source: source)
        let reader = Computation("reader") { try await $0.request(input) }
        let dependent = Computation("dependent") { try await $0.request(reader) + 100 }
        #expect(try await evaluator.makeScope().evaluate(dependent) == 101)

        source.value = 2
        #expect(try await evaluator.makeScope().evaluate(dependent) == 102)
        #expect(trace.bodyRuns(of: reader) == 2)
        #expect(trace.bodyRuns(of: dependent) == 2)
        #expect(trace.invalidations(of: reader) == [.dependencyChanged(AnyRequestKey(input))])
        #expect(trace.invalidations(of: dependent) == [.dependencyChanged(AnyRequestKey(reader))])
    }

    @Test func inputChangesAreNotObservedWithinAScope() async throws {
        let (evaluator, trace) = makeEvaluator()
        let source = Source(1)
        let input = SourceInput(source: source)
        let reader = Computation("reader") { try await $0.request(input) }
        let scope = evaluator.makeScope()
        #expect(try await scope.evaluate(reader) == 1)
        source.value = 2
        #expect(try await scope.evaluate(reader) == 1)
        #expect(trace.bodyRuns(of: input) == 1)
    }

    @Test func unchangedEquatableResultStopsInvalidation() async throws {
        let (evaluator, trace) = makeEvaluator()
        let source = Source(4)
        let parity = Computation("parity") { try await $0.request(SourceInput(source: source)) % 2 }
        let dependent = Computation("dependent") { try await $0.request(parity) + 10 }
        #expect(try await evaluator.makeScope().evaluate(dependent) == 10)

        source.value = 6
        #expect(try await evaluator.makeScope().evaluate(dependent) == 10)
        #expect(trace.bodyRuns(of: parity) == 2)
        #expect(trace.bodyRuns(of: dependent) == 1)
        #expect(trace.validations(of: dependent) == [.valid])

        source.value = 8
        #expect(try await evaluator.makeScope().evaluate(dependent) == 10)
        #expect(trace.bodyRuns(of: parity) == 3)
        #expect(trace.bodyRuns(of: dependent) == 1)

        source.value = 9
        #expect(try await evaluator.makeScope().evaluate(dependent) == 11)
        #expect(trace.bodyRuns(of: parity) == 4)
        #expect(trace.bodyRuns(of: dependent) == 2)
    }

    @Test func recomputedNonEquatableResultInvalidatesDependents() async throws {
        let (evaluator, trace) = makeEvaluator()
        let source = Source(4)
        let parity = OpaqueComputation("parity") { try await Opaque(value: $0.request(SourceInput(source: source)) % 2) }
        let dependent = Computation("dependent") { try await $0.request(parity).value + 10 }
        #expect(try await evaluator.makeScope().evaluate(dependent) == 10)

        source.value = 6
        #expect(try await evaluator.makeScope().evaluate(dependent) == 10)
        #expect(trace.bodyRuns(of: parity) == 2)
        #expect(trace.bodyRuns(of: dependent) == 2)
        #expect(trace.invalidations(of: dependent) == [.dependencyChanged(AnyRequestKey(parity))])
    }

    @Test func invalidationIsTransitive() async throws {
        let (evaluator, trace) = makeEvaluator()
        let source = Source(1)
        let bottom = Computation("bottom") { try await $0.request(SourceInput(source: source)) }
        let middle = Computation("middle") { try await $0.request(bottom) * 10 }
        let top = Computation("top") { try await $0.request(middle) + 1 }
        #expect(try await evaluator.makeScope().evaluate(top) == 11)

        source.value = 2
        #expect(try await evaluator.makeScope().evaluate(top) == 21)
        #expect(trace.bodyRuns(of: bottom) == 2)
        #expect(trace.bodyRuns(of: middle) == 2)
        #expect(trace.bodyRuns(of: top) == 2)
    }

    @Test func onlyAffectedRequestsAreRecomputed() async throws {
        let (evaluator, trace) = makeEvaluator()
        let firstSource = Source(1)
        let secondSource = Source(2)
        let first = Computation("first") { try await $0.request(SourceInput(source: firstSource)) }
        let second = Computation("second") { try await $0.request(SourceInput(source: secondSource)) }
        let scope = evaluator.makeScope()
        #expect(try await scope.evaluate(first) == 1)
        #expect(try await scope.evaluate(second) == 2)

        secondSource.value = 3
        let nextScope = evaluator.makeScope()
        #expect(try await nextScope.evaluate(first) == 1)
        #expect(try await nextScope.evaluate(second) == 3)
        #expect(trace.bodyRuns(of: first) == 1)
        #expect(trace.bodyRuns(of: second) == 2)
    }

    @Test func revertedInputProducesCorrectResult() async throws {
        let (evaluator, _) = makeEvaluator()
        let source = Source(1)
        let reader = Computation("reader") { try await $0.request(SourceInput(source: source)) }
        #expect(try await evaluator.makeScope().evaluate(reader) == 1)
        source.value = 2
        #expect(try await evaluator.makeScope().evaluate(reader) == 2)
        source.value = 1
        #expect(try await evaluator.makeScope().evaluate(reader) == 1)
    }

    @Test func evaluatorsDoNotShareCaches() async throws {
        let (firstEvaluator, firstTrace) = makeEvaluator()
        let (secondEvaluator, secondTrace) = makeEvaluator()
        let request = Computation("request") { _ in 1 }
        #expect(try await firstEvaluator.makeScope().evaluate(request) == 1)
        #expect(try await secondEvaluator.makeScope().evaluate(request) == 1)
        #expect(firstTrace.bodyRuns(of: request) == 1)
        #expect(secondTrace.bodyRuns(of: request) == 1)
    }

    @Test func scopeRetainedRequestIsRecomputedInEachScope() async throws {
        let (evaluator, trace) = makeEvaluator()
        let request = ScopedComputation("scoped") { _ in 1 }

        let scope = evaluator.makeScope()
        #expect(try await scope.evaluate(request) == 1)
        #expect(try await scope.evaluate(request) == 1)
        #expect(trace.bodyRuns(of: request) == 1)

        #expect(try await evaluator.makeScope().evaluate(request) == 1)
        #expect(trace.bodyRuns(of: request) == 2)
    }

    @Test func maximumCountBoundsCachedResults() async throws {
        let (evaluator, trace) = makeEvaluator()
        let first = BoundedComputation("first") { _ in 1 }
        let second = BoundedComputation("second") { _ in 2 }

        let scope = evaluator.makeScope()
        #expect(try await scope.evaluate(first) == 1)
        #expect(try await scope.evaluate(second) == 2)

        let nextScope = evaluator.makeScope()
        #expect(try await nextScope.evaluate(first) == 1)
        #expect(try await nextScope.evaluate(second) == 2)
        #expect(trace.bodyRuns(of: first) + trace.bodyRuns(of: second) >= 3)
    }

    @Test func batchedRequestsReturnValuesInOrder() async throws {
        let (evaluator, _) = makeEvaluator()
        let requests = [3, 1, 2].map { value in Computation("value-\(value)") { _ in value } }
        let root = Computation("root") { context in
            try await context.request(all: requests).reduce(0) { $0 * 10 + $1 }
        }
        #expect(try await evaluator.makeScope().evaluate(root) == 312)
    }

    @Test func batchedRequestsAreEvaluatedConcurrently() async throws {
        let (evaluator, _) = makeEvaluator()
        let conditions = (0..<3).map { _ in WaitCondition() }
        let requests = conditions.indices.map { index in
            Computation("request-\(index)") { _ in
                conditions[index].signal()
                for condition in conditions {
                    await condition.wait()
                }
                return index
            }
        }
        let root = Computation("root") { try await $0.request(all: requests).reduce(0, +) }
        #expect(try await evaluator.makeScope().evaluate(root) == 3)
    }

    @Test func batchChangeRecomputesOnlyAffectedElements() async throws {
        let (evaluator, trace) = makeEvaluator()
        let firstSource = Source(1)
        let secondSource = Source(2)
        let first = Computation("first") { try await $0.request(SourceInput(source: firstSource)) }
        let second = Computation("second") { try await $0.request(SourceInput(source: secondSource)) }
        let root = Computation("root") { try await $0.request(all: [first, second]).reduce(0, +) }
        #expect(try await evaluator.makeScope().evaluate(root) == 3)
        #expect(try await evaluator.makeScope().evaluate(root) == 3)
        #expect(trace.bodyRuns(of: root) == 1)

        secondSource.value = 5
        #expect(try await evaluator.makeScope().evaluate(root) == 6)
        #expect(trace.bodyRuns(of: root) == 2)
        #expect(trace.bodyRuns(of: first) == 1)
        #expect(trace.bodyRuns(of: second) == 2)
        #expect(trace.invalidations(of: root) == [.dependencyChanged(AnyRequestKey(second))])
    }

    @Test func batchedInputsReturnValuesInOrder() async throws {
        let (evaluator, _) = makeEvaluator()
        let inputs = [3, 1, 2].map { SourceInput(source: Source($0, name: "source-\($0)")) }
        let root = Computation("root") { context in
            try await context.request(all: inputs).reduce(0) { $0 * 10 + $1 }
        }
        #expect(try await evaluator.makeScope().evaluate(root) == 312)
        #expect(try await evaluator.makeScope().evaluate(Computation("empty") { try await $0.request(all: [SourceInput]()).count }) == 0)
    }

    @Test func batchedInputsAreIngestedConcurrently() async throws {
        let (evaluator, _) = makeEvaluator()
        let conditions = (0..<3).map { _ in WaitCondition() }
        let inputs = conditions.indices.map { index in
            AsyncInput("input-\(index)") {
                conditions[index].signal()
                for condition in conditions {
                    await condition.wait()
                }
                return index
            }
        }
        let root = Computation("root") { try await $0.request(all: inputs).reduce(0, +) }
        #expect(try await evaluator.makeScope().evaluate(root) == 3)
    }

    @Test func batchedInputsAreIngestedOncePerScope() async throws {
        let (evaluator, trace) = makeEvaluator()
        let input = SourceInput(source: Source(1))
        let root = Computation("root") { context in
            try await context.request(all: [input, input]).reduce(0, +) + context.request(input)
        }
        #expect(try await evaluator.makeScope().evaluate(root) == 3)
        #expect(trace.bodyRuns(of: input) == 1)
    }

    @Test func batchedInputChangeInvalidatesDependent() async throws {
        let (evaluator, trace) = makeEvaluator()
        let firstSource = Source(1, name: "first")
        let secondSource = Source(2, name: "second")
        let first = SourceInput(source: firstSource)
        let second = SourceInput(source: secondSource)
        let root = Computation("root") { try await $0.request(all: [first, second]).reduce(0, +) }
        #expect(try await evaluator.makeScope().evaluate(root) == 3)
        #expect(try await evaluator.makeScope().evaluate(root) == 3)
        #expect(trace.bodyRuns(of: root) == 1)
        #expect(trace.validations(of: root) == [.valid])

        secondSource.value = 5
        #expect(try await evaluator.makeScope().evaluate(root) == 6)
        #expect(trace.bodyRuns(of: root) == 2)
        #expect(trace.invalidations(of: root) == [.dependencyChanged(AnyRequestKey(second))])
    }

    @Test func batchedInputFailurePropagates() async throws {
        let fs = PseudoFS()
        let present = Path.root.join("present")
        try fs.write(present, contents: "contents")
        let (evaluator, trace) = makeEvaluator(fs: fs)
        let root = Computation("root") { context in
            try await context.request(all: [FileContentsInput(path: present), FileContentsInput(path: Path.root.join("missing"))]).count
        }
        await #expect(throws: (any Error).self) {
            try await evaluator.makeScope().evaluate(root)
        }
        #expect(trace.bodyRuns(of: FileContentsInput(path: present)) == 1)
    }

    @Test func errorsPropagateToDependents() async throws {
        let (evaluator, trace) = makeEvaluator()
        let failing = Computation("failing") { _ in throw TestError(message: "failed") }
        let dependent = Computation("dependent") { try await $0.request(failing) + 1 }
        await #expect(throws: TestError(message: "failed")) {
            try await evaluator.makeScope().evaluate(dependent)
        }
        #expect(trace.bodyRuns(of: failing) == 1)
        #expect(trace.bodyRuns(of: dependent) == 1)
    }

    @Test func errorsAreNotCachedAcrossScopes() async throws {
        let (evaluator, trace) = makeEvaluator()
        let failing = Computation("failing") { _ in throw TestError(message: "failed") }
        for _ in 0..<2 {
            await #expect(throws: TestError(message: "failed")) {
                try await evaluator.makeScope().evaluate(failing)
            }
        }
        #expect(trace.bodyRuns(of: failing) == 2)
    }

    @Test func resultsWhichObservedErrorsAreNotCachedAcrossScopes() async throws {
        let (evaluator, trace) = makeEvaluator()
        let failing = Computation("failing") { _ in throw TestError(message: "failed") }
        let tolerant = Computation("tolerant") { context in
            (try? await context.request(failing)) ?? -1
        }

        let scope = evaluator.makeScope()
        #expect(try await scope.evaluate(tolerant) == -1)
        #expect(try await scope.evaluate(tolerant) == -1)
        #expect(trace.bodyRuns(of: tolerant) == 1)

        #expect(try await evaluator.makeScope().evaluate(tolerant) == -1)
        #expect(trace.bodyRuns(of: tolerant) == 2)
        #expect(trace.bodyRuns(of: failing) == 2)
    }

    @Test func recoveryFromErrorIsObservedInNextScope() async throws {
        let (evaluator, _) = makeEvaluator()
        let source = Source(0)
        let checked = Computation("checked") { context in
            let value = try await context.request(SourceInput(source: source))
            guard value > 0 else {
                throw TestError(message: "not positive")
            }
            return value
        }
        await #expect(throws: TestError(message: "not positive")) {
            try await evaluator.makeScope().evaluate(checked)
        }
        source.value = 1
        #expect(try await evaluator.makeScope().evaluate(checked) == 1)
    }

    @Test func cancelledEvaluationIsNotCached() async throws {
        let (evaluator, trace) = makeEvaluator()
        let attempts = Counter()
        let started = WaitCondition()
        let blocker = CancellableWaitCondition()
        let request = Computation("request") { _ in
            if attempts.increment() == 1 {
                started.signal()
                try await blocker.wait()
            }
            return 42
        }
        let scope = evaluator.makeScope()
        let task = Task { try await scope.evaluate(request) }
        await started.wait()
        task.cancel()
        await #expect(throws: CancellationError.self) {
            try await task.value
        }

        #expect(try await scope.evaluate(request) == 42)
        #expect(trace.bodyRuns(of: request) == 2)
        #expect(trace.evaluations(of: request).count == 2)
        checkEvaluationInvariants(trace.events)
    }

    @Test func waitersRecomputeWhenEvaluationIsCancelled() async throws {
        let (evaluator, trace) = makeEvaluator()
        let attempts = Counter()
        let started = WaitCondition()
        let blocker = CancellableWaitCondition()
        let request = Computation("request") { _ in
            if attempts.increment() == 1 {
                started.signal()
                try await blocker.wait()
            }
            return 42
        }
        let joined = EventSignal.join()
        let scope = evaluator.makeScope(observer: joined)
        let cancelled = Task { try await scope.evaluate(request) }
        await started.wait()
        let waiter = Task { try await scope.evaluate(request) }
        await joined.wait()
        cancelled.cancel()

        await #expect(throws: CancellationError.self) {
            try await cancelled.value
        }
        #expect(try await waiter.value == 42)
        #expect(trace.bodyRuns(of: request) == 2)

        let evaluations = trace.evaluations(of: request)
        try #require(evaluations.count == 2)
        #expect(trace.resolutions(of: request) == [.evaluating(evaluations[0]), .joined(evaluations[0]), .evaluating(evaluations[1])])
        checkEvaluationInvariants(trace.events)
    }

    @Test func diagnosesSelfCycle() async throws {
        let (evaluator, trace) = makeEvaluator()
        let request = Computation("self") { context in
            try await context.request(Computation("self") { _ in 0 })
        }
        let error = await #expect(throws: RequestCycleError.self) {
            try await evaluator.makeScope().evaluate(request)
        }
        #expect(error?.cycle == ["(self)", "(self)"])
        let id = try #require(trace.evaluations(of: request).only)
        #expect(try trace.resolutions(of: request) == [.evaluating(id), .cycle(#require(error))])
    }

    @Test func diagnosesIndirectCycle() async throws {
        let (evaluator, _) = makeEvaluator()
        let a = Computation("a") { context in
            try await context.request(Computation("b") { context in
                try await context.request(Computation("c") { context in
                    try await context.request(Computation("a") { _ in 0 })
                })
            })
        }
        let error = await #expect(throws: RequestCycleError.self) {
            try await evaluator.makeScope().evaluate(a)
        }
        #expect(error?.cycle == ["(a)", "(b)", "(c)", "(a)"])
        #expect(error?.description == "cycle in request dependencies: (a) -> (b) -> (c) -> (a)")
    }

    @Test func cycleOnlyIncludesRequestsInTheCycle() async throws {
        let (evaluator, _) = makeEvaluator()
        let root = Computation("root") { context in
            try await context.request(Computation("a") { context in
                try await context.request(Computation("b") { context in
                    try await context.request(Computation("a") { _ in 0 })
                })
            })
        }
        let error = await #expect(throws: RequestCycleError.self) {
            try await evaluator.makeScope().evaluate(root)
        }
        #expect(error?.cycle == ["(a)", "(b)", "(a)"])
    }

    @Test func diagnosesCycleBetweenConcurrentEvaluations() async throws {
        let (evaluator, trace) = makeEvaluator()
        let aStarted = WaitCondition()
        let bStarted = WaitCondition()
        let a = Computation("a") { context in
            aStarted.signal()
            await bStarted.wait()
            return try await context.request(Computation("b") { _ in 0 })
        }
        let b = Computation("b") { context in
            bStarted.signal()
            await aStarted.wait()
            return try await context.request(Computation("a") { _ in 0 })
        }
        let scope = evaluator.makeScope()
        async let aResult = Result { try await scope.evaluate(a) }
        async let bResult = Result { try await scope.evaluate(b) }

        for result in await [aResult, bResult] {
            let error = try #require(result.failureValue(as: RequestCycleError.self))
            #expect(error.cycle.count == 3)
            #expect(error.cycle.first == error.cycle.last)
            #expect(Set(error.cycle) == ["(a)", "(b)"])
        }
        #expect(trace.bodyRuns(of: a) == 1)
        #expect(trace.bodyRuns(of: b) == 1)
        checkEvaluationInvariants(trace.events)
    }

    @Test func nonCyclicConcurrentDependencyIsNotDiagnosedAsCycle() async throws {
        let (evaluator, trace) = makeEvaluator()
        let leafStarted = WaitCondition()
        let proceed = WaitCondition()
        let leaf = Computation("leaf") { _ in
            leafStarted.signal()
            await proceed.wait()
            return 1
        }
        let first = Computation("first") { try await $0.request(leaf) + 10 }
        let second = Computation("second") { try await $0.request(leaf) + 20 }
        let joined = EventSignal.join()
        let scope = evaluator.makeScope(observer: joined)
        async let firstValue = scope.evaluate(first)
        await leafStarted.wait()
        async let secondValue = scope.evaluate(second)
        await joined.wait()
        proceed.signal()
        #expect(try await [firstValue, secondValue] == [11, 21])
        #expect(trace.bodyRuns(of: leaf) == 1)
    }
}

fileprivate extension Result {
    func failureValue<E: Error>(as type: E.Type) -> E? {
        if case let .failure(error) = self {
            return error as? E
        }
        return nil
    }
}
