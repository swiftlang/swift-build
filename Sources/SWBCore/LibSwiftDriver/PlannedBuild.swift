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

#if os(Windows)
private import Foundation
#else
public import Foundation
#endif

import SwiftDriver
import Synchronization
import TSCBasic

public import SWBUtil

private extension Path {
    init(_ virtualPath: TypedVirtualPath) throws {
        switch virtualPath.file {
        case let .absolute(absPath): self = Path(absPath.pathString)
        case .standardInput, .standardOutput, .fileList, .relative, .temporary, .temporaryWithKnownContents, .buildArtifactWithKnownContents:
            fallthrough
        @unknown default:
            throw StubError.error("Cannot build Path from \(virtualPath); unimplemented path type.")
        }
    }
}

/// Describes one single job invocation planned by the Swift driver
public struct SwiftDriverJob: Serializable, CustomDebugStringConvertible {
    public enum Kind: Serializable {
        case target, explicitModule(uniqueID: Int)

        public func serialize<T>(to serializer: T) where T : Serializer {
            serializer.serializeAggregate(2) {
                switch self {
                case .target:
                    serializer.serialize(0)
                    serializer.serializeNil()
                case .explicitModule(let uniqueID):
                    serializer.serialize(1)
                    serializer.serialize(uniqueID)
                }
            }
        }

        public init(from deserializer: any Deserializer) throws {
            try deserializer.beginAggregate(2)
            switch try deserializer.deserialize() as Int {
            case 0:
                self = .target
                try deserializer.deserializeNilThrow()
            case 1:
                self = .explicitModule(uniqueID: try deserializer.deserialize())
            default:
                throw StubError.error("Unexpected Swift driver job kind.")
            }
        }
    }
    /// Explicit module builds will contain an uniqueID that is expensive to calculate for all jobs
    public let kind: Kind
    /// A `String` to be used as the ruleInfo type ('Compile', 'Merge-Modules', …)
    public let ruleInfoType: String
    /// The name of the module this job is part of
    public let moduleName: String
    /// All file inputs for this job
    public let inputs: [Path]
    /// All file inputs that should be shown in the build log
    public let displayInputs: [Path]
    /// Description to use for execDescription
    public let descriptionForLifecycle: String
    /// All file outputs this job produces
    public let outputs: [Path]
    /// The command line to execute for this job
    public private(set) var commandLine: [SWBUtil.ByteString]
    /// The signature uniquely identifying the command line, looking through any indirection through response files, and the signature of the SDK's metadata files.
    ///
    /// The SDK's metadata is included because the command line doesn't change when an SDK is updated in place, and the SDK's files are filtered out of the job's dependencies.
    public private(set) var commandLineSignature: SWBUtil.ByteString
    /// Cache keys for the swift-frontend invocation (one key per output producing input)
    public let cacheKeys: [String]

    fileprivate init(job: SwiftDriver.Job, resolver: ArgsResolver, explicitModulesResolver: ArgsResolver, sdkInputsSignature: String, argumentInterner: SwiftDriverArgumentInterner? = nil) throws {
        /// Converts the resolved arguments, sharing the storage of arguments which are repeated in other jobs of this build.
        func byteStrings(_ args: [String]) -> [SWBUtil.ByteString] {
            argumentInterner?.intern(args) ?? args.map { SWBUtil.ByteString(encodingAsUTF8: $0) }
        }
        let categorizer = SwiftDriverJobCategorizer(job)
        self.ruleInfoType = categorizer.ruleInfoType()
        self.moduleName = job.moduleName
        self.inputs = try job.inputs.map { try Path(resolver.resolve(.path($0.file))) }
        self.displayInputs = try job.displayInputs.map { try Path(resolver.resolve(.path($0.file))) }
        self.outputs = try job.outputs.map { try Path(resolver.resolve(.path($0.file))) }
        self.descriptionForLifecycle = job.descriptionForLifecycle
        let chosenResolver = categorizer.isExplicitDependencyBuild ? explicitModulesResolver : resolver
        let args: ResolvedCommandLine = try chosenResolver.resolveArgumentList(for: job, useResponseFiles: .heuristic)
        switch args {
        case .plain(let args):
            self.commandLine = byteStrings(args)
            let ctx = InsecureHashContext()
            for arg in args {
                ctx.add(string: arg)
            }
            ctx.add(string: sdkInputsSignature)
            self.commandLineSignature = ctx.signature
            self.kind = categorizer.isExplicitDependencyBuild ? .explicitModule(uniqueID: args.hashValue) : .target
        case .usingResponseFile(resolved: let args, responseFileContents: let responseFileContents):
            // When using a response file, jobs should be uniqued based on the contents of the response file
            self.commandLine = byteStrings(args)
            let ctx = InsecureHashContext()
            for arg in responseFileContents {
                ctx.add(string: arg)
            }
            ctx.add(string: sdkInputsSignature)
            self.commandLineSignature = ctx.signature
            self.kind = categorizer.isExplicitDependencyBuild ? .explicitModule(uniqueID: responseFileContents.hashValue) : .target
        }

        self.cacheKeys = job.outputCacheKeys.reduce(into: [String]()) { result, key in
            result.append(key.value)
        }.sorted()
    }

