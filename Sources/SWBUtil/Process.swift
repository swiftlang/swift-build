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

public import Foundation
public import SWBLibc
import Synchronization

#if canImport(Subprocess) && (!canImport(Darwin) || os(macOS))
import Subprocess
#endif

#if canImport(System)
public import System
#else
public import SystemPackage
#endif

#if os(Windows)
public typealias pid_t = Int32
#endif

#if (!canImport(Foundation.NSTask) || targetEnvironment(macCatalyst)) && canImport(Darwin)
public final class Process: @unchecked Sendable {
    public enum TerminationReason: Int, Sendable {
        case exit = 1
        case uncaughtSignal = 2
    }

    public var currentDirectoryURL: URL?
    public var executableURL: URL?
    public var arguments: [String]?
    public var environment: [String: String]?
    public var processIdentifier: Int32 { -1 }
    public var standardError: Any?
    public var standardInput: Any?
    public var standardOutput: Any?
    public var isRunning: Bool { false }
    public var terminationStatus: Int32 { -1 }
    public var terminationReason: TerminationReason { .exit }
    public var terminationHandler: ((Process) -> Void)?
    public var qualityOfService: QualityOfService = .default

    public init() {
    }

    public func terminate() {
    }

    public func waitUntilExit() {
    }

    public func run() throws {
        throw StubError.error("Process spawning is unavailable")
    }
}
#else
public typealias Process = Foundation.Process
#endif

extension Process {
    fileprivate static var hasUnsafeWorkingDirectorySupport: Bool {
        get throws {
            switch try ProcessInfo.processInfo.hostOperatingSystem() {
            case .linux:
                // Amazon Linux 2 has glibc 2.26, and glibc 2.29 is needed for posix_spawn_file_actions_addchdir_np support
                FileManager.default.contents(atPath: "/etc/system-release").map { String(decoding: $0, as: UTF8.self) == "Amazon Linux release 2 (Karoo)\n" } ?? false
            case .openbsd:
                true
            default:
                false
            }
        }
    }
}

extension Process {
    public static func getOutput(url: URL, arguments: [String], currentDirectoryURL: URL? = nil, environment: Environment? = nil, interruptible: Bool = true) async throws -> Processes.ExecutionResult {
        #if canImport(Subprocess) && (!canImport(Darwin) || os(macOS))
        let configuration = try Subprocess.Configuration(url: url, arguments: arguments, currentDirectoryURL: currentDirectoryURL, environment: environment, interruptible: interruptible)
        let result = try await mapLaunchErrors(url: url, arguments: arguments, currentDirectoryURL: currentDirectoryURL, environment: environment) {
            try await Subprocess.run(configuration, input: .none, output: .sequence, error: .sequence) { execution in
                async let stdoutBytes = execution.standardOutput.collectData()
                async let stderrBytes = execution.standardError.collectData()
                return try await (stdoutBytes, stderrBytes)
            }
        }
        try checkSubprocessCancellation()
        return Processes.ExecutionResult(exitStatus: .init(result.terminationStatus), stdout: result.closureResult.0, stderr: result.closureResult.1)
        #else
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()

        // Extend the lifetime of the pipes to avoid file descriptors being closed until the AsyncStream is finished being consumed.
        defer { withExtendedLifetime(stdoutPipe) {} }
        defer { withExtendedLifetime(stderrPipe) {} }

        let (exitStatus, output) = try await _getOutput(url: url, arguments: arguments, currentDirectoryURL: currentDirectoryURL, environment: environment, interruptible: interruptible) { process in
            let stdoutStream = process.makeStream(for: \.standardOutputPipe, using: stdoutPipe)
            let stderrStream = process.makeStream(for: \.standardErrorPipe, using: stderrPipe)
            return (stdoutStream, stderrStream)
        } collect: { (stdoutStream, stderrStream) in
            async let stdoutData = stdoutStream.collect()
            async let stderrData = stderrStream.collect()
            return try await (stdoutData: stdoutData, stderrData: stderrData)
        }
        return Processes.ExecutionResult(exitStatus: exitStatus, stdout: Data(output.stdoutData), stderr: Data(output.stderrData))
        #endif
    }

