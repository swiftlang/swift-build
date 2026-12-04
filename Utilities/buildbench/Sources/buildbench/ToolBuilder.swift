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

struct BuiltTools {
    var buildServiceBundle: URL?
    var swiftpmBinDirectory: URL?
}

struct ToolBuilder {
    var swiftBuildPath: URL
    var workDirectory: URL
    var side: String? = nil
    var verbose: Bool

    private var logDirectory: URL { workDirectory.appending("logs") }

    private func log(_ name: String) -> URL? {
        verbose ? nil : logDirectory.appending("\(name)\(side.map { "-\($0)" } ?? "").log")
    }

    private var label: String { side.map { " (\($0))" } ?? "" }

    func buildSwiftBuild() async throws -> URL {
        try FileManager.default.makeDirectory(logDirectory)
        print("==> Building swift-build\(label) (release) from \(swiftBuildPath.path)")
        let base = ["swift", "build", "-c", "release", "--package-path", swiftBuildPath.path]
        try await Command(arguments: base + ["--product", "SWBBuildServiceBundle"]).checked(log: log("build-swift-build"))
        let binPath = try await Command(arguments: base + ["--show-bin-path"]).capture()
        let bundle = URL(fileURLWithPath: binPath).appending("SWBBuildServiceBundle")
        guard FileManager.default.exists(bundle) else {
            throw SpecError(description: "expected build service at \(bundle.path) but it does not exist")
        }
        print("    \(bundle.path)")
        return bundle
    }

    func buildSwiftPM(url: String, revision: String) async throws -> (binDirectory: URL, revision: String) {
        try FileManager.default.makeDirectory(logDirectory)
        let checkout = workDirectory.appending(side.map { "swiftpm-\($0)" } ?? "swiftpm")
        print("==> Checking out SwiftPM\(label) \(revision) from \(url)")
        let commit = try await Git.checkout(url: url, revision: revision, into: checkout, submodules: false, clean: false, log: log("checkout-swiftpm"))
        print("    \(commit)")

        let editLink = checkout.appending("Packages").appending("swift-build")
        let currentTarget = try? FileManager.default.destinationOfSymbolicLink(atPath: editLink.path)
        if currentTarget.map({ URL(fileURLWithPath: $0).standardizedFileURL.path }) != swiftBuildPath.standardizedFileURL.path {
            print("==> Pointing SwiftPM\(label)'s swift-build dependency at \(swiftBuildPath.path)")
            let package = ["swift", "package", "--package-path", checkout.path]
            if currentTarget != nil || FileManager.default.exists(editLink) {
                _ = try? await Command(arguments: package + ["unedit", "--force", "swift-build"]).run(log: log("unedit-swift-build"))
            }
            try await Command(arguments: package + ["edit", "swift-build", "--path", swiftBuildPath.path]).checked(log: log("edit-swift-build"))
        }

        print("==> Building SwiftPM\(label) (release)")
        let base = ["swift", "build", "-c", "release", "--package-path", checkout.path]
        do {
            try await Command(arguments: base).checked(log: log("build-swiftpm"))
        }
        let binDirectory = URL(fileURLWithPath: try await Command(arguments: base + ["--show-bin-path"]).capture())
        guard FileManager.default.exists(binDirectory.appending("swift-build")) else {
            throw SpecError(description: "expected SwiftPM at \(binDirectory.appending("swift-build").path) but it does not exist")
        }
        print("    \(binDirectory.appending("swift-build").path)")
        return (binDirectory, commit)
    }
}