    public func serialize<T>(to serializer: T) where T : Serializer {
        serializer.serializeAggregate(10) {
            serializer.serialize(kind)
            serializer.serialize(ruleInfoType)
            serializer.serialize(moduleName)
            serializer.serialize(inputs)
            serializer.serialize(displayInputs)
            serializer.serialize(outputs)
            serializer.serialize(commandLine)
            serializer.serialize(commandLineSignature)
            serializer.serialize(descriptionForLifecycle)
            serializer.serialize(cacheKeys)
        }
    }

    public init(from deserializer: any Deserializer) throws {
        try deserializer.beginAggregate(10)
        try self.kind = deserializer.deserialize()
        try self.ruleInfoType = deserializer.deserialize()
        try self.moduleName = deserializer.deserialize()
        try self.inputs = deserializer.deserialize()
        try self.displayInputs = deserializer.deserialize()
        try self.outputs = deserializer.deserialize()
        try self.commandLine = deserializer.deserialize()
        try self.commandLineSignature = deserializer.deserialize()
        try self.descriptionForLifecycle = deserializer.deserialize()
        try self.cacheKeys = deserializer.deserialize()
    }

    public var debugDescription: String {
        ([ruleInfoType, moduleName] + displayInputs.map(\.basename)).joined(separator: " ")
    }

    /// Makes the job use the given CAS path, for a job that was planned using a different local CAS.
    ///
    /// The frontend uses the last `-cas-path` argument, so appending it overrides any prior one, including
    /// one inside a response file.
    fileprivate mutating func setCASPath(_ casPath: Path) {
        // FIXME: This changes the signature, it should be re-evaluated in the context of
        // an incremental build.

        let casPathOption = SWBUtil.ByteString(encodingAsUTF8: "-cas-path")
        let newCASPath = SWBUtil.ByteString(encodingAsUTF8: casPath.str)
        if let idx = commandLine.dropLast().lastIndex(of: casPathOption), commandLine[idx + 1] == newCASPath {
            return // Already using the given CAS path.
        }
        commandLine += [casPathOption, newCASPath]
        let ctx = InsecureHashContext()
        ctx.add(bytes: commandLineSignature.bytes)
        ctx.add(bytes: casPathOption.bytes)
        ctx.add(bytes: newCASPath.bytes)
        commandLineSignature = ctx.signature
    }
}

/// Shares the storage of identical Swift driver job arguments (`-Xcc`, `-fmodule-map-file=...`, `-I`, ...) between all jobs planned for one build.
///
/// Explicit module jobs of different modules repeat most of their arguments, so each distinct argument is converted to a `ByteString` only once.
/// Thread safe, as jobs are planned concurrently.
public final class SwiftDriverArgumentInterner: Sendable {
    private let table = SWBMutex<[String: SWBUtil.ByteString]>([:])

    public init() {}

    /// Number of distinct arguments held.
    public var count: Int { table.withLock { $0.count } }

    /// Converts `args` to `ByteString`s, reusing the storage of previously seen equal arguments.
    ///
    /// The lock is taken once per call, not once per argument.
    public func intern(_ args: [String]) -> [SWBUtil.ByteString] {
        table.withLock { table in
            args.map { arg in
                if let existing = table[arg] {
                    return existing
                }
                let new = SWBUtil.ByteString(encodingAsUTF8: arg)
                table[arg] = new
                return new
            }
        }
    }
}

extension LibSwiftDriver {

    public final class PlannedBuild {
        public enum Errors: Swift.Error, CustomStringConvertible {
            case multipleProducers(output: Path, jobs: [SwiftDriverJob])

            public var description: String {
                switch self {
                case let .multipleProducers(output, jobs):
                    return "Multiple jobs produce \(output): \(jobs)"
                }
            }

            public var localizedDescription: String {
                description
            }
        }

        /// A Swift driver job with access to its dependencies
        public struct PlannedSwiftDriverJob: Serializable, CustomStringConvertible, CustomDebugStringConvertible {
            /// An identifier of this job which is unique inside the containing build
            public let key: JobKey
            /// Access to all information about the job itself
            public let driverJob: SwiftDriverJob
            /// Keys to all dependencies of this job
            public let dependencies: [JobKey]
            /// Working directory for running this job
            public let workingDirectory: Path
            /// A signature which uniquely identifies this planned job.
            public let signature: SWBUtil.ByteString

            internal init(key: JobKey, driverJob: SwiftDriverJob, dependencies: [JobKey], workingDirectory: Path) {
                self.key = key
                self.driverJob = driverJob
                self.dependencies = dependencies
                self.workingDirectory = workingDirectory
                let md5 = InsecureHashContext()
                md5.add(bytes: driverJob.commandLineSignature)
                md5.add(string: workingDirectory.str)
                md5.add(number: dependencies.hashValue)
                self.signature = md5.signature
            }

            public func serialize<T>(to serializer: T) where T : Serializer {
                serializer.serializeAggregate(5) {
                    serializer.serialize(key)
                    serializer.serialize(driverJob)
                    serializer.serialize(dependencies)
                    serializer.serialize(workingDirectory)
                    serializer.serialize(signature)
                }
            }