    public static func getMergedOutput(url: URL, arguments: [String], currentDirectoryURL: URL? = nil, environment: Environment? = nil, interruptible: Bool = true) async throws -> (exitStatus: Processes.ExitStatus, output: Data) {
        #if canImport(Subprocess) && (!canImport(Darwin) || os(macOS))
        let configuration = try Subprocess.Configuration(url: url, arguments: arguments, currentDirectoryURL: currentDirectoryURL, environment: environment, interruptible: interruptible)
        let result = try await mapLaunchErrors(url: url, arguments: arguments, currentDirectoryURL: currentDirectoryURL, environment: environment) {
            try await Subprocess.run(configuration, input: .none, output: .sequence, error: .combinedWithOutput) { execution in
                try await execution.standardOutput.collectData()
            }
        }
        try checkSubprocessCancellation()
        return (.init(result.terminationStatus), result.closureResult)
        #else
        let pipe = Pipe()

        // Extend the lifetime of the pipes to avoid file descriptors being closed until the AsyncStream is finished being consumed.
        defer { withExtendedLifetime(pipe) {} }

        let (exitStatus, output) = try await _getOutput(url: url, arguments: arguments, currentDirectoryURL: currentDirectoryURL, environment: environment, interruptible: interruptible) { process in
            process.standardOutputPipe = pipe
            process.standardErrorPipe = pipe
            return pipe.fileHandleForReading.bytes()
        } collect: { stream in
            try await stream.collect()
        }
        return (exitStatus: exitStatus, output: Data(output))
        #endif
    }

    private static func _getOutput<T: Sendable, U>(url: URL, arguments: [String], currentDirectoryURL: URL?, environment: Environment?, interruptible: Bool, setup: (Process) -> T, collect: @Sendable (T) async throws -> U) async throws -> (exitStatus: Processes.ExitStatus, output: U) {
        let executableFilePath = try url.standardizedFileURL.filePath

        let process = Process()
        process.executableURL = url
        process.arguments = arguments
        if let currentDirectoryURL {
            process.currentDirectoryURL = currentDirectoryURL
        }
        if let environment {
            process.environment = .init(environment)
        }

        if try currentDirectoryURL != nil && hasUnsafeWorkingDirectorySupport {
            throw try RunProcessLaunchError(process, context: "Foundation.Process working directory support is not thread-safe")
        }

        if try !localFS.isExecutable(executableFilePath) {
            throw try RunProcessLaunchError(process, context: "\(executableFilePath.str) is not an executable file")
        }

        let streams = setup(process)

        async let outputTask = await collect(streams)

        do {
            try await process.run(interruptible: interruptible)
        } catch {
            // The process never launched, so the write ends of its output pipes may still be open in this process
            // (swift-corelibs-foundation only closes them after a successful launch), and `outputTask` would never see
            // EOF. Close them so that it can finish.
            closeWriteEnds(of: [process.standardOutputPipe, process.standardErrorPipe])
            if error is CancellationError {
                throw CancellationError()
            }
            throw try RunProcessLaunchError(process, context: error.localizedDescription)
        }

        let output = try await outputTask

        #if !canImport(Darwin)
        // Clear the pipes to prevent file descriptor leaks on platforms using swift-corelibs-foundation
        // This asserts on Darwin
        process.standardOutputPipe = nil
        process.standardErrorPipe = nil
        #endif

        return try (.init(process), output)
    }

    private static func closeWriteEnds(of pipes: [Pipe?]) {
        var closed = Set<ObjectIdentifier>()
        for pipe in pipes.compactMap({ $0 }) where closed.insert(ObjectIdentifier(pipe)).inserted {
            try? pipe.fileHandleForWriting.close()
        }
    }

    public static func run(url: URL, arguments: [String], currentDirectoryURL: URL? = nil, environment: Environment? = nil, interruptible: Bool = true) async throws -> Processes.ExitStatus {
        try await getOutput(url: url, arguments: arguments, currentDirectoryURL: currentDirectoryURL, environment: environment, interruptible: interruptible).exitStatus
    }
}

/// Utilities for working with processes.
//
// NOTE: This is currently just a namespace. We would like to use Process, but it conflicts with one from the Swift stdlib.
public enum Processes: Sendable {
    /// Captures the execution result of a process, including its exit status, and standard output and standard error data.
    public struct ExecutionResult: Sendable {
        public let exitStatus: ExitStatus
        public let stdout: Data
        public let stderr: Data

