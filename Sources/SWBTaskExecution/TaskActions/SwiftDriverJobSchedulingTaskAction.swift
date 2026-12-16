//===----------------------------------------------------------------------===//
//
// This source file is part of the Swift open source project
//
// Copyright (c) 2025 Apple Inc. and the Swift project authors
// Licensed under Apache License v2.0 with Runtime Library Exception
//
// See http://swift.org/LICENSE.txt for license information
// See http://swift.org/CONTRIBUTORS.txt for the list of Swift project authors
//
//===----------------------------------------------------------------------===//

public import SWBUtil
import SWBLibc
public import SWBCore
public import enum SWBLLBuild.BuildValueKind
import Foundation
import SWBProtocol

open class SwiftDriverJobSchedulingTaskAction: TaskAction {
    public override class var toolIdentifier: String {
        assertionFailure("Subclass responsibility")
        return ""
    }

    /// Bump when the set of dependencies this action registers changes, so existing commands rerun once and record them.
    private static let dependencyRegistrationVersion = 2

    public override func computeInitialSignature() -> ByteString {
        let md5 = InsecureHashContext()
        md5.add(bytes: super.computeInitialSignature())
        md5.add(number: Self.dependencyRegistrationVersion)
        return md5.signature
    }


     private enum State {
         /// The action is in it's initial state, and has not yet performed any work
         case initial
         /// The action is waiting for execution inputs to be produced. Execution inputs include everything that would be considered an input to a standalone invocation of the driver (source files, output file map, gate tasks, etc.).
         case waitingForExecutionInputs(openExecutionInputIDs: Set<UInt>, jobTaskIDBase: UInt)
         /// The action has requested the CASFS ingestion for the scanner, and is waiting for it to finish before planning.
         case ingestingCASFS(jobTaskIDBase: UInt)
         /// The action has requested a planning task for a target, and is waiting for the resulting planned build.
         case planning(jobTaskIDBase: UInt)
         /// A planned build is available, and the action is requesting and running tasks for individual jobs.
         case requestingDriverJobs(primaryJobsTaskIDs: Set<UInt>, secondaryJobTaskIDs: Set<UInt>, discoveredJobTaskIDs: Set<UInt>, jobTaskIDBase: UInt)

         /// A dependency of the action failed.
         case failedDependencies
         /// The action failed internally
         case executionError(any Error)

         mutating func reset() {
             self = .initial
         }
     }

    private var state = State.initial

    public override func taskSetup(_ task: any ExecutableTask, executionDelegate: any TaskExecutionDelegate, dynamicExecutionDelegate: any DynamicTaskExecutionDelegate) {
        state.reset()

        // Request execution inputs and move to the `waitingForExecutionInputs` state
        if let executionInputs = task.executionInputs {
            let openExecutionInputIDs = Set(executionInputs.indices.map(UInt.init))
            // `jobTaskIDBase` represents the first ID corresponding to a planned driver job. 0..<executionInputs.count are execution input IDs, executionInputs.count is the dynamic planning ID, executionInputs.count + 1 is the CASFS ingestion ID, and (executionInputs.count + 2)... are driver job IDs.
            let jobTaskIDBase = UInt(executionInputs.count) + 2
            state = .waitingForExecutionInputs(openExecutionInputIDs: openExecutionInputIDs, jobTaskIDBase: jobTaskIDBase)
            for (index, input) in executionInputs.enumerated() {
                dynamicExecutionDelegate.requestInputNode(node: input, nodeID: UInt(index))
            }
        }
    }

    private static func planningTaskID(jobTaskIDBase: UInt) -> UInt {
        return jobTaskIDBase - 2
    }

    private static func casFSIngestionTaskID(jobTaskIDBase: UInt) -> UInt {
        return jobTaskIDBase - 1
    }

