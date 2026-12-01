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

struct RunResults: Codable {
    struct Host: Codable {
        var hostName: String
        var operatingSystem: String
        var processorCount: Int
        var physicalMemory: UInt64
    }

    struct Source: Codable {
        var location: String
        var revision: String
        var dirty: Bool?
    }

    var date: Date
    var host: Host
    var toolchain: String?
    var xcode: String?
    var swiftBuild: Source
    var baselineSwiftBuild: Source?
    var swiftpm: Source?
    var benchmarks: [BenchmarkResult] = []
}

struct BenchmarkResult: Codable {
    var name: String
    var spec: BenchmarkSpec
    var revision: String?
    var candidate = Measurements()
    var baseline: Measurements?
    var comparison: Comparison?
    var error: String?
}

/// The samples of one swift-build in a benchmark, and their summaries.
struct Measurements: Codable {
    struct Sample: Codable {
        var wallTime: Double
        var userTime: Double?
        var systemTime: Double?
        var artifact: String?
        var taskTimes: [String: TaskTypeTiming]?
    }

    var samples: [Sample] = []
    var wallTime: Summary?
    var userTime: Summary?
    var systemTime: Summary?
    var taskTime: [String: Summary]?

    mutating func summarize() {
        wallTime = Summary(samples.map(\.wallTime))
        userTime = Summary(samples.compactMap(\.userTime))
        systemTime = Summary(samples.compactMap(\.systemTime))
        var totals: [String: [Double]] = [:]
        for sample in samples {
            for (type, timing) in sample.taskTimes ?? [:] {
                totals[type, default: []].append(timing.totalTime)
            }
        }
        taskTime = totals.isEmpty ? nil : totals.compactMapValues(Summary.init)
    }
}

struct Summary: Codable {
    var count: Int
    var min: Double
    var max: Double
    var mean: Double
    var median: Double
    var stddev: Double

    init?(_ values: [Double]) {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        count = sorted.count
        min = sorted.first!
        max = sorted.last!
        mean = sorted.reduce(0, +) / Double(count)
        median = count % 2 == 1 ? sorted[count / 2] : (sorted[count / 2 - 1] + sorted[count / 2]) / 2
        if count > 1 {
            let m = mean
            stddev = (sorted.map { ($0 - m) * ($0 - m) }.reduce(0, +) / Double(count - 1)).squareRoot()
        } else {
            stddev = 0
        }
    }
}

extension RunResults.Host {
    static var current: Self {
        let info = ProcessInfo.processInfo
        return .init(
            hostName: info.hostName,
            operatingSystem: info.operatingSystemVersionString,
            processorCount: info.activeProcessorCount,
            physicalMemory: info.physicalMemory
        )
    }
}

extension RunResults {
    func write(to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        try FileManager.default.makeDirectory(url.deletingLastPathComponent())
        try encoder.encode(self).write(to: url, options: .atomic)
    }
}

func formatSeconds(_ value: Double) -> String {
    String(format: "%.2fs", value)
}