        public init(exitStatus: ExitStatus, stdout: Data, stderr: Data) {
            self.exitStatus = exitStatus
            self.stdout = stdout
            self.stderr = stderr
        }
    }

    public enum ExitStatus: Hashable, Equatable, Sendable {
        case exit(_ code: Int32)
        case uncaughtSignal(_ signal: Int32)

        #if os(Windows)
        /// Mask applied to HRESULT/NTSTATUS exit codes to extract the signal value stored in uncaughtSignal.
        private static let ntStatusSignalMask: DWORD = 0x3FFFFFFF
        /// NTSTATUS code used by llbuild when cancelling a process via TerminateProcess. Equivalent to Ctrl+C termination.
        static let statusControlCExit: Int32 = Int32(bitPattern: 0xC000013A & ntStatusSignalMask)

        public init(dwExitCode: DWORD) {
            // Do the same thing as swift-corelibs-foundation (the input value is the GetExitCodeProcess return value)
            if (dwExitCode & 0xF0000000) == 0x80000000     // HRESULT
                || (dwExitCode & 0xF0000000) == 0xC0000000 // NTSTATUS
                || (dwExitCode & 0xF0000000) == 0xE0000000 // NTSTATUS (Customer)
                || dwExitCode == 3 {
                self = .uncaughtSignal(Int32(dwExitCode & Self.ntStatusSignalMask))
            } else {
                self = .exit(Int32(bitPattern: UInt32(dwExitCode)))
            }
        }
        #endif

        public init?(rawValue: Int32) {
            #if os(Windows)
            self = .init(dwExitCode: DWORD(bitPattern: rawValue))
            #else
            func WSTOPSIG(_ status: Int32) -> Int32 {
                return status >> 8
            }

            func WIFCONTINUED(_ status: Int32) -> Bool {
                return _WSTATUS(status) == 0x7f && WSTOPSIG(status) == 0x13
            }

            func WIFSTOPPED(_ status: Int32) -> Bool {
                return _WSTATUS(status) == 0x7f && WSTOPSIG(status) != 0x13
            }

            func WIFEXITED(_ status: Int32) -> Bool {
                return _WSTATUS(status) == 0
            }

            func _WSTATUS(_ status: Int32) -> Int32 {
                return status & 0x7f
            }

            func WIFSIGNALED(_ status: Int32) -> Bool {
                return (_WSTATUS(status) != 0) && (_WSTATUS(status) != 0x7f)
            }

            func WEXITSTATUS(_ status: Int32) -> Int32 {
                return (status >> 8) & 0xff
            }

            func WTERMSIG(_ status: Int32) -> Int32 {
                return status & 0x7f
            }

            if WIFSIGNALED(rawValue) {
                self = .uncaughtSignal(WTERMSIG(rawValue))
            } else if WIFEXITED(rawValue) {
                self = .exit(WEXITSTATUS(rawValue))
            } else {
                assert(WIFCONTINUED(rawValue) || WIFSTOPPED(rawValue))
                return nil
            }
            #endif
        }

        public var isSuccess: Bool {
            switch self {
            case let .exit(exitStatus):
                return exitStatus == 0
            case .uncaughtSignal:
                return false
            }
        }

        public var wasSignaled: Bool {
            switch self {
            case .exit:
                return false
            case .uncaughtSignal:
                return true
            }
        }

        /// Returns whether the exit status represents a POSIX signal number corresponding to user-initiated cancellation of a process (SIGINT or SIGKILL).
        public var wasCanceled: Bool {
            switch self {
            case .exit:
                return false
            case let .uncaughtSignal(signal):
                #if os(Windows)
                // On Windows, llbuild cancels processes via TerminateProcess(handle, STATUS_CONTROL_C_EXIT).
                // The NTSTATUS parsing in ExitStatus.init(rawValue:) strips the top two bits, so
                // STATUS_CONTROL_C_EXIT (0xC000013A) arrives here as 0x13A.
                return signal == Self.statusControlCExit
                #else
                return signal == SIGINT || signal == SIGKILL
                #endif
            }
        }
    }
}

#if canImport(Subprocess) && (!canImport(Darwin) || os(macOS))
extension Processes.ExitStatus {
    init(_ terminationStatus: TerminationStatus) {
        switch terminationStatus {
        case let .exited(code):
            self = .exit(numericCast(code))
        #if !os(Windows)
        case let .signaled(code):
            self = .uncaughtSignal(code)
        #endif
        }
    }
}

