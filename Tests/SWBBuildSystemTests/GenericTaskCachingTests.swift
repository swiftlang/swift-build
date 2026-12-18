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

import Testing
import Foundation

@_spi(Testing) import SWBUtil
import SWBBuildSystem
import SWBCore
import SWBTaskExecution
import SWBTestSupport

@Suite(.disabled(if: getEnvironmentVariable("CI")?.isEmpty == false, "tests run too slowly in CI"), .requireXcode16())
fileprivate struct GenericTaskCachingTests: CoreBasedTests {
    @Test(.requireSDKs(.macOS), .requireHostOS(.macOS))
    func realityToolCachingBasics() async throws {
        try await withTemporaryDirectory { tmpDir in
            let testProject = TestProject(
                "aProject",
                sourceRoot: tmpDir,
                groupTree: TestGroup(
                    "SomeFiles",
                    children: [
                        TestFile("Reality.rkassets"),
                    ]),
                buildConfigurations: [
                    TestBuildConfiguration(
                        "Debug",
                        buildSettings: [
                            "SDKROOT": "macosx",
                            "CODE_SIGNING_ALLOWED": "NO",
                            "GENERATE_INFOPLIST_FILE": "YES",
                            "PRODUCT_NAME": "$(TARGET_NAME)",
                            "VERSIONING_SYSTEM": "apple-generic",
                            "DSTROOT": tmpDir.join("dstroot").str,
                            "ENABLE_GENERIC_TASK_CACHING": "YES",
                            "GENERIC_TASK_CACHE_ENABLE_DIAGNOSTIC_REMARKS": "YES",
                        ]),
                ],
                targets: [
                    TestStandardTarget(
                        "FrameworkTarget",
                        type: .framework,
                        buildPhases: [
                            TestResourcesBuildPhase([
                                TestBuildFile("Reality.rkassets"),
                            ]),
                        ]
                    ),
                ])

            let core = try await getCore()
            let tester = try await BuildOperationTester(core, testProject, simulated: false)
            let SRCROOT = tester.workspace.projects[0].sourceRoot
            try localFS.createDirectory(SRCROOT.join("Reality.rkassets"))

            try await tester.checkBuild(parameters: BuildParameters(configuration: "Debug", overrides: ["CCHROOT": tmpDir.join("cchroot").str]), runDestination: .macOS) { results in
                results.checkTask(.matchRuleType("RealityAssetsCompile")) { task in
                    task.checkCommandLineContainsUninterrupted(["compile", "--platform", "macosx", "--deployment-target", core.loadSDK(.macOS).defaultDeploymentTarget, "-o", "\(SRCROOT.str)/build/Debug/FrameworkTarget.framework/Versions/A/Resources/Reality.reality", "\(SRCROOT.str)/Reality.rkassets"])
                }
                results.checkNoTask(.matchRuleType("RealityAssetsSchemaGen"))
                results.checkRemark(.prefix("caching result"))
                results.checkNoErrors()
            }

            try await tester.checkBuild(runDestination: .macOS, buildCommand: BuildCommand.cleanBuildFolder(style: .regular), body: { _ in })

            try await tester.checkBuild(parameters: BuildParameters(configuration: "Debug", overrides: ["CCHROOT": tmpDir.join("cchroot").str]), runDestination: .macOS) { results in
                results.checkTask(.matchRuleType("RealityAssetsCompile")) { task in
                    task.checkCommandLineContainsUninterrupted(["compile", "--platform", "macosx", "--deployment-target", core.loadSDK(.macOS).defaultDeploymentTarget, "-o", "\(SRCROOT.str)/build/Debug/FrameworkTarget.framework/Versions/A/Resources/Reality.reality", "\(SRCROOT.str)/Reality.rkassets"])
                }
                results.checkNoTask(.matchRuleType("RealityAssetsSchemaGen"))
                results.checkRemark(.prefix("replaying cache hit"))
                results.checkNoErrors()
            }

            try await tester.checkBuild(runDestination: .macOS, buildCommand: BuildCommand.cleanBuildFolder(style: .regular), body: { _ in })

            try localFS.write(SRCROOT.join("Reality.rkassets/foo.txt"), contents: "Foo")

            try await tester.checkBuild(parameters: BuildParameters(configuration: "Debug", overrides: ["CCHROOT": tmpDir.join("cchroot").str]), runDestination: .macOS) { results in
                results.checkTask(.matchRuleType("RealityAssetsCompile")) { task in
                    task.checkCommandLineContainsUninterrupted(["compile", "--platform", "macosx", "--deployment-target", core.loadSDK(.macOS).defaultDeploymentTarget, "-o", "\(SRCROOT.str)/build/Debug/FrameworkTarget.framework/Versions/A/Resources/Reality.reality", "\(SRCROOT.str)/Reality.rkassets"])
                }
                results.checkNoTask(.matchRuleType("RealityAssetsSchemaGen"))
                results.checkRemark(.prefix("caching result"))
                results.checkNoErrors()
            }

            try await tester.checkBuild(runDestination: .macOS, buildCommand: BuildCommand.cleanBuildFolder(style: .regular), body: { _ in })

            try localFS.remove(SRCROOT.join("Reality.rkassets/foo.txt"))

            try await tester.checkBuild(parameters: BuildParameters(configuration: "Debug", overrides: ["CCHROOT": tmpDir.join("cchroot").str]), runDestination: .macOS) { results in
                results.checkTask(.matchRuleType("RealityAssetsCompile")) { task in
                    task.checkCommandLineContainsUninterrupted(["compile", "--platform", "macosx", "--deployment-target", core.loadSDK(.macOS).defaultDeploymentTarget, "-o", "\(SRCROOT.str)/build/Debug/FrameworkTarget.framework/Versions/A/Resources/Reality.reality", "\(SRCROOT.str)/Reality.rkassets"])
                }
                results.checkNoTask(.matchRuleType("RealityAssetsSchemaGen"))
                results.checkRemark(.prefix("replaying cache hit"))
                results.checkNoErrors()
            }
        }
    }

    @Test(.requireSDKs(.iOS), .requireHostOS(.macOS))
    func ibtoolCachingBasics() async throws {
        try await withTemporaryDirectory { tmpDir in
            let testProject = TestProject(
                "aProject",
                sourceRoot: tmpDir,
                groupTree: TestGroup(
                    "SomeFiles",
                    children: [
                        TestFile("Main.storyboard"),
                    ]),
                buildConfigurations: [
                    TestBuildConfiguration(
                        "Debug",
                        buildSettings: [
                            "SDKROOT": "iphoneos",
                            "CODE_SIGNING_ALLOWED": "NO",
                            "GENERATE_INFOPLIST_FILE": "YES",
                            "PRODUCT_NAME": "$(TARGET_NAME)",
                            "VERSIONING_SYSTEM": "apple-generic",
                            "DSTROOT": tmpDir.join("dstroot").str,
                            "ENABLE_GENERIC_TASK_CACHING": "YES",
                            "GENERIC_TASK_CACHE_ENABLE_DIAGNOSTIC_REMARKS": "YES",
                        ]),
                ],
                targets: [
                    TestStandardTarget(
                        "FrameworkTarget",
                        type: .framework,
                        buildPhases: [
                            TestResourcesBuildPhase([
                                TestBuildFile("Main.storyboard"),
                            ]),
                        ]
                    ),
                ])

            let core = try await getCore()
            let tester = try await BuildOperationTester(core, testProject, simulated: false)
            let SRCROOT = tester.workspace.projects[0].sourceRoot

            try await tester.fs.writeStoryboard(SRCROOT.join("Main.storyboard"), .iOS)

            try await tester.checkBuild(parameters: BuildParameters(configuration: "Debug", overrides: ["CCHROOT": tmpDir.join("cchroot").str]), runDestination: .macOS) { results in
                results.checkTaskExists(.matchRuleType("CompileStoryboard"))
                results.checkRemark(.prefix("caching result"))
                results.checkNoErrors()
            }

            try await tester.checkBuild(runDestination: .macOS, buildCommand: BuildCommand.cleanBuildFolder(style: .regular), body: { _ in })

            try await tester.checkBuild(parameters: BuildParameters(configuration: "Debug", overrides: ["CCHROOT": tmpDir.join("cchroot").str]), runDestination: .macOS) { results in
                results.checkTaskExists(.matchRuleType("CompileStoryboard"))
                results.checkRemark(.prefix("replaying cache hit"))
                results.checkNoErrors()
            }

            try await tester.checkBuild(runDestination: .macOS, buildCommand: BuildCommand.cleanBuildFolder(style: .regular), body: { _ in })

            try localFS.append(SRCROOT.join("Main.storyboard"), contents: " ")

            try await tester.checkBuild(parameters: BuildParameters(configuration: "Debug", overrides: ["CCHROOT": tmpDir.join("cchroot").str]), runDestination: .macOS) { results in
                results.checkTaskExists(.matchRuleType("CompileStoryboard"))
                results.checkRemark(.prefix("caching result"))
                results.checkNoErrors()
            }

            try await tester.checkBuild(runDestination: .macOS, buildCommand: BuildCommand.cleanBuildFolder(style: .regular), body: { _ in })

            try await tester.fs.writeStoryboard(SRCROOT.join("Main.storyboard"), .iOS)

            try await tester.checkBuild(parameters: BuildParameters(configuration: "Debug", overrides: ["CCHROOT": tmpDir.join("cchroot").str]), runDestination: .macOS) { results in
                results.checkTaskExists(.matchRuleType("CompileStoryboard"))
                results.checkRemark(.prefix("replaying cache hit"))
                results.checkNoErrors()
            }
        }
    }

    @Test(.requireSDKs(.macOS), .requireHostOS(.macOS))
    func assetCatalogCachingBasics() async throws {
        try await withTemporaryDirectory { tmpDir in
            let testProject = TestProject(
                "aProject",
                sourceRoot: tmpDir,
                groupTree: TestGroup(
                    "SomeFiles",
                    children: [
                        TestFile("Assets.xcassets"),
                    ]),
                buildConfigurations: [
                    TestBuildConfiguration(
                        "Debug",
                        buildSettings: [
                            "SDKROOT": "macosx",
                            "CODE_SIGNING_ALLOWED": "NO",
                            "GENERATE_INFOPLIST_FILE": "YES",
                            "PRODUCT_NAME": "$(TARGET_NAME)",
                            "VERSIONING_SYSTEM": "apple-generic",
                            "DSTROOT": tmpDir.join("dstroot").str,
                            "ENABLE_GENERIC_TASK_CACHING": "YES",
                            "GENERIC_TASK_CACHE_ENABLE_DIAGNOSTIC_REMARKS": "YES",
                        ]),
                ],
                targets: [
                    TestStandardTarget(
                        "FrameworkTarget",
                        type: .framework,
                        buildPhases: [
                            TestResourcesBuildPhase([
                                TestBuildFile("Assets.xcassets"),
                            ]),
                        ]
                    ),
                ])

            let core = try await getCore()
            let tester = try await BuildOperationTester(core, testProject, simulated: false)
            let SRCROOT = tester.workspace.projects[0].sourceRoot
            try await localFS.writeAssetCatalog(SRCROOT.join("Assets.xcassets"))

            try await tester.checkBuild(parameters: BuildParameters(configuration: "Debug", overrides: ["CCHROOT": tmpDir.join("cchroot").str]), runDestination: .macOS) { results in
                results.checkTaskExists(.matchRuleType("CompileAssetCatalogVariant"))
                results.checkRemark(.prefix("caching result"))
                results.checkNoErrors()
            }

            try await tester.checkBuild(runDestination: .macOS, buildCommand: BuildCommand.cleanBuildFolder(style: .regular), body: { _ in })

            try await tester.checkBuild(parameters: BuildParameters(configuration: "Debug", overrides: ["CCHROOT": tmpDir.join("cchroot").str]), runDestination: .macOS) { results in
                results.checkTaskExists(.matchRuleType("CompileAssetCatalogVariant"))
                results.checkRemark(.prefix("replaying cache hit"))
                results.checkNoErrors()
            }

            try await tester.checkBuild(runDestination: .macOS, buildCommand: BuildCommand.cleanBuildFolder(style: .regular), body: { _ in })

            try localFS.write(SRCROOT.join("Assets.xcassets/foo.txt"), contents: "Foo")

            try await tester.checkBuild(parameters: BuildParameters(configuration: "Debug", overrides: ["CCHROOT": tmpDir.join("cchroot").str]), runDestination: .macOS) { results in
                results.checkTaskExists(.matchRuleType("CompileAssetCatalogVariant"))
                results.checkRemark(.prefix("caching result"))
                results.checkNoErrors()
            }

            try await tester.checkBuild(runDestination: .macOS, buildCommand: BuildCommand.cleanBuildFolder(style: .regular), body: { _ in })

            try localFS.remove(SRCROOT.join("Assets.xcassets/foo.txt"))

            try await tester.checkBuild(parameters: BuildParameters(configuration: "Debug", overrides: ["CCHROOT": tmpDir.join("cchroot").str]), runDestination: .macOS) { results in
                results.checkTaskExists(.matchRuleType("CompileAssetCatalogVariant"))
                results.checkRemark(.prefix("replaying cache hit"))
                results.checkNoErrors()
            }
        }
    }

    @Test(.requireSDKs(.macOS), .requireHostOS(.macOS), arguments: [false, true])
    func sandboxDirectoryCleanup(preserveSandboxDirectory: Bool) async throws {
        try await withTemporaryDirectory { tmpDir in
            let sandboxRoot = tmpDir.join("sandbox")
            let testProject = TestProject(
                "aProject",
                sourceRoot: tmpDir,
                groupTree: TestGroup(
                    "SomeFiles",
                    children: [
                        TestFile("Assets.xcassets"),
                    ]),
                buildConfigurations: [
                    TestBuildConfiguration(
                        "Debug",
                        buildSettings: [
                            "SDKROOT": "macosx",
                            "CODE_SIGNING_ALLOWED": "NO",
                            "GENERATE_INFOPLIST_FILE": "YES",
                            "PRODUCT_NAME": "$(TARGET_NAME)",
                            "VERSIONING_SYSTEM": "apple-generic",
                            "DSTROOT": tmpDir.join("dstroot").str,
                            "ENABLE_GENERIC_TASK_CACHING": "YES",
                            "GENERIC_TASK_CACHE_ENABLE_DIAGNOSTIC_REMARKS": "YES",
                            "GENERIC_TASK_CACHE_PRESERVE_SANDBOX_DIR": preserveSandboxDirectory ? "YES" : "NO",
                            "TEMP_SANDBOX_DIR": sandboxRoot.str,
                        ]),
                ],
                targets: [
                    TestStandardTarget(
                        "FrameworkTarget",
                        type: .framework,
                        buildPhases: [
                            TestResourcesBuildPhase([
                                TestBuildFile("Assets.xcassets"),
                            ]),
                        ]
                    ),
                ])

            let core = try await getCore()
            let tester = try await BuildOperationTester(core, testProject, simulated: false)
            let SRCROOT = tester.workspace.projects[0].sourceRoot
            try await localFS.writeAssetCatalog(SRCROOT.join("Assets.xcassets"))

            try await tester.checkBuild(parameters: BuildParameters(configuration: "Debug", overrides: ["CCHROOT": tmpDir.join("cchroot").str]), runDestination: .macOS) { results in
                results.checkTaskExists(.matchRuleType("CompileAssetCatalogVariant"))
                results.checkRemark(.prefix("caching result"))
                if preserveSandboxDirectory {
                    results.checkRemark(.prefix("preserving sandbox directory: \(sandboxRoot.str)"))
                }
                results.checkNoWarnings()
                results.checkNoErrors()
            }

            let sandboxContents = try localFS.listdir(sandboxRoot)
            if preserveSandboxDirectory {
                #expect(!sandboxContents.isEmpty)
            } else {
                #expect(sandboxContents.isEmpty)
            }
        }
    }

    @Test(.requireSDKs(.macOS), .requireHostOS(.macOS))
    func repeatedReplay() async throws {
        try await withTemporaryDirectory { tmpDir in
            let testProject = TestProject(
                "aProject",
                sourceRoot: tmpDir,
                groupTree: TestGroup(
                    "SomeFiles",
                    children: [
                        TestFile("Assets.xcassets"),
                    ]),
                buildConfigurations: [
                    TestBuildConfiguration(
                        "Debug",
                        buildSettings: [
                            "SDKROOT": "macosx",
                            "CODE_SIGNING_ALLOWED": "NO",
                            "GENERATE_INFOPLIST_FILE": "YES",
                            "PRODUCT_NAME": "$(TARGET_NAME)",
                            "VERSIONING_SYSTEM": "apple-generic",
                            "DSTROOT": tmpDir.join("dstroot").str,
                            "ENABLE_GENERIC_TASK_CACHING": "YES",
                            "GENERIC_TASK_CACHE_ENABLE_DIAGNOSTIC_REMARKS": "YES",
                            "COMPILATION_CACHE_LIMIT_SIZE": "1"
                        ]),
                ],
                targets: [
                    TestStandardTarget(
                        "FrameworkTarget",
                        type: .framework,
                        buildPhases: [
                            TestResourcesBuildPhase([
                                TestBuildFile("Assets.xcassets"),
                            ]),
                        ]
                    ),
                ])

            let core = try await getCore()
            let tester = try await BuildOperationTester(core, testProject, simulated: false)
            let SRCROOT = tester.workspace.projects[0].sourceRoot
            try await localFS.writeAssetCatalog(SRCROOT.join("Assets.xcassets"))

            // Repeated replay of the task in incremental builds should successfully place outputs
            try await tester.checkBuild(parameters: BuildParameters(configuration: "Debug", overrides: ["CCHROOT": tmpDir.join("cchroot").str]), runDestination: .macOS) { results in
                results.checkTaskExists(.matchRuleType("CompileAssetCatalogVariant"))
                results.checkRemark(.prefix("caching result"))
                results.checkNoErrors()
            }

            try tester.fs.touch(SRCROOT.join("Assets.xcassets"))

            try await tester.checkBuild(parameters: BuildParameters(configuration: "Debug", overrides: ["CCHROOT": tmpDir.join("cchroot").str]), runDestination: .macOS) { results in
                results.checkTaskExists(.matchRuleType("CompileAssetCatalogVariant"))
                results.checkRemark(.prefix("replaying cache hit"))
                results.checkNoErrors()
            }

            try tester.fs.touch(SRCROOT.join("Assets.xcassets"))

            try await tester.checkBuild(parameters: BuildParameters(configuration: "Debug", overrides: ["CCHROOT": tmpDir.join("cchroot").str]), runDestination: .macOS) { results in
                results.checkTaskExists(.matchRuleType("CompileAssetCatalogVariant"))
                results.checkRemark(.prefix("replaying cache hit"))
                results.checkNoErrors()
            }
        }
    }

    @Test(.requireSDKs(.macOS), .requireHostOS(.macOS))
    func replayReplacesExistingOutputs() async throws {
        try await withTemporaryDirectory { tmpDir in
            let testProject = TestProject(
                "aProject",
                sourceRoot: tmpDir,
                groupTree: TestGroup(
                    "SomeFiles",
                    children: [
                        TestFile("Assets.xcassets"),
                    ]),
                buildConfigurations: [
                    TestBuildConfiguration(
                        "Debug",
                        buildSettings: [
                            "SDKROOT": "macosx",
                            "CODE_SIGNING_ALLOWED": "NO",
                            "GENERATE_INFOPLIST_FILE": "YES",
                            "PRODUCT_NAME": "$(TARGET_NAME)",
                            "VERSIONING_SYSTEM": "apple-generic",
                            "DSTROOT": tmpDir.join("dstroot").str,
                            "ENABLE_GENERIC_TASK_CACHING": "YES",
                            "GENERIC_TASK_CACHE_ENABLE_DIAGNOSTIC_REMARKS": "YES",
                        ]),
                ],
                targets: [
                    TestStandardTarget(
                        "FrameworkTarget",
                        type: .framework,
                        buildPhases: [
                            TestResourcesBuildPhase([
                                TestBuildFile("Assets.xcassets"),
                            ]),
                        ]
                    ),
                ])

            let core = try await getCore()
            let tester = try await BuildOperationTester(core, testProject, simulated: false)
            let SRCROOT = tester.workspace.projects[0].sourceRoot
            try await localFS.writeAssetCatalog(SRCROOT.join("Assets.xcassets"))

            var outputFiles: [Path] = []
            try await tester.checkBuild(parameters: BuildParameters(configuration: "Debug", overrides: ["CCHROOT": tmpDir.join("cchroot").str]), runDestination: .macOS) { results in
                outputFiles = results.getTasks(.matchRuleType("CompileAssetCatalogVariant")).flatMap { $0.outputPaths }.filter { $0.basename.hasPrefix("assetcatalog_generated_info.plist") }
                results.checkRemark(.prefix("caching result"))
                results.checkNoErrors()
            }
            #expect(!outputFiles.isEmpty)

            // Replace the outputs with symlinks to a file outside the build. Replaying the cached result must replace the symlinks rather than write through them.
            let victim = tmpDir.join("victim.txt")
            try localFS.write(victim, contents: "victim")
            for file in outputFiles {
                try localFS.remove(file)
                try localFS.symlink(file, target: victim)
            }

            try tester.fs.touch(SRCROOT.join("Assets.xcassets"))

            try await tester.checkBuild(parameters: BuildParameters(configuration: "Debug", overrides: ["CCHROOT": tmpDir.join("cchroot").str]), runDestination: .macOS) { results in
                results.checkTaskExists(.matchRuleType("CompileAssetCatalogVariant"))
                results.checkRemark(.prefix("replaying cache hit"))
                results.checkNoErrors()
            }

            #expect(try localFS.read(victim) == "victim")
            for file in outputFiles {
                #expect(!localFS.isSymlink(file))
                #expect(localFS.exists(file))
            }
        }
    }

    @Test(.requireSDKs(.iOS), .requireHostOS(.macOS))
    func cacheHitVerification() async throws {
        try await withTemporaryDirectory { tmpDir in
            let testProject = TestProject(
                "aProject",
                sourceRoot: tmpDir,
                groupTree: TestGroup(
                    "SomeFiles",
                    children: [
                        TestFile("Main.storyboard"),
                    ]),
                buildConfigurations: [
                    TestBuildConfiguration(
                        "Debug",
                        buildSettings: [
                            "SDKROOT": "iphoneos",
                            "CODE_SIGNING_ALLOWED": "NO",
                            "GENERATE_INFOPLIST_FILE": "YES",
                            "PRODUCT_NAME": "$(TARGET_NAME)",
                            "VERSIONING_SYSTEM": "apple-generic",
                            "DSTROOT": tmpDir.join("dstroot").str,
                            "ENABLE_GENERIC_TASK_CACHING": "YES",
                            "GENERIC_TASK_CACHE_ENABLE_DIAGNOSTIC_REMARKS": "YES",
                        ]),
                ],
                targets: [
                    TestStandardTarget(
                        "FrameworkTarget",
                        type: .framework,
                        buildPhases: [
                            TestResourcesBuildPhase([
                                TestBuildFile("Main.storyboard"),
                            ]),
                        ]
                    ),
                ])

            let core = try await getCore()
            let tester = try await BuildOperationTester(core, testProject, simulated: false)
            let SRCROOT = tester.workspace.projects[0].sourceRoot
            try await tester.fs.writeStoryboard(SRCROOT.join("Main.storyboard"), .iOS)

            try await tester.checkBuild(parameters: BuildParameters(configuration: "Debug", overrides: ["CCHROOT": tmpDir.join("cchroot").str]), runDestination: .macOS) { results in
                results.checkTaskExists(.matchRuleType("CompileStoryboard"))
                results.checkRemark(.prefix("caching result"))
                results.checkNoErrors()
            }

            try await tester.checkBuild(runDestination: .macOS, buildCommand: BuildCommand.cleanBuildFolder(style: .regular), body: { _ in })

            try await tester.checkBuild(parameters: BuildParameters(configuration: "Debug", overrides: ["CCHROOT": tmpDir.join("cchroot").str, "GENERIC_TASK_CACHE_VERIFY_CACHE_HITS": "YES"]), runDestination: .macOS) { results in
                results.checkTaskExists(.matchRuleType("CompileStoryboard"))
                results.checkRemark(.prefix("verifying cache hit"))
                results.checkRemark(.prefix("executing underlying task"))
                results.checkRemark(.prefix("verified cache hit"))
                #expect(!results.checkRemark(.prefix("replaying cache hit"), failIfNotFound: false))
                #expect(!results.checkRemark(.prefix("caching result"), failIfNotFound: false))
                results.checkNoErrors()
            }
        }
    }

    enum RelocatableTool: String, CaseIterable, CustomTestStringConvertible {
        case actool
        case ibtool
        case realitytool

        var testDescription: String { rawValue }

        var fileName: String {
            switch self {
            case .actool: "Assets.xcassets"
            case .ibtool: "Main.storyboard"
            case .realitytool: "Reality.rkassets"
            }
        }

        var ruleType: String {
            switch self {
            case .actool: "CompileAssetCatalogVariant"
            case .ibtool: "CompileStoryboard"
            case .realitytool: "RealityAssetsCompile"
            }
        }

        var sdkRoot: String {
            switch self {
            case .actool, .realitytool: "macosx"
            case .ibtool: "iphoneos"
            }
        }

        func writeInput(at path: Path, fs: any FSProxy) async throws {
            switch self {
            case .actool: try await fs.writeAssetCatalog(path)
            case .ibtool: try await fs.writeStoryboard(path, .iOS)
            case .realitytool: try fs.createDirectory(path, recursive: true)
            }
        }
    }

    @Test(.requireSDKs(.macOS, .iOS), .requireHostOS(.macOS), arguments: RelocatableTool.allCases)
    func cacheHitsAreRelocatable(tool: RelocatableTool) async throws {
        try await withTemporaryDirectory { tmpDir in
            let cchroot = tmpDir.join("cchroot")

            func makeTester(_ checkoutName: String) async throws -> BuildOperationTester {
                let checkoutRoot = tmpDir.join(checkoutName)
                let testProject = TestProject(
                    "aProject",
                    sourceRoot: checkoutRoot,
                    groupTree: TestGroup(
                        "SomeFiles",
                        children: [
                            TestFile(tool.fileName),
                        ]),
                    buildConfigurations: [
                        TestBuildConfiguration(
                            "Debug",
                            buildSettings: [
                                "SDKROOT": tool.sdkRoot,
                                "CODE_SIGNING_ALLOWED": "NO",
                                "GENERATE_INFOPLIST_FILE": "YES",
                                "PRODUCT_NAME": "$(TARGET_NAME)",
                                "VERSIONING_SYSTEM": "apple-generic",
                                "DSTROOT": checkoutRoot.join("dstroot").str,
                                "ENABLE_GENERIC_TASK_CACHING": "YES",
                                "GENERIC_TASK_CACHE_ENABLE_DIAGNOSTIC_REMARKS": "YES",
                            ]),
                    ],
                    targets: [
                        TestStandardTarget(
                            "FrameworkTarget",
                            type: .framework,
                            buildPhases: [
                                TestResourcesBuildPhase([
                                    TestBuildFile(tool.fileName),
                                ]),
                            ]
                        ),
                    ])
                let tester = try await BuildOperationTester(getCore(), testProject, simulated: false)
                try await tool.writeInput(at: tester.workspace.projects[0].sourceRoot.join(tool.fileName), fs: localFS)
                return tester
            }

            let firstTester = try await makeTester("checkout1")
            try await firstTester.checkBuild(parameters: BuildParameters(configuration: "Debug", overrides: ["CCHROOT": cchroot.str]), runDestination: .macOS) { results in
                results.checkTaskExists(.matchRuleType(tool.ruleType))
                results.checkRemark(.prefix("caching result"))
                results.checkNoErrors()
            }

            let secondTester = try await makeTester("checkout2")
            var replayedOutputs: [Path] = []
            try await secondTester.checkBuild(parameters: BuildParameters(configuration: "Debug", overrides: ["CCHROOT": cchroot.str]), runDestination: .macOS) { results in
                replayedOutputs = results.getTasks(.matchRuleType(tool.ruleType)).flatMap { $0.outputPaths }
                results.checkRemark(.prefix("replaying cache hit"))
                #expect(!results.checkRemark(.prefix("caching result"), failIfNotFound: false))
                results.checkNoErrors()
            }

            #expect(!replayedOutputs.isEmpty)
            for output in replayedOutputs {
                #expect(tmpDir.join("checkout2").isAncestor(of: output))
                #expect(localFS.exists(output))
            }
        }
    }

    private func realityAssetsTester(checkoutRoot: Path, extraSettings: [String: String] = [:], createAssets: (Path) throws -> Void) async throws -> BuildOperationTester {
        let testProject = TestProject(
            "aProject",
            sourceRoot: checkoutRoot,
            groupTree: TestGroup(
                "SomeFiles",
                children: [
                    TestFile("Reality.rkassets"),
                ]),
            buildConfigurations: [
                TestBuildConfiguration(
                    "Debug",
                    buildSettings: [
                        "SDKROOT": "macosx",
                        "CODE_SIGNING_ALLOWED": "NO",
                        "GENERATE_INFOPLIST_FILE": "YES",
                        "PRODUCT_NAME": "$(TARGET_NAME)",
                        "VERSIONING_SYSTEM": "apple-generic",
                        "DSTROOT": checkoutRoot.join("dstroot").str,
                        "ENABLE_GENERIC_TASK_CACHING": "YES",
                        "GENERIC_TASK_CACHE_ENABLE_DIAGNOSTIC_REMARKS": "YES",
                    ].merging(extraSettings, uniquingKeysWith: { $1 })),
            ],
            targets: [
                TestStandardTarget(
                    "FrameworkTarget",
                    type: .framework,
                    buildPhases: [
                        TestResourcesBuildPhase([
                            TestBuildFile("Reality.rkassets"),
                        ]),
                    ]
                ),
            ])
        let tester = try await BuildOperationTester(getCore(), testProject, simulated: false)
        let sourceRoot = tester.workspace.projects[0].sourceRoot
        try localFS.createDirectory(sourceRoot, recursive: true)
        try createAssets(sourceRoot.join("Reality.rkassets"))
        return tester
    }

    @Test(.requireSDKs(.macOS), .requireHostOS(.macOS))
    func symlinksWithinTheInputAreCached() async throws {
        try await withTemporaryDirectory { tmpDir in
            let sandboxRoot = tmpDir.join("sandbox")
            let parameters = BuildParameters(configuration: "Debug", overrides: ["CCHROOT": tmpDir.join("cchroot").str])

            func makeTester(_ checkoutName: String, extraSettings: [String: String] = [:]) async throws -> BuildOperationTester {
                try await realityAssetsTester(checkoutRoot: tmpDir.join(checkoutName), extraSettings: extraSettings) { assets in
                    try localFS.createDirectory(assets.join("Inner/Nested"), recursive: true)
                    try localFS.write(assets.join("Inner/inner.txt"), contents: "inner")
                    try localFS.symlink(assets.join("relative.txt"), target: Path("Inner/inner.txt"))
                    try localFS.symlink(assets.join("NestedLink"), target: Path("Inner/Nested"))
                    try localFS.symlink(assets.join("through-link.txt"), target: Path("NestedLink/../../Inner/inner.txt"))
                }
            }

            let firstTester = try await makeTester("checkout1", extraSettings: [
                "GENERIC_TASK_CACHE_PRESERVE_SANDBOX_DIR": "YES",
                "TEMP_SANDBOX_DIR": sandboxRoot.str,
            ])
            try await firstTester.checkBuild(parameters: parameters, runDestination: .macOS) { results in
                results.checkRemark(.prefix("caching result"))
                #expect(!results.checkRemark(.prefix("not caching task"), failIfNotFound: false))
                results.checkNoErrors()
            }

            let sandboxes = try localFS.traverse(sandboxRoot) { $0.basename == "inputs" ? $0.dirname : nil }
            try #require(sandboxes.count == 1)
            let assets = sandboxes[0].join("inputs/0/Reality.rkassets")
            #expect(try localFS.readlink(assets.join("relative.txt")) == Path("Inner/inner.txt"))
            #expect(try localFS.readlink(assets.join("through-link.txt")) == Path("NestedLink/../../Inner/inner.txt"))
            #expect(try localFS.read(assets.join("through-link.txt")) == "inner")

            let secondTester = try await makeTester("checkout2")
            try await secondTester.checkBuild(parameters: parameters, runDestination: .macOS) { results in
                results.checkRemark(.prefix("replaying cache hit"))
                #expect(!results.checkRemark(.prefix("caching result"), failIfNotFound: false))
                results.checkNoErrors()
            }
        }
    }

    enum UncacheableSymlink: String, CaseIterable, CustomTestStringConvertible {
        case absoluteWithinInput
        case absoluteOutsideInput
        case relativeOutsideInput
        case parentDirectory
        case symlinkedInput

        var testDescription: String { rawValue }
    }

    @Test(.requireSDKs(.macOS), .requireHostOS(.macOS), arguments: UncacheableSymlink.allCases)
    func symlinksResolvingOutsideTheInputRunUncached(_ kind: UncacheableSymlink) async throws {
        try await withTemporaryDirectory { tmpDir in
            let shared = tmpDir.join("checkout/Shared")
            try localFS.createDirectory(shared, recursive: true)
            try localFS.write(shared.join("data.txt"), contents: "shared")

            let tester = try await realityAssetsTester(checkoutRoot: tmpDir.join("checkout")) { assets in
                switch kind {
                case .absoluteWithinInput:
                    try localFS.createDirectory(assets)
                    try localFS.write(assets.join("data.txt"), contents: "data")
                    try localFS.symlink(assets.join("link.txt"), target: assets.join("data.txt"))
                case .absoluteOutsideInput:
                    try localFS.createDirectory(assets)
                    try localFS.symlink(assets.join("data.txt"), target: shared.join("data.txt"))
                case .relativeOutsideInput:
                    try localFS.createDirectory(assets)
                    try localFS.symlink(assets.join("data.txt"), target: Path("../Shared/data.txt"))
                case .parentDirectory:
                    try localFS.createDirectory(assets)
                    try localFS.symlink(assets.join("parent"), target: Path(".."))
                case .symlinkedInput:
                    // realitytool checks the extension of the resolved input.
                    try localFS.createDirectory(shared.join("Real.rkassets"))
                    try localFS.symlink(assets, target: Path("Shared/Real.rkassets"))
                }
            }

            var outputs: [Path] = []
            try await tester.checkBuild(parameters: BuildParameters(configuration: "Debug", overrides: ["CCHROOT": tmpDir.join("cchroot").str]), runDestination: .macOS) { results in
                outputs = results.getTasks(.matchRuleType("RealityAssetsCompile")).flatMap { $0.outputPaths }
                results.checkRemark(.contains("not caching task: symlink"))
                #expect(!results.checkRemark(.prefix("caching result"), failIfNotFound: false))
                #expect(!results.checkRemark(.prefix("executing underlying task"), failIfNotFound: false))
                results.checkNoErrors()
            }

            #expect(!outputs.isEmpty)
            for output in outputs {
                #expect(localFS.exists(output))
            }
        }
    }
}
