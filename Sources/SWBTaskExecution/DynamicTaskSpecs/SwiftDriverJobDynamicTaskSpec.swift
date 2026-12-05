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

import SWBCore
import SWBProtocol
public import SWBUtil

public struct SwiftDriverJobTaskKey: Serializable, CustomDebugStringConvertible {
    let identifier: String
    let variant: String
    let slice: String
    let driverJobSignature: ByteString
    let compilerLocation: LibSwiftDriver.CompilerLocation
    let isUsingWholeModuleOptimization: Bool
    let driverJobKey: LibSwiftDriver.JobKey
    let casOptions: CASOptions?
    let diagnosticAttachmentInfo: LibclangDiagnosticAttachmentInfo?

    init(identifier: String, variant: String, slice: String, driverJobKey: LibSwiftDriver.JobKey, driverJobSignature: ByteString, isUsingWholeModuleOptimization: Bool, compilerLocation: LibSwiftDriver.CompilerLocation, casOptions: CASOptions?, diagnosticAttachmentInfo: LibclangDiagnosticAttachmentInfo?) {
        self.identifier = identifier
        self.variant = variant
        self.slice = slice
        self.driverJobKey = driverJobKey
        self.driverJobSignature = driverJobSignature
        self.isUsingWholeModuleOptimization = isUsingWholeModuleOptimization
        self.compilerLocation = compilerLocation
        self.casOptions = casOptions
        self.diagnosticAttachmentInfo = diagnosticAttachmentInfo
    }

    public func serialize<T>(to serializer: T) where T : Serializer {
        serializer.serializeAggregate(9) {
            serializer.serialize(identifier)
            serializer.serialize(variant)
            serializer.serialize(slice)
            serializer.serialize(driverJobKey)
            serializer.serialize(driverJobSignature)
            serializer.serialize(isUsingWholeModuleOptimization)
            serializer.serialize(compilerLocation)
            serializer.serialize(casOptions)
            serializer.serialize(diagnosticAttachmentInfo)
        }
    }

    public init(from deserializer: any Deserializer) throws {
        try deserializer.beginAggregate(9)
        identifier = try deserializer.deserialize()
        variant = try deserializer.deserialize()
        slice = try deserializer.deserialize()
        driverJobKey = try deserializer.deserialize()
        driverJobSignature = try deserializer.deserialize()
        isUsingWholeModuleOptimization = try deserializer.deserialize()
        compilerLocation = try deserializer.deserialize()
        casOptions = try deserializer.deserialize()
        diagnosticAttachmentInfo = try deserializer.deserialize()
    }

    public var debugDescription: String {
        "<SwiftDriverJob identifier=\(identifier) slice=\(slice) variant=\(variant) jobKey=\(driverJobKey) jobSignature=\(driverJobSignature) isUsingWholeModuleOptimization=\(isUsingWholeModuleOptimization) compilerLocation=\(compilerLocation) casOptions=\(String(describing: casOptions))>"
    }
}

public struct SwiftDriverExplicitDependencyJobTaskKey: Serializable, CustomDebugStringConvertible {
    let slice: String
    let driverJobKey: LibSwiftDriver.JobKey
    let driverJobSignature: ByteString
    let compilerLocation: LibSwiftDriver.CompilerLocation
    let casOptions: CASOptions?

    init(slice: String, driverJobKey: LibSwiftDriver.JobKey, driverJobSignature: ByteString, compilerLocation: LibSwiftDriver.CompilerLocation, casOptions: CASOptions?) {
        self.slice = slice
        self.driverJobKey = driverJobKey
        self.driverJobSignature = driverJobSignature
        self.compilerLocation = compilerLocation
        self.casOptions = casOptions
    }

    public func serialize<T>(to serializer: T) where T : Serializer {
        serializer.serializeAggregate(5) {
            serializer.serialize(slice)
            serializer.serialize(driverJobKey)
            serializer.serialize(driverJobSignature)
            serializer.serialize(compilerLocation)
            serializer.serialize(casOptions)
        }
    }

    public init(from deserializer: any Deserializer) throws {
        try deserializer.beginAggregate(5)
        slice = try deserializer.deserialize()
        driverJobKey = try deserializer.deserialize()
        driverJobSignature = try deserializer.deserialize()
        compilerLocation = try deserializer.deserialize()
        casOptions = try deserializer.deserialize()
    }