    public override func taskDependencyReady(_ task: any ExecutableTask, _ dependencyID: UInt, _ buildValueKind: BuildValueKind?, dynamicExecutionDelegate: any DynamicTaskExecutionDelegate, executionDelegate: any TaskExecutionDelegate) {
        guard let buildValueKind else {
            state = .failedDependencies
            return
        }
        if buildValueKind.isFailed {
            if case .prepareForIndexing = executionDelegate.buildCommand, case .waitingForExecutionInputs = state {
                // Ignore the failed dependency.
            } else {
                state = .failedDependencies
                return
            }
        }

        guard let payload = task.payload as? SwiftTaskPayload, let driverPayload = payload.driverPayload else {
            state = .executionError(StubError.error("Invalid payload for Swift explicit module support"))
            return
        }

        let graph = dynamicExecutionDelegate.operationContext.swiftModuleDependencyGraph

        // Request the driver planning task and move to the `planning` state.
        func requestPlanning(jobTaskIDBase: UInt) {
            dynamicExecutionDelegate.requestDynamicTask(toolIdentifier: SwiftDriverTaskAction.toolIdentifier,
                                                        taskKey: .swiftDriverPlanning(.init(swiftPayload: payload)),
                                                        taskID: Self.planningTaskID(jobTaskIDBase: jobTaskIDBase),
                                                        singleUse: true,
                                                        workingDirectory: task.workingDirectory,
                                                        environment: task.environment,
                                                        forTarget: task.forTarget,
                                                        priority: .unblocksDownstreamTasks,
                                                        showEnvironment: task.showEnvironment,
                                                        reason: .wasScheduledBySwiftDriver)
            state = .planning(jobTaskIDBase: jobTaskIDBase)
        }

        switch state {
        case .initial:
            state = .executionError(StubError.error("taskDependencyReady unexpectedly called in initial state"))
        case .waitingForExecutionInputs(openExecutionInputIDs: var openExecutionInputIDs, jobTaskIDBase: let jobTaskIDBase):
            if openExecutionInputIDs.contains(dependencyID) {
                openExecutionInputIDs.remove(dependencyID)
                state = .waitingForExecutionInputs(openExecutionInputIDs: openExecutionInputIDs, jobTaskIDBase: jobTaskIDBase)
            }
            // If all execution inputs are now available, request the CASFS ingestion (if needed) or the driver planning task.
            if openExecutionInputIDs.isEmpty {
                if let casFSIngestion = driverPayload.casFSIngestion, let casOptions = driverPayload.casOptions {
                    // The ingestion runs whenever the driver needs to run so that the CASFS reflects the current state of the dependencies.
                    let key = IngestCASFSRootTaskKey(payload: IngestCASFSRootTaskPayload(casOpts: casOptions, compilerLocation: driverPayload.compilerLocation), ingestion: casFSIngestion, moduleName: driverPayload.moduleName)
                    dynamicExecutionDelegate.requestDynamicTask(toolIdentifier: IngestCASFSRootTaskAction.toolIdentifier,
                                                                taskKey: .ingestCASFSRoot(key),
                                                                taskID: Self.casFSIngestionTaskID(jobTaskIDBase: jobTaskIDBase),
                                                                singleUse: true,
                                                                workingDirectory: task.workingDirectory,
                                                                environment: task.environment,
                                                                forTarget: task.forTarget,
                                                                priority: .unblocksDownstreamTasks,
                                                                showEnvironment: task.showEnvironment,
                                                                reason: .wasScheduledBySwiftDriver)
                    state = .ingestingCASFS(jobTaskIDBase: jobTaskIDBase)
                } else {
                    requestPlanning(jobTaskIDBase: jobTaskIDBase)
                }
            }
            return
        case .ingestingCASFS(jobTaskIDBase: let jobTaskIDBase):
            if buildValueKind == .skippedCommand {
                state = .failedDependencies
                return
            }
            guard dependencyID == Self.casFSIngestionTaskID(jobTaskIDBase: jobTaskIDBase) else { return }
            requestPlanning(jobTaskIDBase: jobTaskIDBase)
            return
        case .planning(jobTaskIDBase: var jobTaskIDBase):
            if buildValueKind == .skippedCommand {
                // If planning was skipped, for example because it didn't start in a prepare-for-indexing build, move into the failed dependencies state so that we cancel.
                state = .failedDependencies
                return
            }
            // If the planning task is complete, begin requesting dynamic tasks for jobs and move to the `requestingDriverJobs` state.
            guard dependencyID == Self.planningTaskID(jobTaskIDBase: jobTaskIDBase) else { return }
            do {
                let plannedBuild = try graph.queryPlannedBuild(for: driverPayload.uniqueID)
                if !plannedBuild.wasDeserialized && driverPayload.casOptions != nil && driverPayload.enablePrescanCaching {
                    dynamicExecutionDelegate.requestDynamicTask(
                        toolIdentifier: SwiftCachingCacheDepscanPlanTaskAction.toolIdentifier,
                        taskKey: .swiftCachingCacheDepscanPlan(.init(driverPayload: driverPayload)),
                        taskID: jobTaskIDBase,
                        singleUse: true,
                        workingDirectory: task.workingDirectory,
                        environment: task.environment,
                        forTarget: task.forTarget,
                        priority: .unspecified,
                        showEnvironment: false,
                        reason: .wasCompilationCachingQuery
                    )
                    jobTaskIDBase += 1
                }
                let primaryJobs = primaryJobs(for: plannedBuild, driverPayload: driverPayload)
                let untrackedPrimaryJobs = untrackedPrimaryJobs(for: plannedBuild, driverPayload: driverPayload)
                if !primaryJobs.isEmpty {
                    var primaryJobsTaskIDs: Set<UInt> = []
                    scheduleJobs(dynamicExecutionDelegate, task, driverPayload: driverPayload, plannedBuild: plannedBuild, primaryJobs, cacheTaskID: { primaryJobsTaskIDs.insert($0) }, jobTaskIDBase: jobTaskIDBase)
                    scheduleJobs(dynamicExecutionDelegate, task, driverPayload: driverPayload, plannedBuild: plannedBuild, untrackedPrimaryJobs, jobTaskIDBase: jobTaskIDBase)
                    state = .requestingDriverJobs(primaryJobsTaskIDs: primaryJobsTaskIDs, secondaryJobTaskIDs: [], discoveredJobTaskIDs: [], jobTaskIDBase: jobTaskIDBase)
                } else {
                    var secondaryJobTaskIDs: Set<UInt> = []
                    scheduleJobs(dynamicExecutionDelegate, task, driverPayload: driverPayload, plannedBuild: plannedBuild, secondaryJobs(for: plannedBuild, driverPayload: driverPayload), cacheTaskID: { secondaryJobTaskIDs.insert($0) }, jobTaskIDBase: jobTaskIDBase)
                    state = .requestingDriverJobs(primaryJobsTaskIDs: [], secondaryJobTaskIDs: secondaryJobTaskIDs, discoveredJobTaskIDs: [], jobTaskIDBase: jobTaskIDBase)
                }
            } catch {
                state = .executionError(error)
            }
        case .requestingDriverJobs(primaryJobsTaskIDs: var primaryJobsTaskIDs, secondaryJobTaskIDs: var secondaryJobTaskIDs, discoveredJobTaskIDs: var discoveredJobTaskIDs, jobTaskIDBase: let jobTaskIDBase):
            do {
                func scheduleDiscoveredJobs(for dependencyID: UInt) throws {
                    let plannedBuild = try graph.queryPlannedBuild(for: driverPayload.uniqueID)

                    guard let jobFinished = plannedBuild.plannedTargetJob(for: .targetJob(Int(dependencyID - jobTaskIDBase))) else {
                        return
                    }

                    let signatureCtx = InsecureHashContext()
                    signatureCtx.add(string: task.identifier.rawValue)
                    signatureCtx.add(string: "swiftdriverjobdiscoveryactivity")
                    signatureCtx.add(number: dependencyID)

                    try dynamicExecutionDelegate.withActivity(ruleInfo: "SwiftDriverJobDiscovery \(driverPayload.variant) \(driverPayload.slice) \(jobFinished.description)", executionDescription: "Discovering Swift tasks after '\(jobFinished.description)'", signature: signatureCtx.signature, target: task.forTarget, parentActivity: nil) { _ in
                        let discovered = try plannedBuild.getDiscoveredJobsAfterFinishing(job: jobFinished)
                        scheduleJobs(dynamicExecutionDelegate, task, driverPayload: driverPayload, plannedBuild: plannedBuild, discovered, cacheTaskID: { discoveredJobTaskIDs.insert($0) }, jobTaskIDBase: jobTaskIDBase)
                        return .succeeded
                    }
                }

                if primaryJobsTaskIDs.contains(dependencyID) {
                    primaryJobsTaskIDs.remove(dependencyID)

                    // Explicit module tasks have no secondary or discovered, etc. jobs.
                    if Self.toolIdentifier != "swift-driver-explicit-modules" {
                        try scheduleDiscoveredJobs(for: dependencyID)

                        if primaryJobsTaskIDs.isEmpty {
                            // Primary tasks done, schedule secondary tasks
                            let plannedBuild = try graph.queryPlannedBuild(for: driverPayload.uniqueID)
                            scheduleJobs(dynamicExecutionDelegate, task, driverPayload: driverPayload, plannedBuild: plannedBuild, secondaryJobs(for: plannedBuild, driverPayload: driverPayload), cacheTaskID: { secondaryJobTaskIDs.insert($0) }, jobTaskIDBase: jobTaskIDBase)
                        }
                    }
                } else if secondaryJobTaskIDs.contains(dependencyID) {
                    secondaryJobTaskIDs.remove(dependencyID)
                    try scheduleDiscoveredJobs(for: dependencyID)
                } else if discoveredJobTaskIDs.contains(dependencyID) {
                    discoveredJobTaskIDs.remove(dependencyID)
                    try scheduleDiscoveredJobs(for: dependencyID)
                } else {
                    // Ignore any other reported inputs
                }
                state = .requestingDriverJobs(primaryJobsTaskIDs: primaryJobsTaskIDs, secondaryJobTaskIDs: secondaryJobTaskIDs, discoveredJobTaskIDs: discoveredJobTaskIDs, jobTaskIDBase: jobTaskIDBase)
            } catch {
                state = .executionError(error)
            }
        case .failedDependencies:
            break
        case .executionError(_):
            break
        }
    }

