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
package import SWBCore
package import SWBCAS
package import SWBUtil
import Synchronization

public final class DynamicTaskOperationContext {
    private let core: Core
    package private(set) var clangModuleDependencyGraph: ClangModuleDependencyGraph
    package private(set) var swiftModuleDependencyGraph: SwiftModuleDependencyGraph
    package private(set) var compilationCachingUploader: CompilationCachingUploader
    package private(set) var compilationCachingDataPruner: CompilationCachingDataPruner
    package let definingTargetsByModuleName: [String: OrderedSet<ConfiguredTarget>]

    private let casPluginInstances: SWBMutex<[Path: ToolchainCASPlugin]> = .init([:])
    private let casInstances: SWBMutex<[CASOptions.CreationOptions: ToolchainCAS]> = .init([:])
    private let casfsIngestionCache: SWBMutex<[Path: String]> = .init([:])

    private struct SearchPathIngestionKey: Hashable {
        let path: Path
        let depth: Int
    }
    private let casfsSearchPathIngestionCache: SWBMutex<[SearchPathIngestionKey: String]> = .init([:])

    /// The build command of the current build.
    package private(set) var buildCommand: BuildCommand

    package init(core: Core, buildCommand: BuildCommand, definingTargetsByModuleName: [String: OrderedSet<ConfiguredTarget>]) {
        self.core = core
        self.buildCommand = buildCommand
        self.clangModuleDependencyGraph = ClangModuleDependencyGraph(core: core, definingTargetsByModuleName: definingTargetsByModuleName)
        self.swiftModuleDependencyGraph = SwiftModuleDependencyGraph()
        self.compilationCachingUploader = CompilationCachingUploader()
        self.compilationCachingDataPruner = CompilationCachingDataPruner()
        self.definingTargetsByModuleName = definingTargetsByModuleName
    }

    package func getOrCreateCAS(options: CASOptions.CreationOptions) throws -> ToolchainCAS {
        var opts = options
        if opts.pluginPath == nil {
            guard let pluginPath = core.lookupCASPluginPath() else {
                throw StubError.error("could not find CAS plugin path")
            }
            opts.pluginPath = pluginPath
        }

        return try casInstances.withLock { instances in
            try instances.getOrInsert(opts) {
                try createCAS(options: opts)
            }
        }
    }

    private func getOrCreateCASPlugin(pluginPath: Path) throws -> ToolchainCASPlugin {
        return try casPluginInstances.withLock { instances in
            try instances.getOrInsert(pluginPath) {
                try ToolchainCASPlugin(dylib: pluginPath)
            }
        }
    }

    private func createCAS(options: CASOptions.CreationOptions) throws -> ToolchainCAS {
        guard let pluginPath = options.pluginPath else {
            fatalError("caller should have resolved the plugin path")
        }
        let casPlugin = try getOrCreateCASPlugin(pluginPath: pluginPath)
        let pluginOpts: [String: String]
        if let servicePath = options.remoteServicePath {
            pluginOpts = ["remote-service-path": servicePath.str]
        } else {
            pluginOpts = [:]
        }
        return try casPlugin.createCAS(path: options.casPath, options: pluginOpts)
    }

    package func getCachedCASFSIngestion(_ path: Path) -> String? {
        return casfsIngestionCache.withLock { $0[path] }
    }

    package func setCachedCASFSIngestion(_ path: Path, rootID: String) {
        casfsIngestionCache.withLock{ $0[path] = rootID }
    }

    package func getCachedCASFSSearchPathIngestion(_ path: Path, depth: Int) -> String? {
        return casfsSearchPathIngestionCache.withLock { $0[SearchPathIngestionKey(path: path, depth: depth)] }
    }

    package func setCachedCASFSSearchPathIngestion(_ path: Path, depth: Int, rootID: String) {
        casfsSearchPathIngestionCache.withLock { $0[SearchPathIngestionKey(path: path, depth: depth)] = rootID }
    }

    @discardableResult package func waitForCompletion() async -> DynamicTaskOperationContextCompletionToken {
        await self.clangModuleDependencyGraph.waitForCompletion()
        await self.swiftModuleDependencyGraph.waitForCompletion()
        await self.compilationCachingUploader.waitForCompletion()
        await self.compilationCachingDataPruner.waitForCompletion()
        return DynamicTaskOperationContextCompletionToken()
    }

    package func reset(buildCommand: BuildCommand, completionToken: consuming DynamicTaskOperationContextCompletionToken) {
        completionToken.run {
            self.buildCommand = buildCommand
            self.clangModuleDependencyGraph = ClangModuleDependencyGraph(core: core, definingTargetsByModuleName: clangModuleDependencyGraph.definingTargetsByModuleName)
            self.swiftModuleDependencyGraph = SwiftModuleDependencyGraph()
            self.compilationCachingUploader = CompilationCachingUploader()
            self.compilationCachingDataPruner = CompilationCachingDataPruner()
            self.casPluginInstances.withLock { $0.removeAll() }
            self.casInstances.withLock { $0.removeAll() }
            self.casfsIngestionCache.withLock { $0.removeAll() }
            self.casfsSearchPathIngestionCache.withLock { $0.removeAll() }
        }
    }

    /// Open the CASes used by compilation caching tasks, to keep them open until the context is reset.
    ///
    /// Other tools in the build can open the same CAS, and whenever one of them closes it as the last user, it shrinks the files
    /// under an exclusive lock. If we first open the CAS while that happens, those tools can end up waiting behind our shared
    /// lock on Darwin until the build finishes. Opening the CAS before any task runs means no one can take that lock. Errors are
    /// ignored here; the tasks using the CAS report them.
    package func openCompilationCaches(_ caches: [BuildDescription.CompilationCacheInfo]) {
        // FIXME: Also open the CASes used by Swift caching tasks.
        for cache in caches {
            for library in cache.clangLibraries {
                _ = try? clangModuleDependencyGraph.getCASDatabases(libclangPath: library.libclangPath, casOptions: library.casOptions)
            }
        }
    }

    func readSerializedDiagnostics(at path: Path, workingDirectory: Path, appendToOutputStream: Bool, attachmentInfo: LibclangDiagnosticAttachmentInfo?, fs: any FSProxy) -> [Diagnostic] {
        do {
            // Some compilers write an empty file when there are no diagnostics, which is rejected by libclang.
            guard try fs.exists(path) && fs.getFileSize(path).count > 0 else {
                return []
            }
            guard let toolchain = core.toolchainRegistry.defaultToolchain else {
                throw StubError.error("unable to find libclang (no default toolchain)")
            }
            let libclangPath = try toolchain.lookup(subject: .library(basename: "clang"), operatingSystem: core.hostOperatingSystem)
            guard let libClang = core.lookupLibclang(path: libclangPath).libclang else {
                throw StubError.error("unable to open libclang: '\(libclangPath.str)'")
            }
            let serializedDiagnostics = try libClang.loadDiagnostics(filePath: path.str).map {
                Diagnostic($0, workingDirectory: workingDirectory, appendToOutputStream: appendToOutputStream, attachmentInfo: attachmentInfo)
            }
            return serializedDiagnostics
        } catch {
            return []
        }
    }
}

/// Opaque "token" used to enforce that ``DynamicTaskOperationContext/waitForCompletion()`` is always called immediately prior to invoking ``DynamicTaskOperationContext/reset(completionToken:)``.
package struct DynamicTaskOperationContextCompletionToken: Sendable {
    fileprivate init() { }
    consuming fileprivate func run(body: () -> Void) {
        body()
    }
}