            public init(from deserializer: any Deserializer) throws {
                try deserializer.beginAggregate(5)
                try key = deserializer.deserialize()
                try driverJob = deserializer.deserialize()
                try dependencies = deserializer.deserialize()
                try workingDirectory = deserializer.deserialize()
                try signature = deserializer.deserialize()
            }

            public func addingDependencies(_ newDependencies: [JobKey]) -> PlannedSwiftDriverJob {
                PlannedSwiftDriverJob(key: key, driverJob: driverJob, dependencies: dependencies + newDependencies, workingDirectory: workingDirectory)
            }

            public var description: String {
                driverJob.descriptionForLifecycle
            }

            public var debugDescription: String {
                let keyStrConverter: (_ key: JobKey) -> String = { key in
                    let keyStr: String
                    switch key {
                        case .explicitDependencyJob(let index):
                            keyStr = ("explicit(\(index))")
                        case .targetJob(let index):
                            keyStr = ("target(\(index))")

                    }
                    return keyStr
                }
                return "<PlannedSwiftDriverJob [\(keyStrConverter(key))]:\(driverJob.debugDescription) dependencies=\(dependencies.map { keyStrConverter($0) })>"
            }
        }

        /// All target jobs to build (does not include jobs to build explicit dependencies)
        private var plannedTargetJobs: [PlannedSwiftDriverJob]

        /// The references to the original SwiftDriver jobs, needed for dependency discovery
        /// Must have the same count as `plannedTargetJobs`.
        var driverTargetJobs: [SwiftDriver.Job]

        let argsResolver: ArgsResolver
        let explicitModulesResolver: ArgsResolver
        let jobExecutionDelegate: (any JobExecutionDelegate)?
        /// Protect the PlannedBuild's shared state
        let dispatchQueue: SWBQueue
        let eagerCompilationEnabled: Bool
        /// A signature of the SDK's metadata files, which is part of every job's signature. It's only used to wrap jobs which are planned after the build, so it's empty for a deserialized build.
        let sdkInputsSignature: String
        /// State for incremental compilation
        private weak var incrementalCompilationState: IncrementalCompilationState?
        /// Mapping from filePaths to the index of the job producing the file at this path
        private(set) var producerMap: [Path: JobKey]
        /// Indices for jobs that build explicit modules
        let explicitModuleBuildJobKeys: Set<JobKey>
        /// Indices for jobs that unblock downstream targets' compilation
        let compilationRequirementsIndices: Range<JobIndex>
        /// Indices for jobs that perform unblocking compilation
        let compilationIndices: Range<JobIndex>
        /// Indices for jobs to run after compilation
        let afterCompilationIndices: Range<JobIndex>
        /// Indices for jobs that require produced files as input
        let verificationIndices: Range<JobIndex>
        /// Global store of de-duplicated explicit module dependency build jobs
        weak var globalExplicitDependencyJobGraph: (any SwiftGlobalExplicitDependencyGraph)?
        /// Working directory for compilation jobs in this build
        let workingDirectory: Path

        /// Whether this plan was made by the driver and describes a whole build, so it can be replayed by a later build of the same inputs.
        ///
        /// An incremental plan leaves out the jobs which are up to date, and a deserialized plan is already stored.
        public private(set) var canBeStored: Bool

        public func preventStoring() {
            canBeStored = false
        }

        private var jobsUnfinished: Set<JobKey>

        private struct TempOutFile: Serializable {
            let path: String
            let contents: TSCBasic.ByteString

            init(path: String, contents: TSCBasic.ByteString) {
                self.path = path
                self.contents = contents
            }

            public func serialize<T>(to serializer: T) where T : Serializer {
                serializer.serializeAggregate(2) {
                    serializer.serialize(path)
                    serializer.serialize(contents.contents)
                }
            }

            public init(from deserializer: any Deserializer) throws {
                try deserializer.beginAggregate(2)
                self.path = try deserializer.deserialize()
                let contents: [UInt8] = try deserializer.deserialize()

                self.contents = TSCBasic.ByteString(contents)
            }
        }

        public func serialize<T>(to serializer: T) throws where T : Serializer {
            let tempOutFileMaps: [TempOutFile] = try driverTargetJobs.flatMap { job in
                try job.commandLine.compactMap { arg -> TempOutFile? in
                    guard case .path(let path) = arg, path.isTemporary, case .fileList(_, let fileList) = path else {
                        return nil
                    }

                    if case .outputFileMap(let outputFileMap) = fileList {
                        return try TempOutFile(path: argsResolver.resolve(path: path), contents: outputFileMap.encode())
                    } else if case .list(let list) = fileList {
                        let stream = BufferedOutputByteStream()
                        argsResolver.createFileListContents(contents: list, stream: stream)
                        return try TempOutFile(path: argsResolver.resolve(path: path), contents: stream.bytes)
                    } else {
                        return nil
                    }
                }
            }

            let encoder = PropertyListEncoder()
            encoder.outputFormat = .binary
            let driverJobsData = try encoder.encode(driverTargetJobs)

            // FIXME: Include the explicit-module jobs so the module files are present for debug-info purposes.
            serializer.serializeAggregate(5) {
                serializer.serialize(plannedTargetJobs.map{$0.driverJob})
                serializer.serialize(Array(driverJobsData))
                serializer.serialize(eagerCompilationEnabled)
                serializer.serialize(workingDirectory)
                serializer.serialize(tempOutFileMaps)
            }
        }