    public override func performTaskAction(_ task: any ExecutableTask, dynamicExecutionDelegate: any DynamicTaskExecutionDelegate, executionDelegate: any TaskExecutionDelegate, clientDelegate: any TaskExecutionClientDelegate, outputDelegate: any TaskOutputDelegate) async -> CommandResult {
        defer {
            state.reset()
        }

        if case .executionError(let error) = state {
            // Planning may already have succeeded, so keep the directory dependencies recorded to make the next build see changes in them.
            registerKnownDirectoryDependencies(task, dynamicExecutionDelegate: dynamicExecutionDelegate, executionDelegate: executionDelegate, outputDelegate: outputDelegate)
            outputDelegate.error(error.localizedDescription)
            return .failed
        }

        if case .failedDependencies = state {
            registerKnownDirectoryDependencies(task, dynamicExecutionDelegate: dynamicExecutionDelegate, executionDelegate: executionDelegate, outputDelegate: outputDelegate)
            return .cancelled
        }

        guard let driverPayload = (task.payload as? SwiftTaskPayload)?.driverPayload else {
            outputDelegate.error(StubError.error("Invalid payload for Swift explicit module support"))
            return .failed
        }

        // Report skipped jobs if this is the last task action to run
        let graph = dynamicExecutionDelegate.operationContext.swiftModuleDependencyGraph
        // Register these before anything below can fail, because llbuild drops a command's recorded dependencies when it reruns.
        registerKnownDirectoryDependencies(task, dynamicExecutionDelegate: dynamicExecutionDelegate, executionDelegate: executionDelegate, outputDelegate: outputDelegate)
        do {
            let plannedBuild = try graph.queryPlannedBuild(for: driverPayload.uniqueID)
            guard case .requestingDriverJobs(primaryJobsTaskIDs: let primaryJobsTaskIDs, secondaryJobTaskIDs: let secondaryJobTaskIDs, discoveredJobTaskIDs: let discoveredJobTaskIDs, jobTaskIDBase: let jobTaskIDBase) = state else {
                throw StubError.error("Finished job execution in unexpected state: \(state)")
            }
            guard primaryJobsTaskIDs.isEmpty, secondaryJobTaskIDs.isEmpty, discoveredJobTaskIDs.isEmpty else {
                let jobs = primaryJobsTaskIDs.union(secondaryJobTaskIDs).union(discoveredJobTaskIDs).compactMap {
                    plannedBuild.plannedTargetJob(for: .targetJob(Int($0 - jobTaskIDBase)))
                }
                throw StubError.error("Internal error with integrated Swift driver. Some planned jobs weren't tracked accordingly: [\(jobs.map(\.debugDescription))]")
            }

            if shouldReportSkippedJobs(driverPayload: driverPayload) {
                try reportSkippedJobs(task, outputDelegate: outputDelegate, driverPayload: driverPayload, plannedBuild: plannedBuild, dynamicExecutionDelegate: dynamicExecutionDelegate)
            }

            let planningDependencies = try graph.queryPlanningDependencies(for: driverPayload.uniqueID)
            if executionDelegate.userPreferences.enableDebugActivityLogs {
                outputDelegate.emitOutput(ByteString(encodingAsUTF8: "Discovered dependency nodes:\n" + planningDependencies.joined(separator: "\n") + "\n"))
            }

            let dependencyFilteringRootPathString = driverPayload.dependencyFilteringRootPath?.str

            if driverPayload.verifyScannerDependencies {
                if case .makefileIgnoringSubsequentOutputs(let makefilePath) = task.dependencyData {
                    let makeStyleInputs = try Self.parseMakefileDependencies(executionDelegate.fs.read(makefilePath).asString)
                    let scannerInputs = Set(planningDependencies)
                    let explicitInputs = Set(task.inputPaths.map { $0.str })
                    let inputsMissedByScanner = makeStyleInputs
                        .subtracting(scannerInputs)
                        .subtracting(explicitInputs)
                        .filter { missedInput in
                            guard let dependencyFilteringRootPathString else { return true }
                            return !missedInput.hasPrefix(dependencyFilteringRootPathString)
                        }
                    for missedInput in inputsMissedByScanner.sorted() {
                        outputDelegate.emitError("Dependency scanner failed to report input '\(missedInput)' present in '\(makefilePath.str)'")
                    }
                }
            }

            for dep in planningDependencies {
                if let dependencyFilteringRootPathString {
                    // We intentionally do a prefix check instead of an ancestor check here, for performance reasons. The filtering path (SDK path) and paths returned by the compiler are guaranteed to be normalized, which makes this safe.
                    if !dep.hasPrefix(dependencyFilteringRootPathString) {
                        dynamicExecutionDelegate.discoveredDependencyNode(ExecutionNode(identifier: dep))
                    }
                } else {
                    dynamicExecutionDelegate.discoveredDependencyNode(ExecutionNode(identifier: dep))
                }
            }

        } catch {
            outputDelegate.error(error)
            return .failed
        }

        return .succeeded
    }

