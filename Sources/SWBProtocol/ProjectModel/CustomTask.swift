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

public import SWBUtil

public struct CustomTask: SerializableCodable, Sendable {
    public let commandLine: [MacroExpressionSource]
    public let environment: [(MacroExpressionSource, MacroExpressionSource)]
    public let workingDirectory: MacroExpressionSource
    public let executionDescription: MacroExpressionSource
    public let inputFilePaths: [MacroExpressionSource]
    public let outputFilePaths: [MacroExpressionSource]
    public let enableSandboxing: Bool
    public let preparesForIndexing: Bool
    public let alwaysOutOfDate: Bool
    /// The platforms for which the task runs. An empty set matches all platforms.
    public let platformFilters: Set<PlatformFilter>
    /// The build configurations for which the task runs. An empty set matches all build configurations.
    public let buildConfigurationFilters: Set<BuildConfigurationFilter>

    public init(commandLine: [MacroExpressionSource], environment: [(MacroExpressionSource, MacroExpressionSource)], workingDirectory: MacroExpressionSource, executionDescription: MacroExpressionSource, inputFilePaths: [MacroExpressionSource], outputFilePaths: [MacroExpressionSource], enableSandboxing: Bool, preparesForIndexing: Bool, alwaysOutOfDate: Bool, platformFilters: Set<PlatformFilter> = [], buildConfigurationFilters: Set<BuildConfigurationFilter> = []) {
        self.commandLine = commandLine
        self.environment = environment
        self.workingDirectory = workingDirectory
        self.executionDescription = executionDescription
        self.inputFilePaths = inputFilePaths
        self.outputFilePaths = outputFilePaths
        self.enableSandboxing = enableSandboxing
        self.preparesForIndexing = preparesForIndexing
        self.alwaysOutOfDate = alwaysOutOfDate
        self.platformFilters = platformFilters
        self.buildConfigurationFilters = buildConfigurationFilters
    }

    public init(commandLine: [MacroExpressionSource], environment: [(MacroExpressionSource, MacroExpressionSource)], workingDirectory: MacroExpressionSource, executionDescription: MacroExpressionSource, inputFilePaths: [MacroExpressionSource], outputFilePaths: [MacroExpressionSource], enableSandboxing: Bool, preparesForIndexing: Bool) {
        self.commandLine = commandLine
        self.environment = environment
        self.workingDirectory = workingDirectory
        self.executionDescription = executionDescription
        self.inputFilePaths = inputFilePaths
        self.outputFilePaths = outputFilePaths
        self.enableSandboxing = enableSandboxing
        self.preparesForIndexing = preparesForIndexing
        self.alwaysOutOfDate = false
        self.platformFilters = []
        self.buildConfigurationFilters = []
    }

    enum CodingKeys: CodingKey {
        case commandLine
        case environmentVars
        case environmentValues
        case workingDirectory
        case executionDescription
        case inputFilePaths
        case outputFilePaths
        case enableSandboxing
        case preparesForIndexing
        case alwaysOutOfDate
        case platformFilters
        case buildConfigurationFilters
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(self.commandLine, forKey: .commandLine)
        try container.encode(environment.map(\.0), forKey: .environmentVars)
        try container.encode(environment.map(\.1), forKey: .environmentValues)
        try container.encode(workingDirectory, forKey: .workingDirectory)
        try container.encode(executionDescription, forKey: .executionDescription)
        try container.encode(inputFilePaths, forKey: .inputFilePaths)
        try container.encode(outputFilePaths, forKey: .outputFilePaths)
        try container.encode(enableSandboxing, forKey: .enableSandboxing)
        try container.encode(preparesForIndexing, forKey: .preparesForIndexing)
        try container.encode(alwaysOutOfDate, forKey: .alwaysOutOfDate)
        try container.encode(platformFilters.sorted(), forKey: .platformFilters)
        try container.encode(buildConfigurationFilters.sorted(), forKey: .buildConfigurationFilters)
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.commandLine = try container.decode([MacroExpressionSource].self, forKey: .commandLine)
        let environmentVars = try container.decode([MacroExpressionSource].self, forKey: .environmentVars)
        let environmentValues = try container.decode([MacroExpressionSource].self, forKey: .environmentValues)
        self.environment = Array(zip(environmentVars, environmentValues))
        self.workingDirectory = try container.decode(MacroExpressionSource.self, forKey: .workingDirectory)
        self.executionDescription = try container.decode(MacroExpressionSource.self, forKey: .executionDescription)
        self.inputFilePaths = try container.decode([MacroExpressionSource].self, forKey: .inputFilePaths)
        self.outputFilePaths = try container.decode([MacroExpressionSource].self, forKey: .outputFilePaths)
        self.enableSandboxing = try container.decode(Bool.self, forKey: .enableSandboxing)
        self.preparesForIndexing = try container.decode(Bool.self, forKey: .preparesForIndexing)
        self.alwaysOutOfDate = try container.decodeIfPresent(Bool.self, forKey: .alwaysOutOfDate) ?? false
        // The filters are optional, so that data from clients without filter support still decodes.
        self.platformFilters = try container.decodeIfPresent(Set<PlatformFilter>.self, forKey: .platformFilters) ?? []
        self.buildConfigurationFilters = try container.decodeIfPresent(Set<BuildConfigurationFilter>.self, forKey: .buildConfigurationFilters) ?? []
    }
}