extension Subprocess.Configuration {
    fileprivate init(url: URL, arguments: [String], currentDirectoryURL: URL?, environment: Environment?, interruptible: Bool) throws {
        var platformOptions = PlatformOptions()
        if interruptible {
            platformOptions.teardownSequence = [.gracefulShutDown(allowedDurationToNextStep: .seconds(5))]
        }
        self.init(
            executable: .path(FilePath(try url.filePath.str)),
            arguments: .init(arguments),
            environment: environment.map { .custom(.init($0)) } ?? .inherit,
            workingDirectory: try (currentDirectoryURL?.filePath.str).map { FilePath($0) },
            platformOptions: platformOptions
        )
    }
}

/// Throws ``CancellationError`` if the current task was cancelled while a swift-subprocess run was in progress, for consistency with the `Foundation.Process` code path.
///
/// When the calling task is cancelled, swift-subprocess terminates the child process (even if `interruptible` is false) and returns normally with whatever output it had collected, typically none. Returning that as a result would make the cancelled run indistinguishable from a tool which ran to completion and printed nothing, and callers which cache results by command line (such as `AsyncCache`, which only declines to cache a computation that throws ``CancellationError``) would keep the empty output after the cancellation.
fileprivate func checkSubprocessCancellation() throws {
    try Task.checkCancellation()
}

/// Rethrows swift-subprocess errors which indicate that the process could not be launched as ``RunProcessLaunchError``, for consistency with the `Foundation.Process` code path.
fileprivate func mapLaunchErrors<T>(url: URL, arguments: [String], currentDirectoryURL: URL?, environment: Environment?, _ body: () async throws -> T) async throws -> T {
    do {
        return try await body()
    } catch let error as SubprocessError where [.spawnFailed, .executableNotFound, .failedToChangeWorkingDirectory].contains(error.code) {
        throw RunProcessLaunchError(args: [url.path] + arguments, workingDirectory: try currentDirectoryURL?.filePath, environment: environment, context: error.description)
    }
}

extension SubprocessOutputSequence {
    /// Collects the entire sequence into a single `Data` value.
    ///
    /// Avoids the Foundation conveniences guarded by the `SubprocessFoundation` trait so that this compiles regardless of how swift-subprocess was built.
    internal func collectData() async throws -> Data {
        try await reduce(into: Data()) { data, buffer in
            buffer.withUnsafeBytes { data.append(contentsOf: $0) }
        }
    }
}

extension [Subprocess.Environment.Key: String] {
    internal init(_ environment: Environment) {
        self.init()
        let sorted = environment.sorted { $0.key < $1.key }
        for (key, value) in sorted {
            if let typedKey = Subprocess.Environment.Key(rawValue: key.rawValue) {
                self[typedKey] = value
            }
        }
    }
}
#endif

extension Processes.ExitStatus {
    public init(_ process: Process) throws {
        assert(!process.isRunning)
        switch process.terminationReason {
        case .exit:
            self = .exit(process.terminationStatus)
        case .uncaughtSignal:
            self = .uncaughtSignal(process.terminationStatus)
#if canImport(Foundation.NSTask) || !canImport(Darwin)
        @unknown default:
            throw StubError.error("Process terminated with unknown termination reason value: \(process.terminationReason)")
#endif
        }
    }
}

extension Processes.ExitStatus: CustomStringConvertible {
    public var description: String {
        switch self {
        case let .exit(status):
            return "exited with status \(status)"
        case let .uncaughtSignal(signal):
            return "terminated with uncaught signal \(signal)"
        }
    }
}

public protocol RunProcessError: Sendable {
    var args: [String] { get }
    var workingDirectory: Path? { get }
    var environment: Environment? { get }
}