    /// Registers directory-listing dependencies (e.g. umbrella/framework module header directories) so that adding or removing a file in one of these directories reruns the planning.
    ///
    /// If planning failed before it produced a dependency graph, registers the directories the last successful planning found instead, because llbuild drops this command's recorded dependencies when it reruns.
    private func registerKnownDirectoryDependencies(_ task: any ExecutableTask, dynamicExecutionDelegate: any DynamicTaskExecutionDelegate, executionDelegate: any TaskExecutionDelegate, outputDelegate: any TaskOutputDelegate) {
        guard let driverPayload = (task.payload as? SwiftTaskPayload)?.driverPayload else {
            return
        }
        let fs = executionDelegate.fs
        let recordPath = driverPayload.directoryDependenciesPath
        let directoryDependencies: [Path]
        if let directories = try? dynamicExecutionDelegate.operationContext.swiftModuleDependencyGraph.queryPlanningDirectoryDependencies(for: driverPayload.uniqueID) {
            directoryDependencies = ClangModuleDependencyGraph.trackableDirectoryDependencies(directories.map(Path.init), filteringRootPath: driverPayload.dependencyFilteringRootPath)
            // Failing to record them only loses this fallback.
            try? fs.createDirectory(recordPath.dirname, recursive: true)
            _ = try? fs.writeIfChanged(recordPath, contents: ByteString(encodingAsUTF8: directoryDependencies.map(\.str).joined(separator: "\n")))
        } else if let previous = try? fs.read(recordPath) {
            directoryDependencies = previous.asString.split(separator: "\n").map { Path(String($0)) }
        } else {
            return
        }
        if executionDelegate.userPreferences.enableDebugActivityLogs && !directoryDependencies.isEmpty {
            outputDelegate.emitOutput(ByteString(encodingAsUTF8: "Discovered directory dependency nodes:\n" + directoryDependencies.map(\.str).joined(separator: "\n") + "\n"))
        }
        for directory in directoryDependencies {
            dynamicExecutionDelegate.discoveredDependencyDirectoryTree(directory)
        }
    }

