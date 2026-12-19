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

package import Foundation

@_spi(Testing) package import SWBCore

package import SWBUtil
package import SWBMacro

package struct MockCommandProducer: CommandProducer, Sendable {
    let core: Core
    package let platform: Platform?
    package let sdk: SDK?
    package let sdkVariant: SDKVariant?
    package var sdkInputsSignature: String {
        sdk?.inputsSignature ?? ""
    }
    package var project: SWBCore.Project? {
        return nil
    }
    package var specRegistry: SpecRegistry {
        return core.specRegistry
    }
    package let productType: ProductTypeSpec?
    package let executableSearchPaths: StackedSearchPath
    package let toolchains: [Toolchain]
    package let discoveredCommandLineToolSpecInfoCache = DiscoveredCommandLineToolSpecInfoCache(processExecutionCache: ProcessExecutionCache())
    package var userPreferences: UserPreferences {
        UserPreferences.defaultForTesting
    }
    package var hostOperatingSystem: OperatingSystem {
        core.hostOperatingSystem
    }
    package var processEnvironment: [String: String] {
        [:]
    }

    package init(core: Core, productTypeIdentifier: String, platform platformName: String?, useStandardExecutableSearchPaths: Bool = false, toolchain: Toolchain? = nil, fs: any FSProxy = localFS) throws {
        self.core = core
        let platform = platformName.map(core.platformRegistry.lookup(name:)) ?? nil
        self.platform = platform
        self.sdk = (platform?.sdkCanonicalName).map(core.sdkRegistry.lookup) ?? nil
        self.sdkVariant = self.sdk?.defaultVariant
        self.productType = try core.specRegistry.getSpec(productTypeIdentifier, domain: platform?.name ?? "", ofType: ProductTypeSpec.self)

        // Construct some executable search paths if instructed, by mimicking part of what Settings.createExecutableSearchPaths() does, specifically:
        //  - Add from __XCODE_BUILT_PRODUCTS_DIR_PATHS, if present.
        //  - Add the binary paths for the default toolchain.
        //  - Add the platform search paths.
        //  - Add the standard search paths.
        // But we don't add the entries from __XCODE_BUILT_PRODUCTS_DIR_PATHS or from PATH, to ensure a consistent test experience.
        // The filesystem in which to search is always the local file system.
        var paths = OrderedSet<Path>()
        if useStandardExecutableSearchPaths {
            for path in core.toolchainRegistry.defaultToolchain?.executableSearchPaths.paths ?? [] {
                paths.append(path)
            }
            for path in platform?.executableSearchPaths.paths ?? [] {
                paths.append(path)
            }
            switch core.developerPath {
            case .xcode(let path):
                paths.append(path.join("usr").join("bin"))
                paths.append(path.join("usr").join("local").join("bin"))
            case .swiftToolchain(let path, xcodeDeveloperPath: let xcodeDeveloperPath):
                if core.hostOperatingSystem != .windows {
                    paths.append(path.join("usr").join("bin"))
                    paths.append(path.join("usr").join("local").join("bin"))
                }
                if let xcodeDeveloperPath {
                    paths.append(xcodeDeveloperPath.join("usr").join("bin"))
                    paths.append(xcodeDeveloperPath.join("usr").join("local").join("bin"))
                }
            }
            switch core.hostOperatingSystem {
            case .macOS:
                paths.append(contentsOf: [
                    .root.join("usr").join("bin"),
                    .root.join("bin"),
                    .root.join("usr").join("sbin"),
                    .root.join("sbin"),
                ])
            case .linux:
                paths.append(contentsOf: [
                    .root.join("usr").join("sbin"),
                    .root.join("usr").join("bin"),
                    .root.join("sbin"),
                    .root.join("bin"),
                ])
            case .freebsd:
                paths.append(contentsOf: [
                    .root.join("sbin"),
                    .root.join("bin"),
                    .root.join("usr").join("sbin"),
                    .root.join("usr").join("bin"),
                    .root.join("usr").join("local").join("sbin"),
                    .root.join("usr").join("local").join("bin"),
                ])
            case .openbsd:
                paths.append(contentsOf: [
                    .root.join("bin"),
                    .root.join("sbin"),
                    .root.join("usr").join("bin"),
                    .root.join("usr").join("sbin"),
                ])
            case .android:
                paths.append(.root.join("system").join("bin"))
            case .iOS, .tvOS, .watchOS, .visionOS, .windows, .unknown:
                break
            }
        }
        self.executableSearchPaths = StackedSearchPath(paths: [Path](paths), fs: fs)
        self.toolchains = toolchain.map { [$0] } ?? []

        // Work around compiler (can't use self.getSpec before self initialization)
        func getSpec<T: Spec>(_ identifier: String, ofType type: T.Type) throws -> T {
            try core.specRegistry.getSpec(identifier, domain: platform?.name ?? "", ofType: type)
        }

        func getSpec<T: Spec & IdentifiedSpecType>(ofType type: T.Type) throws -> T {
            try getSpec(T.identifier, ofType: type)
        }

        self.clangSpec = try getSpec(ofType: ClangCompilerSpec.self)
        self.clangAssemblerSpec = try getSpec(ofType: ClangAssemblerSpec.self)
        self.clangPreprocessorSpec = try getSpec(ofType: ClangPreprocessorSpec.self)
        self.clangStaticAnalyzerSpec = try getSpec(ofType: ClangStaticAnalyzerSpec.self)
        self.entityLinkerToolSpec = try getSpec("com.apple.build-tools.clang-ssaf-linker", ofType: CommandLineToolSpec.self)
        self.ssafAnalyzerToolSpec = try getSpec("com.apple.build-tools.clang-ssaf-analyzer", ofType: CommandLineToolSpec.self)
        self.srcEditMergeToolSpec = try getSpec("com.apple.build-tools.clang-ssaf-src-edit-merge", ofType: CommandLineToolSpec.self)
        self.ssafSourceTransformationSpec = try getSpec(ofType: SSAFSourceTransformationSpec.self)
        self.clangModuleVerifierSpec = try getSpec(ofType: ClangModuleVerifierSpec.self)
        self.diffSpec = try getSpec("com.apple.build-tools.diff", ofType: CommandLineToolSpec.self)
        self.stripSpec = try getSpec("com.apple.build-tools.strip", ofType: StripToolSpec.self)
        self.ldLinkerSpec = try getSpec(ofType: LdLinkerSpec.self)
        self.libtoolLinkerSpec = try getSpec(ofType: LibtoolLinkerSpec.self)
        self.lipoSpec = try getSpec(ofType: LipoToolSpec.self)
        self.codesignSpec = try getSpec("com.apple.build-tools.codesign", ofType: CodesignToolSpec.self)
        self.copySpec = try getSpec(ofType: CopyToolSpec.self)
        self.copyPngSpec = try? getSpec("com.apple.build-tasks.copy-png-file", ofType: CommandLineToolSpec.self)
        self.copyTiffSpec = try? getSpec("com.apple.build-tasks.copy-tiff-file", ofType: CommandLineToolSpec.self)
        self.writeFileSpec = try getSpec("com.apple.build-tools.write-file", ofType: WriteFileSpec.self)
        self.createBuildDirectorySpec = try getSpec("com.apple.tools.create-build-directory", ofType: CreateBuildDirectorySpec.self)
        self.ingestCASFSRootSpec = try getSpec(IngestCASFSRootSpec.identifier, ofType: IngestCASFSRootSpec.self)
        self.unifdefSpec = try getSpec("public.build-task.unifdef", ofType: UnifdefToolSpec.self)
        self.mkdirSpec = try getSpec("com.apple.tools.mkdir", ofType: MkdirToolSpec.self)
        self.swiftCompilerSpec = try getSpec(ofType: SwiftCompilerSpec.self)
        self.processSDKImportsSpec = try getSpec(ProcessSDKImportsSpec.identifier, ofType: ProcessSDKImportsSpec.self)
    }

    package let specDataCaches = Registry<Spec, any SpecDataCache>()

    package var configuredTarget: ConfiguredTarget? {
        return nil
    }

    package var preferredArch: String? {
        return nil
    }

    package var sparseSDKs: [SDK] {
        return []
    }

    package func tripleForString(_ tripleString: String) throws -> LLVMTriple {
        try LLVMTriple(tripleString)
    }

    package let clangSpec: ClangCompilerSpec
    package let clangAssemblerSpec: ClangCompilerSpec
    package let clangPreprocessorSpec: ClangCompilerSpec
    package let clangStaticAnalyzerSpec: ClangCompilerSpec
    package let entityLinkerToolSpec: CommandLineToolSpec
    package let ssafAnalyzerToolSpec: CommandLineToolSpec
    package let srcEditMergeToolSpec: CommandLineToolSpec
    package let ssafSourceTransformationSpec: ClangCompilerSpec
    package let clangModuleVerifierSpec: ClangCompilerSpec
    package let diffSpec: CommandLineToolSpec
    package let stripSpec: StripToolSpec
    package let ldLinkerSpec: LdLinkerSpec
    package let libtoolLinkerSpec: LibtoolLinkerSpec
    package let lipoSpec: LipoToolSpec
    package let codesignSpec: CodesignToolSpec
    package let copySpec: CopyToolSpec
    package let copyPngSpec: CommandLineToolSpec?
    package let copyTiffSpec: CommandLineToolSpec?
    package let writeFileSpec: WriteFileSpec
    package let createBuildDirectorySpec: CreateBuildDirectorySpec
    package let ingestCASFSRootSpec: IngestCASFSRootSpec
    package let unifdefSpec: UnifdefToolSpec
    package let mkdirSpec: MkdirToolSpec
    package let swiftCompilerSpec: SwiftCompilerSpec
    package let processSDKImportsSpec: ProcessSDKImportsSpec

    package var defaultWorkingDirectory: Path {
        return Path("/tmp")
    }

    package var moduleInfo: ModuleInfo? {
        return nil
    }

    package var needsVFS: Bool {
        return true
    }

    package var generateAssemblyCommands: Bool {
        return false
    }

    package var generatePreprocessCommands: Bool {
        return false
    }

    package var filePathResolver: FilePathResolver {
        fatalError("tests should never access CommandProducer.filePathResolver")
    }

    package func lookupReference(for guid: String) -> Reference? {
        fatalError("unexpected API use")
    }

    package var signingSettings: Settings.SigningSettings? {
        return nil
    }

    package var xcodeProductBuildVersion: ProductBuildVersion? {
        return nil
    }

    package func expandedSearchPaths(for items: [String], scope: MacroEvaluationScope) -> [String] {
        return items
    }

    package func onDemandResourcesAssetPack(for tags: ODRTagSet) -> ODRAssetPackInfo? {
        return nil
    }

    package func targetSwiftDependencyScopes(for target: ConfiguredTarget, triple: LLVMTriple, variant: String) -> [MacroEvaluationScope] {
        return []
    }

    package var swiftMacroImplementationDescriptors: Set<SWBCore.SwiftMacroImplementationDescriptor>? {
        nil
    }

    package func supportsEagerLinking(scope: MacroEvaluationScope) -> Bool {
        false
    }

    package func projectHeaderInfo(for target: Target) -> ProjectHeaderInfo? {
        return nil
    }

    public var projectLocation: Diagnostic.Location {
        return .unknown
    }

    package func discoveredCommandLineToolSpecInfo(_ delegate: any SWBCore.CoreClientTargetDiagnosticProducingDelegate, _ toolName: String, _ path: Path, _ process: @Sendable (Data) async throws -> any SWBCore.DiscoveredCommandLineToolSpecInfo) async throws -> any SWBCore.DiscoveredCommandLineToolSpecInfo {
        try await discoveredCommandLineToolSpecInfoCache.run(delegate, toolName, path, process)
    }

    package func discoveredCommandLineToolSpecInfo(_ delegate: any SWBCore.CoreClientTargetDiagnosticProducingDelegate, _ toolName: String?, _ commandLine: [String], _ process: @Sendable (Processes.ExecutionResult) async throws -> any SWBCore.DiscoveredCommandLineToolSpecInfo) async throws -> any SWBCore.DiscoveredCommandLineToolSpecInfo {
        try await discoveredCommandLineToolSpecInfoCache.run(delegate, toolName, commandLine, process)
    }

    package func shouldUseSDKStatCache() async -> Bool {
        false
    }

    package var canConstructAppIntentsMetadataTask: Bool {
        return false
    }

    package var canConstructAppIntentsSSUTask: Bool {
        return false
    }

    package var targetRequiredToBuildForIndexing: Bool {
        return false
    }

    package var hasEnabledCASSandbox: Bool {
        return false
    }

    package var casSandboxDependenciesNode: PlannedPathNode? { nil }

    package var casSandboxObjCOutputsNode: PlannedPathNode? { nil }

    package var targetShouldBuildModuleForInstallAPI: Bool {
        false
    }

    package var dynamicallyBuildingTargetGuids: Set<String> {
        []
    }

    package var systemInfo: SystemInfo? {
        return nil
    }
    package func lookupLibclang(path: SWBUtil.Path) -> (libclang: SWBCore.Libclang?, version: Version?) {
        (nil, nil)
    }
    package func lookupPlatformNames(platform: SWBUtil.BuildVersion.Platform) -> Set<String> {
        core.lookupPlatformNames(platform: platform)
    }
    package func lookupPlatformInfo(platform: SWBUtil.BuildVersion.Platform) -> (any PlatformInfoProvider)? {
        core.lookupPlatformInfo(platform: platform)
    }

    package func matchesAnyProjectIdentities(scope: SWBMacro.MacroEvaluationScope, projectIdentities: Set<String>) -> Bool {
        false
    }
}
