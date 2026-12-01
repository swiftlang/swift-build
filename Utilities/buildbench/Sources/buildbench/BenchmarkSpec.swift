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

enum BuildSystemKind: String, Codable, Sendable {
    case xcode
    case swiftpm
}

struct BenchmarkSpec: Codable, Sendable {
    var name: String
    var description: String?
    var buildSystem: BuildSystemKind
    var repository: RepositorySpec
    var path: String?
    var samples: Int
    var warmups: Int
    var cleanBuildDirectory: Bool
    var cleanModuleCache: Bool
    var prepareCommand: String?
    var environment: [String: String]
    var swiftpm: SwiftPMSpec?
    var xcode: XcodeSpec?
    var taskTypes: [String]
}

struct RepositorySpec: Codable, Sendable {
    var url: String
    var revision: String
    var submodules: Bool
}

struct SwiftPMSpec: Codable, Sendable {
    var configuration: String = "debug"
    var product: String? = nil
    var target: String? = nil
    var buildTests: Bool = false
    var arguments: [String] = []
}

struct XcodeSpec: Codable, Sendable {
    var workspace: String? = nil
    var project: String? = nil
    var scheme: String? = nil
    var configuration: String? = nil
    var destination: String? = nil
    var actions: [String] = ["build"]
    var arguments: [String] = []
}


extension BenchmarkSpec {
    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        description = try c.decodeIfPresent(String.self, forKey: .description)
        buildSystem = try c.decode(BuildSystemKind.self, forKey: .buildSystem)
        repository = try c.decode(RepositorySpec.self, forKey: .repository)
        path = try c.decodeIfPresent(String.self, forKey: .path)
        samples = try c.decodeIfPresent(Int.self, forKey: .samples) ?? 5
        warmups = try c.decodeIfPresent(Int.self, forKey: .warmups) ?? 0
        cleanBuildDirectory = try c.decodeIfPresent(Bool.self, forKey: .cleanBuildDirectory) ?? true
        cleanModuleCache = try c.decodeIfPresent(Bool.self, forKey: .cleanModuleCache) ?? true
        prepareCommand = try c.decodeIfPresent(String.self, forKey: .prepareCommand)
        environment = try c.decodeIfPresent([String: String].self, forKey: .environment) ?? [:]
        swiftpm = try c.decodeIfPresent(SwiftPMSpec.self, forKey: .swiftpm)
        xcode = try c.decodeIfPresent(XcodeSpec.self, forKey: .xcode)
        taskTypes = try c.decodeIfPresent([String].self, forKey: .taskTypes) ?? []
    }
}

extension RepositorySpec {
    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        url = try c.decode(String.self, forKey: .url)
        revision = try c.decode(String.self, forKey: .revision)
        submodules = try c.decodeIfPresent(Bool.self, forKey: .submodules) ?? true
    }
}

extension SwiftPMSpec {
    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        configuration = try c.decodeIfPresent(String.self, forKey: .configuration) ?? "debug"
        product = try c.decodeIfPresent(String.self, forKey: .product)
        target = try c.decodeIfPresent(String.self, forKey: .target)
        buildTests = try c.decodeIfPresent(Bool.self, forKey: .buildTests) ?? false
        arguments = try c.decodeIfPresent([String].self, forKey: .arguments) ?? []
    }
}

extension XcodeSpec {
    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        workspace = try c.decodeIfPresent(String.self, forKey: .workspace)
        project = try c.decodeIfPresent(String.self, forKey: .project)
        scheme = try c.decodeIfPresent(String.self, forKey: .scheme)
        configuration = try c.decodeIfPresent(String.self, forKey: .configuration)
        destination = try c.decodeIfPresent(String.self, forKey: .destination)
        actions = try c.decodeIfPresent([String].self, forKey: .actions) ?? ["build"]
        arguments = try c.decodeIfPresent([String].self, forKey: .arguments) ?? []
    }
}

struct SpecError: Error, CustomStringConvertible {
    var description: String
}

extension BenchmarkSpec {
    static func load(from url: URL) throws -> BenchmarkSpec {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw SpecError(description: "\(url.path): unable to read: \(error.localizedDescription)")
        }
        var spec: BenchmarkSpec
        do {
            spec = try JSONDecoder().decode(BenchmarkSpec.self, from: data)
        } catch let error as DecodingError {
            throw SpecError(description: "\(url.path): \(error.readableDescription)")
        }
        if spec.name.isEmpty {
            spec.name = url.deletingPathExtension().lastPathComponent
        }
        try spec.validate(file: url)
        return spec
    }

    func validate(file: URL) throws {
        func fail(_ message: String) throws -> Never {
            throw SpecError(description: "\(file.path): \(message)")
        }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_."))
        if name.unicodeScalars.contains(where: { !allowed.contains($0) }) || name.hasPrefix(".") {
            try fail("benchmark name '\(name)' may only contain letters, digits, '-', '_' and '.'")
        }
        if samples < 1 { try fail("'samples' must be at least 1") }
        if taskTypes.contains(where: \.isEmpty) { try fail("'taskTypes' must not contain empty names") }
        if Set(taskTypes).count != taskTypes.count { try fail("'taskTypes' contains duplicates") }
        if warmups < 0 { try fail("'warmups' must not be negative") }
        switch buildSystem {
        case .swiftpm:
            if xcode != nil { try fail("'xcode' options given for a 'swiftpm' benchmark") }
        case .xcode:
            if swiftpm != nil { try fail("'swiftpm' options given for an 'xcode' benchmark") }
            if let xcode, xcode.workspace != nil, xcode.project != nil {
                try fail("only one of 'xcode.workspace' and 'xcode.project' may be given")
            }
            #if !os(macOS)
            try fail("'xcode' benchmarks are only supported on macOS")
            #endif
        }
    }
}

extension DecodingError {
    var readableDescription: String {
        func path(_ context: Context) -> String {
            let p = context.codingPath.map { $0.intValue.map { "[\($0)]" } ?? $0.stringValue }.joined(separator: ".")
            return p.isEmpty ? "" : "at '\(p)': "
        }
        switch self {
        case let .keyNotFound(key, context):
            return "\(path(context))missing required key '\(key.stringValue)'"
        case let .typeMismatch(type, context):
            return "\(path(context))expected \(type): \(context.debugDescription)"
        case let .valueNotFound(type, context):
            return "\(path(context))missing value of type \(type)"
        case let .dataCorrupted(context):
            return "\(path(context))\(context.debugDescription)"
        @unknown default:
            return String(describing: self)
        }
    }
}