    open func primaryJobs(for plannedBuild: LibSwiftDriver.PlannedBuild, driverPayload: SwiftDriverPayload) -> ArraySlice<LibSwiftDriver.PlannedBuild.PlannedSwiftDriverJob> {
        assertionFailure("Subclass responsibility")
        return []
    }

    open func untrackedPrimaryJobs(for plannedBuild: LibSwiftDriver.PlannedBuild, driverPayload: SwiftDriverPayload) -> ArraySlice<LibSwiftDriver.PlannedBuild.PlannedSwiftDriverJob> {
        assertionFailure("Subclass responsibility")
        return []
    }

    open func secondaryJobs(for plannedBuild: LibSwiftDriver.PlannedBuild, driverPayload: SwiftDriverPayload) -> ArraySlice<LibSwiftDriver.PlannedBuild.PlannedSwiftDriverJob> {
        return []
    }

    open func shouldReportSkippedJobs(driverPayload: SwiftDriverPayload) -> Bool {
        /// Open to subclasses to decide
        false
    }

    private func reportSkippedJobs(_ task: any ExecutableTask, outputDelegate: any TaskOutputDelegate, driverPayload: SwiftDriverPayload, plannedBuild: LibSwiftDriver.PlannedBuild, dynamicExecutionDelegate: any DynamicTaskExecutionDelegate) throws {
        let spec = SwiftDriverJobDynamicTaskSpec()
        let diagnosticAttachmentInfo = (task.payload as? SwiftTaskPayload)?.diagnosticAttachmentInfo
        try plannedBuild.reportSkippedJobs { skippedJob in
            switch skippedJob {
            case .compile(let displayInputs):
                // When reported as skipped, compile jobs are treated like per-file virtual subtasks which have been 'hoisted' up as top-level tasks.
                guard let target = task.forTarget, let singleInput = displayInputs.only else {
                    return
                }
                outputDelegate.previouslyBatchedSubtaskUpToDate(signature: SwiftCompilerSpec.computeRuleInfoAndSignatureForPerFileVirtualBatchSubtask(variant: driverPayload.variant, slice: driverPayload.slice, path: singleInput).1, target: target)
            case .other(let job):
                // Other jobs are reported as skipped/up-to-date in the usual way.
                let taskKey = SwiftDriverJobTaskKey(identifier: driverPayload.uniqueID, variant: driverPayload.variant, slice: driverPayload.slice, driverJobKey: job.key, driverJobSignature: job.signature, isUsingWholeModuleOptimization: driverPayload.isUsingWholeModuleOptimization, compilerLocation: driverPayload.compilerLocation, casOptions: driverPayload.casOptions, diagnosticAttachmentInfo: diagnosticAttachmentInfo)
                let dynamicTask = DynamicTask(toolIdentifier: SwiftDriverJobTaskAction.toolIdentifier, taskKey: .swiftDriverJob(taskKey), workingDirectory: task.workingDirectory, environment: task.environment, target: task.forTarget, showEnvironment: task.showEnvironment)
                let subtask = try spec.buildExecutableTask(dynamicTask: dynamicTask, context: dynamicExecutionDelegate.operationContext)
                outputDelegate.subtaskUpToDate(subtask)
            }
        }
    }

