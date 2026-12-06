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

struct BenchmarkRunner {
    var spec: BenchmarkSpec
    var tools: BuiltTools
    var baselineTools: BuiltTools?
    var workDirectory: URL
    var verbose: Bool

    private struct Side {
        enum Kind: String {
            case candidate, baseline
        }
        var kind: Kind
        var tools: BuiltTools
        var directory: URL

        var buildDirectory: URL { directory.appending("build") }
        var moduleCacheDirectory: URL { directory.appending("module-cache") }
        var logDirectory: URL { directory.appending("logs") }
        var artifactDirectory: URL { directory.appending("artifacts") }
    }

    private var benchmarkDirectory: URL { workDirectory.appending("benchmarks").appending(spec.name) }
    private var sourceDirectory: URL { benchmarkDirectory.appending("source") }
    private var projectDirectory: URL {
        spec.path.map { sourceDirectory.appending($0) } ?? sourceDirectory
    }

    private var preservedBuildEntries: Set<String> {
        switch spec.buildSystem {
        case .xcode:
            return ["SourcePackages"]
        case .swiftpm:
            return ["checkouts", "repositories", "artifacts", "registry", "prebuilts", "workspace-state.json"]
        }
    }

    private var swiftpmUserDirectory: URL { workDirectory.appending("swiftpm-user") }

    private func swiftpmIsolationArguments() throws -> [String] {
        var args: [String] = []
        for (option, name) in [("--config-path", "configuration"), ("--security-path", "security"), ("--cache-path", "cache")] {
            let directory = swiftpmUserDirectory.appending(name)
            try FileManager.default.makeDirectory(directory)
            args += [option, directory.path]
        }
        return args
    }

    private func log(_ name: String, in directory: URL) -> URL? {
        verbose ? nil : directory.appending("\(name).log")
    }

    private func artifact(_ name: String, for side: Side) -> URL {
        switch spec.buildSystem {
        case .xcode:
            return side.artifactDirectory.appending("\(name).xcresult")
        case .swiftpm:
            return side.artifactDirectory.appending("\(name).trace.json")
        }
    }

    func run(into result: inout BenchmarkResult) async throws {
        print("==> Benchmark \(spec.name)" + (spec.description.map { ": \($0)" } ?? ""))

        let benchmarkLogs = benchmarkDirectory.appending("logs")
        try FileManager.default.removeIfPresent(benchmarkLogs)
        try FileManager.default.makeDirectory(benchmarkLogs)

        print("    Checking out \(spec.repository.url) @ \(spec.repository.revision)")
        let commit = try await Git.checkout(
            url: spec.repository.url,
            revision: spec.repository.revision,
            into: sourceDirectory,
            submodules: spec.repository.submodules,
            clean: true,
            log: log("checkout", in: benchmarkLogs)
        )
        result.revision = commit
        print("    \(commit)")
        guard FileManager.default.exists(projectDirectory) else {
            throw SpecError(description: "project directory \(projectDirectory.path) does not exist")
        }

        var sides = [Side(kind: .candidate, tools: tools, directory: benchmarkDirectory.appending("candidate"))]
        if let baselineTools {
            sides.append(Side(kind: .baseline, tools: baselineTools, directory: benchmarkDirectory.appending("baseline")))
            result.baseline = Measurements()
        }
        let isComparison = sides.count > 1

        for side in sides {
            for directory in [side.logDirectory, side.artifactDirectory, side.buildDirectory, side.moduleCacheDirectory] {
                try FileManager.default.removeIfPresent(directory)
            }
            for directory in [side.logDirectory, side.artifactDirectory, side.buildDirectory] {
                try FileManager.default.makeDirectory(directory)
            }
            print("    Resolving package dependencies" + (isComparison ? " (\(side.kind.rawValue))" : ""))
            try await resolveCommand(side).checked(log: log("resolve", in: side.logDirectory))
        }

        for round in 0..<(spec.warmups + spec.samples) {
            let isWarmup = round < spec.warmups
            let number = isWarmup ? round + 1 : round - spec.warmups + 1
            let label = isWarmup ? "warmup \(number)/\(spec.warmups)" : "sample \(number)/\(spec.samples)"
            let logName = isWarmup ? "warmup-\(number)" : "sample-\(number)"

            for side in round.isMultiple(of: 2) ? sides : sides.reversed() {
                if spec.cleanBuildDirectory {
                    try FileManager.default.removeContents(of: side.buildDirectory, preserving: preservedBuildEntries)
                }
                if spec.cleanModuleCache {
                    try FileManager.default.removeIfPresent(side.moduleCacheDirectory)
                }
                if let prepareCommand = spec.prepareCommand {
                    try await Command(arguments: ["/bin/sh", "-c", prepareCommand], directory: projectDirectory)
                        .checked(log: log("\(logName)-prepare", in: side.logDirectory))
                }

                let artifact = artifact(logName, for: side)
                let measurement = try await buildCommand(side, artifact: artifact).checked(log: log(logName, in: side.logDirectory))
                var line = "    \(label)" + (isComparison ? " (\(side.kind.rawValue))" : "") + ": \(formatSeconds(measurement.wallTime))"
                if let user = measurement.userTime, let system = measurement.systemTime {
                    line += " (user \(formatSeconds(user)), sys \(formatSeconds(system)))"
                }
                print(line)

                guard !isWarmup else { continue }
                let taskTimes = try await taskTimes(from: artifact)
                for type in spec.taskTypes {
                    if let timing = taskTimes?[type] {
                        print("      \(type): \(timing.count) tasks, \(formatSeconds(timing.totalTime))")
                    }
                }
                let sample = Measurements.Sample(
                    wallTime: measurement.wallTime,
                    userTime: measurement.userTime,
                    systemTime: measurement.systemTime,
                    artifact: FileManager.default.exists(artifact) ? artifact.path : nil,
                    taskTimes: taskTimes
                )
                switch side.kind {
                case .candidate: result.candidate.samples.append(sample)
                case .baseline: result.baseline?.samples.append(sample)
                }
            }
        }

        result.candidate.summarize()
        result.baseline?.summarize()
        if let baseline = result.baseline {
            result.comparison = Comparison(baseline: baseline, candidate: result.candidate)
        }
    }

