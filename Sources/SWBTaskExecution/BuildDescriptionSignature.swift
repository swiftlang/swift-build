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
@_spi(BuildDescriptionSignatureComponents) import SWBCore
package import SWBTaskConstruction
package import SWBUtil
import struct SWBProtocol.BuildDescriptionID

/// The type of the signature for a build description.
package typealias BuildDescriptionSignature = ByteString

/// Represents the components of a build description signature.
///
/// Any difference between two ``BuildDescriptionSignatureComponents`` instances indicates that the build description should be recomputed.
package struct BuildDescriptionSignatureComponents: Codable, Hashable, Sendable {
    enum BuildCommandCategory: Codable, Hashable, Sendable {
        case preprocess
        case assemble
        case other
    }

    struct TargetMetadata: Codable, Hashable, Sendable {
        let name: String
        let signature: String
        let buildParameters: BuildParameters
        let provisioningInputs: ProvisioningTaskInputs
        let macroConfigSignature: FilesSignature
        let specializeGuidForActiveRunDestination: Bool
    }

    struct ProjectMetadata: Codable, Hashable, Sendable {
        let name: String
        /// Only for the first project, whose settings choose the cache directory. Other projects' xcconfig files are covered by their targets.
        let macroConfigSignature: FilesSignature?
    }

    let workspaceSignature: String
    let buildRequestParameters: BuildParameters
    let useParallelTargets: Bool
    let useImplicitDependencies: Bool
    let buildCommandCategory: BuildCommandCategory
    let enableStaleFileRemoval: Bool
    let targets: [TargetMetadata]
    let projects: [ProjectMetadata]
    let systemInfo: SystemInfo?
    let userInfo: UserInfo?
    let developerPath: Path
    let xcodeVersionString: String
    let xcodeProductBuildVersionString: String
    let buildServiceModTime: Date

    /// A stat-based signature of the on-disk metadata files of all installed SDKs.
    ///
    /// This catches any in-place change to an SDK's metadata files — including SDKs updated independently of Xcode,
    /// SDKs that have no `ProductBuildVersion`, and edits to `SDKSettings.plist`/`SDKSettings.json` that don't move
    /// the version — so an updated SDK forces a fresh build description rather than reusing the previous one from disk.
    let sdkInputsSignature: FilesSignature

    /// The paths of the registered toolchains, in the registry's fixed order.
    ///
    /// External toolchains can move between builds without any other input changing: the Metal Toolchain component
    /// is mounted under a new random directory name each time (e.g. after a reboot). Tool paths inside the build
    /// description point into that directory, so a moved toolchain forces a fresh build description rather than
    /// reusing one that references a path that no longer exists.
    let toolchainPaths: [Path]

    fileprivate init(_ request: BuildPlanRequest) {
        workspaceSignature = request.workspaceContext.workspace.signature
        buildRequestParameters = request.buildRequest.parameters
        useParallelTargets = request.buildRequest.useParallelTargets
        useImplicitDependencies = request.buildRequest.useImplicitDependencies
        switch request.buildRequest.buildCommand {
        case .generatePreprocessedFile:
            buildCommandCategory = .preprocess
        case .generateAssemblyCode:
            buildCommandCategory = .assemble
        default:
            buildCommandCategory = .other
        }
        enableStaleFileRemoval = request.buildRequest.buildCommand.shouldEnableStaleFileRemoval
        targets = request.buildGraph.allTargets.map {
            TargetMetadata(
                name: $0.target.name,
                signature: $0.target.signature,
                buildParameters: $0.parameters,
                provisioningInputs: request.provisioningInputs(for: $0),
                macroConfigSignature: request.buildRequestContext.getCachedSettings($0.parameters, target: $0.target).inputPathsAffectingSettingsSignature,
                specializeGuidForActiveRunDestination: $0.specializeGuidForActiveRunDestination)
        }
        let firstProjectGUID = request.workspaceContext.workspace.projects.first?.guid
        projects = request.workspaceContext.workspace.projects.map {
            ProjectMetadata(
                name: $0.name,
                macroConfigSignature: $0.guid == firstProjectGUID ? request.buildRequestContext.getCachedSettings(request.buildRequest.parameters, project: $0).inputPathsAffectingSettingsSignature : nil)
        }
        systemInfo = request.workspaceContext.systemInfo
        userInfo = request.workspaceContext.userInfo?.filteredUserInfoForSignature
        developerPath = request.workspaceContext.core.developerPath.path
        xcodeVersionString = request.workspaceContext.core.xcodeVersionString
        xcodeProductBuildVersionString = request.workspaceContext.core.xcodeProductBuildVersionString
        buildServiceModTime = request.workspaceContext.core.buildServiceModTime

        // Hash the SDK metadata files directly, so in-place SDK edits — including version bumps and SDKs updated
        // independently of Xcode — force a fresh build description instead of reusing a stale one from disk.
        sdkInputsSignature = request.workspaceContext.core.sdkInputsSignature

        // Include where each toolchain lives, so a toolchain that moved (e.g. the Metal Toolchain's cryptex mount,
        // renamed on every mount) forces a fresh build description instead of reusing one with stale tool paths.
        toolchainPaths = request.workspaceContext.core.toolchainRegistry.toolchains.map(\.path)
    }
}