    public var debugDescription: String {
        "<SwiftDriverExplicitDependencyJob slice=\(slice) jobKey=\(driverJobKey) jobSignature=\(driverJobSignature) compilerLocation=\(compilerLocation) casOptions=\(String(describing: casOptions))>"
    }
}

struct SwiftDriverJobDynamicTaskPayload: TaskPayload {
    let serializedDiagnosticInfo: [SerializedDiagnosticInfo]
    let compilerLocation: LibSwiftDriver.CompilerLocation
    let isUsingWholeModuleOptimization: Bool
    let casOptions: CASOptions?
    let diagnosticAttachmentInfo: LibclangDiagnosticAttachmentInfo?

    init(serializedDiagnosticInfo: [SerializedDiagnosticInfo], isUsingWholeModuleOptimization: Bool, compilerLocation: LibSwiftDriver.CompilerLocation, casOptions: CASOptions?, diagnosticAttachmentInfo: LibclangDiagnosticAttachmentInfo?) {
        self.serializedDiagnosticInfo = serializedDiagnosticInfo
        self.isUsingWholeModuleOptimization = isUsingWholeModuleOptimization
        self.compilerLocation = compilerLocation
        self.casOptions = casOptions
        self.diagnosticAttachmentInfo = diagnosticAttachmentInfo
    }

    init(from deserializer: any Deserializer) throws {
        try deserializer.beginAggregate(5)
        self.serializedDiagnosticInfo = try deserializer.deserialize()
        self.isUsingWholeModuleOptimization = try deserializer.deserialize()
        self.compilerLocation = try deserializer.deserialize()
        self.casOptions = try deserializer.deserialize()
        self.diagnosticAttachmentInfo = try deserializer.deserialize()
    }

    func serialize<T>(to serializer: T) where T : Serializer {
        serializer.serializeAggregate(5) {
            serializer.serialize(serializedDiagnosticInfo)
            serializer.serialize(isUsingWholeModuleOptimization)
            serializer.serialize(compilerLocation)
            serializer.serialize(casOptions)
            serializer.serialize(diagnosticAttachmentInfo)
        }
    }
}

