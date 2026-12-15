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
}