    internal func constructDriverJobTaskKey(driverPayload: SwiftDriverPayload,
                                            diagnosticAttachmentInfo: LibclangDiagnosticAttachmentInfo?,
                                            plannedJob: LibSwiftDriver.PlannedBuild.PlannedSwiftDriverJob) -> DynamicTaskKey {
        let key: DynamicTaskKey
        if plannedJob.driverJob.categorizer.isExplicitDependencyBuild {
            key = .swiftDriverExplicitDependencyJob(SwiftDriverExplicitDependencyJobTaskKey(
                slice: driverPayload.slice,
                driverJobKey: plannedJob.key,
                driverJobSignature: plannedJob.signature,
                compilerLocation: driverPayload.compilerLocation,
                casOptions: driverPayload.casOptions))
        } else {
            key = .swiftDriverJob(SwiftDriverJobTaskKey(
                identifier: driverPayload.uniqueID,
                variant: driverPayload.variant,
                slice: driverPayload.slice,
                driverJobKey: plannedJob.key,
                driverJobSignature: plannedJob.signature,
                isUsingWholeModuleOptimization: driverPayload.isUsingWholeModuleOptimization,
                compilerLocation: driverPayload.compilerLocation,
                casOptions: driverPayload.casOptions,
                diagnosticAttachmentInfo: diagnosticAttachmentInfo))
        }
        return key
    }

