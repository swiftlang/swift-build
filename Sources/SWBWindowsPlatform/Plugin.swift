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
public import SWBCore
import Foundation

public let initializePlugin: PluginInitializationFunction = { manager in
    let plugin = WindowsPlugin()
    manager.register(WindowsDeveloperDirectoryExtension(), type: DeveloperDirectoryExtensionPoint.self)
    manager.register(WindowsPlatformSpecsExtension(), type: SpecificationsExtensionPoint.self)
    manager.register(WindowsEnvironmentExtension(plugin: plugin), type: EnvironmentExtensionPoint.self)
    manager.register(WindowsPlatformExtension(plugin: plugin), type: PlatformInfoExtensionPoint.self)
    manager.register(WindowsSDKRegistryExtension(), type: SDKRegistryExtensionPoint.self)
}

public final class WindowsPlugin: Sendable {
    private let vsInstallations = AsyncSingleValueCache<[VSInstallation]>()
    private let latestVsInstallationDirectory = AsyncSingleValueCache<Path?>()

    public func cachedVSInstallations() async throws -> [VSInstallation] {
        try await vsInstallations.value {
            // Always pass localFS because this will be cached, and executes a process on the host system so there's no reason to pass in any proxy.
            try await VSInstallation.findInstallations(fs: localFS)
        }
    }

    func cachedLatestVSInstallDirectory(fs: any FSProxy) async throws -> Path? {
       try await latestVsInstallationDirectory.value {
            try Self.latestMSVCToolsDirectory(installations: await cachedVSInstallations(), fs: fs)
        }
    }

    /// Returns the newest MSVC toolset directory of the newest installation which has one.
    ///
    /// Installations without MSVC are skipped, because other products based on the Visual Studio shell (such as SQL Server Management Studio) can have a higher version than the installation which provides the C++ tools.
    @_spi(Testing) public static func latestMSVCToolsDirectory(installations: [VSInstallation], fs: any FSProxy) throws -> Path? {
        for installation in installations.sorted(by: { $0.installationVersion > $1.installationVersion }) {
            let msvcDir = installation.installationPath.join("VC").join("Tools").join("MSVC")
            if fs.exists(msvcDir), let latestVersion = try fs.listdir(msvcDir).map({ try Version($0) }).max() {
                return msvcDir.join(latestVersion.description)
            }
        }
        return nil
    }
}

struct WindowsDeveloperDirectoryExtension: DeveloperDirectoryExtension {
    func fallbackDeveloperDirectory(hostOperatingSystem: OperatingSystem) async throws -> Core.DeveloperPath? {
        guard hostOperatingSystem == .windows else {
            return nil
        }
        guard let userProgramFiles = URL.userProgramFiles, let swiftPath = try? userProgramFiles.appending(component: "Swift").filePath else {
            throw StubError.error("Could not determine path to user program files")
        }
        return .swiftToolchain(swiftPath, xcodeDeveloperPath: nil)
    }
}

struct WindowsPlatformSpecsExtension: SpecificationsExtension {
    func specificationFiles(resourceSearchPaths: [Path]) -> Bundle? {
        findResourceBundle(nameWhenInstalledInToolchain: "SwiftBuild_SWBWindowsPlatform", resourceSearchPaths: resourceSearchPaths, defaultBundle: Bundle.module)
    }
}

@_spi(Testing) public struct WindowsEnvironmentExtension: EnvironmentExtension {
    public let plugin: WindowsPlugin

    @_spi(Testing) public func additionalEnvironmentVariables(context: any EnvironmentExtensionAdditionalEnvironmentVariablesContext) async throws -> [String: String] {
        if context.hostOperatingSystem == .windows {
            let vcToolsInstallDir = "VCToolsInstallDir"
            guard let dir = try? await plugin.cachedLatestVSInstallDirectory(fs: context.fs) else {
                return [:]
            }
            return [vcToolsInstallDir: dir.str]
        } else {
           return [:]
        }
    }
}

struct WindowsPlatformExtension: PlatformInfoExtension {
    let plugin: WindowsPlugin
    func additionalPlatforms(context: any PlatformInfoExtensionAdditionalPlatformsContext) throws -> [(path: Path, data: [String: PropertyListItem])] {
        let operatingSystem = context.hostOperatingSystem
        guard operatingSystem == .windows else {
            return []
        }

        return try context.developerPath.withPlatformsInWindowsLayout(named: "Windows", allowUnversionedPlatforms: true, fs: context.fs) { platformInfoPlistPath, platformInfoPlist, version in
            (platformInfoPlistPath.dirname, platformInfoPlist.addingContents(of: [
                "Type": .plString("Platform"),
                "Name": .plString("windows"),
                "Identifier": .plString("windows"),
                "Description": .plString("Windows"),
                "FamilyName": .plString("Windows"),
                "FamilyIdentifier": .plString("windows"),
                "IsDeploymentPlatform": .plString("YES"),
                "Version": .plString(version),
            ]))
        }
    }

    public func adjustPlatformSDKSearchPaths(platformName: String, platformPath: Path, sdkSearchPaths: inout [Path]) {
        // Block the default registration mechanism from picking up the incomplete SDKSettings.plist on disk.
        // The WindowsSDKRegistryExtension will handle discovery and registration of the SDK.
        if platformName == "windows" {
            sdkSearchPaths = []
        }
    }