        public convenience init(
            from deserializer: any Deserializer,
            globalExplicitDependencyJobGraph: (any SwiftGlobalExplicitDependencyGraph)?,
            tempDirPath: Path,
            explicitModulesTempDirPath: Path,
            casPath: Path?,
        ) throws {
            try deserializer.beginAggregate(5)
            var driverJobs: [SwiftDriverJob] = try deserializer.deserialize()
            if let casPath {
                // The build may have been planned on a different machine, using a different local CAS.
                for idx in driverJobs.indices {
                    driverJobs[idx].setCASPath(casPath)
                }
            }
            let driverJobsData: [Data.Element] = try deserializer.deserialize()
            let eagerCompilationEnabled: Bool = try deserializer.deserialize()
            let workingDirectory: Path = try deserializer.deserialize()
            let tempOutFileMaps: [TempOutFile] = try deserializer.deserialize()

            let driverTargetJobs = try PropertyListDecoder().decode([SwiftDriver.Job].self, from: Data(driverJobsData))

            // rdar://91153940 Inject file system, diagnostics engine and environment
            let fileSystem = localFileSystem
            let argsResolver = try ArgsResolver(fileSystem: fileSystem, temporaryDirectory: VirtualPath(path: tempDirPath.str))
            let explicitModulesResolver = try ArgsResolver(fileSystem: fileSystem, temporaryDirectory: VirtualPath(path: explicitModulesTempDirPath.str))

            try self.init(
                driverJobs: driverJobs,
                driverTargetJobs: driverTargetJobs,
                incrementalCompilationState: nil,
                argsResolver: argsResolver,
                explicitModulesResolver: explicitModulesResolver,
                jobExecutionDelegate: nil,
                globalExplicitDependencyJobGraph: globalExplicitDependencyJobGraph,
                workingDirectory: workingDirectory,
                eagerCompilationEnabled: eagerCompilationEnabled,
                sdkInputsSignature: ""
            )
            self.canBeStored = false

            for tempOutFileMap in tempOutFileMaps {
                try localFileSystem.writeFileContents(AbsolutePath(validating: tempOutFileMap.path), bytes: tempOutFileMap.contents)
            }
        }

        internal convenience init(workload: SwiftDriver.DriverExecutorWorkload, argsResolver: ArgsResolver, explicitModulesResolver: ArgsResolver, jobExecutionDelegate: (any JobExecutionDelegate)?, globalExplicitDependencyJobGraph: (any SwiftGlobalExplicitDependencyGraph)?, workingDirectory: Path, eagerCompilationEnabled: Bool, sdkInputsSignature: String) throws {
            let incrementalCompilationState: IncrementalCompilationState?
            let jobsToWrap: [SwiftDriver.Job]
            switch workload.kind {
            case let .all(jobs):
                incrementalCompilationState = nil
                jobsToWrap = jobs
            case let .incremental(state):
                incrementalCompilationState = state
                jobsToWrap = state.mandatoryJobsInOrder + state.jobsAfterCompiles
            }

            let driverTargetJobs = jobsToWrap.filter {
                !SwiftDriverJobCategorizer($0).isExplicitDependencyBuild
            }

            try self.init(
                driverJobs: try Self.wrapJobs(jobsToWrap, argsResolver: argsResolver, explicitModulesResolver: explicitModulesResolver, sdkInputsSignature: sdkInputsSignature, argumentInterner: globalExplicitDependencyJobGraph?.argumentInterner),
                driverTargetJobs: driverTargetJobs,
                incrementalCompilationState: incrementalCompilationState,
                argsResolver: argsResolver,
                explicitModulesResolver: explicitModulesResolver,
                jobExecutionDelegate: jobExecutionDelegate,
                globalExplicitDependencyJobGraph: globalExplicitDependencyJobGraph,
                workingDirectory: workingDirectory,
                eagerCompilationEnabled: eagerCompilationEnabled,
                sdkInputsSignature: sdkInputsSignature
            )
        }

