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
    var workDirectory: URL
    var verbose: Bool

    private var benchmarkDirectory: URL { workDirectory.appending("benchmarks").appending(spec.name) }
    private var sourceDirectory: URL { benchmarkDirectory.appending("source") }
    private var buildDirectory: URL { benchmarkDirectory.appending("build") }
    private var moduleCacheDirectory: URL { benchmarkDirectory.appending("module-cache") }
    private var logDirectory: URL { benchmarkDirectory.appending("logs") }
    private var artifactDirectory: URL { benchmarkDirectory.appending("artifacts") }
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

    private func log(_ name: String) -> URL? {
        verbose ? nil : logDirectory.appending("\(name).log")
    }

    private func artifact(_ name: String) -> URL {
        switch spec.buildSystem {
        case .xcode:
            return artifactDirectory.appending("\(name).xcresult")
        case .swiftpm:
            return artifactDirectory.appending("\(name).trace.json")
        }
    }

    func run(into result: inout BenchmarkResult) async throws {
        print("==> Benchmark \(spec.name)" + (spec.description.map { ": \($0)" } ?? ""))

        try FileManager.default.removeIfPresent(logDirectory)
        try FileManager.default.makeDirectory(logDirectory)
        try FileManager.default.removeIfPresent(artifactDirectory)
        try FileManager.default.makeDirectory(artifactDirectory)

        print("    Checking out \(spec.repository.url) @ \(spec.repository.revision)")
        let commit = try await Git.checkout(
            url: spec.repository.url,
            revision: spec.repository.revision,
            into: sourceDirectory,
            submodules: spec.repository.submodules,
            clean: true,
            log: log("checkout")
        )
        result.revision = commit
        print("    \(commit)")
        guard FileManager.default.exists(projectDirectory) else {
            throw SpecError(description: "project directory \(projectDirectory.path) does not exist")
        }

        try FileManager.default.removeIfPresent(buildDirectory)
        try FileManager.default.removeIfPresent(moduleCacheDirectory)
        try FileManager.default.makeDirectory(buildDirectory)

        print("    Resolving package dependencies")
        try await resolveCommand().checked(log: log("resolve"))

        let total = spec.warmups + spec.samples
        for index in 0..<total {
            let isWarmup = index < spec.warmups
            let label = isWarmup ? "warmup \(index + 1)/\(spec.warmups)" : "sample \(index - spec.warmups + 1)/\(spec.samples)"
            let logName = isWarmup ? "warmup-\(index + 1)" : "sample-\(index - spec.warmups + 1)"

            if spec.cleanBuildDirectory {
                try FileManager.default.removeContents(of: buildDirectory, preserving: preservedBuildEntries)
            }
            if spec.cleanModuleCache {
                try FileManager.default.removeIfPresent(moduleCacheDirectory)
            }
            if let prepareCommand = spec.prepareCommand {
                try await Command(arguments: ["/bin/sh", "-c", prepareCommand], directory: projectDirectory)
                    .checked(log: log("\(logName)-prepare"))
            }

            let artifact = artifact(logName)
            let measurement = try await buildCommand(artifact: artifact).checked(log: log(logName))
            var line = "    \(label): \(formatSeconds(measurement.wallTime))"
            if let user = measurement.userTime, let system = measurement.systemTime {
                line += " (user \(formatSeconds(user)), sys \(formatSeconds(system)))"
            }
            print(line)

            if !isWarmup {
                let taskTimes = try await taskTimes(from: artifact)
                for type in spec.taskTypes {
                    if let timing = taskTimes?[type] {
                        print("      \(type): \(timing.count) tasks, \(formatSeconds(timing.totalTime))")
                    }
                }
                result.samples.append(.init(
                    wallTime: measurement.wallTime,
                    userTime: measurement.userTime,
                    systemTime: measurement.systemTime,
                    artifact: FileManager.default.exists(artifact) ? artifact.path : nil,
                    taskTimes: taskTimes
                ))
            }
        }
        result.summarize()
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

    private func resolveCommand() throws -> Command {
        switch spec.buildSystem {
        case .swiftpm:
            let bin = try swiftpmBinDirectory()
            return Command(
                arguments: [bin.appending("swift-package").path, "--package-path", projectDirectory.path, "--scratch-path", buildDirectory.path, "resolve"],
                environment: spec.environment
            )
        case .xcode:
            return Command(
                arguments: ["xcrun", "xcodebuild", "-resolvePackageDependencies"] + xcodebuildCommonArguments(),
                directory: projectDirectory,
                environment: try xcodeEnvironment()
            )
        }
    }

    private func buildCommand(artifact: URL) throws -> Command {
        switch spec.buildSystem {
        case .swiftpm:
            let options = spec.swiftpm ?? SwiftPMSpec()
            var args = [
                try swiftpmBinDirectory().appending("swift-build").path,
                "--package-path", projectDirectory.path,
                "--scratch-path", buildDirectory.path,
                "--configuration", options.configuration,
                "-Xswiftc", "-module-cache-path", "-Xswiftc", moduleCacheDirectory.path,
                "--trace-events-file", artifact.path,
            ]
            if let product = options.product { args += ["--product", product] }
            if let target = options.target { args += ["--target", target] }
            if options.buildTests { args.append("--build-tests") }
            args += options.arguments
            return Command(arguments: args, directory: projectDirectory, environment: spec.environment)

        case .xcode:
            let options = spec.xcode ?? XcodeSpec()
            let args = ["xcrun", "xcodebuild"]
                + xcodebuildCommonArguments()
                + options.arguments
                + ["-resultBundlePath", artifact.path]
                + ["MODULE_CACHE_DIR=\(moduleCacheDirectory.path)"]
                + options.actions
            return Command(arguments: args, directory: projectDirectory, environment: try xcodeEnvironment())
        }
    }

    private func xcodebuildCommonArguments() -> [String] {
        let options = spec.xcode ?? XcodeSpec()
        var args: [String] = []
        if let workspace = options.workspace { args += ["-workspace", workspace] }
        if let project = options.project { args += ["-project", project] }
        if let scheme = options.scheme { args += ["-scheme", scheme] }
        if let configuration = options.configuration { args += ["-configuration", configuration] }
        if let destination = options.destination { args += ["-destination", destination] }
        args += ["-derivedDataPath", buildDirectory.path]
        return args
    }

    private func xcodeEnvironment() throws -> [String: String] {
        guard let bundle = tools.buildServiceBundle else {
            throw SpecError(description: "internal error: swift-build was not built")
        }
        return spec.environment.merging(["XCBBUILDSERVICE_PATH": bundle.path]) { _, new in new }
    }

    private func swiftpmBinDirectory() throws -> URL {
        guard let bin = tools.swiftpmBinDirectory else {
            throw SpecError(description: "internal error: SwiftPM was not built")
        }
        return bin
    }
}
