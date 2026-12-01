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

struct TaskTypeTiming: Codable, Sendable {
    var count: Int = 0
    var totalTime: Double = 0
}

struct TaskTimingError: Error, CustomStringConvertible {
    var description: String
}

enum TaskTimings {
    static func fromTraceEvents(_ file: URL, taskTypes: [String]) throws -> [String: TaskTypeTiming] {
        throw TaskTimingError(description: "Not yet implemented")
    }

    static func fromResultBundle(_ bundle: URL, taskTypes: [String], scratchFile: URL) async throws -> [String: TaskTypeTiming] {
        final class Section: Decodable {
            struct Details: Decodable {
                var commandDetails: String?
            }
            var duration: Double?
            var subsections: [Section]?
            var commandInvocationDetails: Details?
        }

        defer { try? FileManager.default.removeIfPresent(scratchFile) }
        try await Command(arguments: ["xcrun", "xcresulttool", "get", "log", "--type", "build", "--compact", "--path", bundle.path])
            .writeOutput(to: scratchFile)
        let root = try JSONDecoder().decode(Section.self, from: Data(contentsOf: scratchFile))

        var timings = Dictionary(uniqueKeysWithValues: taskTypes.map { ($0, TaskTypeTiming()) })
        func visit(_ section: Section, enclosingTypes: Set<String>) {
            var enclosingTypes = enclosingTypes
            if let ruleInfo = section.commandInvocationDetails?.commandDetails,
               let type = taskType(fromRuleInfo: ruleInfo), timings[type] != nil {
                if !enclosingTypes.contains(type) {
                    timings[type]!.count += 1
                    timings[type]!.totalTime += section.duration ?? 0
                }
                enclosingTypes.insert(type)
            }
            for subsection in section.subsections ?? [] {
                visit(subsection, enclosingTypes: enclosingTypes)
            }
        }
        visit(root, enclosingTypes: [])
        return timings
    }

    static func taskType(fromRuleInfo ruleInfo: String) -> String? {
        var type = ""
        var escaped = false
        for character in ruleInfo {
            if escaped {
                type.append(character)
                escaped = false
            } else if character == "\\" {
                escaped = true
            } else if character == " " || character.isNewline {
                break
            } else {
                type.append(character)
            }
        }
        return type.isEmpty ? nil : type
    }
}