        /// Common initializer which plans the given driver jobs, used both for freshly planned and deserialized builds.
        /// - Parameters:
        ///   - driverJobs: All jobs of the build, including explicit-module jobs.
        ///   - driverTargetJobs: The original SwiftDriver jobs corresponding to the target (non explicit-module) jobs in `driverJobs`.
        private init(
            driverJobs: [SwiftDriverJob],
            driverTargetJobs: [SwiftDriver.Job],
            incrementalCompilationState: IncrementalCompilationState?,
            argsResolver: ArgsResolver,
            explicitModulesResolver: ArgsResolver,
            jobExecutionDelegate: (any JobExecutionDelegate)?,
            globalExplicitDependencyJobGraph: (any SwiftGlobalExplicitDependencyGraph)?,
            workingDirectory: Path,
            eagerCompilationEnabled: Bool,
            sdkInputsSignature: String
        ) throws {
            guard let explicitDependencyJobGraph = globalExplicitDependencyJobGraph else {
                fatalError("Explicit Modules Swift build plan invoked without a globalExplicitDependencyJobGraph.")
            }

            let groupedJobs = try driverJobs.grouped(by: [
                    /* 0 */ \.categorizer.isExplicitDependencyBuild,
                    /* 1 */ \.categorizer.isEmitModule,
                    /* 2 */ \.categorizer.isGeneratePch,
                    /* 3 */ \.categorizer.isCompile,
                    /* 4 */ \.categorizer.isVerification,
                    /* 5 */ { _ in true }
                ])

            var wrappedJobs: [SwiftDriverJob] = []
            var producerMap: [Path: JobKey] = [:]

            let explicitModuleBuildJobKeys = try Self.addExplicitDependencyBuildJobs(groupedJobs[0],
                                                                                     to: explicitDependencyJobGraph,
                                                                                     workingDirectory: workingDirectory,
                                                                                     producing: &producerMap)

            let compilationRequirementsIndices = try Self.addTargetJobs(groupedJobs[2] + groupedJobs[1] + (eagerCompilationEnabled ? [] : groupedJobs[3]),
                                                                        to: &wrappedJobs,
                                                                        producing: &producerMap)

            let compilationIndices = try Self.addTargetJobs(eagerCompilationEnabled ? groupedJobs[3] : [],
                                                            to: &wrappedJobs,
                                                            producing: &producerMap)

            let verificationIndices = try Self.addTargetJobs(groupedJobs[4],
                                                             to: &wrappedJobs,
                                                             producing: &producerMap)

            let afterCompilationIndices = try Self.addTargetJobs(groupedJobs[5],
                                                                 to: &wrappedJobs,
                                                                 producing: &producerMap)

            let plannedTargetJobs: [PlannedSwiftDriverJob] = wrappedJobs.enumerated().map { index, driverJob in
                let givenInputs = driverJob.inputs.compactMap { producerMap[$0] }
                var implicitInputs: [JobKey] = []
                if !eagerCompilationEnabled {
                    implicitInputs.append(contentsOf: (afterCompilationIndices.contains(index) ? Array(compilationIndices) : []).map { JobKey.targetJob($0) })
                }
                if compilationIndices.contains(index) || compilationRequirementsIndices.contains(index) {
                    implicitInputs.append(contentsOf: explicitModuleBuildJobKeys)
                }
                let dependencies = Set(givenInputs + implicitInputs).sorted()
                return PlannedSwiftDriverJob(key: .targetJob(index), driverJob: driverJob, dependencies: dependencies, workingDirectory: workingDirectory)
            }

            self.plannedTargetJobs = plannedTargetJobs
            self.driverTargetJobs = driverTargetJobs
            self.incrementalCompilationState = incrementalCompilationState
            self.canBeStored = incrementalCompilationState.map { $0.skippedJobs.isEmpty && $0.skippedJobsNonCompile.isEmpty } ?? true
            self.producerMap = producerMap
            self.explicitModuleBuildJobKeys = explicitModuleBuildJobKeys
            self.compilationRequirementsIndices = compilationRequirementsIndices
            self.compilationIndices = compilationIndices
            self.afterCompilationIndices = afterCompilationIndices
            self.verificationIndices = verificationIndices
            self.globalExplicitDependencyJobGraph = globalExplicitDependencyJobGraph
            self.argsResolver = argsResolver
            self.explicitModulesResolver = explicitModulesResolver
            self.jobExecutionDelegate = jobExecutionDelegate
            self.eagerCompilationEnabled = eagerCompilationEnabled
            self.sdkInputsSignature = sdkInputsSignature
            self.workingDirectory = workingDirectory

            self.jobsUnfinished = Set(plannedTargetJobs.map { $0.key })
            self.jobsUnfinished.formUnion(explicitModuleBuildJobKeys)

            self.dispatchQueue = SWBQueue(label: "org.swift.swift-build.SwiftDriver.PlannedBuildExecutionQueue", autoreleaseFrequency: .workItem)
        }

        private static func wrapJobs(_ jobs: [SwiftDriver.Job], argsResolver: ArgsResolver, explicitModulesResolver: ArgsResolver, sdkInputsSignature: String, argumentInterner: SwiftDriverArgumentInterner?) throws -> [SwiftDriverJob] {
            try jobs.map { job in
                try SwiftDriverJob(job: job, resolver: argsResolver, explicitModulesResolver: explicitModulesResolver, sdkInputsSignature: sdkInputsSignature, argumentInterner: argumentInterner)
            }
        }

        @discardableResult
        private static func addExplicitDependencyBuildJobs(_ explicitDependencyDriverJobs: [SwiftDriverJob],
                                                           to explicitDependencyJobGraph: any SwiftGlobalExplicitDependencyGraph,
                                                           workingDirectory: Path, producing producerMap: inout [Path: JobKey]) throws -> Set<JobKey> {
            return try explicitDependencyJobGraph.addExplicitDependencyBuildJobs(explicitDependencyDriverJobs,
                                                                                 workingDirectory: workingDirectory,
                                                                                 producerMap: &producerMap)
        }

