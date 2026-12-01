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

import Foundation
import Subprocess
#if canImport(System)
import System
#else
import SystemPackage
#endif
#if canImport(Darwin)
import Darwin
#endif

struct Command: Sendable {
    var arguments: [String]
    var directory: URL? = nil
    var environment: [String: String] = [:]

    struct Result {
        var status: TerminationStatus
        var wallTime: Double
        var userTime: Double?
        var systemTime: Double?
    }

    var displayString: String {
        arguments.map { arg in
            arg.isEmpty || arg.contains(where: { " \"'$\\".contains($0) }) ? "'\(arg.replacingOccurrences(of: "'", with: "'\\''"))'" : arg
        }.joined(separator: " ")
    }

    private var configuration: Configuration {
        get throws {
            guard let first = arguments.first else {
                throw SpecError(description: "internal error: empty command")
            }
            var subprocessEnvironment = Environment.inherit
            if !environment.isEmpty {
                var updates: [Environment.Key: String?] = [:]
                for (key, value) in environment {
                    guard let key = Environment.Key(rawValue: key) else {
                        throw SpecError(description: "invalid environment variable name '\(key)'")
                    }
                    updates[key] = value
                }
                subprocessEnvironment = subprocessEnvironment.updating(updates)
            }
            return Configuration(
                executable: first.hasPrefix("/") ? .path(FilePath(first)) : .name(first),
                arguments: Arguments(Array(arguments.dropFirst())),
                environment: subprocessEnvironment,
                workingDirectory: directory.map { FilePath($0.path) }
            )
        }
    }

    func run(log: URL?) async throws -> Result {
        let configuration = try configuration
        var logDescriptor: FileDescriptor?
        if let log {
            var header = "$ \(displayString)\n"
            if let directory { header += "# in \(directory.path)\n" }
            for (key, value) in environment.sorted(by: { $0.key < $1.key }) { header += "# \(key)=\(value)\n" }
            FileManager.default.createFile(atPath: log.path, contents: Data((header + "\n").utf8))
            logDescriptor = try FileDescriptor.open(FilePath(log.path), .writeOnly, options: [.append])
        } else {
            print("$ \(displayString)")
        }
        fflush(stdout)
        defer { try? logDescriptor?.close() }

        let usageBefore = childCPUTimes()
        let clock = ContinuousClock()
        let start = clock.now
        let status: TerminationStatus
        if let logDescriptor {
            status = try await Subprocess.run(
                configuration,
                output: .fileDescriptor(logDescriptor, closeAfterSpawningProcess: false),
                error: .combinedWithOutput
            ).terminationStatus
        } else {
            status = try await Subprocess.run(
                configuration,
                output: .currentStandardOutput,
                error: .currentStandardError
            ).terminationStatus
        }
        let elapsed = clock.now - start
        let usageAfter = childCPUTimes()

        var result = Result(status: status, wallTime: elapsed.seconds)
        if let usageBefore, let usageAfter {
            result.userTime = usageAfter.user - usageBefore.user
            result.systemTime = usageAfter.system - usageBefore.system
        }
        return result
    }

    @discardableResult
    func checked(log: URL?) async throws -> Result {
        let result = try await run(log: log)
        guard result.status.isSuccess else {
            throw CommandFailure(command: self, status: result.status, log: log)
        }
        return result
    }

    func capture() async throws -> String {
        let result = try await Subprocess.run(try configuration, output: .string(limit: 16 * 1024 * 1024), error: .discarded)
        guard result.terminationStatus.isSuccess else {
            throw CommandFailure(command: self, status: result.terminationStatus, log: nil)
        }
        return result.standardOutput.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func writeOutput(to file: URL) async throws {
        FileManager.default.createFile(atPath: file.path, contents: nil)
        let descriptor = try FileDescriptor.open(FilePath(file.path), .writeOnly, options: [.truncate])
        defer { try? descriptor.close() }
        let result = try await Subprocess.run(try configuration, output: .fileDescriptor(descriptor, closeAfterSpawningProcess: false), error: .discarded)
        guard result.terminationStatus.isSuccess else {
            throw CommandFailure(command: self, status: result.terminationStatus, log: nil)
        }
    }
}

struct CommandFailure: Error, CustomStringConvertible {
    var command: Command
    var status: TerminationStatus
    var log: URL?

    var description: String {
        var message = "command failed (\(status)): \(command.displayString)"
        if let log {
            message += "\nlog: \(log.path)"
            if let contents = try? String(contentsOf: log, encoding: .utf8) {
                let tail = contents.split(separator: "\n", omittingEmptySubsequences: false).suffix(40).joined(separator: "\n")
                message += "\n--- last lines of log ---\n\(tail)"
            }
        }
        return message
    }
}

private func childCPUTimes() -> (user: Double, system: Double)? {
    #if canImport(Darwin)
    var usage = rusage()
    guard getrusage(RUSAGE_CHILDREN, &usage) == 0 else { return nil }
    func seconds(_ tv: timeval) -> Double { Double(tv.tv_sec) + Double(tv.tv_usec) / 1_000_000 }
    return (seconds(usage.ru_utime), seconds(usage.ru_stime))
    #else
    return nil
    #endif
}

extension Duration {
    var seconds: Double {
        let (s, attoseconds) = components
        return Double(s) + Double(attoseconds) / 1e18
    }
}

extension URL {
    func appending(_ component: String) -> URL {
        appendingPathComponent(component)
    }
}

extension FileManager {
    func exists(_ url: URL) -> Bool {
        fileExists(atPath: url.path)
    }

    func removeIfPresent(_ url: URL) throws {
        if exists(url) || (try? destinationOfSymbolicLink(atPath: url.path)) != nil {
            try removeItem(at: url)
        }
    }

    func removeContents(of directory: URL, preserving: Set<String> = []) throws {
        guard exists(directory) else { return }
        for entry in try contentsOfDirectory(atPath: directory.path) where !preserving.contains(entry) {
            try removeItem(at: directory.appending(entry))
        }
    }

    func makeDirectory(_ url: URL) throws {
        try createDirectory(at: url, withIntermediateDirectories: true)
    }
}