    public func additionalPlatformExecutableSearchPaths(platformName: String, platformPath: Path, fs: any FSProxy) async -> [Path] {
        guard let dir = try? await plugin.cachedLatestVSInstallDirectory(fs: fs) else {
            return []
        }

        // Note: Do not add in the target directories under the host as these will end up in the global search paths, i.e. PATH
        // Let the commandlinetool discovery add in the target subdirectory based on the targeted architecture.
        switch Architecture.hostStringValue {
        case "aarch64":
            return [dir.join("bin/Hostarm64")]
        case "x86_64":
            return [dir.join("bin/Hostx64")]
        default:
            return []
        }
    }

    public func platformName(triple: LLVMTriple) -> String? {
        if triple.system == "windows" {
            return triple.system
        }

        return nil
    }
}

struct WindowsSDKRegistryExtension: SDKRegistryExtension {
    func additionalSDKs(context: any SDKRegistryExtensionAdditionalSDKsContext) async throws -> [(path: Path, platform: SWBCore.Platform?, data: [String: PropertyListItem])] {
        guard let windowsPlatform = context.platformRegistry.lookup(name: "windows") else {
            return []
        }

        var additionalSDKs: [(path: Path, platform: SWBCore.Platform?, data: [String: PropertyListItem])] = []
        for sdkDir in try context.fs.listdir(windowsPlatform.path.join("Developer").join("SDKs")) {
            let windowsSDKSettingsPlistPath = windowsPlatform.path.join("Developer").join("SDKs").join(sdkDir).join("SDKSettings.plist")
            let windowsSDKSettingsPlist = try PropertyList.fromPath(windowsSDKSettingsPlistPath, fs: context.fs)
            guard case let .plDict(dict) = windowsSDKSettingsPlist else {
                throw StubError.error("Unexpected top-level property list type in \(windowsSDKSettingsPlistPath.str) (expected dictionary)")
            }
            let testingLibraryPath = windowsPlatform.path.join("Developer").join("Library")
            let defaultProperties: [String: PropertyListItem] = [
                "LD_DEPENDENCY_INFO_FILE": .plString(""),
                "PRELINK_DEPENDENCY_INFO_FILE": .plString(""),

                "GENERATE_TEXT_BASED_STUBS": "NO",
                "GENERATE_INTERMEDIATE_TEXT_BASED_STUBS": "NO",

                "LIBRARY_SEARCH_PATHS": "$(inherited) $(SDKROOT)/usr/lib/swift/windows/$(CURRENT_ARCH)",
                "TEST_LIBRARY_SEARCH_PATHS": .plArray([
                    .plString("\(testingLibraryPath.strWithPosixSlashes)/Testing-$(SWIFT_TESTING_VERSION)/usr/lib/swift/windows/"),
                    .plString("\(testingLibraryPath.strWithPosixSlashes)/Testing-$(SWIFT_TESTING_VERSION)/usr/lib/swift/windows/$(CURRENT_ARCH)"),
                    .plString("\(testingLibraryPath.strWithPosixSlashes)/XCTest-$(XCTEST_VERSION)/usr/lib/swift/windows/$(CURRENT_ARCH)"),
                    .plString("\(testingLibraryPath.strWithPosixSlashes)/XCTest-$(XCTEST_VERSION)/usr/lib/swift/windows"),
                ]),

                "DEFAULT_USE_RUNTIME": "MD",
            ].addingContents(of: dict["DefaultProperties"]?.dictValue ?? [:]) // allow the on-disk copy to override

            let canonicalName: String
            if case let .plString(providedCanonicalName) = dict["CanonicalName"] {
                if sdkDir == "WindowsExperimental.sdk" && providedCanonicalName == "windows" {
                    // Some versions of the Windows distribution report the same canonical name for Windows.SDK and WindowsExperimental.sdk.
                    canonicalName = "windows-experimental"
                } else {
                    canonicalName = providedCanonicalName
                }
            } else {
                canonicalName = "windows"
            }

            try additionalSDKs.append((windowsSDKSettingsPlistPath.dirname, windowsPlatform, dict.merging([
                "Type": .plString("SDK"),
                "Version": .plString(Version(ProcessInfo.processInfo.operatingSystemVersion).zeroTrimmed.description),
                "CanonicalName": .plString(canonicalName),
                "IsBaseSDK": .plBool(true),
                "DefaultProperties": .plDict([
                    "PLATFORM_NAME": .plString("windows"),
                ].merging(defaultProperties, uniquingKeysWith: { _, new in new })),
                "SupportedTargets": .plDict([
                    "windows": .plDict([
                        "Archs": .plArray([
                            .plString("aarch64"),
                            .plString("arm64ec"),
                            .plString("armv7"),
                            .plString("i686"),
                            .plString("x86_64"),
                        ]),
                        "LLVMTargetTripleEnvironment": .plString("msvc"),
                        "LLVMTargetTripleSys": .plString("windows"),
                        "LLVMTargetTripleVendor": .plString("unknown"),
                    ])
                ]),
            ]) { old, new in new }))
        }
        return additionalSDKs
    }
}
