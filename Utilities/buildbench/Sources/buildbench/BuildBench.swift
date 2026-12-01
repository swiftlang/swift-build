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

import ArgumentParser
import Foundation

@main
struct BuildBench: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "buildbench",
        abstract: "Swift Build benchmark tool",
    )

    @Argument(help: "Benchmark JSON specs", completion: .file(extensions: ["json"]))
    var benchmarks: [String]

    @Option(help: "Scratch directory")
    var scratchDir: String?

    @Option(help: "swift-build checkout to benchmark")
    var swiftBuildPath: String?

    @Option(name: .customLong("swiftpm-url"), help: "SwiftPM repository to clone for 'swiftpm' benchmarks")
    var swiftpmURL: String = "https://github.com/swiftlang/swift-package-manager.git"

    @Option(name: .customLong("swiftpm-revision"), help: "SwiftPM revision to build for 'swiftpm' benchmarks")
    var swiftpmRevision: String = "main"

    @Option(help: "Path to write results JSON")
    var output: String?

    @Flag
    var verbose = false

    func run() async throws {
        let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        let specs = try benchmarks.map { try BenchmarkSpec.load(from: URL(fileURLWithPath: $0, relativeTo: cwd).absoluteURL) }
        var seen = Set<String>()
        for spec in specs where !seen.insert(spec.name).inserted {
            throw ValidationError("duplicate benchmark name '\(spec.name)'")
        }

        let swiftBuildPath = try resolveSwiftBuildPath(cwd: cwd)
        let scratchDirectory = scratchDir.map { URL(fileURLWithPath: $0, relativeTo: cwd).absoluteURL }
            ?? swiftBuildPath.appending(".buildbench")
        try FileManager.default.makeDirectory(scratchDirectory)

        let timestamp = ISO8601DateFormatter.string(from: Date(), timeZone: .current, formatOptions: [.withFullDate, .withTime])
        let outputURL = output.map { URL(fileURLWithPath: $0, relativeTo: cwd).absoluteURL }
            ?? scratchDirectory.appending("results").appending("\(timestamp).json")

        let swiftBuildState = await Git.describe(swiftBuildPath)
        var results = RunResults(
            date: Date(),
            host: .current,
            toolchain: try? await Command(arguments: ["swift", "--version"]).capture().split(separator: "\n").first.map(String.init),
            swiftBuild: .init(location: swiftBuildPath.path, revision: swiftBuildState?.revision ?? "unknown", dirty: swiftBuildState?.dirty)
        )
        if let state = swiftBuildState, state.dirty {
            print("note: \(swiftBuildPath.path) has uncommitted changes; they will be included in the benchmarked build")
        }

        let builder = ToolBuilder(swiftBuildPath: swiftBuildPath, workDirectory: scratchDirectory, verbose: verbose)
        var tools = BuiltTools()
        if specs.contains(where: { $0.buildSystem == .xcode }) {
            tools.buildServiceBundle = try await builder.buildSwiftBuild()
            results.xcode = try? await Command(arguments: ["xcrun", "xcodebuild", "-version"]).capture().replacingOccurrences(of: "\n", with: " ")
        }
        if specs.contains(where: { $0.buildSystem == .swiftpm }) {
            let swiftpm = try await builder.buildSwiftPM(url: swiftpmURL, revision: swiftpmRevision)
            tools.swiftpmBinDirectory = swiftpm.binDirectory
            results.swiftpm = .init(location: swiftpmURL, revision: swiftpm.revision)
        }

        var failures = 0
        for spec in specs {
            var result = BenchmarkResult(name: spec.name, spec: spec)
            do {
                try await BenchmarkRunner(spec: spec, tools: tools, workDirectory: scratchDirectory, verbose: verbose).run(into: &result)
            } catch {
                failures += 1
                result.error = String(describing: error)
                print("error: benchmark '\(spec.name)' failed: \(error)")
            }
            results.benchmarks.append(result)
            try results.write(to: outputURL)
        }

        printSummary(results)
        print("\nResults written to \(outputURL.path)")
        if failures > 0 {
            throw ExitCode.failure
        }
    }

    private func resolveSwiftBuildPath(cwd: URL) throws -> URL {
        func isSwiftBuildCheckout(_ url: URL) -> Bool {
            FileManager.default.exists(url.appending("Sources").appending("SWBBuildServiceBundle"))
        }
        if let swiftBuildPath {
            let path = URL(fileURLWithPath: swiftBuildPath, relativeTo: cwd).absoluteURL.standardizedFileURL
            guard isSwiftBuildCheckout(path) else {
                throw ValidationError("\(path.path) does not look like a swift-build checkout")
            }
            return path
        }
        for start in [cwd, URL(fileURLWithPath: #filePath, relativeTo: cwd).absoluteURL] {
            var candidate = start.standardizedFileURL
            while candidate.path != "/" {
                if isSwiftBuildCheckout(candidate) { return candidate }
                candidate = candidate.deletingLastPathComponent()
            }
        }
        throw ValidationError("unable to locate the swift-build checkout; run from within it or pass --swift-build-path")
    }

    private func printSummary(_ results: RunResults) {
        func row(_ label: String, _ summary: Summary) -> [String] {
            [label, "\(summary.count)", formatSeconds(summary.min), formatSeconds(summary.median), formatSeconds(summary.mean), formatSeconds(summary.stddev)]
        }
        let rows: [[String]] = results.benchmarks.flatMap { result -> [[String]] in
            guard let wall = result.wallTime else {
                return [[result.name, "failed", "", "", "", ""]]
            }
            let taskRows = result.spec.taskTypes.compactMap { type in
                result.taskTime?[type].map { row("  \(type) (total task time)", $0) }
            }
            return [row(result.name, wall)] + taskRows
        }
        let header = ["benchmark", "samples", "min", "median", "mean", "stddev"]
        let widths = header.indices.map { column in ([header] + rows).map { $0[column].count }.max() ?? 0 }
        func format(_ row: [String]) -> String {
            row.enumerated().map { column, cell in
                column == 0 ? cell.padding(toLength: widths[column], withPad: " ", startingAt: 0)
                    : String(repeating: " ", count: widths[column] - cell.count) + cell
            }.joined(separator: "  ")
        }
        print("\n==> Summary (wall time)")
        print(format(header))
        rows.forEach { print(format($0)) }
    }
}