final class SwiftDriverJobDynamicTaskSpec: DynamicTaskSpec {
    func buildExecutableTask(dynamicTask: DynamicTask, context: DynamicTaskOperationContext) throws -> Task {
        let commandLinePrefix: [ByteString] = [
            "builtin-swiftTaskExecution",
            "--"
        ]
        var commandLine: [ByteString]
        let serializedDiagnosticInfo: [SerializedDiagnosticInfo]
        let forTarget: ConfiguredTarget?
        let ruleInfo: [String]
        let descriptionForLifecycle: String
        let isUsingWholeModuleOptimization: Bool
        let compilerLocation: LibSwiftDriver.CompilerLocation
        let casOpts: CASOptions?
        let diagnosticAttachmentInfo: LibclangDiagnosticAttachmentInfo?
        let taskOutputPaths: [Path]
        switch dynamicTask.taskKey {
        case .swiftDriverJob(let key):
            guard let job = try context.swiftModuleDependencyGraph.queryPlannedBuild(for: key.identifier).plannedTargetJob(for: key.driverJobKey)?.driverJob else {
                throw StubError.error("Failed to lookup Swift driver job \(key.driverJobKey) in build plan \(key.identifier)")
            }
            commandLine = commandLinePrefix + job.commandLine
            var diagnosticInfo: [SerializedDiagnosticInfo] = []
            let diaOutputs = job.outputs.filter({ $0.fileExtension == "dia" })
            if job.categorizer.isCompile && !key.isUsingWholeModuleOptimization {
                // If this is a non-WMO compile job, group serialized diagnostics by their corresponding source file.
                var sourcePathsByBasename: [String: Path] = [:]
                for input in job.inputs {
                    if input.fileExtension == "swift" {
                        sourcePathsByBasename[input.basenameWithoutSuffix] = input
                    }
                }
                for diaOutput in diaOutputs {
                    if let sourceFilePath = sourcePathsByBasename[diaOutput.basenameWithoutSuffix] {
                        diagnosticInfo.append(.init(serializedDiagnosticsPath: diaOutput, sourceFilePath: sourceFilePath))
                    } else {
                        diagnosticInfo.append(.init(serializedDiagnosticsPath: diaOutput, sourceFilePath: nil))
                    }
                }
            } else {
                for diaOutput in diaOutputs {
                    diagnosticInfo.append(.init(serializedDiagnosticsPath: diaOutput, sourceFilePath: nil))
                }
            }

            serializedDiagnosticInfo = diagnosticInfo
            ruleInfo = ["Swift\(job.ruleInfoType)", key.variant, key.slice, job.descriptionForLifecycle] + job.displayInputs.map(\.str)
            forTarget = dynamicTask.target
            descriptionForLifecycle = job.descriptionForLifecycle
            isUsingWholeModuleOptimization = key.isUsingWholeModuleOptimization
            compilerLocation = key.compilerLocation
            casOpts = key.casOptions
            diagnosticAttachmentInfo = key.diagnosticAttachmentInfo
            // Not tracking outputs for regular driver jobs yet due to
            // ObjC header duplicate producer issue (rdar://88393903).
            taskOutputPaths = []
        case .swiftDriverExplicitDependencyJob(let key):
            guard let job = context.swiftModuleDependencyGraph.plannedExplicitDependencyBuildJob(for: key.driverJobKey)?.driverJob else {
                throw StubError.error("Failed to lookup explicit modules Swift driver job \(key.driverJobKey)")
            }
            commandLine = commandLinePrefix + job.commandLine
            serializedDiagnosticInfo = []
            assert(job.outputs.count > 0, "Explicit modules job was expected to have at least one primary output")
            ruleInfo = ["SwiftExplicitDependency\(job.ruleInfoType)", key.slice, job.outputs.first?.str ?? "<unknown>"]
            forTarget = nil
            descriptionForLifecycle = job.descriptionForLifecycle
            // WMO doesn't apply to explicit module builds
            isUsingWholeModuleOptimization = false
            compilerLocation = key.compilerLocation
            casOpts = key.casOptions
            diagnosticAttachmentInfo = nil
            taskOutputPaths = job.outputs
        default:
            fatalError("Unexpected dynamic task: \(dynamicTask)")
        }

        return Task(type: self,
                    payload:
                        SwiftDriverJobDynamicTaskPayload(
                            serializedDiagnosticInfo: serializedDiagnosticInfo,
                            isUsingWholeModuleOptimization: isUsingWholeModuleOptimization,
                            compilerLocation: compilerLocation,
                            casOptions: casOpts,
                            diagnosticAttachmentInfo: diagnosticAttachmentInfo
                        ),
                    forTarget: forTarget,
                    ruleInfo: ruleInfo,
                    commandLine: commandLine.map { .literal($0) },
                    environment: dynamicTask.environment,
                    workingDirectory: dynamicTask.workingDirectory,
                    showEnvironment: dynamicTask.showEnvironment,
                    execDescription: descriptionForLifecycle,
                    preparesForIndexing: true,
                    outputPaths: taskOutputPaths,
                    showCommandLineInLog: false,
                    isDynamic: true
                )
    }

    var payloadType: (any TaskPayload.Type)? {
        SwiftDriverJobDynamicTaskPayload.self
    }

    func customOutputParserType(for task: any ExecutableTask) -> (any TaskOutputParser.Type)? {
        if serializedDiagnosticsInfo(task, localFS).isEmpty {
            GenericOutputParser.self
        } else {
            SwiftCompilerOutputParser.self
        }
    }

    func serializedDiagnosticsInfo(_ task: any ExecutableTask, _ fs: any FSProxy) -> [SerializedDiagnosticInfo] {
        return (task.payload as? SwiftDriverJobDynamicTaskPayload)?.serializedDiagnosticInfo ?? []
    }

    func buildTaskAction(dynamicTaskKey: DynamicTaskKey, context: DynamicTaskOperationContext) throws -> TaskAction {
        switch dynamicTaskKey {
            case .swiftDriverJob(let key):
            guard let job = try context.swiftModuleDependencyGraph.queryPlannedBuild(for: key.identifier).plannedTargetJob(for: key.driverJobKey) else {
                throw StubError.error("Failed to lookup Swift driver job \(key.driverJobKey) in build plan \(key.identifier)")
            }
            return SwiftDriverJobTaskAction(job, variant: key.variant, slice: key.slice, identifier: .targetCompile(key.identifier), isUsingWholeModuleOptimization: key.isUsingWholeModuleOptimization)
            case .swiftDriverExplicitDependencyJob(let key):
                // WMO doesn't apply to explicit module builds
                guard let job = context.swiftModuleDependencyGraph.plannedExplicitDependencyBuildJob(for: key.driverJobKey) else {
                    throw StubError.error("Failed to lookup explicit module Swift driver job \(key.driverJobKey)")
                }
            return SwiftDriverJobTaskAction(job, variant: nil, slice: key.slice, identifier: .explicitDependency, isUsingWholeModuleOptimization: false)
            default:
                fatalError("Unexpected dynamic task key: \(dynamicTaskKey)")
        }
    }
}