/// Env vars stripped from `UserInfo` before hashing into the signature.
/// These change across terminal/shell sessions but don't affect build output
/// and including them can invalidate the on-disk cache for cosmetic differences.
fileprivate let environmentDenylist: Set<String> = [
    "Apple_PubSub_Socket_Render",
    "ITERM_SESSION_ID",
    "LC_TERMINAL",          // iTerm-specific, not a real locale category
    "LC_TERMINAL_VERSION",
    "OLDPWD",
    "PROMPT_COMMAND",
    "PS1",
    "PS2",
    "RANDOM",
    "SECONDS",
    "SECURITYSESSIONID",
    "SHLVL",
    "SSH_AGENT_PID",
    "SSH_AUTH_SOCK",
    "SSH_CLIENT",
    "SSH_CONNECTION",
    "SSH_TTY",
    "TERM_PROGRAM",
    "TERM_PROGRAM_VERSION",
    "TERM_SESSION_ID",
    "TMUX",
    "TMUX_PANE",
    "WINDOWID",
    "XPC_FLAGS",
    "XPC_SERVICE_NAME",
    "_",
    "__CFBundleIdentifier",
]

extension UserInfo {
    fileprivate var filteredUserInfoForSignature: Self {
        var ui = self
        for key in environmentDenylist {
            ui.processEnvironment.removeValue(forKey: key)
            ui.buildSystemEnvironment.removeValue(forKey: key)
        }
        return ui
    }
}

extension BuildDescriptionSignatureComponents {
    var humanReadableString: ByteString {
        get throws {
            try ByteString(JSONEncoder(outputFormatting: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]).encode(self))
        }
    }

    func signatureStringValue(humanReadableString: ByteString) -> BuildDescriptionSignature {
        let hashContext = InsecureHashContext()
        hashContext.add(bytes: humanReadableString)
        return hashContext.signature
    }
}

extension BuildDescriptionSignature {
    /// Compare data that is used to compute the build description signature of two build plan requests and return a string
    /// with the list of differences or `nil` if they are equal.
    static func compareBuildDescriptionSignatures(_ request: BuildPlanRequest, _ otherRequest: BuildPlanRequest, _ cacheDir: Path) throws -> (previousSignaturePath: Path, currentSignaturePath: Path)? {
        let requestComponents = BuildDescriptionSignatureComponents(request)
        let otherRequestComponents = BuildDescriptionSignatureComponents(otherRequest)
        if requestComponents == otherRequestComponents {
            return nil
        }

        let fs = request.workspaceContext.fs
        let tempDir = try fs.createTemporaryDirectory(parent: fs.realpath(Path.temporaryDirectory))

        func write(_ components: BuildDescriptionSignatureComponents, _ name: String) throws -> Path {
            let path = tempDir.join("\(name).signature")
            try request.workspaceContext.fs.write(path, contents: components.humanReadableString)
            return path
        }

        return try (
            previousSignaturePath: write(otherRequestComponents, "previous"),
            currentSignaturePath: write(requestComponents, "current")
        )
    }

    /// Returns the signature to use to cache a build description for a particular workspace and request.
    package static func buildDescriptionSignature(_ request: BuildPlanRequest, cacheDir: Path) throws -> BuildDescriptionSignature {
        let signatureComponents = BuildDescriptionSignatureComponents(request)
        let humanReadableString = try signatureComponents.humanReadableString
        let signature = signatureComponents.signatureStringValue(humanReadableString: humanReadableString)

        if request.workspaceContext.userPreferences.enableDebugActivityLogs {
            let detailsPath = BuildDescription.buildDescriptionPackagePath(inDir: cacheDir, signature: signature).join("description.signature")
            try request.workspaceContext.fs.createDirectory(detailsPath.dirname, recursive: true)
            try request.workspaceContext.fs.write(detailsPath, contents: humanReadableString)
        }

        return signature
    }

    /// Returns the signature to use for a build description for a particular build description ID.
    static func buildDescriptionSignature(_ buildDescriptionID: BuildDescriptionID) -> BuildDescriptionSignature {
        return BuildDescriptionSignature(encodingAsUTF8: buildDescriptionID.rawValue)
    }
}
