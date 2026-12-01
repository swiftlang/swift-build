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

enum Git {
    static func checkout(url: String, revision: String, into directory: URL, submodules: Bool, clean: Bool, log: URL?) async throws -> String {
        if !FileManager.default.exists(directory.appending(".git")) {
            try FileManager.default.removeIfPresent(directory)
            try FileManager.default.makeDirectory(directory.deletingLastPathComponent())
            try await Command(arguments: ["git", "clone", url, directory.path], environment: nonInteractive).checked(log: log)
        } else {
            try await git(directory, "remote", "set-url", "origin", url).checked(log: log)
            try await git(directory, "fetch", "--tags", "--force", "origin").checked(log: log)
        }

        var resolved: String?
        for candidate in ["origin/\(revision)", revision] where resolved == nil {
            resolved = try? await git(directory, "rev-parse", "--verify", "--quiet", "\(candidate)^{commit}").capture()
        }
        guard let commit = resolved else {
            throw SpecError(description: "unable to resolve revision '\(revision)' in \(url)")
        }

        try await git(directory, "checkout", "--force", "--detach", commit).checked(log: log)
        if clean {
            try await git(directory, "clean", "-ffdx").checked(log: log)
        }
        if submodules {
            try await git(directory, "submodule", "update", "--init", "--recursive", "--force").checked(log: log)
        }
        return commit
    }

    static func resolveCommit(_ revision: String, in directory: URL) async -> String? {
        try? await git(directory, "rev-parse", "--verify", "--quiet", "\(revision)^{commit}").capture()
    }

    static func worktree(of repository: URL, at directory: URL, commit: String, log: URL?) async throws {
        if FileManager.default.exists(directory.appending(".git")) {
            try await git(directory, "checkout", "--force", "--detach", commit).checked(log: log)
        } else {
            try FileManager.default.removeIfPresent(directory)
            try await git(repository, "worktree", "prune").checked(log: log)
            try await git(repository, "worktree", "add", "--force", "--detach", directory.path, commit).checked(log: log)
        }
    }

    static func describe(_ directory: URL) async -> (revision: String, dirty: Bool)? {
        guard let revision = try? await git(directory, "rev-parse", "HEAD").capture(),
              let status = try? await git(directory, "status", "--porcelain", "--untracked-files=no").capture() else {
            return nil
        }
        return (revision, !status.isEmpty)
    }

    private static let nonInteractive = ["GIT_TERMINAL_PROMPT": "0"]

    private static func git(_ directory: URL, _ arguments: String...) -> Command {
        Command(arguments: ["git", "-C", directory.path] + arguments, environment: nonInteractive)
    }
}