        @discardableResult
        private static func addTargetJobs(_ driverJobs: [SwiftDriverJob], to jobs: inout [SwiftDriverJob], producing producerMap: inout [Path: JobKey]) throws -> Range<JobIndex> {
            let initialCount = jobs.count

            for job in driverJobs {
                try addProducts(of: job, index: .targetJob(jobs.count), knownJobs: jobs, to: &producerMap)
                jobs.append(job)
            }

            return initialCount ..< jobs.count
        }

        internal static func addProducts(of job: SwiftDriverJob, index: JobKey, knownJobs: [SwiftDriverJob], to producerMap: inout [Path: JobKey]
        ) throws {
            for output in job.outputs {
                if let otherJobKey = producerMap.updateValue(index, forKey: output) {
                    // Due to rdar://88393903 emit-module and compile jobs will specify to produce the Objective-C header file of the Swift target. Since we're not tracking outputs yet in llbuild for dynamic tasks it won't matter but we should throw the error again once llbuild starts tracking outputs. (rdar://70881411)

                    _ = otherJobKey
//                    switch otherJobKey {
//                        case .targetJob(let otherJobIndex):
//                            throw PlannedBuild.Errors.multipleProducers(output: output, jobs: [job, knownJobs[otherJobIndex]])
//                        case .explicitDependencyJob(let otherJobIndex):
//                            throw PlannedBuild.Errors.multipleProducers(output: output, jobs: [job, knownJobs[otherJobIndex]])
//                    }
                }
                producerMap[output] = index
            }
        }

        private func driverJob(for plannedDriverJob: PlannedSwiftDriverJob) throws -> SwiftDriver.Job {
            switch plannedDriverJob.key {
                case .targetJob(let index):
                    guard let job = driverTargetJobs[safe: index] else {
                        throw StubError.error("Data inconsistency between planned driver jobs and actual jobs. Job \(plannedDriverJob.driverJob) is unknown.")
                    }
                    return job
                case .explicitDependencyJob(_):
                throw StubError.error("Querying SwiftDriver.job unsupported for an Explicit Dependency Build job.")
            }
        }

        public func explicitModulesPlannedDriverJobs() -> [PlannedSwiftDriverJob] {
            guard let explicitDependencyJobGraph = globalExplicitDependencyJobGraph else {
                fatalError("Explicit Modules Swift build plan invoked without a globalExplicitDependencyJobGraph.")
            }
            return explicitDependencyJobGraph.getExplicitDependencyBuildJobs(for: Array(explicitModuleBuildJobKeys))
        }

        /// How many explicit module dependency jobs does this build plan have
        public var explicitModuleBuildJobCount: Int {
            explicitModuleBuildJobKeys.count
        }

        public var targetBuildJobCount: Int {
            compilationRequirementsIndices.count + compilationIndices.count + afterCompilationIndices.count
        }

        public func compilationRequirementsPlannedDriverJobs() -> ArraySlice<PlannedSwiftDriverJob> {
            dispatchQueue.blocking_sync {
                self.plannedTargetJobs[compilationRequirementsIndices]
            }
        }

        public func compilationPlannedDriverJobs() -> ArraySlice<PlannedSwiftDriverJob> {
            dispatchQueue.blocking_sync {
                self.plannedTargetJobs[compilationIndices]
            }
        }

        public func afterCompilationPlannedDriverJobs() -> ArraySlice<PlannedSwiftDriverJob> {
            dispatchQueue.blocking_sync {
                self.plannedTargetJobs[afterCompilationIndices]
            }
        }

        public func verificationPlannedDriverJobs() -> ArraySlice<PlannedSwiftDriverJob> {
            dispatchQueue.blocking_sync {
                self.plannedTargetJobs[verificationIndices]
            }
        }

        /// Returns a planned job for the given key
        /// - Parameter key: The key identifying the job
        /// - Returns: The job if known, `nil` if unknown
        public func plannedTargetJob(for key: JobKey) -> PlannedSwiftDriverJob? {
            guard case .targetJob(let index) = key else { return nil }
            return dispatchQueue.blocking_sync {
                guard index < plannedTargetJobs.count else { return nil }
                return plannedTargetJobs[index]
            }
        }

        /// Get all dependencies for a given planned job
        /// - Parameter job: The job that needs to be part of this build's planned jobs
        /// - Returns: An array of all jobs that are dependencies of the given job (that consume an output of `job` as their input)
        public func dependencies(for job: PlannedSwiftDriverJob) -> [PlannedSwiftDriverJob] {
            return job.dependencies.compactMap { dependencyKey in
                switch dependencyKey {
                    case .targetJob(_):
                        return plannedTargetJob(for: dependencyKey)
                    case .explicitDependencyJob(_):
                        guard let explicitDependencyJobGraph = globalExplicitDependencyJobGraph else {
                            fatalError("Explicit Module build job detected without a globalExplicitDependencyJobGraph.")
                        }
                        return explicitDependencyJobGraph.plannedExplicitDependencyBuildJob(for: dependencyKey)
                }
            }
        }

