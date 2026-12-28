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

import Foundation
import SwiftBuild
import Testing

func testCodable<T>(
    _ original: T,
    _ modify: ((inout T) -> Void)? = nil,
    _ expectedOutput: String? = nil,
    _ fileID: String = #fileID,
    _ filePath: String = #filePath,
    _ line: Int = #line,
    _ column: Int = #column
) throws where T: Codable & Equatable {
    var original = original
    if let modify { modify(&original) }
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
    let data = try encoder.encode(original)
    let obj = try JSONDecoder().decode(T.self, from: data)
    #expect(original == obj, sourceLocation: SourceLocation(fileID: fileID, filePath: filePath, line: line, column: column))
    let reencodedData = try encoder.encode(original)
    #expect(data == reencodedData, sourceLocation: SourceLocation(fileID: fileID, filePath: filePath, line: line, column: column))
    if let expectedOutput {
        #expect(String(decoding: data, as: UTF8.self) == expectedOutput, sourceLocation: SourceLocation(fileID: fileID, filePath: filePath, line: line, column: column))
    }
}

/// The sorted top-level keys of `value`'s JSON encoding.
func encodedKeys<T: Encodable>(_ value: T) throws -> [String] {
    let object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(value))
    return try #require(object as? [String: Any]).keys.sorted()
}

@Suite
fileprivate struct CustomTaskTests {
    @Test func basicEncoding() throws {
        let task = ProjectModel.CustomTask(
            commandLine: [],
            environment: [],
            workingDirectory: nil,
            executionDescription: "",
            inputFilePaths: [],
            outputFilePaths: [],
            enableSandboxing: false,
            preparesForIndexing: false,
            alwaysOutOfDate: false
        )
        try testCodable(task) { $0.commandLine = ["foo", "bar"] }
        try testCodable(task) { $0.environment = [Pair("a", "b"), Pair("c", "d")] }
        try testCodable(task) { $0.workingDirectory = "tmp" }
        try testCodable(task) { $0.executionDescription = "execution description" }
        try testCodable(task) { $0.inputFilePaths = ["input1", "input2"] }
        try testCodable(task) { $0.outputFilePaths = ["output1", "output2"] }
        try testCodable(task) { $0.enableSandboxing = true }
        try testCodable(task) { $0.preparesForIndexing = true }
        try testCodable(task) { $0.alwaysOutOfDate = true }
        try testCodable(task) { $0.platformFilters = [ProjectModel.PlatformFilter(platform: "macos"), ProjectModel.PlatformFilter(platform: "linux", environment: "gnu")] }
        try testCodable(task) { $0.buildConfigurationFilters = [ProjectModel.BuildConfigurationFilter(buildConfiguration: "Debug")] }
    }

    @Test func filtersAreEncodedOnlyWhenSet() throws {
        var task = ProjectModel.CustomTask.example
        // An unfiltered task does not encode the filter keys, so that its PIF does not change.
        #expect(try !encodedKeys(task).contains("platformFilters"))
        #expect(try !encodedKeys(task).contains("buildConfigurationFilters"))

        task.platformFilters = [ProjectModel.PlatformFilter(platform: "macos")]
        task.buildConfigurationFilters = [ProjectModel.BuildConfigurationFilter(buildConfiguration: "Release")]
        #expect(try encodedKeys(task).contains("platformFilters"))
        #expect(try encodedKeys(task).contains("buildConfigurationFilters"))
    }

    @Test func decodesWithoutFilters() throws {
        // A PIF from a client without filter support has no filter keys.
        let json = """
        {"commandLine":["tool"],"environment":[],"executionDescription":"","inputFilePaths":[],"outputFilePaths":[],"enableSandboxing":"false","preparesForIndexing":"false"}
        """
        let task = try JSONDecoder().decode(ProjectModel.CustomTask.self, from: Data(json.utf8))
        #expect(task.platformFilters.isEmpty)
        #expect(task.buildConfigurationFilters.isEmpty)
    }
}

extension ProjectModel.CustomTask {
    static var example: Self {
        return ProjectModel.CustomTask(
            commandLine: ["foo", "bar"],
            environment: [Pair("a", "b"), Pair("c", "d")],
            workingDirectory: "tmp",
            executionDescription: "execution description",
            inputFilePaths: ["input1", "input2"],
            outputFilePaths: ["output1", "output2"],
            enableSandboxing: true,
            preparesForIndexing: true
        )
    }
}