extension RunProcessError {
    fileprivate var commandIdentityPrefixString: String {
        let hostOS = try! ProcessInfo.processInfo.hostOperatingSystem()
        let encoder = defaultCommandSequenceEncoder(hostOS: hostOS, unixEncodingStrategy: .singleQuotes)

        let prefix: String
        let commandString: String
        if hostOS == .windows {
            prefix = "cmd /c "
            // FIXME: Windows doesn't technically distinguish inherited and empty environment, but emptying out the environment is kind of complicated and usually doesn't work... ignore the problem for now.
            commandString = ([String: String](environment ?? Environment()).sorted(byKey: <).map { key, value in encoder.encodeExportEnvironmentVariable(key: key, value: value) } + [encoder.encode(args)]).joined(separator: " && ")
        } else {
            prefix = ""
            let fullArgs: [String]
            if let environment {
                fullArgs = ["env", "-i"] + [String: String](environment).sorted(byKey: <).map { key, value in "\(key)=\(value)" } + args
            } else {
                fullArgs = args
            }
            commandString = encoder.encode(fullArgs)
        }

        let fullCommandString: String
        if let workingDirectory {
            let directoryCommandString = encoder.encodeSetWorkingDirectory(workingDirectory)
            let joined = [directoryCommandString, commandString].joined(separator: " && ")
            fullCommandString = hostOS != .windows ? "(\(joined))" : joined
        } else {
            fullCommandString = commandString
        }

        return "The command `\(prefix + fullCommandString)`"
    }
}

public struct RunProcessLaunchError: Error, RunProcessError {
    public let args: [String]
    public let workingDirectory: Path?
    public let environment: Environment?
    public let context: String

    public init(args: [String], workingDirectory: Path?, environment: Environment?, context: String) {
        self.args = args
        self.workingDirectory = workingDirectory
        self.environment = environment
        self.context = context
    }

    public init(_ process: Process, context: String) throws {
        self.args = ((process.executableURL?.path).map { [$0] } ?? []) + (process.arguments ?? [])
        self.workingDirectory = try process.currentDirectoryURL?.filePath
        self.environment = process.environment.map { .init($0) } ?? nil
        self.context = context
    }
}

extension RunProcessLaunchError: CustomStringConvertible, LocalizedError {
    public var description: String {
        return "\(commandIdentityPrefixString) failed to launch. \(context)."
    }

    public var errorDescription: String? {
        return description
    }
}

public struct RunProcessNonZeroExitError: Error, RunProcessError {
    public let args: [String]
    public let workingDirectory: Path?
    public let environment: Environment?
    public let status: Processes.ExitStatus

    public enum Output: Sendable {
        case separate(stdout: ByteString, stderr: ByteString)
        case merged(ByteString)
    }

    public let output: Output?

    public init(args: [String], workingDirectory: Path?, environment: Environment?, status: Processes.ExitStatus, mergedOutput: ByteString) {
        self.init(args: args, workingDirectory: workingDirectory, environment: environment, status: status, output: .merged(mergedOutput))
    }

    public init(args: [String], workingDirectory: Path?, environment: Environment?, status: Processes.ExitStatus, stdout: ByteString, stderr: ByteString) {
        self.init(args: args, workingDirectory: workingDirectory, environment: environment, status: status, output: .separate(stdout: stdout, stderr: stderr))
    }

    public init(args: [String], workingDirectory: Path?, environment: Environment?, status: Processes.ExitStatus, output: Output) {
        self.args = args
        self.workingDirectory = workingDirectory
        self.environment = environment
        self.status = status
        self.output = output
    }

    public init?(_ process: Process) throws {
        self.args = ((process.executableURL?.path).map { [$0] } ?? []) + (process.arguments ?? [])
        self.workingDirectory = try process.currentDirectoryURL?.filePath
        self.environment = process.environment.map { .init($0) } ?? nil
        self.status = try .init(process)
        self.output = nil
        if self.status.isSuccess {
            return nil
        }
    }
}

extension RunProcessNonZeroExitError: CustomStringConvertible, LocalizedError {
    public var description: String {
        let message = "\(commandIdentityPrefixString) \(status)."
        switch output {
        case let .separate(stdout, stderr) where !stdout.isEmpty || !stderr.isEmpty:
            return message + [
                !stdout.isEmpty ? " The command's standard output was:\n\n\(stdout.asString)" : nil,
                !stderr.isEmpty ? " The command's standard error was:\n\n\(stderr.asString)" : nil,
            ].compactMap { $0 }.joined(separator: "\n\n")
        case let .merged(output) where !output.isEmpty:
            return message + " The command's output was:\n\n\(output.asString)"
        default:
            return message + " The command had no output."
        }
    }

    public var errorDescription: String? {
        return description
    }
}