        // MARK: - Job Execution Lifecycle

        public func jobStarted(job: PlannedSwiftDriverJob, arguments: [String], pid: pid_t) throws {
            try dispatchQueue.blocking_sync {
                let driverJob = try self.driverJob(for: job)
                self.jobExecutionDelegate?.jobStarted(job: driverJob, arguments: arguments, pid: Int(pid))
            }
        }

        public func jobFinished(job: PlannedSwiftDriverJob, arguments: [String], pid: pid_t, environment: [String: String], exitStatus: Processes.ExitStatus, output: SWBUtil.ByteString) throws {
            try dispatchQueue.blocking_sync {
                let driverJob = try self.driverJob(for: job)
                // FIXME: Need to separate stdout and stderr
                let result = ProcessResult(arguments: arguments, environmentBlock: ProcessEnvironmentBlock(environment), exitStatus: .init(exitStatus), output: .success(output.bytes), stderrOutput: .success([]))
                self.jobExecutionDelegate?.jobFinished(job: driverJob, result: result, pid: Int(pid))
            }
        }

        /// A job the incremental build skipped, described as far as reporting it as up to date needs.
        public enum SkippedJob {
            /// A compile job, reported through the files it would have compiled.
            case compile(displayInputs: [Path])
            /// Any other job, planned in full.
            case other(PlannedSwiftDriverJob)
        }

        public func reportSkippedJobs(_ iterator: (SkippedJob) throws -> Void) throws {
            try dispatchQueue.blocking_sync {
                let skippedJobs = self.incrementalCompilationState?.skippedJobs ?? []
                // Planning a compile job in full resolves and hashes its whole command line and looks each of its inputs up in
                // the producer map, which takes seconds in a module with thousands of files, so only the other jobs get planned.
                let otherJobs = skippedJobs.filter { $0.kind != .compile }
                let wrappedJobs = try Self.wrapJobs(otherJobs, argsResolver: argsResolver, explicitModulesResolver: explicitModulesResolver, sdkInputsSignature: sdkInputsSignature, argumentInterner: globalExplicitDependencyJobGraph?.argumentInterner)
                var jobs: [SwiftDriverJob] = []
                try Self.addTargetJobs(wrappedJobs, to: &jobs, producing: &producerMap)
                let plannedJobs: [PlannedSwiftDriverJob] = jobs.enumerated().map { index, jobToAdd in
                    let givenDependencies = jobToAdd.inputs.compactMap { producerMap[$0] }
                    return PlannedSwiftDriverJob(key: .targetJob(self.plannedTargetJobs.count + index), driverJob: jobToAdd, dependencies: givenDependencies, workingDirectory: workingDirectory)
                }
                plannedTargetJobs.append(contentsOf: plannedJobs)

                assert(otherJobs.count == plannedJobs.count, "Unable to plan all skipped driver jobs.")
                var plannedOtherJobs = plannedJobs.makeIterator()
                for driverJob in skippedJobs {
                    if driverJob.kind == .compile {
                        try iterator(.compile(displayInputs: driverJob.displayInputs.map { try Path(argsResolver.resolve(.path($0.file))) }))
                    } else if let plannedJob = plannedOtherJobs.next() {
                        try iterator(.other(plannedJob))
                    }
                    self.jobExecutionDelegate?.jobSkipped(job: driverJob)
                }
            }
        }

        public func getCrashReproducerCommand(for job: PlannedSwiftDriverJob, output dir: Path) async throws -> [String]? {
            try await dispatchQueue.sync {
                let driverJob = try self.driverJob(for: job)
                guard let reproJob = self.jobExecutionDelegate?.getReproducerJob(job: driverJob, output: try VirtualPath(path: dir.str)) else {
                  return nil
                }
                return try self.argsResolver.resolveArgumentList(for: reproJob, useResponseFiles: .heuristic)
            }
        }