    private func taskTimes(from artifact: URL) async throws -> [String: TaskTypeTiming]? {
        guard !spec.taskTypes.isEmpty else { return nil }
        guard FileManager.default.exists(artifact) else {
            throw TaskTimingError(description: "can't extract task timings: the build didn't write \(artifact.path)")
        }
        switch spec.buildSystem {
        case .xcode:
            return try await TaskTimings.fromResultBundle(
                artifact,
                taskTypes: spec.taskTypes,
                scratchFile: artifact.deletingPathExtension().appendingPathExtension("build-log.json")
            )
        case .swiftpm:
            return try TaskTimings.fromTraceEvents(artifact, taskTypes: spec.taskTypes)
        }
    }

    private func resolveCommand(_ side: Side) throws -> Command {
        switch spec.buildSystem {
        case .swiftpm:
            let bin = try swiftpmBinDirectory(side)
            return Command(
                arguments: [bin.appending("swift-package").path, "--package-path", projectDirectory.path, "--scratch-path", side.buildDirectory.path]
                    + (try swiftpmIsolationArguments()) + ["resolve"],
                environment: spec.environment
            )
        case .xcode:
            return Command(
                arguments: ["xcrun", "xcodebuild", "-resolvePackageDependencies"] + xcodebuildCommonArguments(side),
                directory: projectDirectory,
                environment: try xcodeEnvironment(side)
            )
        }
    }

    private func buildCommand(_ side: Side, artifact: URL) throws -> Command {
        switch spec.buildSystem {
        case .swiftpm:
            let options = spec.swiftpm ?? SwiftPMSpec()
            var args = [
                try swiftpmBinDirectory(side).appending("swift-build").path,
                "--package-path", projectDirectory.path,
                "--scratch-path", side.buildDirectory.path,
                "--configuration", options.configuration,
                "-Xswiftc", "-module-cache-path", "-Xswiftc", side.moduleCacheDirectory.path,
                "--trace-events-file", artifact.path,
            ] + (try swiftpmIsolationArguments())
            if let product = options.product { args += ["--product", product] }
            if let target = options.target { args += ["--target", target] }
            if options.buildTests { args.append("--build-tests") }
            args += options.arguments
            return Command(arguments: args, directory: projectDirectory, environment: spec.environment)

        case .xcode:
            let options = spec.xcode ?? XcodeSpec()
            let args = ["xcrun", "xcodebuild"]
                + xcodebuildCommonArguments(side)
                + options.arguments
                + ["-resultBundlePath", artifact.path]
                + ["MODULE_CACHE_DIR=\(side.moduleCacheDirectory.path)"]
                + options.actions
            return Command(arguments: args, directory: projectDirectory, environment: try xcodeEnvironment(side))
        }
    }

    private func xcodebuildCommonArguments(_ side: Side) -> [String] {
        let options = spec.xcode ?? XcodeSpec()
        var args: [String] = []
        if let workspace = options.workspace { args += ["-workspace", workspace] }
        if let project = options.project { args += ["-project", project] }
        if let scheme = options.scheme { args += ["-scheme", scheme] }
        if let configuration = options.configuration { args += ["-configuration", configuration] }
        if let destination = options.destination { args += ["-destination", destination] }
        args += ["-derivedDataPath", side.buildDirectory.path]
        return args
    }

    private func xcodeEnvironment(_ side: Side) throws -> [String: String] {
        guard let bundle = side.tools.buildServiceBundle else {
            throw SpecError(description: "internal error: swift-build (\(side.kind.rawValue)) was not built")
        }
        return spec.environment.merging(["XCBBUILDSERVICE_PATH": bundle.path]) { _, new in new }
    }

    private func swiftpmBinDirectory(_ side: Side) throws -> URL {
        guard let bin = side.tools.swiftpmBinDirectory else {
            throw SpecError(description: "internal error: SwiftPM (\(side.kind.rawValue)) was not built")
        }
        return bin
    }
}