    private func scheduleJobs<S: Collection>(_ dynamicExecutionDelegate: any DynamicTaskExecutionDelegate, _ task: any ExecutableTask, driverPayload: SwiftDriverPayload, plannedBuild: LibSwiftDriver.PlannedBuild, _ jobs: S, cacheTaskID: ((UInt) -> Void)? = nil, jobTaskIDBase: UInt) where S.Element == LibSwiftDriver.PlannedBuild.PlannedSwiftDriverJob {
        let diagnosticAttachmentInfo = (task.payload as? SwiftTaskPayload)?.diagnosticAttachmentInfo
        for plannedJob in jobs {
            let isExplicitDependencyBuildJob = plannedJob.driverJob.categorizer.isExplicitDependencyBuild
            let taskID: UInt
            switch plannedJob.key {
                case .targetJob(let index):
                    taskID = UInt(index) + jobTaskIDBase
                case .explicitDependencyJob(let index):
                    taskID = UInt(index) + jobTaskIDBase + UInt(plannedBuild.targetBuildJobCount)
            }
            cacheTaskID?(taskID)
            let taskKey = constructDriverJobTaskKey(driverPayload: driverPayload, diagnosticAttachmentInfo: diagnosticAttachmentInfo, plannedJob: plannedJob)
            dynamicExecutionDelegate.requestDynamicTask(
                toolIdentifier: SwiftDriverJobTaskAction.toolIdentifier,
                taskKey: taskKey,
                taskID: taskID,
                singleUse: true,
                workingDirectory: plannedJob.workingDirectory,
                environment: task.environment,
                forTarget: isExplicitDependencyBuildJob ? nil : task.forTarget,
                priority: plannedJob.driverJob.categorizer.priority,
                showEnvironment: task.showEnvironment,
                reason: .wasScheduledBySwiftDriver
            )
        }
    }

    /// Parses a makefile-style dependency file as emitted by swiftc.
    /// Only parses the first rule (consistent with makefileIgnoringSubsequentOutputs).
    @_spi(Testing) public static func parseMakefileDependencies(_ contents: String) -> Set<String> {
        let (_, dependencyPortion) = contents.split(":")
        guard !dependencyPortion.isEmpty else { return [] }

        var paths: Set<String> = []
        var current = ""
        var iterator = dependencyPortion.makeIterator()
        while let c = iterator.next() {
            if c == "\\" {
                guard let next = iterator.next() else {
                    current.append(c)
                    break
                }
                switch next {
                case "\n":
                    while let peek = iterator.next() {
                        if !peek.isWhitespace || peek.isNewline {
                            if peek == "\\" {
                                guard let afterBackslash = iterator.next() else {
                                    current.append(peek)
                                    break
                                }
                                if afterBackslash == " " || afterBackslash == "#" {
                                    current.append(afterBackslash)
                                } else if afterBackslash == "\n" {
                                    continue
                                } else {
                                    current.append(peek)
                                    current.append(afterBackslash)
                                }
                            } else {
                                current.append(peek)
                            }
                            break
                        }
                    }
                case " ", "#":
                    current.append(next)
                default:
                    current.append(c)
                    current.append(next)
                }
            } else if c.isNewline {
                break
            } else if c.isWhitespace {
                if !current.isEmpty {
                    paths.insert(current)
                    current = ""
                }
            } else {
                current.append(c)
            }
        }
        if !current.isEmpty {
            paths.insert(current)
        }
        return paths
    }
}