        public func getDiscoveredJobsAfterFinishing(job: PlannedSwiftDriverJob) throws -> [PlannedSwiftDriverJob] {

            dispatchQueue.blocking_sync {
                _ = self.jobsUnfinished.remove(job.key)
            }

            switch job.key {
            case .explicitDependencyJob(_):
                // Explicit dependency jobs do not participate in the incremental machinery
                return []
            case .targetJob(let jobIndex):
                // result is not used but needed for API compatibility
                let result = TSCBasic.ProcessResult(arguments: [], environmentBlock: ProcessEnvironmentBlock(), exitStatus: .terminated(code: 0), output: .success([]), stderrOutput: .success([]))
                guard let newJobs = try incrementalCompilationState?.collectJobsDiscoveredToBeNeededAfterFinishing(job: driverTargetJobs[jobIndex], result: result) else {
                    return []
                }
                let wrappedJobs = try Self.wrapJobs(newJobs, argsResolver: argsResolver, explicitModulesResolver: explicitModulesResolver, sdkInputsSignature: sdkInputsSignature, argumentInterner: globalExplicitDependencyJobGraph?.argumentInterner)
                var jobs: [SwiftDriverJob] = []
                return try dispatchQueue.blocking_sync {
                    let plannedJobsRange = try Self.addTargetJobs(wrappedJobs, to: &jobs, producing: &producerMap)
                    let plannedJobs: [PlannedSwiftDriverJob] = jobs.enumerated().map { index, jobToAdd in
                        let givenDependencies = jobToAdd.inputs.compactMap { producerMap[$0] }
                        return PlannedSwiftDriverJob(key: .targetJob(self.plannedTargetJobs.count + index), driverJob: jobToAdd, dependencies: givenDependencies, workingDirectory: workingDirectory)
                    }
                    self.plannedTargetJobs.append(contentsOf: plannedJobs)
                    self.jobsUnfinished.formUnion(Set(plannedJobsRange.map { .targetJob($0) }))
                    // Update secondary jobs' dependencies
                    let newPrimaryJobsKeys = plannedJobs.map(\.key)
                    for index in afterCompilationIndices {
                        plannedTargetJobs[index] = plannedTargetJobs[index].addingDependencies(newPrimaryJobsKeys)
                    }
                    self.driverTargetJobs.append(contentsOf: newJobs)
                    return plannedJobs
                }
            }
        }
    }
}

private extension TSCBasic.ProcessResult.ExitStatus {
    init(_ status: SWBUtil.Processes.ExitStatus) {
        switch status {
        case let .exit(code):
            self = .terminated(code: code)
        case let .uncaughtSignal(signal):
#if os(Windows)
            self = .abnormal(exception: UInt32(signal))
#else
            self = .signalled(signal: signal)
#endif
        }
    }
}

public struct SwiftDriverJobCategorizer {
    fileprivate let ruleInfoType: () -> String
    fileprivate let containsInputs: ((_ fileExtension: String?, _ basename: String) -> Bool) -> Bool
    fileprivate let containsOutputs: ((_ fileExtension: String?, _ basename: String) -> Bool) -> Bool
    fileprivate let isExplicitModuleJob: () -> Bool

    fileprivate init(_ job: SwiftDriverJob) {
        ruleInfoType = { job.ruleInfoType }
        containsInputs = { block in
            job.inputs.contains(where: { path in
                block(path.fileExtension, path.basename)
            })
        }
        containsOutputs = { block in
            job.outputs.contains(where: { path in
                block(path.fileExtension, path.basename)
            })
        }
        isExplicitModuleJob = {
            switch job.kind {
            case .explicitModule: return true
            case .target: return false
            }
        }
    }

    fileprivate init(_ job: SwiftDriver.Job) {
        ruleInfoType = { job.kind.rawValue.capitalized.replacingOccurrences(of: "-", with: "") }
        containsInputs = { block in
            job.inputs.contains { path in
                block(path.file.extension, path.file.basenameWithoutExt)
            }
        }
        containsOutputs = { block in
            job.outputs.contains { path in
                block(path.file.extension, path.file.basenameWithoutExt)
            }
        }
        isExplicitModuleJob = {
            switch job.kind {
            case .generatePCM, .compileModuleFromInterface: return true
            default: return false
            }
        }
    }
}

public extension SwiftDriverJobCategorizer {
    var isExplicitDependencyBuild: Bool {
        isExplicitModuleJob()
    }

    var isEmitModule: Bool {
        containsInputs { ext, _ in ext == "swift" } &&
        containsOutputs { ext, basename in ext == "swiftmodule" && !basename.contains("~partial") }
    }

    var isCompile: Bool {
        // Compile jobs may not contain .o file if build for IS_ZIPPERED
        containsInputs { ext, _ in ext == "swift" } &&
        containsOutputs { ext, _ in ext == "d" || ext == "o" }
    }

    var isGeneratePch: Bool {
        containsInputs { ext, _ in ext == "h" } &&
        containsOutputs { ext, _ in ext == "pch" }
    }

    // FIXME: Track the SwiftDriver.Job.Kind of SWBCore.SwiftDriverJobs that are not for explicit modules, and use that to classify verification tasks.
    private static let moduleInterfaceVerificationRuleInfoType = "VerifyEmittedModuleInterface"
    var isVerification: Bool {
        ruleInfoType() == Self.moduleInterfaceVerificationRuleInfoType
    }

    var priority: TaskPriority {
        if isExplicitDependencyBuild || isEmitModule || isGeneratePch {
            return .unblocksDownstreamTasks
        } else {
            return .unspecified
        }
    }
}

public extension SwiftDriverJob {
    var categorizer: SwiftDriverJobCategorizer {
        .init(self)
    }
}

private extension Array {
    func grouped(by conditionsInOrder: [(Element) -> Bool]) throws -> [[Element]] {
        var result: [[Element]] = .init(repeating: [], count: conditionsInOrder.count)
    arrayLoop:
        for element in self {
            for (index, condition) in conditionsInOrder.enumerated() {
                if condition(element) {
                    result[index].append(element)
                    continue arrayLoop
                }
            }
            throw StubError.error("Non of given conditions matches element \(element)")
        }
        return result
    }
}