final class SwiftCompilerOutputParser: TaskOutputParser {
    let workspaceContext: WorkspaceContext
    let buildRequestContext: BuildRequestContext
    let delegate: any TaskOutputParserDelegate
    private let task: any ExecutableTask

    init(for task: any ExecutableTask, workspaceContext: WorkspaceContext, buildRequestContext: BuildRequestContext, delegate: any TaskOutputParserDelegate, progressReporter: (any SubtaskProgressReporter)?) {
        self.workspaceContext = workspaceContext
        self.buildRequestContext = buildRequestContext
        self.delegate = delegate
        self.task = task
    }

    func write(bytes: ByteString) {
        delegate.emitOutput(bytes)
    }

    func close(result: TaskResult?) {
        let attachmentInfo = (task.payload as? SwiftDriverJobDynamicTaskPayload)?.diagnosticAttachmentInfo

        for entry in task.type.serializedDiagnosticsInfo(task, workspaceContext.fs) {
            // Use a subtask even if there's not source file, otherwise the diagnostic will get the signature
            // of the compiler task which can be very large, causing slowdown when needing to serialize and send
            // a lot of diagnostics for a compilation.
            let sourceFilePath = entry.sourceFilePath
            // FIXME: find a better way to get at these
            let variant = task.ruleInfo[1]
            let slice = task.ruleInfo[2]
            let (ruleInfo, signature) = SwiftCompilerSpec.computeRuleInfoAndSignatureForPerFileVirtualBatchSubtask(variant: variant, slice: slice, path: sourceFilePath, extraName: entry.sourceFilePath == nil ? task.ruleInfo[0] : nil)
            let subtaskDelegate = delegate.startSubtask(
                buildOperationIdentifier: self.delegate.buildOperationIdentifier,
                taskName: "Swift Compiler",
                signature: signature,
                ruleInfo: ruleInfo.joined(separator: " "),
                executionDescription: "Compile\(sourceFilePath.map{" \($0.basename)"} ?? "")",
                commandLine: sourceFilePath.map{["builtin-SwiftPerFileCompile", ByteString(encodingAsUTF8: $0.basename)]} ?? [],
                additionalOutput: [],
                interestingPath: sourceFilePath,
                workingDirectory: task.workingDirectory,
                serializedDiagnosticsPaths: [entry.serializedDiagnosticsPath]
            )
            let diagnostics: [Diagnostic]
            if result.shouldSkipParsingDiagnostics {
                diagnostics = []
            } else {
                diagnostics = subtaskDelegate.processSerializedDiagnostics(at: entry.serializedDiagnosticsPath, workingDirectory: task.workingDirectory, workspaceContext: workspaceContext, attachmentInfo: attachmentInfo)
            }
            let exitStatus: Processes.ExitStatus
            switch result {
            case .exit(let status, _)?:
                switch status {
                case .exit(let exitCode):
                    if exitCode == 0 {
                        // The batch compile succeeded, mark the individual files as succeeded.
                        exitStatus = status
                    } else {
                        // The batch compile failed. Mark files which reported errors as failed, and files which did not as cancelled.
                        if diagnostics.contains(where: { $0.behavior == .error }) {
                            exitStatus = status
                        } else {
                            exitStatus = .buildSystemCanceledTask
                        }
                    }
                case .uncaughtSignal(_):
                    // If the batch compile failed due to a signal, there is likely not enough information to attribute the failure
                    // to a particular file.
                    exitStatus = status
                }
            case .failedSetup?:
                exitStatus = .buildSystemCanceledTask
            case .skipped?:
                exitStatus = .exit(0)
            case nil:
                exitStatus = .buildSystemCanceledTask
            }
            subtaskDelegate.taskCompleted(exitStatus: exitStatus)
            subtaskDelegate.close()
        }
        delegate.close()
    }
}
