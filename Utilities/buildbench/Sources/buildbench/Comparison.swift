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

struct Comparison: Codable {
    struct Metric: Codable {
        var baselineMedian: Double
        var candidateMedian: Double
        var change: Double
        var confidenceInterval: [Double]?
        var significant: Bool
    }

    var rounds: Int
    var wallTime: Metric?
    var taskTime: [String: Metric]?

    init(baseline: Measurements, candidate: Measurements) {
        rounds = min(baseline.samples.count, candidate.samples.count)
        wallTime = Self.compare(baseline.samples.map(\.wallTime), candidate.samples.map(\.wallTime))
        var taskTime: [String: Metric] = [:]
        let types = Set(candidate.samples.flatMap { ($0.taskTimes ?? [:]).keys })
        for type in types {
            let pairs = zip(baseline.samples, candidate.samples).compactMap { base, cand -> (Double, Double)? in
                guard let b = base.taskTimes?[type]?.totalTime, let c = cand.taskTimes?[type]?.totalTime else { return nil }
                return (b, c)
            }
            taskTime[type] = Self.compare(pairs.map(\.0), pairs.map(\.1))
        }
        self.taskTime = taskTime.isEmpty ? nil : taskTime
    }

    private static func compare(_ baseline: [Double], _ candidate: [Double]) -> Metric? {
        let pairs = Array(zip(baseline, candidate))
        let ratios = pairs.compactMap { $0.0 > 0 ? $0.1 / $0.0 : nil }
        guard !ratios.isEmpty, let baselineMedian = median(pairs.map(\.0)), let candidateMedian = median(pairs.map(\.1)) else {
            return nil
        }
        let change = median(ratios)! - 1
        var interval: [Double]?
        if ratios.count >= 2 {
            let (lower, upper) = bootstrapInterval(ratios)
            interval = [lower - 1, upper - 1]
        }
        return Metric(
            baselineMedian: baselineMedian,
            candidateMedian: candidateMedian,
            change: change,
            confidenceInterval: interval,
            significant: interval.map { $0[0] > 0 || $0[1] < 0 } ?? false
        )
    }

    private static func bootstrapInterval(_ values: [Double], resamples: Int = 10_000) -> (Double, Double) {
        var medians: [Double] = []
        medians.reserveCapacity(resamples)
        var resample = [Double](repeating: 0, count: values.count)
        for _ in 0..<resamples {
            for index in resample.indices {
                resample[index] = values.randomElement()!
            }
            medians.append(median(resample)!)
        }
        medians.sort()
        return (medians[Int(Double(resamples) * 0.025)], medians[Int(Double(resamples) * 0.975) - 1])
    }

    private static func median(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        let count = sorted.count
        return count % 2 == 1 ? sorted[count / 2] : (sorted[count / 2 - 1] + sorted[count / 2]) / 2
    }
}

func formatChange(_ value: Double) -> String {
    String(format: "%+.1f%%", value * 100)
}
