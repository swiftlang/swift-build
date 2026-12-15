//===----------------------------------------------------------------------===//
//
// This source file is part of the Swift open source project
//
// Copyright (c) 2025-2026 Apple Inc. and the Swift project authors
// Licensed under Apache License v2.0 with Runtime Library Exception
//
// See http://swift.org/LICENSE.txt for license information
// See http://swift.org/CONTRIBUTORS.txt for the list of Swift project authors
//
//===----------------------------------------------------------------------===//

import Testing

import SWBCore
import class SWBMacro.MacroEvaluationScope
import struct SWBProtocol.ArenaInfo
import SWBTestSupport
@_spi(Testing) import SWBUtil

import SWBTaskConstruction
import Foundation

/// Task construction tests related to Swift compilation.
@Suite
fileprivate struct SwiftTaskConstructionTests: CoreBasedTests {
    /// The Swift explicit modules planning and jobs are driven by files in the SDK, but the SDK's files are filtered out of their dependencies and their command lines don't change when an SDK is updated in place. They carry a signature of the SDK's metadata files so updating the SDK reruns them.
    @Test(.requireSDKs(.macOS))
    func explicitModulesPlanningCarriesSDKInputsSignature() async throws {
        let testProject = try await TestProject(
            "aProject",
            groupTree: TestGroup("SomeFiles", children: [TestFile("main.swift")]),
            buildConfigurations: [
                TestBuildConfiguration(
                    "Debug",
                    buildSettings: [
                        "PRODUCT_NAME": "$(TARGET_NAME)",
                        "SWIFT_EXEC": try await swiftCompilerPath.str,
                        "SWIFT_VERSION": try await swiftVersion,
                        "SWIFT_ENABLE_EXPLICIT_MODULES": "YES",
                    ]),
            ],
            targets: [
                TestStandardTarget("Tool", type: .commandLineTool, buildPhases: [TestSourcesBuildPhase(["main.swift"])])
            ])

        let core = try await getCore()
        let sdk = try #require(core.sdkRegistry.lookup("macosx"))
        let expected = sdk.inputsSignature
        let tester = try TaskConstructionTester(core, testProject)
        try await tester.checkBuild(runDestination: .macOS) { results in
            try results.checkTask(.matchRuleType("SwiftDriver Compilation")) { task in
                let payload = try #require((task.execTask.payload as? SwiftTaskPayload)?.driverPayload)
                #expect(!expected.isEmpty)
                #expect(payload.sdkInputsSignature == expected)
                // The signature is part of the task's signature, so that the planning reruns when it changes.
                #expect(task.execTask.additionalSignatureData.contains("SDK:\(expected)"))
            }
        }
    }

    @Test(.requireSDKs(.macOS))
    func swiftInBundleResourcesPhase() async throws {
        let testProject = try await TestProject(
            "aProject",
            groupTree: TestGroup(
                "SomeFiles",
                children: [
                    TestFile("main.swift")
                ]
            ),
            buildConfigurations: [
                TestBuildConfiguration(
                    "Debug",
                    buildSettings: [
                        "GENERATE_INFOPLIST_FILE": "YES",
                        "PRODUCT_NAME": "$(TARGET_NAME)",
                        "CURRENT_PROJECT_VERSION": "3.1",
                        "SWIFT_VERSION": swiftVersion,
                    ]
                )
            ],
            targets: [
                TestStandardTarget(
                    "AppTarget",
                    type: .application,
                    buildConfigurations: [
                        TestBuildConfiguration(
                            "Debug"
                        )
                    ],
                    buildPhases: [
                        TestResourcesBuildPhase([
                            "main.swift"
                        ])
                    ]
                )
            ]
        )

        let tester = try await TaskConstructionTester(getCore(), testProject)
        let SRCROOT = tester.workspace.projects[0].sourceRoot.str
        await tester.checkBuild(runDestination: .macOS) { results in
            results.checkWarning(StringPattern(stringLiteral: "The Swift file \"\(SRCROOT)/main.swift\" cannot be processed by a Copy Bundle Resources build phase (in target 'AppTarget' from project 'aProject')"))
        }
    }

    @Test(.requireSDKs(.macOS), .requireXcode26())
    func swiftAppBasics_preSwiftOS() async throws {
        try await _testSwiftAppBasics(deploymentTargetVersion: "10.14.0", shouldEmitSwiftRPath: true, shouldFilterSwiftLibs: false, shouldBackDeploySwiftConcurrency: true, shouldBackDeploySwiftSpan: true)
    }

    @Test(.requireSDKs(.macOS), .requireXcode26())
    func swiftAppBasics_postSwiftOS() async throws {
        try await _testSwiftAppBasics(deploymentTargetVersion: "12.0", shouldEmitSwiftRPath: true, shouldFilterSwiftLibs: true, shouldBackDeploySwiftConcurrency: false, shouldBackDeploySwiftSpan: true, missingSpanCompatibilitySuppressesRPath: true)
    }

    @Test(.requireSDKs(.macOS), .requireXcode26())
    func swiftAppBasics_postSwiftSpan() async throws {
        try await _testSwiftAppBasics(deploymentTargetVersion: "26.0", shouldEmitSwiftRPath: false, shouldFilterSwiftLibs: true, shouldBackDeploySwiftConcurrency: false, shouldBackDeploySwiftSpan: false)
    }

    @Test(.requireSDKs(.macOS), .requireXcode26())
    func swiftAppBasics_preSwiftOSDeploymentTarget_postSwiftOSTargetDevice() async throws {
        try await _testSwiftAppBasics(deploymentTargetVersion: "10.14.0", targetDeviceOSVersion: "11.0", targetDevicePlatformName: "macosx", shouldEmitSwiftRPath: true, shouldFilterSwiftLibs: true, shouldBackDeploySwiftConcurrency: true, shouldBackDeploySwiftSpan: true)
    }

    @Test(.requireSDKs(.macOS), .requireXcode26())
    func swiftAppBasics_preSwiftOSDeploymentTarget_postSwiftOSTargetDevice_mixedPlatform() async throws {
        try await _testSwiftAppBasics(deploymentTargetVersion: "10.14.0", targetDeviceOSVersion: "14.0", targetDevicePlatformName: "iphoneos", shouldEmitSwiftRPath: true, shouldFilterSwiftLibs: false, shouldBackDeploySwiftConcurrency: true, shouldBackDeploySwiftSpan: true)
    }

    @Test(.requireSDKs(.macOS), .requireXcode26())
    func swiftAppBasics_postSwiftOSDeploymentTarget_preSwiftConcurrencySupportedNatively() async throws {
        try await _testSwiftAppBasics(deploymentTargetVersion: "11.0", shouldEmitSwiftRPath: true, shouldFilterSwiftLibs: true, shouldBackDeploySwiftConcurrency: true, shouldBackDeploySwiftSpan: true)
    }

    @Test(.requireSDKs(.macOS), .requireXcode26(), .userDefaults(["AllowRuntimeSearchPathAdditionForSwiftConcurrency": "0"]))
    func swiftAppBasics_postSwiftOSDeploymentTarget_preSwiftConcurrencySupportedNatively_DisallowRpathInjection() async throws {
        try await _testSwiftAppBasics(deploymentTargetVersion: "11.0", shouldEmitSwiftRPath:true, shouldFilterSwiftLibs: true, shouldBackDeploySwiftConcurrency: true, shouldBackDeploySwiftSpan: true,
        missingSpanCompatibilitySuppressesRPath: true)
    }

    func _testSwiftAppBasics(deploymentTargetVersion: String, targetDeviceOSVersion: String? = nil, targetDevicePlatformName: String? = nil, toolchain toolchainIdentifier: String = "default", shouldEmitSwiftRPath: Bool, shouldFilterSwiftLibs: Bool, shouldBackDeploySwiftConcurrency: Bool, shouldBackDeploySwiftSpan: Bool,
        missingSpanCompatibilitySuppressesRPath: Bool = false) async throws {
        let swiftCompilerPath = try await self.swiftCompilerPath
        let swiftVersion = try await self.swiftVersion
        let swiftFeatures = try await self.swiftFeatures

        // Test the basics of task construction for an app.
        let testProject = try await TestProject(
            "aProject",
            groupTree: TestGroup(
                "SomeFiles",
                children: [
                    TestFile("main.swift"),
                    TestFile("foo.swift"),
                    TestFile("bar.swift"),
                    TestFile("baz.fake-swift"),
                ]),
            buildConfigurations: [
                TestBuildConfiguration(
                    "Debug",
                    buildSettings: [
                        "GENERATE_INFOPLIST_FILE": "YES",
                        "CODE_SIGN_IDENTITY": "",
                        "PRODUCT_NAME": "$(TARGET_NAME)",
                        "GCC_GENERATE_DEBUGGING_SYMBOLS": "NO",
                        "CURRENT_PROJECT_VERSION": "3.1",
                        "SWIFT_EXEC": swiftCompilerPath.str,
                        "SWIFT_VERSION": swiftVersion,
                        "MACOSX_DEPLOYMENT_TARGET": deploymentTargetVersion,
                        "SWIFT_EMIT_MODULE_INTERFACE": "YES",
                        "SWIFT_ENABLE_EXPLICIT_MODULES": "YES",
                        "SWIFT_INCLUDE_PATHS": "/tmp/include",
                        "SWIFT_SYSTEM_INCLUDE_PATHS": "/tmp/system/include",
                        "TAPI_EXEC": tapiToolPath.str,
                        "__DIAGNOSE_INVALID_DEPLOYMENT_TARGET_AS_ERROR": "NO",
                    ])],
            targets: [
                TestStandardTarget(
                    "AppTarget",
                    type: .application,
                    buildConfigurations: [
                        TestBuildConfiguration("Debug",
                                               buildSettings: [
                                                "VERSIONING_SYSTEM": "apple-generic",
                                               ]),
                    ],
                    buildPhases: [
                        TestSourcesBuildPhase([
                            "main.swift",
                            "foo.swift",
                            "baz.fake-swift",
                        ]),
                        TestFrameworksBuildPhase([
                            "FwkTarget.framework"])
                    ],
                    buildRules: [TestBuildRule(filePattern: "*/*.fake-swift", script: "echo \"make some swift stuff\"", outputs: [
                        "$(DERIVED_FILES_DIR)/$(INPUT_FILE_BASE).swift"
                    ])],
                    dependencies: ["FwkTarget"]),
                TestStandardTarget(
                    "FwkTarget",
                    type: .framework,
                    buildPhases: [
                        TestSourcesBuildPhase([
                            "bar.swift"])],
                    dependencies: ["MockTarget"]),
                // This target is a mock to ensure we still generate a VFS, even if we wouldn't for the "key" target.
                TestAggregateTarget("MockTarget"),
            ])
        let core = try await getCore()
        let tester = try TaskConstructionTester(core, testProject)
        let SRCROOT = tester.workspace.projects[0].sourceRoot.str
        let MACOSX_DEPLOYMENT_TARGET = deploymentTargetVersion

        // Create a fake codesign_allocate tool so it can be found in the executable search paths.
        let fs = PseudoFS()
        try await fs.writeFileContents(swiftCompilerPath) { $0 <<< "binary" }
        try await fs.writeFileContents(core.developerPath.path.join("Toolchains/XcodeDefault.xctoolchain/usr/bin/codesign_allocate")) { $0 <<< "binary" }

        // NOTE: The toolchain cannot be set normally and must be passed in as an override.
        var overrides = ["TOOLCHAINS": toolchainIdentifier]
        overrides["TARGET_DEVICE_OS_VERSION"] = targetDeviceOSVersion
        overrides["TARGET_DEVICE_PLATFORM_NAME"] = targetDevicePlatformName
        let parameters = BuildParameters(configuration: "Debug", overrides: overrides)
        let defaultToolchain = try #require(core.toolchainRegistry.defaultToolchain)
        let effectiveToolchain = core.toolchainRegistry.lookup(toolchainIdentifier) ?? defaultToolchain

        // Disable the expectation that we'll have the Swift rpath if we're testing with a version that
        // predates the inclusion of the Span back-deployment library.
        // NOTE: This should be removed when CI moves forward to Xcode 26 everywhere.
        let predatesCompatibilitySpan = core.xcodeProductBuildVersion <= (try! ProductBuildVersion("17A1"))
        let shouldEmitSwiftRPath = shouldEmitSwiftRPath && !(predatesCompatibilitySpan && missingSpanCompatibilitySuppressesRPath)

        // Check the debug build.
        await tester.checkBuild(parameters, runDestination: .macOS, fs: fs) { results in
            results.checkTarget("AppTarget") { target in
                // There should be a WriteAuxiliaryFile task to create the versioning file.
                results.checkWriteAuxiliaryFileTask(.matchTarget(target), .matchRule(["WriteAuxiliaryFile", "\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/DerivedSources/AppTarget_vers.c"])) { task, contents in
                    task.checkInputs([
                        .namePattern(.and(.prefix("target-"), .suffix("-immediate")))])
                    task.checkOutputs([
                        .path("\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/DerivedSources/AppTarget_vers.c")])

                    #expect(contents == " extern const unsigned char AppTargetVersionString[];\n extern const double AppTargetVersionNumber;\n\n const unsigned char AppTargetVersionString[] __attribute__ ((used)) = \"@(#)PROGRAM:AppTarget  PROJECT:aProject-3.1\" \"\\n\";\n const double AppTargetVersionNumber __attribute__ ((used)) = (double)3.1;\n")
                }

                // There should be one RuleScriptExecution task.
                results.checkTask(.matchTarget(target), .matchRuleType("RuleScriptExecution")) { task in
                    task.checkRuleInfo(["RuleScriptExecution", "\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/DerivedSources/baz.swift", "\(SRCROOT)/baz.fake-swift", "normal", results.runDestinationTargetArchitecture])
                    task.checkCommandLine(["/bin/sh", "-c", "echo \"make some swift stuff\""])
                    task.checkInputs([
                        .path("\(SRCROOT)/baz.fake-swift"),
                        .namePattern(.and(.prefix("target-"), .suffix("Producer"))),
                        .namePattern(.prefix("target-")),
                        .name("WorkspaceHeaderMapVFSFilesWritten")
                    ])
                    task.checkOutputs([
                        .path("\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/DerivedSources/baz.swift")
                    ])
                }

                results.checkTask(.matchTarget(target), .matchRuleType("SwiftDriver Compilation")) { task in
                    task.checkRuleInfo(["SwiftDriver Compilation", target.target.name, "normal", results.runDestinationTargetArchitecture, "com.apple.xcode.tools.swift.compiler"])
                    if LibSwiftDriver.supportsDriverFlag(spelled: "-Isystem") && swiftFeatures.has(.Isystem) {
                        task.checkCommandLineContains([swiftCompilerPath.str, "-module-name", "AppTarget", "-O", "@\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/Objects-normal/\(results.runDestinationTargetArchitecture)/AppTarget.SwiftFileList", "-sdk", core.loadSDK(.macOS).path.str, "-target", "\(results.runDestinationTargetArchitecture)-apple-macos\(MACOSX_DEPLOYMENT_TARGET)", /* options from the xcspec which sometimes change appear here */ "-swift-version", swiftVersion, "-I", "\(SRCROOT)/build/Debug", "-I", "/tmp/include", "-Isystem", "/tmp/system/include", "-F", "\(SRCROOT)/build/Debug", "-c", "-j\(compilerParallelismLevel)", "-incremental", "-output-file-map", "\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/Objects-normal/\(results.runDestinationTargetArchitecture)/AppTarget-OutputFileMap.json", "-emit-dependencies", "-emit-module", "-emit-module-path", "\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/Objects-normal/\(results.runDestinationTargetArchitecture)/AppTarget.swiftmodule", "-serialize-diagnostics", "-Xcc", "-iquote", "-Xcc", "\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/AppTarget-generated-files.hmap", "-Xcc", "-I\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/AppTarget-own-target-headers.hmap", "-Xcc", "-I\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/AppTarget-all-target-headers.hmap", "-Xcc", "-iquote", "-Xcc", "\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/AppTarget-project-headers.hmap", "-Xcc", "-I\(SRCROOT)/build/Debug/include", "-Xcc", "-I\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/DerivedSources-normal/\(results.runDestinationTargetArchitecture)", "-Xcc", "-I\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/DerivedSources", "-emit-objc-header", "-emit-objc-header-path", "\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/Objects-normal/\(results.runDestinationTargetArchitecture)/AppTarget-Swift.h", "-working-directory", SRCROOT])
                    } else {
                        task.checkCommandLineContains([swiftCompilerPath.str, "-module-name", "AppTarget", "-O", "@\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/Objects-normal/\(results.runDestinationTargetArchitecture)/AppTarget.SwiftFileList", "-sdk", core.loadSDK(.macOS).path.str, "-target", "\(results.runDestinationTargetArchitecture)-apple-macos\(MACOSX_DEPLOYMENT_TARGET)", /* options from the xcspec which sometimes change appear here */ "-swift-version", swiftVersion, "-I", "\(SRCROOT)/build/Debug", "-I", "/tmp/include", "-I", "/tmp/system/include", "-F", "\(SRCROOT)/build/Debug", "-c", "-j\(compilerParallelismLevel)", "-incremental", "-output-file-map", "\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/Objects-normal/\(results.runDestinationTargetArchitecture)/AppTarget-OutputFileMap.json", "-emit-dependencies", "-emit-module", "-emit-module-path", "\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/Objects-normal/\(results.runDestinationTargetArchitecture)/AppTarget.swiftmodule", "-serialize-diagnostics", "-Xcc", "-iquote", "-Xcc", "\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/AppTarget-generated-files.hmap", "-Xcc", "-I\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/AppTarget-own-target-headers.hmap", "-Xcc", "-I\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/AppTarget-all-target-headers.hmap", "-Xcc", "-iquote", "-Xcc", "\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/AppTarget-project-headers.hmap", "-Xcc", "-I\(SRCROOT)/build/Debug/include", "-Xcc", "-I\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/DerivedSources-normal/\(results.runDestinationTargetArchitecture)", "-Xcc", "-I\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/DerivedSources", "-emit-objc-header", "-emit-objc-header-path", "\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/Objects-normal/\(results.runDestinationTargetArchitecture)/AppTarget-Swift.h", "-working-directory", SRCROOT])
                    }

                    task.checkInputs([
                        .path("\(SRCROOT)/main.swift"),
                        .path("\(SRCROOT)/foo.swift"),
                        .path("\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/DerivedSources/baz.swift"),
                        .path("\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/Objects-normal/\(results.runDestinationTargetArchitecture)/AppTarget.SwiftFileList"),
                        .path("\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/Objects-normal/\(results.runDestinationTargetArchitecture)/AppTarget-OutputFileMap.json"),
                        .path("\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/Objects-normal/\(results.runDestinationTargetArchitecture)/AppTarget_const_extract_protocols.json"),
                        .namePattern(.suffix(".hmap")),
                        .namePattern(.suffix(".hmap")),
                        .namePattern(.suffix(".hmap")),
                        .namePattern(.suffix(".hmap")),
                        .namePattern(.suffix("generated-headers")),
                        .namePattern(.suffix("copy-headers-completion")),
                        .namePattern(.and(.prefix("target-"), .suffix("Producer"))),
                        .namePattern(.prefix("target-")),
                        .name("WorkspaceHeaderMapVFSFilesWritten")
                    ])

                    task.checkOutputs([
                        .path("\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/Objects-normal/\(results.runDestinationTargetArchitecture)/AppTarget Swift Compilation Finished"),
                        .path("\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/Objects-normal/\(results.runDestinationTargetArchitecture)/main.o"),
                        .path("\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/Objects-normal/\(results.runDestinationTargetArchitecture)/foo.o"),
                        .path("\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/Objects-normal/\(results.runDestinationTargetArchitecture)/baz.o"),
                        .path("\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/Objects-normal/\(results.runDestinationTargetArchitecture)/main.swiftconstvalues"),
                        .path("\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/Objects-normal/\(results.runDestinationTargetArchitecture)/foo.swiftconstvalues"),
                        .path("\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/Objects-normal/\(results.runDestinationTargetArchitecture)/baz.swiftconstvalues"),
                    ])
                }

                results.checkTask(.matchTarget(target), .matchRuleType("SwiftDriver Compilation Requirements")) { task in
                    task.checkRuleInfo(["SwiftDriver Compilation Requirements", target.target.name, "normal", results.runDestinationTargetArchitecture, "com.apple.xcode.tools.swift.compiler"])
                    if LibSwiftDriver.supportsDriverFlag(spelled: "-Isystem") && swiftFeatures.has(.Isystem) {
                        task.checkCommandLineContains([swiftCompilerPath.str, "-module-name", "AppTarget", "-O", "@\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/Objects-normal/\(results.runDestinationTargetArchitecture)/AppTarget.SwiftFileList", "-sdk", core.loadSDK(.macOS).path.str, "-target", "\(results.runDestinationTargetArchitecture)-apple-macos\(MACOSX_DEPLOYMENT_TARGET)", /* options from the xcspec which sometimes change appear here */ "-swift-version", swiftVersion, "-I", "\(SRCROOT)/build/Debug", "-I", "/tmp/include", "-Isystem", "/tmp/system/include", "-F", "\(SRCROOT)/build/Debug", "-c", "-j\(compilerParallelismLevel)", "-incremental", "-output-file-map", "\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/Objects-normal/\(results.runDestinationTargetArchitecture)/AppTarget-OutputFileMap.json", "-emit-dependencies", "-emit-module", "-emit-module-path", "\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/Objects-normal/\(results.runDestinationTargetArchitecture)/AppTarget.swiftmodule", "-serialize-diagnostics", "-Xcc", "-iquote", "-Xcc", "\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/AppTarget-generated-files.hmap", "-Xcc", "-I\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/AppTarget-own-target-headers.hmap", "-Xcc", "-I\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/AppTarget-all-target-headers.hmap", "-Xcc", "-iquote", "-Xcc", "\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/AppTarget-project-headers.hmap", "-Xcc", "-I\(SRCROOT)/build/Debug/include", "-Xcc", "-I\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/DerivedSources-normal/\(results.runDestinationTargetArchitecture)", "-Xcc", "-I\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/DerivedSources", "-emit-objc-header", "-emit-objc-header-path", "\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/Objects-normal/\(results.runDestinationTargetArchitecture)/AppTarget-Swift.h", "-working-directory", SRCROOT])
                    } else {
                        task.checkCommandLineContains([swiftCompilerPath.str, "-module-name", "AppTarget", "-O", "@\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/Objects-normal/\(results.runDestinationTargetArchitecture)/AppTarget.SwiftFileList", "-sdk", core.loadSDK(.macOS).path.str, "-target", "\(results.runDestinationTargetArchitecture)-apple-macos\(MACOSX_DEPLOYMENT_TARGET)", /* options from the xcspec which sometimes change appear here */ "-swift-version", swiftVersion, "-I", "\(SRCROOT)/build/Debug", "-I", "/tmp/include", "-I", "/tmp/system/include", "-F", "\(SRCROOT)/build/Debug", "-c", "-j\(compilerParallelismLevel)", "-incremental", "-output-file-map", "\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/Objects-normal/\(results.runDestinationTargetArchitecture)/AppTarget-OutputFileMap.json", "-emit-dependencies", "-emit-module", "-emit-module-path", "\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/Objects-normal/\(results.runDestinationTargetArchitecture)/AppTarget.swiftmodule", "-serialize-diagnostics", "-Xcc", "-iquote", "-Xcc", "\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/AppTarget-generated-files.hmap", "-Xcc", "-I\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/AppTarget-own-target-headers.hmap", "-Xcc", "-I\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/AppTarget-all-target-headers.hmap", "-Xcc", "-iquote", "-Xcc", "\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/AppTarget-project-headers.hmap", "-Xcc", "-I\(SRCROOT)/build/Debug/include", "-Xcc", "-I\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/DerivedSources-normal/\(results.runDestinationTargetArchitecture)", "-Xcc", "-I\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/DerivedSources", "-emit-objc-header", "-emit-objc-header-path", "\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/Objects-normal/\(results.runDestinationTargetArchitecture)/AppTarget-Swift.h", "-working-directory", SRCROOT])
                    }

                    task.checkInputs([
                        .path("\(SRCROOT)/main.swift"),
                        .path("\(SRCROOT)/foo.swift"),
                        .path("\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/DerivedSources/baz.swift"),
                        .path("\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/Objects-normal/\(results.runDestinationTargetArchitecture)/AppTarget.SwiftFileList"),
                        .path("\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/Objects-normal/\(results.runDestinationTargetArchitecture)/AppTarget-OutputFileMap.json"),
                        .path("\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/Objects-normal/\(results.runDestinationTargetArchitecture)/AppTarget_const_extract_protocols.json"),
                        .namePattern(.suffix(".hmap")),
                        .namePattern(.suffix(".hmap")),
                        .namePattern(.suffix(".hmap")),
                        .namePattern(.suffix(".hmap")),
                        .namePattern(.suffix("copy-headers-completion")),
                        .namePattern(.and(.prefix("target-"), .suffix("Producer"))),
                        .namePattern(.prefix("target-")),
                        .name("WorkspaceHeaderMapVFSFilesWritten")
                    ])

                    if swiftFeatures.has(.debugInfoExplicitDependency) {
                        task.checkOutputs([
                            .path("\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/Objects-normal/\(results.runDestinationTargetArchitecture)/AppTarget Swift Compilation Requirements Finished"),
                            .path("\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/Objects-normal/\(results.runDestinationTargetArchitecture)/AppTarget.swiftmodule"),
                            .path("\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/Objects-normal/\(results.runDestinationTargetArchitecture)/AppTarget-dependency-scan.dia"),
                            .path("\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/Objects-normal/\(results.runDestinationTargetArchitecture)/AppTarget.swiftsourceinfo"),
                            .path("\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/Objects-normal/\(results.runDestinationTargetArchitecture)/AppTarget.abi.json"),
                            .path("\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/Objects-normal/\(results.runDestinationTargetArchitecture)/AppTarget.swiftinterface"),
                            .path("\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/Objects-normal/\(results.runDestinationTargetArchitecture)/AppTarget.private.swiftinterface"),
                            .path("\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/Objects-normal/\(results.runDestinationTargetArchitecture)/AppTarget-Swift.h"),
                            .path("\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/Objects-normal/\(results.runDestinationTargetArchitecture)/AppTarget.swiftdoc")
                        ])
                    } else {
                        task.checkOutputs([
                            .path("\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/Objects-normal/\(results.runDestinationTargetArchitecture)/AppTarget Swift Compilation Requirements Finished"),
                            .path("\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/Objects-normal/\(results.runDestinationTargetArchitecture)/AppTarget.swiftmodule"),
                            .path("\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/Objects-normal/\(results.runDestinationTargetArchitecture)/AppTarget-linker-args.resp"),
                            .path("\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/Objects-normal/\(results.runDestinationTargetArchitecture)/AppTarget-dependency-scan.dia"),
                            .path("\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/Objects-normal/\(results.runDestinationTargetArchitecture)/AppTarget.swiftsourceinfo"),
                            .path("\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/Objects-normal/\(results.runDestinationTargetArchitecture)/AppTarget.abi.json"),
                            .path("\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/Objects-normal/\(results.runDestinationTargetArchitecture)/AppTarget.swiftinterface"),
                            .path("\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/Objects-normal/\(results.runDestinationTargetArchitecture)/AppTarget.private.swiftinterface"),
                            .path("\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/Objects-normal/\(results.runDestinationTargetArchitecture)/AppTarget-Swift.h"),
                            .path("\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/Objects-normal/\(results.runDestinationTargetArchitecture)/AppTarget.swiftdoc")
                        ])
                    }
                }

                results.checkWriteAuxiliaryFileTask(.matchTarget(target), .matchRule(["WriteAuxiliaryFile", "\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/Objects-normal/\(results.runDestinationTargetArchitecture)/AppTarget-OutputFileMap.json"])) { task, contents in
                    // Check the inputs and outputs.
                    task.checkInputs([
                        .namePattern(.and(.prefix("target-"), .suffix("-immediate")))])

                    task.checkOutputs([
                        .path("\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/Objects-normal/\(results.runDestinationTargetArchitecture)/AppTarget-OutputFileMap.json")])

                    // Check the contents.
                    guard let plist = try? PropertyList.fromJSONData(contents) else {
                        Issue.record("could not convert output file map from JSON to plist")
                        return
                    }
                    guard let dict = plist.dictValue else {
                        Issue.record("output file map is not a dictionary")
                        return
                    }

                    #expect(dict.count == 4)

                    // Check the global dictionary.
                    if let globalDict = dict[""] {
                        XCTAssertEqualPropertyListItems(globalDict, .plDict([
                            "swift-dependencies": .plString("\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/Objects-normal/\(results.runDestinationTargetArchitecture)/AppTarget-primary.swiftdeps"),
                            "diagnostics": .plString("\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/Objects-normal/\(results.runDestinationTargetArchitecture)/AppTarget-primary.dia"),
                            "emit-module-diagnostics": .plString("\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/Objects-normal/\(results.runDestinationTargetArchitecture)/AppTarget-primary-emit-module.dia"),
                            "emit-module-dependencies": .plString("\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/Objects-normal/\(results.runDestinationTargetArchitecture)/AppTarget-primary-emit-module.d"),
                            "pch": .plString("\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/Objects-normal/\(results.runDestinationTargetArchitecture)/AppTarget-primary-Bridging-header.pch"),
                        ]))
                    }
                    else {
                        Issue.record("output file map does not contain a global dictionary")
                    }

                    // Check the dictionary for the Swift file.
                    for filepath in [
                        "\(SRCROOT)/main.swift",
                        "\(SRCROOT)/foo.swift",
                        "\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/DerivedSources/baz.swift",
                    ] {
                        let filename = Path(filepath).basenameWithoutSuffix
                        if let fileDict = dict[filepath]?.dictValue {
                            #expect(fileDict["object"]?.stringValue == "\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/Objects-normal/\(results.runDestinationTargetArchitecture)/\(filename).o")
                            #expect(fileDict["diagnostics"]?.stringValue == "\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/Objects-normal/\(results.runDestinationTargetArchitecture)/\(filename).dia")
                            #expect(fileDict["dependencies"]?.stringValue == "\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/Objects-normal/\(results.runDestinationTargetArchitecture)/\(filename).d")
                            #expect(fileDict["swift-dependencies"]?.stringValue == "\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/Objects-normal/\(results.runDestinationTargetArchitecture)/\(filename).swiftdeps")
                            #expect(fileDict["swiftmodule"]?.stringValue == "\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/Objects-normal/\(results.runDestinationTargetArchitecture)/\(filename)~partial.swiftmodule")
                            #expect(fileDict["llvm-bc"]?.stringValue == "\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/Objects-normal/\(results.runDestinationTargetArchitecture)/\(filename).bc")
                            #expect(fileDict["const-values"]?.stringValue == "\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/Objects-normal/\(results.runDestinationTargetArchitecture)/\(filename).swiftconstvalues")
                            if swiftFeatures.has(.indexUnitOutputPathWithoutWarning) {
                                #expect(fileDict["index-unit-output-path"]?.stringValue == "/aProject.build/Debug/AppTarget.build/Objects-normal/\(results.runDestinationTargetArchitecture)/\(filename).o")
                                #expect(fileDict.count == 8)
                            } else {
                                #expect(fileDict.count == 6)
                            }
                        }
                        else {
                            Issue.record("output file map does not contain a dictionary for '\(filename).swift'")
                        }
                    }
                }

                results.checkWriteAuxiliaryFileTask(.matchTarget(target), .matchRule(["WriteAuxiliaryFile", "\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/Objects-normal/\(results.runDestinationTargetArchitecture)/AppTarget.SwiftFileList"])) { task, contents in
                    let inputFiles = ["\(SRCROOT)/main.swift", "\(SRCROOT)/foo.swift", "\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/DerivedSources/baz.swift"]
                    let lines = contents.asString.components(separatedBy: .newlines)
                    #expect(lines == inputFiles + [""])
                }

                // There should be one 'CompileC' task (of the _vers file).
                results.checkTask(.matchTarget(target), .matchRuleType("CompileC")) { task in
                    task.checkRuleInfo(["CompileC", "\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/Objects-normal/\(results.runDestinationTargetArchitecture)/AppTarget_vers.o", "\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/DerivedSources/AppTarget_vers.c", "normal", results.runDestinationTargetArchitecture, "c", "com.apple.compilers.llvm.clang.1_0.compiler"])
                }

                // There should be a 'Copy' of the generated header.
                results.checkTask(.matchTarget(target), .matchRule(["SwiftMergeGeneratedHeaders", "\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/DerivedSources/AppTarget-Swift.h", "\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/Objects-normal/\(results.runDestinationTargetArchitecture)/AppTarget-Swift.h"])) { _ in }

                // There should be a 'Copy' of the module file.
                results.checkTask(.matchTarget(target), .matchRule(["Copy", "\(SRCROOT)/build/Debug/AppTarget.swiftmodule/\(results.runDestinationTargetArchitecture)-apple-macos.swiftmodule", "\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/Objects-normal/\(results.runDestinationTargetArchitecture)/AppTarget.swiftmodule"])) { _ in }

                results.checkTask(.matchTarget(target), .matchRule(["Copy", "\(SRCROOT)/build/Debug/AppTarget.swiftmodule/\(results.runDestinationTargetArchitecture)-apple-macos.abi.json", "\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/Objects-normal/\(results.runDestinationTargetArchitecture)/AppTarget.abi.json"])) { _ in }
                // There should be a 'Copy' of the doc file.
                results.checkTask(.matchTarget(target), .matchRule(["Copy", "\(SRCROOT)/build/Debug/AppTarget.swiftmodule/\(results.runDestinationTargetArchitecture)-apple-macos.swiftdoc", "\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/Objects-normal/\(results.runDestinationTargetArchitecture)/AppTarget.swiftdoc"])) { _ in }

                // There should be a 'Copy' of the sourceinfo file.
                results.checkTask(.matchTarget(target), .matchRule(["Copy", "\(SRCROOT)/build/Debug/AppTarget.swiftmodule/Project/\(results.runDestinationTargetArchitecture)-apple-macos.swiftsourceinfo", "\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/Objects-normal/\(results.runDestinationTargetArchitecture)/AppTarget.swiftsourceinfo"])) { _ in }

                // There should be a 'Copy' of the swiftinterface file.
                results.checkTask(.matchTarget(target), .matchRule(["Copy", "\(SRCROOT)/build/Debug/AppTarget.swiftmodule/\(results.runDestinationTargetArchitecture)-apple-macos.swiftinterface", "\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/Objects-normal/\(results.runDestinationTargetArchitecture)/AppTarget.swiftinterface"])) { _ in }

                // There should be a 'Copy' of the private swiftinterface file.
                results.checkTask(.matchTarget(target), .matchRule(["Copy", "\(SRCROOT)/build/Debug/AppTarget.swiftmodule/\(results.runDestinationTargetArchitecture)-apple-macos.private.swiftinterface", "\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/Objects-normal/\(results.runDestinationTargetArchitecture)/AppTarget.private.swiftinterface"])) { _ in }

                // There should be one link task, and a task to generate its link file list.
                results.checkTask(.matchTarget(target), .matchRule(["WriteAuxiliaryFile", "\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/Objects-normal/\(results.runDestinationTargetArchitecture)/AppTarget.LinkFileList"])) { _ in }
                results.checkTask(.matchTarget(target), .matchRuleType("Ld")) { task in
                    task.checkRuleInfo(["Ld", "\(SRCROOT)/build/Debug/AppTarget.app/Contents/MacOS/AppTarget", "normal"])

                    let toolchain = toolchainIdentifier != "default" ? "OSX10.15" : "XcodeDefault"
                    task.checkCommandLine(([
                        ["clang", "-Xlinker", "-reproducible", "-target", "\(results.runDestinationTargetArchitecture)-apple-macos\(MACOSX_DEPLOYMENT_TARGET)", "-isysroot", core.loadSDK(.macOS).path.str, "-Os", "-Xlinker", "-no_warn_duplicate_libraries", "-L\(SRCROOT)/build/EagerLinkingTBDs/Debug", "-L\(SRCROOT)/build/Debug", "-F\(SRCROOT)/build/EagerLinkingTBDs/Debug", "-F\(SRCROOT)/build/Debug", "-filelist", "\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/Objects-normal/\(results.runDestinationTargetArchitecture)/AppTarget.LinkFileList"],
                        shouldEmitSwiftRPath ? ["-Xlinker", "-rpath", "-Xlinker", "/usr/lib/swift"] : [],
                        ["-Xlinker", "-dependency_info", "-Xlinker", "\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/Objects-normal/\(results.runDestinationTargetArchitecture)/AppTarget_dependency_info.dat", "-fobjc-link-runtime", "-L\(core.developerPath.path.str)/Toolchains/\(toolchain).xctoolchain/usr/lib/swift/macosx", "-L/usr/lib/swift", "-framework", "FwkTarget", "-o", "\(SRCROOT)/build/Debug/AppTarget.app/Contents/MacOS/AppTarget"]
                    ] as [[String]]).reduce([], +))

                    task.checkInputs([
                        .path("\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/Objects-normal/\(results.runDestinationTargetArchitecture)/AppTarget_vers.o"),
                        .path("\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/Objects-normal/\(results.runDestinationTargetArchitecture)/main.o"),
                        .path("\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/Objects-normal/\(results.runDestinationTargetArchitecture)/foo.o"),
                        .path("\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/Objects-normal/\(results.runDestinationTargetArchitecture)/baz.o"),
                        .path("\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/Objects-normal/\(results.runDestinationTargetArchitecture)/AppTarget.LinkFileList"),
                        .path("\(SRCROOT)/build/Debug"),
                        .namePattern(.and(.prefix("target-"), .suffix("Producer"))),
                        .namePattern(.prefix("target-"))])

                    task.checkOutputs([
                        .path("\(SRCROOT)/build/Debug/AppTarget.app/Contents/MacOS/AppTarget"),
                        .namePattern(.prefix("Linked Binary \(SRCROOT)/build/Debug/AppTarget.app/Contents/MacOS/AppTarget")),
                        .path("\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/Objects-normal/\(results.runDestinationTargetArchitecture)/AppTarget_dependency_info.dat"),
                    ])
                }

                // There should be a task to embed the Swift standard libraries.
                // There should be a 'CopySwiftLibs' task.
                results.checkTask(.matchTarget(target), .matchRuleType("CopySwiftLibs")) { task -> Void in
                    task.checkRuleInfo(["CopySwiftLibs", "\(SRCROOT)/build/Debug/AppTarget.app"])
                    task.checkCommandLine(([["builtin-swiftStdLibTool", "--copy", "--verbose", "--scan-executable", "\(SRCROOT)/build/Debug/AppTarget.app/Contents/MacOS/AppTarget", "--scan-folder", "\(SRCROOT)/build/Debug/AppTarget.app/Contents/Frameworks", "--scan-folder", "\(SRCROOT)/build/Debug/AppTarget.app/Contents/PlugIns", "--scan-folder", "\(SRCROOT)/build/Debug/AppTarget.app/Contents/Library/SystemExtensions", "--scan-folder", "\(SRCROOT)/build/Debug/AppTarget.app/Contents/Extensions", "--scan-folder", "\(SRCROOT)/build/Debug/FwkTarget.framework", "--platform", "macosx", "--toolchain", effectiveToolchain.path.str], (toolchainIdentifier == "default" ? [] : ["--toolchain", defaultToolchain.path.str]), ["--destination", "\(SRCROOT)/build/Debug/AppTarget.app/Contents/Frameworks", "--strip-bitcode", "--strip-bitcode-tool", "\(effectiveToolchain.path.str)/usr/bin/bitcode_strip", "--emit-dependency-info", "\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/SwiftStdLibToolInputDependencies.dep"], shouldFilterSwiftLibs ? ["--filter-for-swift-os"] : [], shouldBackDeploySwiftConcurrency ? ["--back-deploy-swift-concurrency"] : [], shouldBackDeploySwiftSpan ? ["--back-deploy-swift-span"] : []] as [[String]]).reduce([], +))

                    task.checkInputs([
                        .path("\(SRCROOT)/build/Debug/AppTarget.app/Contents/MacOS/AppTarget"),
                        .namePattern(.prefix("target-")),
                        .namePattern(.prefix("target-")),
                        .namePattern(.and(.prefix("target-"), .suffix("-immediate")))])

                    task.checkOutputs([
                        .name("CopySwiftStdlib \(SRCROOT)/build/Debug/AppTarget.app"),])

                    task.checkEnvironment([
                        "CODESIGN_ALLOCATE":    .equal(core.developerPath.path.join("Toolchains/XcodeDefault.xctoolchain/usr/bin/codesign_allocate").str),
                        "DEVELOPER_DIR":        .equal(core.developerPath.path.str),
                        "SDKROOT":              .equal(core.loadSDK(.macOS).path.str),
                        // This is coming from our overrides in unit test infrastructure.
                        "TOOLCHAINS": .equal(toolchainIdentifier),
                    ], exact: true)
                }

                // There should be a product 'Touch' task.
                results.checkTask(.matchTarget(target), .matchRuleType("Touch")) { task in
                    task.checkRuleInfo(["Touch", "\(SRCROOT)/build/Debug/AppTarget.app"])
                    task.checkCommandLine(["builtin-touch", "\(SRCROOT)/build/Debug/AppTarget.app"])
                }

                results.checkTask(.matchTarget(target), .matchRuleType("RegisterExecutionPolicyException")) { task in
                    task.checkRuleInfo(["RegisterExecutionPolicyException", "\(SRCROOT)/build/Debug/AppTarget.app"])
                }

                // There should be a 'RegisterWithLaunchServices' task.
                results.checkTask(.matchTarget(target), .matchRuleType("RegisterWithLaunchServices")) { task in
                    task.checkRuleInfo(["RegisterWithLaunchServices", "\(SRCROOT)/build/Debug/AppTarget.app"])
                    task.checkInputs([
                        .path("\(SRCROOT)/build/Debug/AppTarget.app"),
                        .namePattern(.and(.prefix("target-"), .suffix("-Barrier-Validate"))),
                        .namePattern(.and(.prefix("target-"), .suffix("-will-sign"))),
                        .namePattern(.and(.prefix("target"), .suffix("-entry"))),
                    ])
                    #expect(task.outputs.map{ $0.name } == [
                        "AppTarget.app", "LSRegisterURL \(SRCROOT)/build/Debug/AppTarget.app"])
                }

                // Ignore all the MkDir tasks.
                results.checkTasks(.matchTarget(target), .matchRuleType("MkDir")) { _ in }
            }

            // Check the framework target - it exists to check that swift-stdlib-tool examines it, but we match its tasks so we can assert that all tasks are matched.
            results.checkTarget("FwkTarget") { target in
                // There should be one Swift compilation phase (3 tasks) a link step, and a tapi step.
                results.checkTask(.matchTarget(target), .matchRuleType("SwiftDriver Compilation")) { _ in }
                results.checkTask(.matchTarget(target), .matchRuleType("SwiftDriver Compilation Requirements")) { _ in }
                results.checkTask(.matchTarget(target), .matchRuleType("SwiftMergeGeneratedHeaders")) { _ in }
                results.checkTask(.matchTarget(target), .matchRuleType("Ld")) { _ in }
                results.checkTask(.matchTarget(target), .matchRuleType("GenerateTAPI")) { _ in }

                // check the presence of a couple auxiliary files.
                results.checkTask(.matchTarget(target), .matchRuleType("WriteAuxiliaryFile"), .matchRuleItemBasename("FwkTarget-OutputFileMap.json")) { _ in }
                results.checkTask(.matchTarget(target), .matchRuleType("WriteAuxiliaryFile"), .matchRuleItemBasename("FwkTarget.SwiftFileList")) { _ in }
                results.checkTask(.matchTarget(target), .matchRuleType("WriteAuxiliaryFile"), .matchRuleItemBasename("FwkTarget.LinkFileList")) { _ in }
                if SWBFeatureFlag.enableEagerLinkingByDefault.value {
                    results.checkTask(.matchTarget(target), .matchRuleType("WriteAuxiliaryFile"), .matchRuleItemBasename("FwkTarget-normal.json")) { _ in }
                }

                // Ignore various boring task types for this target.
                results.checkTasks(.matchTarget(target), .matchRuleType("Copy")) { _ in }
                results.checkTasks(.matchTarget(target), .matchRuleType("MkDir")) { _ in }
                results.checkTasks(.matchTarget(target), .matchRuleType("SymLink")) { _ in }
                results.checkTasks(.matchTarget(target), .matchRuleType("Touch")) { _ in }
                results.checkTasks(.matchTarget(target), .matchRuleType("CreateBuildDirectory")) { _ in }
            }

            // Verify there is a task to create the VFS.
            results.checkTasks(.matchRuleType("WriteAuxiliaryFile"), .matchRuleItemBasename("all-product-headers.yaml")) { tasks in
                let sortedTasks = tasks.sorted { $0.ruleInfo.lexicographicallyPrecedes($1.ruleInfo) }
                sortedTasks[0].checkRuleInfo(["WriteAuxiliaryFile", .suffix("all-product-headers.yaml")])
            }

            // Verify there is a task to create the mock Info.plist
            results.checkTasks(.matchRuleType("WriteAuxiliaryFile"), .matchRuleItemBasename("empty.plist")) { _ in }

            // check the remaining auxiliary files tasks, which should just be headermaps.
            results.checkTasks(.matchRuleType("WriteAuxiliaryFile")) { tasks in
                #expect(tasks.contains(where: {$0.ruleInfo[1].hasSuffix(".hmap")}))
                #expect(tasks.contains(where: {$0.ruleInfo[1].hasSuffix("const_extract_protocols.json")}))
            }

            // Ignore all Gate and build directory tasks.
            results.checkTasks(.matchRuleType("Gate")) { _ in }
            results.checkTasks(.matchRuleType("CreateBuildDirectory")) { _ in }
            results.checkTasks(.matchRuleType("ProcessInfoPlistFile")) { _ in }
            results.checkTasks(.matchRuleType("RegisterExecutionPolicyException")) { _ in }

            // Skip the validate task.
            results.checkTasks(.matchRuleType("Validate")) { _ in }

            // Ignore all Extract App Intents Metadata tasks.
            results.checkTasks(.matchRuleType("ExtractAppIntentsMetadata")) { _ in }

            // Ignore all module interface verification tasks.
            results.checkTasks(.matchRuleType("SwiftDriver Interface Verification")) { _ in }

            // There should be no other unmatched tasks.
            results.checkNoTask()

            // Many of the tests herein use deployment targets which predate the earliest technically supported ones.
            results.checkWarning(.regex(#/^\[targetIntegrity\] The .+ deployment target '[^']+' is set to [\d\.x]+, but the range of supported deployment target versions is [\d\.x]+ to [\d\.x]+. \(in target 'AppTarget' from project '[^']+'\)$/#), failIfNotFound: false)
            results.checkWarning(.regex(#/^\[targetIntegrity\] The .+ deployment target '[^']+' is set to [\d\.x]+, but the range of supported deployment target versions is [\d\.x]+ to [\d\.x]+. \(in target 'FwkTarget' from project '[^']+'\)$/#), failIfNotFound: false)
            results.checkWarning(.regex(#/^\[targetIntegrity\] The .+ deployment target '[^']+' is set to [\d\.x]+, but the range of supported deployment target versions is [\d\.x]+ to [\d\.x]+. \(in target 'MockTarget' from project '[^']+'\)$/#), failIfNotFound: false)

            // There shouldn't be any diagnostics.
            results.checkNoDiagnostics()
        }
    }

    @Test(.requireSDKs(.iOS))
    func swiftMinimumSupportedSimulatorDeviceFallback() async throws {
        let testProject = try await TestProject(
            "Test",
            groupTree: TestGroup(
                "SomeFiles", path: "Sources",
                children: [
                    TestFile("File1.swift"),
                ]),
            buildConfigurations: [
                TestBuildConfiguration("Debug", buildSettings: [
                    "GENERATE_INFOPLIST_FILE": "YES",
                    "CODE_SIGNING_ALLOWED": "NO",
                    "SWIFT_EXEC": swiftCompilerPath.str,
                    "SWIFT_VERSION": swiftVersion,
                    "PRODUCT_NAME": "$(TARGET_NAME)",
                    "SDKROOT": "auto",
                    "SDK_VARIANT": "auto",
                    "SUPPORTED_PLATFORMS": "$(AVAILABLE_PLATFORMS)",
                ]),
            ],
            targets: [
                TestStandardTarget(
                    "Executable",
                    type: .application,
                    buildConfigurations: [
                        TestBuildConfiguration("Debug", buildSettings: [
                            "SDKROOT": "iphoneos",
                            "SUPPORTED_PLATFORMS": "iphoneos iphonesimulator",
                        ])
                    ],
                    buildPhases: [
                        TestSourcesBuildPhase([TestBuildFile("File1.swift")]),
                    ]),
            ])

        let tester = try await TaskConstructionTester(getCore(), testProject)
        await tester.checkBuild(BuildParameters(action: .build, configuration: "Debug"), runDestination: .iOSSimulator) { results in
            results.checkTask(.matchRuleType("Ld"), .matchRuleItem("/tmp/Test/Test/build/Debug-iphonesimulator/Executable.app/Executable")) { task in
                task.checkCommandLineNoMatch([.equal("-Xlinker"), .equal("-rpath"), .equal("-Xlinker"), .equal("/usr/lib/swift")])
            }
        }
    }

    @Test(.requireSDKs(.macOS))
    func swiftModuleWithoutUmbrellaHeader() async throws {
        let testProject = try await TestProject(
            "aProject",
            groupTree: TestGroup(
                "SomeFiles", path: "Sources",
                children: [
                    TestFile("Foo.swift"),
                ]),
            buildConfigurations: [
                TestBuildConfiguration(
                    "Debug",
                    buildSettings: [
                        "GENERATE_INFOPLIST_FILE": "YES",
                        "PRODUCT_NAME": "$(TARGET_NAME)",
                        "GCC_GENERATE_DEBUGGING_SYMBOLS": "NO",
                    ]),
            ],
            targets: [
                TestStandardTarget(
                    "CoreFoo", type: .framework,
                    buildConfigurations: [
                        TestBuildConfiguration("Debug",
                                               buildSettings: [
                                                "SDKROOT": "macosx",
                                                "DEFINES_MODULE": "YES",
                                                "SWIFT_EXEC": swiftCompilerPath.str,
                                                "SWIFT_VERSION": swiftVersion,
                                                "TAPI_EXEC": tapiToolPath.str,
                                               ]),
                    ],
                    buildPhases: [
                        TestSourcesBuildPhase([
                            "Foo.swift",
                        ]),
                    ])
            ])
        let tester = try await TaskConstructionTester(getCore(), testProject)

        await tester.checkBuild(BuildParameters(action: .install, configuration: "Debug"), runDestination: .macOS) { results in
            // Check the actual module map.
            results.checkWriteAuxiliaryFileTask(.matchRule(["WriteAuxiliaryFile", "/tmp/Test/aProject/build/aProject.build/Debug/CoreFoo.build/module.modulemap"])) { task, contents in
                #expect(contents == (OutputByteStream()
                                     <<< "framework module CoreFoo {\n"
                                     <<< "  header \"CoreFoo-Swift.h\"\n"
                                     <<< "}\n").bytes)
            }
        }
    }

    // Tests a package interface generation when SWIFT_PACKAGE_NAME is set.
    @Test(.requireSDKs(.macOS), .enabled(if: LibSwiftDriver.supportsDriverFlag(spelled: "-emit-package-module-interface-path")), .requireSwiftFeatures(.emitPackageModuleInterfacePath))
    func packageInterfaceGen() async throws {
        let swiftCompilerPath = try await self.swiftCompilerPath
        let swiftVersion = try await self.swiftVersion
        let testProject = TestProject(
            "aProject",
            groupTree: TestGroup(
                "SomeFiles", path: "Sources",
                children: [
                    TestFile("Foo.swift"),
                    TestFile("CoreFoo.h"),
                ]),
            buildConfigurations: [
                TestBuildConfiguration(
                    "Debug",
                    buildSettings: [
                        "CODE_SIGN_IDENTITY": "",
                        "PRODUCT_NAME": "$(TARGET_NAME)",
                        "GCC_GENERATE_DEBUGGING_SYMBOLS": "NO",
                    ]),
            ],
            targets: [
                TestStandardTarget(
                    "CoreFoo", type: .framework,
                    buildConfigurations: [
                        TestBuildConfiguration("Debug",
                                               buildSettings: [
                                                "SDKROOT": "macosx",
                                                "DEFINES_MODULE": "YES",
                                                "SWIFT_VERSION": swiftVersion,
                                                "SWIFT_PACKAGE_NAME": "FooPkg",
                                                "SWIFT_EMIT_MODULE_INTERFACE": "YES",
                                                "SWIFT_ENABLE_EXPLICIT_MODULES": "YES",
                                               ]),
                    ],
                    buildPhases: [
                        TestSourcesBuildPhase([
                            "Foo.swift",
                        ]),
                        TestHeadersBuildPhase([
                            TestBuildFile("CoreFoo.h", headerVisibility: .public),
                        ]),
                    ])
            ])
        let core = try await getCore()
        let tester = try TaskConstructionTester(core, testProject)
        let SRCROOT = tester.workspace.projects[0].sourceRoot.str
        let fs = PseudoFS()
        try await fs.writeFileContents(swiftCompilerPath) { $0 <<< "binary" }

        // We intentionally check an install build here, to ensure the unextended module map contents are rewritten appropriately.
        try await tester.checkBuild(BuildParameters(action: .install, configuration: "Debug"), runDestination: .macOS, fs: fs) { results in
            try await results.checkTarget("CoreFoo") { target in
                let _ = results.checkTask(.matchTarget(target), .matchRuleType("SwiftDriver Compilation")) { task in
                    task.checkRuleInfo(["SwiftDriver Compilation", "CoreFoo", "normal", results.runDestinationTargetArchitecture, "com.apple.xcode.tools.swift.compiler"])
                    task.checkCommandLineMatches([
                        .anySequence,
                        .equal(swiftCompilerPath.str),
                        "-module-name", "CoreFoo", "-Xcc", "-fmessage-length=0", "-O",
                        .anySequence,
                        // The Swift response file
                        "@/tmp/Test/aProject/build/aProject.build/Debug/CoreFoo.build/Objects-normal/\(results.runDestinationTargetArchitecture)/CoreFoo.SwiftFileList",
                        .anySequence,
                        "-sdk", .equal(core.loadSDK(.macOS).path.str),
                        "-target", "\(results.runDestinationTargetArchitecture)-apple-macos\(core.loadSDK(.macOS).defaultDeploymentTarget)",
                        /* options from the xcspec which sometimes change appear here */
                        .anySequence,
                        "-swift-version", .equal(swiftVersion),
                        // The Swift search arguments.
                        "-I", "/tmp/Test/aProject/build/Debug", "-F", "/tmp/Test/aProject/build/Debug",
                        // Compilation mode arguments.
                        "-parse-as-library", "-c", "-j\(compilerParallelismLevel)",
                        .anySequence,
                        "-incremental",
                        .anySequence,
                        // The output file map.
                        "-output-file-map", "/tmp/Test/aProject/build/aProject.build/Debug/CoreFoo.build/Objects-normal/\(results.runDestinationTargetArchitecture)/CoreFoo-OutputFileMap.json",
                        .anySequence,
                        // Configure the output.
                        "-emit-dependencies",
                        // The module emission arguments.
                        "-emit-module", "-emit-module-path", "/tmp/Test/aProject/build/aProject.build/Debug/CoreFoo.build/Objects-normal/\(results.runDestinationTargetArchitecture)/CoreFoo.swiftmodule",
                        "-serialize-diagnostics", "-dependency-scan-serialize-diagnostics-path", "/tmp/Test/aProject/build/aProject.build/Debug/CoreFoo.build/Objects-normal/\(results.runDestinationTargetArchitecture)/CoreFoo-dependency-scan.dia",
                        "-emit-module-interface-path", "/tmp/Test/aProject/build/aProject.build/Debug/CoreFoo.build/Objects-normal/\(results.runDestinationTargetArchitecture)/CoreFoo.swiftinterface",
                        "-emit-private-module-interface-path", "/tmp/Test/aProject/build/aProject.build/Debug/CoreFoo.build/Objects-normal/\(results.runDestinationTargetArchitecture)/CoreFoo.private.swiftinterface",
                        // Package interface path argument should be present
                        "-emit-package-module-interface-path",
                        "/tmp/Test/aProject/build/aProject.build/Debug/CoreFoo.build/Objects-normal/\(results.runDestinationTargetArchitecture)/CoreFoo.package.swiftinterface",
                        .anySequence,
                        // Package name argument should be present
                        "-package-name", "FooPkg",
                        .anySequence,
                        // The C-family include arguments, for the Clang importer.
                        "-Xcc", "-iquote", "-Xcc", "/tmp/Test/aProject/build/aProject.build/Debug/CoreFoo.build/CoreFoo-generated-files.hmap", "-Xcc", "-I/tmp/Test/aProject/build/aProject.build/Debug/CoreFoo.build/CoreFoo-own-target-headers.hmap", "-Xcc", "-I/tmp/Test/aProject/build/aProject.build/Debug/CoreFoo.build/CoreFoo-all-non-framework-target-headers.hmap", "-Xcc", "-ivfsoverlay", "-Xcc", .suffix("all-product-headers.yaml"), "-Xcc", "-iquote", "-Xcc", "/tmp/Test/aProject/build/aProject.build/Debug/CoreFoo.build/CoreFoo-project-headers.hmap", "-Xcc", "-I/tmp/Test/aProject/build/Debug/include", "-Xcc", "-I/tmp/Test/aProject/build/aProject.build/Debug/CoreFoo.build/DerivedSources-normal/\(results.runDestinationTargetArchitecture)", "-Xcc", "-I/tmp/Test/aProject/build/aProject.build/Debug/CoreFoo.build/DerivedSources/\(results.runDestinationTargetArchitecture)", "-Xcc", "-I/tmp/Test/aProject/build/aProject.build/Debug/CoreFoo.build/DerivedSources",
                        // Generated API header arguments.
                        "-emit-objc-header", "-emit-objc-header-path", "/tmp/Test/aProject/build/aProject.build/Debug/CoreFoo.build/Objects-normal/\(results.runDestinationTargetArchitecture)/CoreFoo-Swift.h",
                        .anySequence,
                        // Import the target's public module, while hiding the Swift generated header.
                        "-import-underlying-module", "-Xcc", "-ivfsoverlay", "-Xcc", "/tmp/Test/aProject/build/aProject.build/Debug/CoreFoo.build/unextended-module-overlay.yaml",
                        "-working-directory", "/tmp/Test/aProject",
                        .anySequence])
                    task.checkOutputs([
                        .path("\(SRCROOT)/build/aProject.build/Debug/CoreFoo.build/Objects-normal/\(results.runDestinationTargetArchitecture)/CoreFoo Swift Compilation Finished"),
                        .path("\(SRCROOT)/build/aProject.build/Debug/CoreFoo.build/Objects-normal/\(results.runDestinationTargetArchitecture)/Foo.o"),
                        .path("\(SRCROOT)/build/aProject.build/Debug/CoreFoo.build/Objects-normal/\(results.runDestinationTargetArchitecture)/Foo.swiftconstvalues"),
                    ])
                    return task
                }

                let features = try await swiftFeatures
                let _ = results.checkTask(.matchTarget(target), .matchRuleType("SwiftDriver Compilation Requirements")) { task in
                    task.checkRuleInfo(["SwiftDriver Compilation Requirements", "CoreFoo", "normal", results.runDestinationTargetArchitecture, "com.apple.xcode.tools.swift.compiler"])
                    task.checkCommandLineMatches([
                        .anySequence,
                        .equal(swiftCompilerPath.str),
                        "-module-name", "CoreFoo", "-Xcc", "-fmessage-length=0", "-O",
                        .anySequence,
                        // The Swift response file
                        "@/tmp/Test/aProject/build/aProject.build/Debug/CoreFoo.build/Objects-normal/\(results.runDestinationTargetArchitecture)/CoreFoo.SwiftFileList",
                        .anySequence,
                        "-sdk", .equal(core.loadSDK(.macOS).path.str),
                        "-target", "\(results.runDestinationTargetArchitecture)-apple-macos\(core.loadSDK(.macOS).defaultDeploymentTarget)",
                        /* options from the xcspec which sometimes change appear here */
                        .anySequence,
                        "-swift-version", .equal(swiftVersion),
                        // The Swift search arguments.
                        "-I", "/tmp/Test/aProject/build/Debug", "-F", "/tmp/Test/aProject/build/Debug",
                        // Compilation mode arguments.
                        "-parse-as-library", "-c", "-j\(compilerParallelismLevel)",
                        .anySequence,
                        "-incremental",
                        .anySequence,
                        // The output file map.
                        "-output-file-map", "/tmp/Test/aProject/build/aProject.build/Debug/CoreFoo.build/Objects-normal/\(results.runDestinationTargetArchitecture)/CoreFoo-OutputFileMap.json",
                        .anySequence,
                        // Configure the output.
                        "-emit-dependencies",
                        // The module emission arguments.
                        "-emit-module", "-emit-module-path", "/tmp/Test/aProject/build/aProject.build/Debug/CoreFoo.build/Objects-normal/\(results.runDestinationTargetArchitecture)/CoreFoo.swiftmodule",
                        "-serialize-diagnostics", "-dependency-scan-serialize-diagnostics-path", "/tmp/Test/aProject/build/aProject.build/Debug/CoreFoo.build/Objects-normal/\(results.runDestinationTargetArchitecture)/CoreFoo-dependency-scan.dia",
                        "-emit-module-interface-path", "/tmp/Test/aProject/build/aProject.build/Debug/CoreFoo.build/Objects-normal/\(results.runDestinationTargetArchitecture)/CoreFoo.swiftinterface",
                        "-emit-private-module-interface-path", "/tmp/Test/aProject/build/aProject.build/Debug/CoreFoo.build/Objects-normal/\(results.runDestinationTargetArchitecture)/CoreFoo.private.swiftinterface",
                        // Package interface path argument should be present
                        "-emit-package-module-interface-path", "/tmp/Test/aProject/build/aProject.build/Debug/CoreFoo.build/Objects-normal/\(results.runDestinationTargetArchitecture)/CoreFoo.package.swiftinterface",
                        .anySequence,
                        // Package name argument should be present
                        "-package-name", "FooPkg",
                        .anySequence,
                        // The C-family include arguments, for the Clang importer.
                        "-Xcc", "-iquote", "-Xcc", "/tmp/Test/aProject/build/aProject.build/Debug/CoreFoo.build/CoreFoo-generated-files.hmap", "-Xcc", "-I/tmp/Test/aProject/build/aProject.build/Debug/CoreFoo.build/CoreFoo-own-target-headers.hmap", "-Xcc", "-I/tmp/Test/aProject/build/aProject.build/Debug/CoreFoo.build/CoreFoo-all-non-framework-target-headers.hmap", "-Xcc", "-ivfsoverlay", "-Xcc", .suffix("all-product-headers.yaml"), "-Xcc", "-iquote", "-Xcc", "/tmp/Test/aProject/build/aProject.build/Debug/CoreFoo.build/CoreFoo-project-headers.hmap", "-Xcc", "-I/tmp/Test/aProject/build/Debug/include", "-Xcc", "-I/tmp/Test/aProject/build/aProject.build/Debug/CoreFoo.build/DerivedSources-normal/\(results.runDestinationTargetArchitecture)", "-Xcc", "-I/tmp/Test/aProject/build/aProject.build/Debug/CoreFoo.build/DerivedSources/\(results.runDestinationTargetArchitecture)", "-Xcc", "-I/tmp/Test/aProject/build/aProject.build/Debug/CoreFoo.build/DerivedSources",
                        // Generated API header arguments.
                        "-emit-objc-header", "-emit-objc-header-path", "/tmp/Test/aProject/build/aProject.build/Debug/CoreFoo.build/Objects-normal/\(results.runDestinationTargetArchitecture)/CoreFoo-Swift.h",
                        .anySequence,
                        // Import the target's public module, while hiding the Swift generated header.
                        "-import-underlying-module", "-Xcc", "-ivfsoverlay", "-Xcc", "/tmp/Test/aProject/build/aProject.build/Debug/CoreFoo.build/unextended-module-overlay.yaml",
                        "-working-directory", "/tmp/Test/aProject",
                        .anySequence])
                    if features.has(.debugInfoExplicitDependency) {
                        task.checkOutputs([
                            .path("\(SRCROOT)/build/aProject.build/Debug/CoreFoo.build/Objects-normal/\(results.runDestinationTargetArchitecture)/CoreFoo Swift Compilation Requirements Finished"),
                            .path("\(SRCROOT)/build/aProject.build/Debug/CoreFoo.build/Objects-normal/\(results.runDestinationTargetArchitecture)/CoreFoo.swiftmodule"),
                            .path("\(SRCROOT)/build/aProject.build/Debug/CoreFoo.build/Objects-normal/\(results.runDestinationTargetArchitecture)/CoreFoo-dependency-scan.dia"),
                            .path("\(SRCROOT)/build/aProject.build/Debug/CoreFoo.build/Objects-normal/\(results.runDestinationTargetArchitecture)/CoreFoo.swiftsourceinfo"),
                            .path("\(SRCROOT)/build/aProject.build/Debug/CoreFoo.build/Objects-normal/\(results.runDestinationTargetArchitecture)/CoreFoo.abi.json"),
                            .path("\(SRCROOT)/build/aProject.build/Debug/CoreFoo.build/Objects-normal/\(results.runDestinationTargetArchitecture)/CoreFoo.swiftinterface"),
                            .path("\(SRCROOT)/build/aProject.build/Debug/CoreFoo.build/Objects-normal/\(results.runDestinationTargetArchitecture)/CoreFoo.private.swiftinterface"),
                            .path("\(SRCROOT)/build/aProject.build/Debug/CoreFoo.build/Objects-normal/\(results.runDestinationTargetArchitecture)/CoreFoo.package.swiftinterface"),
                            .path("\(SRCROOT)/build/aProject.build/Debug/CoreFoo.build/Objects-normal/\(results.runDestinationTargetArchitecture)/CoreFoo-Swift.h"),
                            .path("\(SRCROOT)/build/aProject.build/Debug/CoreFoo.build/Objects-normal/\(results.runDestinationTargetArchitecture)/CoreFoo.swiftdoc"),
                        ])
                    } else {
                        task.checkOutputs([
                            .path("\(SRCROOT)/build/aProject.build/Debug/CoreFoo.build/Objects-normal/\(results.runDestinationTargetArchitecture)/CoreFoo Swift Compilation Requirements Finished"),
                            .path("\(SRCROOT)/build/aProject.build/Debug/CoreFoo.build/Objects-normal/\(results.runDestinationTargetArchitecture)/CoreFoo.swiftmodule"),
                            .path("\(SRCROOT)/build/aProject.build/Debug/CoreFoo.build/Objects-normal/\(results.runDestinationTargetArchitecture)/CoreFoo-linker-args.resp"),
                            .path("\(SRCROOT)/build/aProject.build/Debug/CoreFoo.build/Objects-normal/\(results.runDestinationTargetArchitecture)/CoreFoo-dependency-scan.dia"),
                            .path("\(SRCROOT)/build/aProject.build/Debug/CoreFoo.build/Objects-normal/\(results.runDestinationTargetArchitecture)/CoreFoo.swiftsourceinfo"),
                            .path("\(SRCROOT)/build/aProject.build/Debug/CoreFoo.build/Objects-normal/\(results.runDestinationTargetArchitecture)/CoreFoo.abi.json"),
                            .path("\(SRCROOT)/build/aProject.build/Debug/CoreFoo.build/Objects-normal/\(results.runDestinationTargetArchitecture)/CoreFoo.swiftinterface"),
                            .path("\(SRCROOT)/build/aProject.build/Debug/CoreFoo.build/Objects-normal/\(results.runDestinationTargetArchitecture)/CoreFoo.private.swiftinterface"),
                            .path("\(SRCROOT)/build/aProject.build/Debug/CoreFoo.build/Objects-normal/\(results.runDestinationTargetArchitecture)/CoreFoo.package.swiftinterface"),
                            .path("\(SRCROOT)/build/aProject.build/Debug/CoreFoo.build/Objects-normal/\(results.runDestinationTargetArchitecture)/CoreFoo-Swift.h"),
                            .path("\(SRCROOT)/build/aProject.build/Debug/CoreFoo.build/Objects-normal/\(results.runDestinationTargetArchitecture)/CoreFoo.swiftdoc"),
                        ])
                    }
                    return task
                }

                // There should be a 'Copy' of .swiftinterface file.
                results.checkTask(.matchTarget(target), .matchRule(["Copy", "/tmp/aProject.dst/Library/Frameworks/CoreFoo.framework/Versions/A/Modules/CoreFoo.swiftmodule/\(results.runDestinationTargetArchitecture)-apple-macos.swiftinterface", "\(SRCROOT)/build/aProject.build/Debug/CoreFoo.build/Objects-normal/\(results.runDestinationTargetArchitecture)/CoreFoo.swiftinterface"])) { _ in }

                // There should be a 'Copy' of .private.swiftinterface file.
                results.checkTask(.matchTarget(target), .matchRule(["Copy", "/tmp/aProject.dst/Library/Frameworks/CoreFoo.framework/Versions/A/Modules/CoreFoo.swiftmodule/\(results.runDestinationTargetArchitecture)-apple-macos.private.swiftinterface", "\(SRCROOT)/build/aProject.build/Debug/CoreFoo.build/Objects-normal/\(results.runDestinationTargetArchitecture)/CoreFoo.private.swiftinterface"])) { _ in }

                // There should be a 'Copy' of .package.swiftinterface file.
                results.checkTask(.matchTarget(target), .matchRule(["Copy", "/tmp/aProject.dst/Library/Frameworks/CoreFoo.framework/Versions/A/Modules/CoreFoo.swiftmodule/\(results.runDestinationTargetArchitecture)-apple-macos.package.swiftinterface", "\(SRCROOT)/build/aProject.build/Debug/CoreFoo.build/Objects-normal/\(results.runDestinationTargetArchitecture)/CoreFoo.package.swiftinterface"])) { _ in }
            }
            // Check there are no diagnostics.
            results.checkNoDiagnostics()
        }
    }

    /// Check the behavior of the Swift compiler, from task construction purposes.
    ///
    /// Command line specific checks should typically be tested via the Core Spec tests, instead of here, unless the important pieces are the interactions between tasks.
    @Test(.requireSDKs(.macOS))
    func swiftCompiler() async throws {
        let swiftCompilerPath = try await self.swiftCompilerPath
        let swiftVersion = try await self.swiftVersion
        let swiftFeatures = try await self.swiftFeatures
        let testProject = TestProject(
            "aProject",
            groupTree: TestGroup(
                "SomeFiles", path: "Sources",
                children: [
                    TestFile("Foo.swift"),
                    TestFile("CoreFoo.h"),
                ]),
            buildConfigurations: [
                TestBuildConfiguration(
                    "Debug",
                    buildSettings: [
                        "CODE_SIGN_IDENTITY": "",
                        "PRODUCT_NAME": "$(TARGET_NAME)",
                        "GCC_GENERATE_DEBUGGING_SYMBOLS": "NO",
                        "SWIFT_ENABLE_EXPLICIT_MODULES": "YES",
                    ]),
            ],
            targets: [
                TestStandardTarget(
                    "CoreFoo", type: .framework,
                    buildConfigurations: [
                        TestBuildConfiguration("Debug",
                                               buildSettings: [
                                                "SDKROOT": "macosx",
                                                "DEFINES_MODULE": "YES",
                                                "SWIFT_VERSION": swiftVersion,
                                                "SWIFT_EMIT_MODULE_INTERFACE": "YES",
                                               ]),
                    ],
                    buildPhases: [
                        TestSourcesBuildPhase([
                            "Foo.swift",
                        ]),
                        TestHeadersBuildPhase([
                            TestBuildFile("CoreFoo.h", headerVisibility: .public),
                        ]),
                    ])
            ])
        let core = try await getCore()
        let tester = try TaskConstructionTester(core, testProject)
        let SRCROOT = tester.workspace.projects[0].sourceRoot.str

        let fs = PseudoFS()

        try await fs.writeFileContents(swiftCompilerPath) { $0 <<< "binary" }

        // We intentionally check an install build here, to ensure the unextended module map contents are rewritten appropriately.
        try await tester.checkBuild(BuildParameters(action: .install, configuration: "Debug"), runDestination: .macOS, fs: fs) { results in
            try results.checkTarget("CoreFoo") { target in
                let swiftCompilationRequirementsTask: any PlannedTask = try results.checkTask(.matchTarget(target), .matchRuleType("SwiftDriver Compilation")) { task in
                    task.checkRuleInfo(["SwiftDriver Compilation", "CoreFoo", "normal", results.runDestinationTargetArchitecture, "com.apple.xcode.tools.swift.compiler"])

                    task.checkCommandLineMatches([
                        .anySequence,
                        .equal(swiftCompilerPath.str),
                        "-module-name", "CoreFoo", "-Xcc", "-fmessage-length=0", "-O",
                        .anySequence,
                        // The Swift response file
                        "@/tmp/Test/aProject/build/aProject.build/Debug/CoreFoo.build/Objects-normal/\(results.runDestinationTargetArchitecture)/CoreFoo.SwiftFileList",
                        .anySequence,
                        "-sdk", .equal(core.loadSDK(.macOS).path.str),
                        "-target", "\(results.runDestinationTargetArchitecture)-apple-macos\(core.loadSDK(.macOS).defaultDeploymentTarget)",
                        /* options from the xcspec which sometimes change appear here */
                        .anySequence,
                        "-swift-version", .equal(swiftVersion),

                        // The Swift search arguments.
                        "-I", "/tmp/Test/aProject/build/Debug", "-F", "/tmp/Test/aProject/build/Debug",

                        // Compilation mode arguments.
                        "-parse-as-library", "-c", "-j\(compilerParallelismLevel)",

                            .anySequence,
                        "-incremental",

                        // The output file map.
                        "-output-file-map", "/tmp/Test/aProject/build/aProject.build/Debug/CoreFoo.build/Objects-normal/\(results.runDestinationTargetArchitecture)/CoreFoo-OutputFileMap.json",
                        .anySequence,

                        // Configure the output.
                        "-emit-dependencies",

                        // The module emission arguments.
                        "-emit-module", "-emit-module-path", "/tmp/Test/aProject/build/aProject.build/Debug/CoreFoo.build/Objects-normal/\(results.runDestinationTargetArchitecture)/CoreFoo.swiftmodule",
                        "-serialize-diagnostics", "-dependency-scan-serialize-diagnostics-path", "/tmp/Test/aProject/build/aProject.build/Debug/CoreFoo.build/Objects-normal/\(results.runDestinationTargetArchitecture)/CoreFoo-dependency-scan.dia",
                        "-emit-module-interface-path", "/tmp/Test/aProject/build/aProject.build/Debug/CoreFoo.build/Objects-normal/\(results.runDestinationTargetArchitecture)/CoreFoo.swiftinterface",
                        "-emit-private-module-interface-path", "/tmp/Test/aProject/build/aProject.build/Debug/CoreFoo.build/Objects-normal/\(results.runDestinationTargetArchitecture)/CoreFoo.private.swiftinterface",
                        .anySequence,

                        // The C-family include arguments, for the Clang importer.
                        "-Xcc", "-iquote", "-Xcc", "/tmp/Test/aProject/build/aProject.build/Debug/CoreFoo.build/CoreFoo-generated-files.hmap", "-Xcc", "-I/tmp/Test/aProject/build/aProject.build/Debug/CoreFoo.build/CoreFoo-own-target-headers.hmap", "-Xcc", "-I/tmp/Test/aProject/build/aProject.build/Debug/CoreFoo.build/CoreFoo-all-non-framework-target-headers.hmap", "-Xcc", "-ivfsoverlay", "-Xcc", .suffix("all-product-headers.yaml"), "-Xcc", "-iquote", "-Xcc", "/tmp/Test/aProject/build/aProject.build/Debug/CoreFoo.build/CoreFoo-project-headers.hmap", "-Xcc", "-I/tmp/Test/aProject/build/Debug/include", "-Xcc", "-I/tmp/Test/aProject/build/aProject.build/Debug/CoreFoo.build/DerivedSources-normal/\(results.runDestinationTargetArchitecture)", "-Xcc", "-I/tmp/Test/aProject/build/aProject.build/Debug/CoreFoo.build/DerivedSources/\(results.runDestinationTargetArchitecture)", "-Xcc", "-I/tmp/Test/aProject/build/aProject.build/Debug/CoreFoo.build/DerivedSources",

                        // Generated API header arguments.
                        "-emit-objc-header", "-emit-objc-header-path", "/tmp/Test/aProject/build/aProject.build/Debug/CoreFoo.build/Objects-normal/\(results.runDestinationTargetArchitecture)/CoreFoo-Swift.h",
                        .anySequence,

                        // Import the target's public module, while hiding the Swift generated header.
                        "-import-underlying-module", "-Xcc", "-ivfsoverlay", "-Xcc", "/tmp/Test/aProject/build/aProject.build/Debug/CoreFoo.build/unextended-module-overlay.yaml",

                        "-working-directory", "/tmp/Test/aProject",
                        .anySequence])

                    task.checkInputs([
                        .path("\(SRCROOT)/Sources/Foo.swift"),
                        .path("/tmp/Test/aProject/build/aProject.build/Debug/CoreFoo.build/Objects-normal/\(results.runDestinationTargetArchitecture)/CoreFoo.SwiftFileList"),
                        .path("\(SRCROOT)/build/aProject.build/Debug/CoreFoo.build/Objects-normal/\(results.runDestinationTargetArchitecture)/CoreFoo-OutputFileMap.json"),
                        .path("\(SRCROOT)/build/aProject.build/Debug/CoreFoo.build/Objects-normal/\(results.runDestinationTargetArchitecture)/CoreFoo_const_extract_protocols.json"),
                        .path("\(SRCROOT)/build/aProject.build/Debug/CoreFoo.build/unextended-module.modulemap"),
                        .path("\(SRCROOT)/build/aProject.build/Debug/CoreFoo.build/unextended-module-overlay.yaml"),
                        .namePattern(.suffix(".hmap")),
                        .namePattern(.suffix(".hmap")),
                        .namePattern(.suffix(".hmap")),
                        .namePattern(.suffix("all-product-headers.yaml")),
                        .namePattern(.suffix(".hmap")),
                        .path("/tmp/aProject.dst/Library/Frameworks/CoreFoo.framework/Versions/A/Modules/module.modulemap"),
                        .namePattern(.suffix("generated-headers")),
                        .namePattern(.suffix("copy-headers-completion")),
                        .namePattern(.prefix("target")),
                        .namePattern(.prefix("target-")),
                        .name("WorkspaceHeaderMapVFSFilesWritten")
                    ])

                    task.checkOutputs([
                        .path("\(SRCROOT)/build/aProject.build/Debug/CoreFoo.build/Objects-normal/\(results.runDestinationTargetArchitecture)/CoreFoo Swift Compilation Finished"),
                        .path("\(SRCROOT)/build/aProject.build/Debug/CoreFoo.build/Objects-normal/\(results.runDestinationTargetArchitecture)/Foo.o"),
                        .path("\(SRCROOT)/build/aProject.build/Debug/CoreFoo.build/Objects-normal/\(results.runDestinationTargetArchitecture)/Foo.swiftconstvalues"),
                    ])


                    return task
                }

                let swiftCompilationTask: any PlannedTask = try results.checkTask(.matchTarget(target), .matchRuleType("SwiftDriver Compilation Requirements")) { task in
                    task.checkRuleInfo(["SwiftDriver Compilation Requirements", "CoreFoo", "normal", results.runDestinationTargetArchitecture, "com.apple.xcode.tools.swift.compiler"])

                    task.checkCommandLineMatches([
                        .anySequence,
                        .equal(swiftCompilerPath.str),
                        "-module-name", "CoreFoo", "-Xcc", "-fmessage-length=0", "-O",
                        .anySequence,
                        // The Swift response file
                        "@/tmp/Test/aProject/build/aProject.build/Debug/CoreFoo.build/Objects-normal/\(results.runDestinationTargetArchitecture)/CoreFoo.SwiftFileList",
                        .anySequence,
                        "-sdk", .equal(core.loadSDK(.macOS).path.str),
                        "-target", "\(results.runDestinationTargetArchitecture)-apple-macos\(core.loadSDK(.macOS).defaultDeploymentTarget)",
                        /* options from the xcspec which sometimes change appear here */
                        .anySequence,
                        "-swift-version", .equal(swiftVersion),

                        // The Swift search arguments.
                        "-I", "/tmp/Test/aProject/build/Debug", "-F", "/tmp/Test/aProject/build/Debug",

                        // Compilation mode arguments.
                        "-parse-as-library", "-c", "-j\(compilerParallelismLevel)",

                            .anySequence,
                        "-incremental",

                        // The output file map.
                        "-output-file-map", "/tmp/Test/aProject/build/aProject.build/Debug/CoreFoo.build/Objects-normal/\(results.runDestinationTargetArchitecture)/CoreFoo-OutputFileMap.json",
                        .anySequence,

                        // Configure the output.
                        "-emit-dependencies",

                        // The module emission arguments.
                        "-emit-module", "-emit-module-path", "/tmp/Test/aProject/build/aProject.build/Debug/CoreFoo.build/Objects-normal/\(results.runDestinationTargetArchitecture)/CoreFoo.swiftmodule",
                        "-serialize-diagnostics", "-dependency-scan-serialize-diagnostics-path", "/tmp/Test/aProject/build/aProject.build/Debug/CoreFoo.build/Objects-normal/\(results.runDestinationTargetArchitecture)/CoreFoo-dependency-scan.dia",
                        "-emit-module-interface-path", "/tmp/Test/aProject/build/aProject.build/Debug/CoreFoo.build/Objects-normal/\(results.runDestinationTargetArchitecture)/CoreFoo.swiftinterface",
                        "-emit-private-module-interface-path", "/tmp/Test/aProject/build/aProject.build/Debug/CoreFoo.build/Objects-normal/\(results.runDestinationTargetArchitecture)/CoreFoo.private.swiftinterface",
                        .anySequence,

                        // The C-family include arguments, for the Clang importer.
                        "-Xcc", "-iquote", "-Xcc", "/tmp/Test/aProject/build/aProject.build/Debug/CoreFoo.build/CoreFoo-generated-files.hmap", "-Xcc", "-I/tmp/Test/aProject/build/aProject.build/Debug/CoreFoo.build/CoreFoo-own-target-headers.hmap", "-Xcc", "-I/tmp/Test/aProject/build/aProject.build/Debug/CoreFoo.build/CoreFoo-all-non-framework-target-headers.hmap", "-Xcc", "-ivfsoverlay", "-Xcc", .suffix("all-product-headers.yaml"), "-Xcc", "-iquote", "-Xcc", "/tmp/Test/aProject/build/aProject.build/Debug/CoreFoo.build/CoreFoo-project-headers.hmap", "-Xcc", "-I/tmp/Test/aProject/build/Debug/include", "-Xcc", "-I/tmp/Test/aProject/build/aProject.build/Debug/CoreFoo.build/DerivedSources-normal/\(results.runDestinationTargetArchitecture)", "-Xcc", "-I/tmp/Test/aProject/build/aProject.build/Debug/CoreFoo.build/DerivedSources/\(results.runDestinationTargetArchitecture)", "-Xcc", "-I/tmp/Test/aProject/build/aProject.build/Debug/CoreFoo.build/DerivedSources",

                        // Generated API header arguments.
                        "-emit-objc-header", "-emit-objc-header-path", "/tmp/Test/aProject/build/aProject.build/Debug/CoreFoo.build/Objects-normal/\(results.runDestinationTargetArchitecture)/CoreFoo-Swift.h",
                        .anySequence,

                        // Import the target's public module, while hiding the Swift generated header.
                        "-import-underlying-module", "-Xcc", "-ivfsoverlay", "-Xcc", "/tmp/Test/aProject/build/aProject.build/Debug/CoreFoo.build/unextended-module-overlay.yaml",

                        "-working-directory", "/tmp/Test/aProject",
                        .anySequence])

                    task.checkInputs([
                        .path("\(SRCROOT)/Sources/Foo.swift"),
                        .path("/tmp/Test/aProject/build/aProject.build/Debug/CoreFoo.build/Objects-normal/\(results.runDestinationTargetArchitecture)/CoreFoo.SwiftFileList"),
                        .path("\(SRCROOT)/build/aProject.build/Debug/CoreFoo.build/Objects-normal/\(results.runDestinationTargetArchitecture)/CoreFoo-OutputFileMap.json"),
                        .path("\(SRCROOT)/build/aProject.build/Debug/CoreFoo.build/Objects-normal/\(results.runDestinationTargetArchitecture)/CoreFoo_const_extract_protocols.json"),
                        .path("\(SRCROOT)/build/aProject.build/Debug/CoreFoo.build/unextended-module.modulemap"),
                        .path("\(SRCROOT)/build/aProject.build/Debug/CoreFoo.build/unextended-module-overlay.yaml"),
                        .namePattern(.suffix(".hmap")),
                        .namePattern(.suffix(".hmap")),
                        .namePattern(.suffix(".hmap")),
                        .namePattern(.suffix("all-product-headers.yaml")),
                        .namePattern(.suffix(".hmap")),
                        .path("/tmp/aProject.dst/Library/Frameworks/CoreFoo.framework/Versions/A/Modules/module.modulemap"),
                        .namePattern(.suffix("copy-headers-completion")),
                        .namePattern(.prefix("target")),
                        .namePattern(.prefix("target-")),
                        .name("WorkspaceHeaderMapVFSFilesWritten")
                    ])

                    if swiftFeatures.has(.debugInfoExplicitDependency) {
                        task.checkOutputs([
                            .path("\(SRCROOT)/build/aProject.build/Debug/CoreFoo.build/Objects-normal/\(results.runDestinationTargetArchitecture)/CoreFoo Swift Compilation Requirements Finished"),
                            .path("\(SRCROOT)/build/aProject.build/Debug/CoreFoo.build/Objects-normal/\(results.runDestinationTargetArchitecture)/CoreFoo.swiftmodule"),
                            .path("\(SRCROOT)/build/aProject.build/Debug/CoreFoo.build/Objects-normal/\(results.runDestinationTargetArchitecture)/CoreFoo-dependency-scan.dia"),
                            .path("\(SRCROOT)/build/aProject.build/Debug/CoreFoo.build/Objects-normal/\(results.runDestinationTargetArchitecture)/CoreFoo.swiftsourceinfo"),
                            .path("\(SRCROOT)/build/aProject.build/Debug/CoreFoo.build/Objects-normal/\(results.runDestinationTargetArchitecture)/CoreFoo.abi.json"),
                            .path("\(SRCROOT)/build/aProject.build/Debug/CoreFoo.build/Objects-normal/\(results.runDestinationTargetArchitecture)/CoreFoo.swiftinterface"),
                            .path("\(SRCROOT)/build/aProject.build/Debug/CoreFoo.build/Objects-normal/\(results.runDestinationTargetArchitecture)/CoreFoo.private.swiftinterface"),
                            .path("\(SRCROOT)/build/aProject.build/Debug/CoreFoo.build/Objects-normal/\(results.runDestinationTargetArchitecture)/CoreFoo-Swift.h"),
                            .path("\(SRCROOT)/build/aProject.build/Debug/CoreFoo.build/Objects-normal/\(results.runDestinationTargetArchitecture)/CoreFoo.swiftdoc"),
                        ])
                    } else {
                        task.checkOutputs([
                            .path("\(SRCROOT)/build/aProject.build/Debug/CoreFoo.build/Objects-normal/\(results.runDestinationTargetArchitecture)/CoreFoo Swift Compilation Requirements Finished"),
                            .path("\(SRCROOT)/build/aProject.build/Debug/CoreFoo.build/Objects-normal/\(results.runDestinationTargetArchitecture)/CoreFoo.swiftmodule"),
                            .path("\(SRCROOT)/build/aProject.build/Debug/CoreFoo.build/Objects-normal/\(results.runDestinationTargetArchitecture)/CoreFoo-linker-args.resp"),
                            .path("\(SRCROOT)/build/aProject.build/Debug/CoreFoo.build/Objects-normal/\(results.runDestinationTargetArchitecture)/CoreFoo-dependency-scan.dia"),
                            .path("\(SRCROOT)/build/aProject.build/Debug/CoreFoo.build/Objects-normal/\(results.runDestinationTargetArchitecture)/CoreFoo.swiftsourceinfo"),
                            .path("\(SRCROOT)/build/aProject.build/Debug/CoreFoo.build/Objects-normal/\(results.runDestinationTargetArchitecture)/CoreFoo.abi.json"),
                            .path("\(SRCROOT)/build/aProject.build/Debug/CoreFoo.build/Objects-normal/\(results.runDestinationTargetArchitecture)/CoreFoo.swiftinterface"),
                            .path("\(SRCROOT)/build/aProject.build/Debug/CoreFoo.build/Objects-normal/\(results.runDestinationTargetArchitecture)/CoreFoo.private.swiftinterface"),
                            .path("\(SRCROOT)/build/aProject.build/Debug/CoreFoo.build/Objects-normal/\(results.runDestinationTargetArchitecture)/CoreFoo-Swift.h"),
                            .path("\(SRCROOT)/build/aProject.build/Debug/CoreFoo.build/Objects-normal/\(results.runDestinationTargetArchitecture)/CoreFoo.swiftdoc"),
                        ])
                    }


                    return task
                }

                results.checkTask(.matchRuleType("SwiftMergeGeneratedHeaders")) { task in
                    task.checkRuleInfo(["SwiftMergeGeneratedHeaders", "/tmp/aProject.dst/Library/Frameworks/CoreFoo.framework/Versions/A/Headers/CoreFoo-Swift.h", "\(SRCROOT)/build/aProject.build/Debug/CoreFoo.build/Objects-normal/\(results.runDestinationTargetArchitecture)/CoreFoo-Swift.h"])
                    task.checkInputs([
                        .path("\(SRCROOT)/build/aProject.build/Debug/CoreFoo.build/Objects-normal/\(results.runDestinationTargetArchitecture)/CoreFoo-Swift.h"),
                        .namePattern(.and(.prefix("target"), .suffix("begin-compiling"))),
                        .name("WorkspaceHeaderMapVFSFilesWritten")
                    ])
                    task.checkOutputs([
                        .path("/tmp/aProject.dst/Library/Frameworks/CoreFoo.framework/Versions/A/Headers/CoreFoo-Swift.h")
                    ])
                    task.checkCommandLine(["builtin-swiftHeaderTool", "-arch", results.runDestinationTargetArchitecture, "\(SRCROOT)/build/aProject.build/Debug/CoreFoo.build/Objects-normal/\(results.runDestinationTargetArchitecture)/CoreFoo-Swift.h", "-o", "/tmp/aProject.dst/Library/Frameworks/CoreFoo.framework/Versions/A/Headers/CoreFoo-Swift.h"])
                }

                // Check the content of the Swift response file creation task
                results.checkWriteAuxiliaryFileTask(.matchRule(["WriteAuxiliaryFile", "/tmp/Test/aProject/build/aProject.build/Debug/CoreFoo.build/Objects-normal/\(results.runDestinationTargetArchitecture)/CoreFoo.SwiftFileList"])) { task, contents in
                    let lines = contents.asString.components(separatedBy: .newlines)
                    #expect(lines == ["/tmp/Test/aProject/Sources/Foo.swift", ""])
                }

                // Check the overlay which redirects to the unextended module map.
                results.checkWriteAuxiliaryFileTask(.matchRule(["WriteAuxiliaryFile", "\(SRCROOT)/build/aProject.build/Debug/CoreFoo.build/unextended-module-overlay.yaml"])) { task, contents in
                    let stream = OutputByteStream()
                    stream <<< "{\n"
                    stream <<< "  \"version\": 0,\n"
                    stream <<< "  \"use-external-names\": false,\n"
                    stream <<< "  \"case-sensitive\": false,\n"
                    stream <<< "  \"roots\": [{\n"
                    stream <<< "    \"type\": \"directory\",\n"
                    stream <<< "    \"name\": \"/tmp/Test/aProject/build/Debug/CoreFoo.framework/Modules\",\n"
                    stream <<< "    \"contents\": [{\n"
                    stream <<< "      \"type\": \"file\",\n"
                    stream <<< "      \"name\": \"module.modulemap\",\n"
                    stream <<< "      \"external-contents\": \"/tmp/Test/aProject/build/aProject.build/Debug/CoreFoo.build/unextended-module.modulemap\",\n"
                    stream <<< "    }]\n"
                    stream <<< "    },\n"
                    stream <<< "    {\n"
                    stream <<< "    \"type\": \"directory\",\n"
                    stream <<< "    \"name\": \"/tmp/Test/aProject/build/Debug/CoreFoo.framework/Headers\",\n"
                    stream <<< "    \"contents\": [{\n"
                    stream <<< "      \"type\": \"file\",\n"
                    stream <<< "      \"name\": \"CoreFoo-Swift.h\",\n"
                    stream <<< "      \"external-contents\": \"/tmp/Test/aProject/build/aProject.build/Debug/CoreFoo.build/unextended-interface-header.h\",\n"
                    stream <<< "    }]\n"
                    stream <<< "  }]\n"
                    stream <<< "}\n"
                    #expect(contents == stream.bytes)
                }

                // Check the actual module map.
                results.checkWriteAuxiliaryFileTask(.matchRule(["WriteAuxiliaryFile", "/tmp/Test/aProject/build/aProject.build/Debug/CoreFoo.build/module.modulemap"])) { task, contents in
                    let stream = OutputByteStream()
                    stream <<< "framework module CoreFoo {\n"
                    stream <<< "  umbrella header \"CoreFoo.h\"\n"
                    stream <<< "  export *\n"
                    stream <<< "\n"
                    stream <<< "  module * { export * }\n"
                    stream <<< "}\n"
                    stream <<< "\n"
                    stream <<< "module CoreFoo.Swift {\n"
                    stream <<< "  header \"CoreFoo-Swift.h\"\n"
                    stream <<< "}\n"
                    #expect(contents == stream.bytes)

                    results.checkTaskDependsOn(swiftCompilationTask, antecedent: task)
                    results.checkTaskDependsOn(swiftCompilationRequirementsTask, antecedent: task)
                }

                // Check the unextended module map.
                results.checkWriteAuxiliaryFileTask(.matchRule(["WriteAuxiliaryFile", "/tmp/Test/aProject/build/aProject.build/Debug/CoreFoo.build/unextended-module.modulemap"])) { task, contents in
                    let stream = OutputByteStream()
                    stream <<< "framework module CoreFoo {\n"
                    stream <<< "  umbrella header \"CoreFoo.h\"\n"
                    stream <<< "  export *\n"
                    stream <<< "\n"
                    stream <<< "  module * { export * }\n"
                    stream <<< "}\n"
                    stream <<< "\n"
                    stream <<< "module CoreFoo.__Swift {\n"
                    stream <<< "  exclude header \"CoreFoo-Swift.h\"\n"
                    stream <<< "}\n"
                    #expect(contents == stream.bytes)
                }

                // Check the copied module map.
                results.checkTask(.matchRule(["Copy", "/tmp/aProject.dst/Library/Frameworks/CoreFoo.framework/Versions/A/Modules/module.modulemap", "/tmp/Test/aProject/build/aProject.build/Debug/CoreFoo.build/module.modulemap"])) { task in
                    results.checkTaskDependsOn(swiftCompilationTask, antecedent: task)
                    results.checkTaskDependsOn(swiftCompilationRequirementsTask, antecedent: task)
                }

                // Ignore the CpHeader task (of the public header).
                results.checkTask(.matchTarget(target), .matchRuleType("CpHeader")) { _ in }

                // Ignore the link.
                results.checkTask(.matchTarget(target), .matchRuleType("Ld")) { _ in }
                results.checkTask(.matchTarget(target), .matchRuleType("GenerateTAPI")) { _ in }
            }
            // Ignore all the auxiliary file tasks.
            results.checkTasks(.matchRuleType("WriteAuxiliaryFile")) { tasks in }
            results.checkTasks(.matchRuleType("ProcessInfoPlistFile")) { _ in }
            // Ignore all the mkdir, symlink, and touch tasks.
            results.checkTasks(.matchRuleType("MkDir")) { tasks in }
            results.checkTasks(.matchRuleType("SymLink")) { tasks in }
            results.checkTasks(.matchRuleType("Touch")) { tasks in }
            // Ignore all Gate tasks.
            results.checkTasks(.matchRuleType("Gate")) { _ in }
            // Ignore all RegisterWithLaunchServices tasks.
            results.checkTasks(.matchRuleType("RegisterWithLaunchServices")) { _ in }
            results.checkTasks(.matchRuleType("RegisterExecutionPolicyException")) { _ in }
            // Ignore all Copy tasks.
            results.checkTasks(.matchRuleType("Copy")) { _ in }
            // Ignore all build directory related tasks.
            results.checkTasks(.matchRuleType("CreateBuildDirectory")) { _ in }
            // Ignore all Extract App Intents Metadata tasks.
            results.checkTasks(.matchRuleType("ExtractAppIntentsMetadata")) { _ in }

            // Ignore other install tasks.
            results.checkTasks(.matchRuleType("SetMode")) { _ in  }
            results.checkTasks(.matchRuleType("SetOwnerAndGroup")) { _ in  }
            results.checkTasks(.matchRuleType("Strip")) { _ in  }

            // Ignore all module interface verification tasks.
            results.checkTasks(.matchRuleType("SwiftDriver Interface Verification")) { _ in }

            // Check there are no other tasks.
            results.checkNoTask()

            // Check there are no diagnostics.
            results.checkNoDiagnostics()
        }
    }

    @Test(.requireSDKs(.macOS))
    func swiftModuleCacheFlags() async throws {
        let swiftCompilerPath = try await self.swiftCompilerPath
        let swiftVersion = try await self.swiftVersion
        let testProject = TestProject(
            "aProject",
            groupTree: TestGroup(
                "SomeFiles", path: "Sources",
                children: [
                    TestFile("Foo.swift"),
                ]),
            buildConfigurations: [
                TestBuildConfiguration(
                    "Debug",
                    buildSettings: [
                        "CODE_SIGN_IDENTITY": "",
                        "PRODUCT_NAME": "$(TARGET_NAME)",
                        "GCC_GENERATE_DEBUGGING_SYMBOLS": "NO",
                        "SWIFT_ENABLE_EXPLICIT_MODULES": "YES",
                        "SWIFT_EXPLICIT_MODULES_OUTPUT_PATH": "/path/to/ExplicitModules",
                        "SDK_EXPLICIT_MODULES_OUTPUT_PATH": "/path/to/SDKExplicitModules",
                    ]),
            ],
            targets: [
                TestStandardTarget(
                    "CoreFoo", type: .framework,
                    buildConfigurations: [
                        TestBuildConfiguration("Debug",
                                               buildSettings: [
                                                "SDKROOT": "macosx",
                                                "SWIFT_VERSION": swiftVersion,
                                               ]),
                    ],
                    buildPhases: [
                        TestSourcesBuildPhase([
                            "Foo.swift",
                        ]),
                    ])
            ])
        let core = try await getCore()
        let tester = try TaskConstructionTester(core, testProject)

        let fs = PseudoFS()

        try await fs.writeFileContents(swiftCompilerPath) { $0 <<< "binary" }
        let arena = ArenaInfo(derivedDataPath: Path("/path/to/DerivedData"), buildProductsPath: Path.root, buildIntermediatesPath: Path.root, pchPath: Path.root, indexRegularBuildProductsPath: nil, indexRegularBuildIntermediatesPath: nil, indexPCHPath: Path.root, indexDataStoreFolderPath: nil, indexEnableDataStore: false)
        await tester.checkBuild(BuildParameters(configuration: "Debug", arena: arena), runDestination: .macOS, fs: fs) { results in
            results.checkTarget("CoreFoo")  { target in
                results.checkTask(.matchTarget(target), .matchRuleType("SwiftDriver Compilation")) { task in
                    task.checkCommandLineContains(["-module-cache-path", "/path/to/ExplicitModules"])
                    if LibSwiftDriver.supportsDriverFlag(spelled: "-clang-scanner-module-cache-path") {
                        task.checkCommandLineContains(["-clang-scanner-module-cache-path", "/path/to/DerivedData/ModuleCache.noindex"])
                    }
                    if LibSwiftDriver.supportsDriverFlag(spelled: "-sdk-module-cache-path") {
                        task.checkCommandLineContains(["-sdk-module-cache-path", "/path/to/SDKExplicitModules"])
                    }

                    // Check module cache pruning options are passed.
                    task.checkCommandLineContains(["-Xcc","-fmodules-prune-interval=86400"])
                    task.checkCommandLineContains(["-Xcc","-fmodules-prune-after=345600"])
                }
            }
            results.checkNoDiagnostics()
        }
    }

    @Test(.requireSDKs(.macOS))
    func swiftLTO() async throws {
        let testProject = try await TestProject(
            "aProject",
            groupTree: TestGroup(
                "SomeFiles", path: "Sources",
                children: [
                    TestFile("Foo.swift"),
                    TestFile("Bar.swift"),
                ]),
            buildConfigurations: [
                TestBuildConfiguration(
                    "Debug",
                    buildSettings: [
                        "CODE_SIGN_IDENTITY": "",
                        "PRODUCT_NAME": "$(TARGET_NAME)",
                        "SWIFT_VERSION": swiftVersion,
                        "LIBTOOL": libtoolPath.str,
                    ]),
            ],
            targets: [
                TestStandardTarget(
                    "CoreFoo", type: .framework,
                    buildPhases: [
                        TestSourcesBuildPhase(["Foo.swift"]),
                        TestFrameworksBuildPhase([TestBuildFile("libBar.a"),])
                    ], dependencies: ["Bar"]),
                TestStandardTarget(
                    "Bar", type: .staticLibrary,
                    buildPhases: [
                        TestSourcesBuildPhase([
                            "Bar.swift",
                        ]),
                    ])
            ])
        let tester = try await TaskConstructionTester(getCore(), testProject)
        let fs = PseudoFS()
        try await fs.writeFileContents(swiftCompilerPath) { $0 <<< "binary" }
        for ltoSetting in ["YES", "YES_THIN"] {
            await tester.checkBuild(BuildParameters(configuration: "Debug", overrides: ["SWIFT_LTO": ltoSetting]), runDestination: .macOS, fs: fs) { results in
                results.checkNoDiagnostics()
                results.checkTarget("Bar") { target in
                    results.checkTask(.matchTarget(target), .matchRuleType("SwiftDriver Compilation")) { compileTask in
                        if ltoSetting == "YES" {
                            compileTask.checkCommandLineContains(["-lto=llvm-full"])
                        } else {
                            compileTask.checkCommandLineContains(["-lto=llvm-thin"])
                        }
                        compileTask.checkOutputs(contain: [.namePattern(.suffix("Bar.bc"))])
                    }
                    results.checkTask(.matchTarget(target), .matchRuleType("Libtool")) { archiverTask in
                        results.checkTaskFollows(archiverTask, .matchTarget(target), .matchRuleType("SwiftDriver Compilation"))
                        archiverTask.checkInputs(contain: [.namePattern(.suffix("Bar.bc"))])
                    }
                }
                results.checkTarget("CoreFoo") { target in
                    results.checkTask(.matchTarget(target), .matchRuleType("SwiftDriver Compilation")) { compileTask in
                        if ltoSetting == "YES" {
                            compileTask.checkCommandLineContains(["-lto=llvm-full"])
                        } else {
                            compileTask.checkCommandLineContains(["-lto=llvm-thin"])
                        }
                        compileTask.checkOutputs(contain: [.namePattern(.suffix("Foo.bc"))])
                    }
                    results.checkTask(.matchTarget(target), .matchRuleType("Ld")) { linkerTask in
                        results.checkTaskFollows(linkerTask, .matchTarget(target), .matchRuleType("SwiftDriver Compilation"))
                        linkerTask.checkInputs(contain: [.namePattern(.suffix("Foo.bc"))])
                        if ltoSetting == "YES_THIN" {
                            linkerTask.checkCommandLineMatches([.anySequence, "-Xlinker", "-cache_path_lto", "-Xlinker", .suffix("/LTOCache"), .anySequence])
                        }
                    }
                }
            }
        }
    }

    /// Check handling of multiple archs.
    func testMultipleArchs(runDestination: RunDestinationInfo, archs: [String], excludedArchs: [String] = [], targetTripleSuffix: String, installObjcHeader: Bool = true, buildLibraryForDistribution: Bool = false, enableWMO: Bool = false, skipInstalledHeaderInterfaceVerification: Bool? = true) async throws {
        let sdkroot = runDestination.sdk
        var buildSettings: [String: String] = try await [
                        "GENERATE_INFOPLIST_FILE": "YES",
                        "PRODUCT_NAME": "$(TARGET_NAME)",
                        "GCC_GENERATE_DEBUGGING_SYMBOLS": "NO",
                        "SWIFT_OBJC_INTERFACE_HEADER_NAME": installObjcHeader ? "$(SWIFT_MODULE_NAME)-Swift.h" : "",
                        "SWIFT_ALLOW_INSTALL_OBJC_HEADER": installObjcHeader ? "YES" : "NO",
                        "TAPI_EXEC": tapiToolPath.str,
                        "BUILD_LIBRARY_FOR_DISTRIBUTION": buildLibraryForDistribution ? "YES" : "NO",
                        "SWIFT_WHOLE_MODULE_OPTIMIZATION": enableWMO ? "YES" : "NO",
                    ]
        if let skipInstalledHeaderInterfaceVerification {
            buildSettings["SWIFT_SKIP_INSTALLED_HEADER_INTERFACE_VERIFICATION"] = skipInstalledHeaderInterfaceVerification ? "YES" : "NO"
        }
        let testProject = try await TestProject(
            "aProject",
            groupTree: TestGroup(
                "SomeFiles", path: "Sources",
                children: [
                    TestFile("Foo.swift"),
                    TestFile("CoreFoo.h"),
                ]),
            buildConfigurations: [
                TestBuildConfiguration(
                    "Debug",
                    buildSettings: buildSettings),
            ],
            targets: [
                TestStandardTarget(
                    "CoreFoo", type: .framework,
                    buildConfigurations: [
                        TestBuildConfiguration("Debug",
                                               buildSettings: [
                                                "SDKROOT": sdkroot,
                                                "DEFINES_MODULE": "YES",
                                                "SWIFT_EXEC": swiftCompilerPath.str,
                                                "SWIFT_VERSION": swiftVersion,
                                                "ARCHS": archs.joined(separator: " "),
                                                "EXCLUDED_ARCHS": excludedArchs.joined(separator: " "),
                                               ]),
                    ],
                    buildPhases: [
                        TestSourcesBuildPhase([
                            "Foo.swift",
                        ]),
                        TestHeadersBuildPhase([
                            TestBuildFile("CoreFoo.h", headerVisibility: .public),
                        ]),
                    ])
            ])
        let tester = try await TaskConstructionTester(getCore(), testProject)
        let SRCROOT = tester.workspace.projects[0].sourceRoot.str

        func configurationDir(configuration: String) -> String {
            "\(configuration)\(runDestination.builtProductsDirSuffix(core: tester.core))"
        }

        // Create files in the filesystem so they're known to exist.
        let fs = PseudoFS()
        try fs.createDirectory(Path("/Users/whoever/Library/MobileDevice/Provisioning Profiles"), recursive: true)
        try fs.write(Path("/Users/whoever/Library/MobileDevice/Provisioning Profiles/8db0e92c-592c-4f06-bfed-9d945841b78d.mobileprovision"), contents: "profile")
        // Setting a correct path for macos
        let frameworkModulesDir = sdkroot == "macosx" ? "Versions/A/Modules" : "Modules"
        let frameworkHeadersDir = sdkroot == "macosx" ? "Versions/A/Headers" : "Headers"
        await tester.checkBuild(BuildParameters(configuration: "Debug", overrides: ["ONLY_ACTIVE_ARCH": "NO"]), runDestination: runDestination, fs: fs) { results in
            results.checkTarget("CoreFoo") { target in
                // We should have one planning per arch.
                for arch in archs {
                    results.checkTaskExists(.matchRule(["SwiftDriver Compilation", "CoreFoo", "normal", arch, "com.apple.xcode.tools.swift.compiler"]))
                    results.checkTaskExists(.matchRule(["SwiftDriver Compilation Requirements", "CoreFoo", "normal", arch, "com.apple.xcode.tools.swift.compiler"]))
                }

                // We should have a Copy of the appropriate arch.
                for arch in archs {
                    results.checkTask(.matchRule(["Copy", "\(SRCROOT)/build/\(configurationDir(configuration: "Debug"))/CoreFoo.framework/\(frameworkModulesDir)/CoreFoo.swiftmodule/\(arch)\(targetTripleSuffix).swiftmodule", "\(SRCROOT)/build/aProject.build/\(configurationDir(configuration: "Debug"))/CoreFoo.build/Objects-normal/\(arch)/CoreFoo.swiftmodule"])) { _ in }
                }

                // Check we only have one task for the Swift generated API header file.
                if installObjcHeader {
                if archs.count > 1 {
                    results.checkTask(.matchRuleType("SwiftMergeGeneratedHeaders"), .matchRuleItemBasename("CoreFoo-Swift.h")) { task in
                        task.checkRuleInfo(["SwiftMergeGeneratedHeaders", "\(SRCROOT)/build/\(configurationDir(configuration: "Debug"))/CoreFoo.framework/\(frameworkHeadersDir)/CoreFoo-Swift.h"] + archs.sorted().map { arch in "\(SRCROOT)/build/aProject.build/\(configurationDir(configuration: "Debug"))/CoreFoo.build/Objects-normal/\(arch)/CoreFoo-Swift.h" })
                    }
                } else {
                    results.checkTask(.matchRuleType("SwiftMergeGeneratedHeaders"), .matchRuleItemBasename("CoreFoo-Swift.h")) { task in
                        task.checkRuleInfo(["SwiftMergeGeneratedHeaders", "\(SRCROOT)/build/\(configurationDir(configuration: "Debug"))/CoreFoo.framework/\(frameworkHeadersDir)/CoreFoo-Swift.h", "\(SRCROOT)/build/aProject.build/\(configurationDir(configuration: "Debug"))/CoreFoo.build/Objects-normal/\(archs[0])/CoreFoo-Swift.h"])
                    }
                }
                }

                // Check that the Compilation Verification task follows MergeHeaders
                if buildLibraryForDistribution {
                    for arch in archs {
                        if installObjcHeader {
                            results.checkTask(.matchRuleType("SwiftDriver Interface Verification"), .matchRuleItem(arch)) { task in
                                results.checkTaskFollows(task, .matchRuleType("SwiftMergeGeneratedHeaders"))
                                results.checkTaskFollows(task, .matchRuleType("SwiftDriver Compilation Requirements"), .matchRuleItem(arch))
                                if skipInstalledHeaderInterfaceVerification != false {
                                    task.checkCommandLineContains(["-no-verify-emitted-module-interface"])
                                } else {
                                    task.checkCommandLineDoesNotContain("-no-verify-emitted-module-interface")
                                }
                            }
                        } else {
                            results.checkTask(.matchRuleType("SwiftDriver Interface Verification"), .matchRuleItem(arch)) { task in
                                results.checkTaskFollows(task, .matchRuleType("SwiftDriver Compilation Requirements"), .matchRuleItem(arch))
                                task.checkCommandLineDoesNotContain("-no-verify-emitted-module-interface")
                            }
                        }
                    }
                }
            }

            for arch in archs.filter({ ["armv7", "armv7s"].contains($0) }) where sdkroot == "iphoneos" {
                results.checkWarning(.equal("The \(arch) architecture is deprecated for your deployment target (iOS \(results.runDestinationSDK.version)). You should update your ARCHS build setting to remove the \(arch) architecture. (in target 'CoreFoo' from project 'aProject')"))
            }
        }
    }

    @Test(.requireSDKs(.macOS), arguments: [true, false])
    func swiftInterfaceVerificationFollowsMergeHeaders(enableWMO: Bool) async throws {
        try await testMultipleArchs(
            runDestination: .macOS,
            archs: ["arm64", "arm64e"],
            targetTripleSuffix: "-apple-macos",
            installObjcHeader: true,
            buildLibraryForDistribution: true,
            enableWMO: enableWMO)
    }

    @Test(.requireSDKs(.macOS), arguments: [true, false])
    func swiftInterfaceVerificationWithoutMergeHeaders(enableWMO: Bool) async throws {
        try await testMultipleArchs(
            runDestination: .macOS,
            archs: ["arm64", "arm64e"],
            targetTripleSuffix: "-apple-macos",
            installObjcHeader: false,
            buildLibraryForDistribution: true,
            enableWMO: enableWMO)
    }

    @Test(.requireSDKs(.macOS), arguments: [true, false])
    func swiftInterfaceVerificationNotSkippedWithInstalledHeader(enableWMO: Bool) async throws {
        try await testMultipleArchs(
            runDestination: .macOS,
            archs: ["arm64", "arm64e"],
            targetTripleSuffix: "-apple-macos",
            installObjcHeader: true,
            buildLibraryForDistribution: true,
            enableWMO: enableWMO,
            skipInstalledHeaderInterfaceVerification: false)
    }

    @Test(.requireSDKs(.macOS), arguments: [true, false])
    func swiftInterfaceVerificationSkippedByDefault(enableWMO: Bool) async throws {
        try await testMultipleArchs(
            runDestination: .macOS,
            archs: ["arm64", "arm64e"],
            targetTripleSuffix: "-apple-macos",
            installObjcHeader: true,
            buildLibraryForDistribution: true,
            enableWMO: enableWMO,
            skipInstalledHeaderInterfaceVerification: nil)
    }

    @Test(.requireSDKs(.iOS))
    func multipleArchs_iOS() async throws {
        try await testMultipleArchs(
            runDestination: .anyiOSDevice,
            archs: ["arm64", "arm64e"],
            targetTripleSuffix: "-apple-ios")
    }

    @Test(.requireSDKs(.watchOS))
    func multipleArchs_watchOS() async throws {
        try await testMultipleArchs(
            runDestination: .anywatchOSDevice,
            archs: ["arm64"],
            targetTripleSuffix: "-apple-watchos")

        try await testMultipleArchs(
            runDestination: .anywatchOSDevice,
            archs: ["arm64_32"],
            targetTripleSuffix: "-apple-watchos")

        try await testMultipleArchs(
            runDestination: .anywatchOSDevice,
            archs: ["arm64", "arm64_32"],
            targetTripleSuffix: "-apple-watchos")
    }

    /// Check handling of Swift combined with explicit module map files.
    @Test(.requireSDKs(.macOS))
    func swiftModuleAndExplicitModuleMap() async throws {
        let testProject = try await TestProject(
            "aProject",
            groupTree: TestGroup(
                "SomeFiles", path: "Sources",
                children: [
                    TestFile("Foo.swift"),
                ]),
            buildConfigurations: [
                TestBuildConfiguration(
                    "Debug",
                    buildSettings: [
                        "GENERATE_INFOPLIST_FILE": "YES",
                        "PRODUCT_NAME": "$(TARGET_NAME)",
                        "MODULEMAP_FILE": "Foo.modulemap",
                    ]),
            ],
            targets: [
                TestStandardTarget(
                    "CoreFoo", type: .framework,
                    buildConfigurations: [
                        TestBuildConfiguration("Debug",
                                               buildSettings: [
                                                "SDKROOT": "macosx",
                                                "DEFINES_MODULE": "YES",
                                                "SWIFT_VERSION": swiftVersion,
                                                "TAPI_EXEC": tapiToolPath.str,
                                               ]),
                    ],
                    buildPhases: [
                        TestSourcesBuildPhase([
                            "Foo.swift",
                        ]),
                    ])
            ])
        let tester = try await TaskConstructionTester(getCore(), testProject)
        let SRCROOT = tester.workspace.projects[0].sourceRoot

        let fs = PseudoFS()
        try await fs.writeFileContents(swiftCompilerPath) { $0 <<< "binary" }
        try fs.createDirectory(SRCROOT, recursive: true)
        try fs.write(SRCROOT.join("Foo.modulemap"), contents: [])

        await tester.checkBuild(runDestination: .macOS, fs: fs) { results in
            results.checkTarget("CoreFoo") { target in
                // Check the Swift planning.
                results.checkTask(.matchTarget(target), .matchRuleType("SwiftDriver Compilation")) { task in
                    task.checkRuleInfo(["SwiftDriver Compilation", "CoreFoo", "normal", results.runDestinationTargetArchitecture, "com.apple.xcode.tools.swift.compiler"])

                    task.checkCommandLineContains([
                        // Import the target's public module, while hiding the Swift generated header.
                        "-import-underlying-module", "-Xcc", "-ivfsoverlay", "-Xcc", "/tmp/Test/aProject/build/aProject.build/Debug/CoreFoo.build/unextended-module-overlay.yaml"])
                }
            }

            // Check there are no diagnostics.
            results.checkNoDiagnostics()
        }
    }

    @Test(.requireSDKs(.macOS))
    func cXXInteropDisablesExplicitModules() async throws {
        let testProject = try await TestProject(
            "aProject",
            groupTree: TestGroup(
                "SomeFiles", path: "Sources",
                children: [
                    TestFile("main.swift"),
                ]),
            buildConfigurations: [
                TestBuildConfiguration(
                    "Debug",
                    buildSettings: [
                        "PRODUCT_NAME": "$(TARGET_NAME)",
                        "SWIFT_ENABLE_EXPLICIT_MODULES": "YES",
                        "_SWIFT_EXPLICIT_MODULES_ALLOW_CXX_INTEROP": "NO",
                    ]),
            ],
            targets: [
                TestStandardTarget(
                    "Exec", type: .commandLineTool,
                    buildConfigurations: [
                        TestBuildConfiguration("Debug",
                                               buildSettings: [
                                                "SWIFT_EXEC": swiftCompilerPath.str,
                                                "SWIFT_VERSION": swiftVersion,
                                               ]),
                    ],
                    buildPhases: [
                        TestSourcesBuildPhase([
                            "main.swift",
                        ]),
                    ])
            ])
        let tester = try await TaskConstructionTester(getCore(), testProject)

        await tester.checkBuild(runDestination: .macOS) { results in
            results.checkTarget("Exec") { target in
                results.checkTask(.matchTarget(target), .matchRuleType("SwiftDriver Compilation Requirements")) { task in
                    task.checkCommandLineContains(["-explicit-module-build"])
                }
            }
            results.checkNoDiagnostics()
        }

        await tester.checkBuild(BuildParameters(configuration: "Debug", overrides: ["SWIFT_OBJC_INTEROP_MODE": "objcxx"]), runDestination: .macOS) { results in
            results.checkTarget("Exec") { target in
                results.checkTask(.matchTarget(target), .matchRuleType("SwiftDriver Compilation Requirements")) { task in
                    task.checkCommandLineDoesNotContain("-explicit-module-build")
                }
            }
            results.checkNoDiagnostics()
        }

        await tester.checkBuild(BuildParameters(configuration: "Debug", overrides: ["OTHER_SWIFT_FLAGS": "-cxx-interoperability-mode=default"]), runDestination: .macOS) { results in
            results.checkTarget("Exec") { target in
                results.checkTask(.matchTarget(target), .matchRuleType("SwiftDriver Compilation Requirements")) { task in
                    task.checkCommandLineDoesNotContain("-explicit-module-build")
                }
            }
            results.checkNoDiagnostics()
        }
    }

    @Test(.requireSDKs(.macOS), .enabled(if: LibSwiftDriver.supportsDriverFlag(spelled: "-incremental-dependency-scan")))
    func optOutIncrementalScanning() async throws {
        let testProject = try await TestProject(
            "aProject",
            groupTree: TestGroup(
                "SomeFiles", path: "Sources",
                children: [
                    TestFile("main.swift"),
                ]),
            buildConfigurations: [
                TestBuildConfiguration(
                    "Debug",
                    buildSettings: [
                        "PRODUCT_NAME": "$(TARGET_NAME)",
                        "SWIFT_ENABLE_EXPLICIT_MODULES": "YES",
                    ]),
            ],
            targets: [
                TestStandardTarget(
                    "Exec", type: .commandLineTool,
                    buildConfigurations: [
                        TestBuildConfiguration("Debug",
                                               buildSettings: [
                                                "SWIFT_EXEC": swiftCompilerPath.str,
                                                "SWIFT_VERSION": swiftVersion,
                                               ]),
                    ],
                    buildPhases: [
                        TestSourcesBuildPhase([
                            "main.swift",
                        ]),
                    ])
            ])
        let tester = try await TaskConstructionTester(getCore(), testProject)

        await tester.checkBuild(BuildParameters(configuration: "Debug", overrides: ["SWIFT_ENABLE_INCREMENTAL_SCAN": "YES"]), runDestination: .macOS) { results in
            results.checkTarget("Exec") { target in
                results.checkTask(.matchTarget(target), .matchRuleType("SwiftDriver Compilation Requirements")) { task in
                    task.checkCommandLineContains(["-explicit-module-build"])
                    task.checkCommandLineContains(["-incremental"])
                    task.checkCommandLineContains(["-incremental-dependency-scan"])
                }
            }
            results.checkNoDiagnostics()
        }

        await tester.checkBuild(runDestination: .macOS) { results in
            results.checkTarget("Exec") { target in
                results.checkTask(.matchTarget(target), .matchRuleType("SwiftDriver Compilation Requirements")) { task in
                    task.checkCommandLineContains(["-explicit-module-build"])
                    task.checkCommandLineContains(["-incremental"])
                    task.checkCommandLineDoesNotContain("-incremental-dependency-scan")
                }
            }
            results.checkNoDiagnostics()
        }
    }

    @Test(.requireSDKs(.macOS))
    func swift4DisablesExplicitModules() async throws {
        let testProject = try await TestProject(
            "aProject",
            groupTree: TestGroup(
                "SomeFiles", path: "Sources",
                children: [
                    TestFile("main.swift"),
                ]),
            buildConfigurations: [
                TestBuildConfiguration(
                    "Debug",
                    buildSettings: [
                        "PRODUCT_NAME": "$(TARGET_NAME)",
                        "SWIFT_ENABLE_EXPLICIT_MODULES": "YES",
                    ]),
            ],
            targets: [
                TestStandardTarget(
                    "Exec", type: .commandLineTool,
                    buildConfigurations: [
                        TestBuildConfiguration("Debug",
                                               buildSettings: [
                                                "SWIFT_EXEC": swiftCompilerPath.str,
                                               ]),
                    ],
                    buildPhases: [
                        TestSourcesBuildPhase([
                            "main.swift",
                        ]),
                    ])
            ])
        let tester = try await TaskConstructionTester(getCore(), testProject)

        await tester.checkBuild(BuildParameters(configuration: "Debug", overrides: ["SWIFT_VERSION": "6.0"]), runDestination: .macOS) { results in
            results.checkTarget("Exec") { target in
                results.checkTask(.matchTarget(target), .matchRuleType("SwiftDriver Compilation Requirements")) { task in
                    task.checkCommandLineContains(["-explicit-module-build"])
                }
            }
            results.checkNoDiagnostics()
        }

        await tester.checkBuild(BuildParameters(configuration: "Debug", overrides: ["SWIFT_VERSION": "5.0"]), runDestination: .macOS) { results in
            results.checkTarget("Exec") { target in
                results.checkTask(.matchTarget(target), .matchRuleType("SwiftDriver Compilation Requirements")) { task in
                    task.checkCommandLineContains(["-explicit-module-build"])
                }
            }
            results.checkNoDiagnostics()
        }

        await tester.checkBuild(BuildParameters(configuration: "Debug", overrides: ["SWIFT_VERSION": "4.0"]), runDestination: .macOS) { results in
            results.checkTarget("Exec") { target in
                results.checkTask(.matchTarget(target), .matchRuleType("SwiftDriver Compilation Requirements")) { task in
                    task.checkCommandLineDoesNotContain("-explicit-module-build")
                }
            }
            results.checkNoDiagnostics()
        }

        await tester.checkBuild(BuildParameters(configuration: "Debug", overrides: ["SWIFT_VERSION": "4.2"]), runDestination: .macOS) { results in
            results.checkTarget("Exec") { target in
                results.checkTask(.matchTarget(target), .matchRuleType("SwiftDriver Compilation Requirements")) { task in
                    task.checkCommandLineDoesNotContain("-explicit-module-build")
                }
            }
            results.checkNoDiagnostics()
        }

        await tester.checkBuild(BuildParameters(configuration: "Debug", overrides: ["SWIFT_VERSION": "4.2", "_SWIFT_EXPLICIT_MODULES_ALLOW_BEFORE_SWIFT_5": "YES"]), runDestination: .macOS) { results in
            results.checkTarget("Exec") { target in
                results.checkTask(.matchTarget(target), .matchRuleType("SwiftDriver Compilation Requirements")) { task in
                    task.checkCommandLineContains(["-explicit-module-build"])
                }
            }
            results.checkNoDiagnostics()
        }
    }

    @Test(.requireSDKs(.host))
    func languageModeOverriddenByOtherSwiftFlags() async throws {
        let testProject = try await TestProject(
            "aProject",
            groupTree: TestGroup(
                "SomeFiles", path: "Sources",
                children: [
                    TestFile("main.swift"),
                ]),
            buildConfigurations: [
                TestBuildConfiguration(
                    "Debug",
                    buildSettings: [
                        "PRODUCT_NAME": "$(TARGET_NAME)",
                    ]),
            ],
            targets: [
                TestStandardTarget(
                    "Exec", type: .commandLineTool,
                    buildConfigurations: [
                        TestBuildConfiguration("Debug",
                                               buildSettings: [
                                                "SWIFT_EXEC": swiftCompilerPath.str,
                                                "SWIFT_VERSION": "5",
                                               ]),
                    ],
                    buildPhases: [
                        TestSourcesBuildPhase([
                            "main.swift",
                        ]),
                    ])
            ])
        let tester = try await TaskConstructionTester(getCore(), testProject)

        await tester.checkBuild(BuildParameters(configuration: "Debug", overrides: ["OTHER_SWIFT_FLAGS": "-swift-version 6"]), runDestination: .host) { results in
            results.checkTarget("Exec") { target in
                results.checkTask(.matchTarget(target), .matchRuleType("SwiftDriver Compilation Requirements")) { task in
                    task.checkCommandLineNoMatch(["-swift-version", "5"])
                    task.checkCommandLineContains(["-swift-version", "6"])
                }
            }
            results.checkWarning(.equal("language mode was overridden by extra Swift flags and may be inconsistent with code generated during the build (in target 'Exec' from project 'aProject')"))
            results.checkNoDiagnostics()
        }

        await tester.checkBuild(BuildParameters(configuration: "Debug", overrides: ["OTHER_SWIFT_FLAGS": "-language-mode 6"]), runDestination: .host) { results in
            results.checkTarget("Exec") { target in
                results.checkTask(.matchTarget(target), .matchRuleType("SwiftDriver Compilation Requirements")) { task in
                    task.checkCommandLineNoMatch(["-swift-version", "5"])
                    task.checkCommandLineContains(["-language-mode", "6"])
                }
            }
            results.checkWarning(.equal("language mode was overridden by extra Swift flags and may be inconsistent with code generated during the build (in target 'Exec' from project 'aProject')"))
            results.checkNoDiagnostics()
        }
    }

    /// Check control of whether Swift module is copied for other targets to use.
    @Test(.requireSDKs(.macOS))
    func swiftModuleNotCopiedWhenAskedNotTo() async throws {
        let testProject = try await TestProject(
            "aProject",
            groupTree: TestGroup(
                "SomeFiles", path: "Sources",
                children: [
                    TestFile("main.swift"),
                ]),
            buildConfigurations: [
                TestBuildConfiguration(
                    "Debug",
                    buildSettings: [
                        "PRODUCT_NAME": "$(TARGET_NAME)",
                    ]),
            ],
            targets: [
                TestStandardTarget(
                    "Exec", type: .commandLineTool,
                    buildConfigurations: [
                        TestBuildConfiguration("Debug",
                                               buildSettings: [
                                                "SWIFT_EXEC": swiftCompilerPath.str,
                                                "SWIFT_VERSION": swiftVersion,
                                                "SWIFT_INSTALL_MODULE": "NO",
                                               ]),
                    ],
                    buildPhases: [
                        TestSourcesBuildPhase([
                            "main.swift",
                        ]),
                    ])
            ])
        let tester = try await TaskConstructionTester(getCore(), testProject)

        let fs = PseudoFS()

        await tester.checkBuild(runDestination: .macOS, fs: fs) { results in
            results.checkTarget("Exec") { target in
                // Check the Swift compile.
                results.checkTask(.matchTarget(target), .matchRuleType("SwiftDriver Compilation Requirements")) { task in
                    task.checkRuleInfo(["SwiftDriver Compilation Requirements", "Exec", "normal", results.runDestinationTargetArchitecture, "com.apple.xcode.tools.swift.compiler"])
                    task.checkOutputs(contain: [.pathPattern(.suffix("Exec.swiftmodule"))])
                }

                // Check that nothing is copying (or in any other way putting) the .swiftmodule into the build directory.
                results.checkNoTask(.matchTarget(target), .matchRuleItemPattern(.contains("/Debug/Exec.swiftmodule/")))
            }

            // Check there are no diagnostics.
            results.checkNoDiagnostics()
        }
    }

    /// Check handling of Swift bridging header.
    @Test(.requireSDKs(.macOS), arguments: [false, true])
    func swiftBridgingHeader(isInternal: Bool) async throws {
        let bridgingHeaderIsInternal = isInternal ? "YES" : "NO"
        let testProject = try await TestProject(
            "aProject",
            groupTree: TestGroup(
                "SomeFiles", path: "Sources",
                children: [
                    TestFile("Foo.swift"),
                ]),
            buildConfigurations: [
                TestBuildConfiguration(
                    "Debug",
                    buildSettings: [
                        "GENERATE_INFOPLIST_FILE": "YES",
                        "PRODUCT_NAME": "$(TARGET_NAME)",
                    ]),
            ],
            targets: [
                TestStandardTarget(
                    "FooApp", type: .application,
                    buildConfigurations: [
                        TestBuildConfiguration("Debug",
                                               buildSettings: [
                                                "SDKROOT": "macosx",
                                                "SWIFT_OBJC_BRIDGING_HEADER": "swift-bridge-header.h",
                                                "SWIFT_BRIDGING_HEADER_IS_INTERNAL": bridgingHeaderIsInternal,
                                                "SWIFT_VERSION": swiftVersion,
                                               ]),
                    ],
                    buildPhases: [
                        TestSourcesBuildPhase([
                            "Foo.swift",
                        ]),
                    ])
            ])
        let tester = try await TaskConstructionTester(getCore(), testProject)
        let SRCROOT = tester.workspace.projects[0].sourceRoot

        let fs = PseudoFS()
        try await fs.writeFileContents(swiftCompilerPath) { $0 <<< "binary" }
        try fs.createDirectory(SRCROOT, recursive: true)
        let bridgeHeader = SRCROOT.join("swift-bridge-header.h")
        try fs.write(bridgeHeader, contents: [])

        await tester.checkBuild(runDestination: .macOS, fs: fs) { results in
            results.checkTarget("FooApp") { target in
                // Check the Swift compile.
                results.checkTask(.matchTarget(target), .matchRuleType("SwiftDriver Compilation")) { task in
                    task.checkRuleInfo(["SwiftDriver Compilation", "FooApp", "normal", results.runDestinationTargetArchitecture, "com.apple.xcode.tools.swift.compiler"])

                    let expectedFlag = isInternal ? "-internal-import-bridging-header" : "-import-objc-header"
                    task.checkCommandLineContains([
                        expectedFlag, bridgeHeader.str])
                    task.checkInputs(contain: [.path(bridgeHeader.str)])
                }
            }

            // Check there are no diagnostics.
            results.checkNoDiagnostics()
        }
    }

    /// Check that the internal bridging header blocklist defaults the listed product types to an internal bridging header, unless the project or module is on the blocklist.
    @Test(.requireSDKs(.macOS), arguments: [false, true])
    func swiftInternalBridgingHeaderBlocklist(hasBlocklist: Bool) async throws {
        try await withTemporaryDirectory { tmpDir in
            func bridgingHeaderTarget(_ name: String, type: TestStandardTarget.TargetType, source: String = "Foo.swift", buildSettings: [String: String] = [:]) -> TestStandardTarget {
                TestStandardTarget(
                    name, type: type,
                    buildConfigurations: [
                        TestBuildConfiguration("Debug", buildSettings: buildSettings.merging([
                            "SWIFT_OBJC_BRIDGING_HEADER": "swift-bridge-header.h",
                        ], uniquingKeysWith: { a, _ in a })),
                    ],
                    buildPhases: [
                        TestSourcesBuildPhase([TestBuildFile(source)]),
                    ])
            }
            let projectBuildConfigurations = try await [
                TestBuildConfiguration(
                    "Debug",
                    buildSettings: [
                        "BLOCKLISTS_PATH": tmpDir.str,
                        "GENERATE_INFOPLIST_FILE": "YES",
                        "LIBTOOL": libtoolPath.str,
                        "PRODUCT_NAME": "$(TARGET_NAME)",
                        "SDKROOT": "macosx",
                        "SWIFT_EXEC": swiftCompilerPath.str,
                        "SWIFT_VERSION": swiftVersion,
                    ]),
            ]
            let testWorkspace = TestWorkspace(
                "Test",
                sourceRoot: tmpDir.join("Test"),
                projects: [
                    TestProject(
                        "aProject",
                        groupTree: TestGroup("SomeFiles", children: [TestFile("Foo.swift")]),
                        buildConfigurations: projectBuildConfigurations,
                        targets: [
                            bridgingHeaderTarget("Fwk", type: .framework),
                            bridgingHeaderTarget("Dylib", type: .dynamicLibrary),
                            bridgingHeaderTarget("StaticFwk", type: .staticFramework),
                            bridgingHeaderTarget("App", type: .application),
                            bridgingHeaderTarget("ListedModule", type: .framework),
                            bridgingHeaderTarget("ExplicitlyInternal", type: .framework, buildSettings: ["SWIFT_BRIDGING_HEADER_IS_INTERNAL": "YES"]),
                        ]),
                    TestProject(
                        "KnownProject",
                        groupTree: TestGroup("SomeFiles", children: [TestFile("Bar.swift")]),
                        buildConfigurations: projectBuildConfigurations,
                        targets: [
                            bridgingHeaderTarget("KnownProjectFwk", type: .framework, source: "Bar.swift"),
                        ]),
                ])

            if hasBlocklist {
                try await localFS.writeFileContents(tmpDir.join("swift-internal-bridging-header.json")) { file in
                    file <<<
                        """
                        {
                            "ProductTypes": ["com.apple.product-type.framework", "com.apple.product-type.library.dynamic"],
                            "KnownFailures": ["KnownProject"],
                            "Modules": ["ListedModule"]
                        }
                        """
                }
            }

            // Construct a custom core to test project identity based matching.
            let core = try await Self.makeCore(registerExtraPlugins: { pluginManager in
                struct TestSettingsBuilderExtension: SettingsBuilderExtension {
                    func matchesAnyProjectIdentities(scope: MacroEvaluationScope, projectIdentities: Set<String>) -> Bool {
                        projectIdentities.contains(scope.evaluate(BuiltinMacros.PROJECT_NAME))
                    }
                }
                pluginManager.register(TestSettingsBuilderExtension(), type: SettingsBuilderExtensionPoint.self)
            })
            let tester = try TaskConstructionTester(core, testWorkspace)

            let fs = PseudoFS()
            try await fs.writeFileContents(swiftCompilerPath) { $0 <<< "binary" }
            for project in tester.workspace.projects {
                try fs.createDirectory(project.sourceRoot, recursive: true)
                try fs.write(project.sourceRoot.join("swift-bridge-header.h"), contents: [])
            }

            let parameters = BuildParameters(configuration: "Debug")
            let buildRequest = BuildRequest(parameters: parameters, buildTargets: tester.workspace.projects.flatMap(\.targets).map({ BuildRequest.BuildTargetInfo(parameters: parameters, target: $0) }), continueBuildingAfterErrors: true, useParallelTargets: true, useImplicitDependencies: false, useDryRun: false)

            let internalTargets: Set<String> = hasBlocklist ? ["Fwk", "Dylib", "StaticFwk", "ExplicitlyInternal"] : ["ExplicitlyInternal"]
            await tester.checkBuild(runDestination: .macOS, buildRequest: buildRequest, fs: fs) { results in
                for project in tester.workspace.projects {
                    let bridgeHeader = project.sourceRoot.join("swift-bridge-header.h")
                    for targetName in project.targets.map(\.name) {
                        results.checkTarget(targetName) { target in
                            results.checkTask(.matchTarget(target), .matchRuleType("SwiftDriver Compilation")) { task in
                                let expectedFlag = internalTargets.contains(targetName) ? "-internal-import-bridging-header" : "-import-objc-header"
                                task.checkCommandLineContains([expectedFlag, bridgeHeader.str])
                            }
                        }
                    }
                }

                if hasBlocklist {
                    results.checkWarning(.equal("The bridging header is imported as internal because public bridging headers are not supported in Framework targets; set 'SWIFT_BRIDGING_HEADER_IS_INTERNAL = YES' to silence this warning (in target 'Fwk' from project 'aProject')"))
                    results.checkWarning(.equal("The bridging header is imported as internal because public bridging headers are not supported in Dynamic Library targets; set 'SWIFT_BRIDGING_HEADER_IS_INTERNAL = YES' to silence this warning (in target 'Dylib' from project 'aProject')"))
                    // Product types based on a listed product type are also included.
                    results.checkWarning(.equal("The bridging header is imported as internal because public bridging headers are not supported in Static Framework targets; set 'SWIFT_BRIDGING_HEADER_IS_INTERNAL = YES' to silence this warning (in target 'StaticFwk' from project 'aProject')"))
                    // Blocklisted modules and projects keep a public bridging header, but are still diagnosed.
                    results.checkWarning(.equal("Importing the bridging header as internal will become a requirement for Framework targets in the future; set 'SWIFT_BRIDGING_HEADER_IS_INTERNAL = YES' (in target 'ListedModule' from project 'aProject')"))
                    results.checkWarning(.equal("Importing the bridging header as internal will become a requirement for Framework targets in the future; set 'SWIFT_BRIDGING_HEADER_IS_INTERNAL = YES' (in target 'KnownProjectFwk' from project 'KnownProject')"))
                }
                results.checkNoDiagnostics()
            }
        }
    }

    /// Check that the path of Swift bridging header is being normalized.
    @Test(.requireSDKs(.macOS))
    func swiftBridgingHeaderPathNormalized() async throws {
        let testProject = try await TestProject(
            "aProject",
            groupTree: TestGroup(
                "SomeFiles", path: "Sources",
                children: [
                    TestFile("Foo.swift"),
                ]),
            buildConfigurations: [
                TestBuildConfiguration(
                    "Debug",
                    buildSettings: [
                        "GENERATE_INFOPLIST_FILE": "YES",
                        "PRODUCT_NAME": "$(TARGET_NAME)",
                    ]),
            ],
            targets: [
                TestStandardTarget(
                    "FooApp", type: .application,
                    buildConfigurations: [
                        TestBuildConfiguration("Debug",
                                               buildSettings: [
                                                "SDKROOT": "macosx",
                                                "SWIFT_OBJC_BRIDGING_HEADER": "../aProject/./swift-bridge-header.h",
                                                "SWIFT_VERSION": swiftVersion,
                                               ]),
                    ],
                    buildPhases: [
                        TestSourcesBuildPhase([
                            "Foo.swift",
                        ]),
                    ])
            ])
        let tester = try await TaskConstructionTester(getCore(), testProject)
        let SRCROOT = tester.workspace.projects[0].sourceRoot

        let fs = PseudoFS()
        try await fs.writeFileContents(swiftCompilerPath) { $0 <<< "binary" }
        try fs.createDirectory(SRCROOT, recursive: true)
        let bridgeHeader = SRCROOT.join("swift-bridge-header.h")
        try fs.write(bridgeHeader, contents: [])

        await tester.checkBuild(runDestination: .macOS, fs: fs) { results in
            results.checkTarget("FooApp") { target in
                // Check the Swift compile.
                results.checkTask(.matchTarget(target), .matchRuleType("SwiftDriver Compilation")) { task in
                    task.checkRuleInfo(["SwiftDriver Compilation", "FooApp", "normal", results.runDestinationTargetArchitecture, "com.apple.xcode.tools.swift.compiler"])

                    task.checkCommandLineContains([
                        "-import-objc-header", bridgeHeader.str])
                }
            }

            // Check there are no diagnostics.
            results.checkNoDiagnostics()
        }
    }

    /// Check control of whether Swift Objective-C interface header is copied for other targets to use.
    @Test(.requireSDKs(.macOS))
    func swiftObjectiveCHeaderInstallation() async throws {
        let testProject = try await TestProject(
            "aProject",
            groupTree: TestGroup(
                "SomeFiles", path: "Sources",
                children: [
                    TestFile("main.swift"),
                ]),
            buildConfigurations: [
                TestBuildConfiguration(
                    "Debug",
                    buildSettings: [
                        "GENERATE_INFOPLIST_FILE": "YES",
                        "PRODUCT_NAME": "$(TARGET_NAME)",
                        "SWIFT_EXEC": swiftCompilerPath.str,
                        "SWIFT_VERSION": swiftVersion,
                        "LIBTOOL": libtoolPath.str,
                    ]),
            ],
            targets: [
                TestAggregateTarget(
                    "All",
                    dependencies: [
                        "DynamicFramework",
                        "StaticFramework",
                        "DynamicFrameworkNoInstallHeader",
                        "StaticFrameworkNoInstallHeader",
                        "DynamicFrameworkNoInstallModule",
                        "StaticFrameworkNoInstallModule",
                    ]),
                TestStandardTarget(
                    "DynamicFramework",
                    type: .framework,
                    buildPhases: [
                        TestSourcesBuildPhase([
                            "main.swift",
                        ]),
                    ]
                ),
                TestStandardTarget(
                    "StaticFramework",
                    type: .staticFramework,
                    buildPhases: [
                        TestSourcesBuildPhase([
                            "main.swift",
                        ]),
                    ]
                ),
                TestStandardTarget(
                    "DynamicFrameworkNoInstallHeader",
                    type: .framework,
                    buildConfigurations: [
                        TestBuildConfiguration("Debug", buildSettings: [
                            "SWIFT_INSTALL_OBJC_HEADER": "NO",
                        ]),
                    ],
                    buildPhases: [
                        TestSourcesBuildPhase([
                            "main.swift",
                        ]),
                    ]
                ),
                TestStandardTarget(
                    "StaticFrameworkNoInstallHeader",
                    type: .staticFramework,
                    buildConfigurations: [
                        TestBuildConfiguration("Debug", buildSettings: [
                            "SWIFT_INSTALL_OBJC_HEADER": "NO",
                        ]),
                    ],
                    buildPhases: [
                        TestSourcesBuildPhase([
                            "main.swift",
                        ]),
                    ]
                ),
                TestStandardTarget(
                    "DynamicFrameworkNoInstallModule",
                    type: .framework,
                    buildConfigurations: [
                        TestBuildConfiguration("Debug", buildSettings: [
                            "SWIFT_INSTALL_MODULE": "NO",
                        ]),
                    ],
                    buildPhases: [
                        TestSourcesBuildPhase([
                            "main.swift",
                        ]),
                    ]
                ),
                TestStandardTarget(
                    "StaticFrameworkNoInstallModule",
                    type: .staticFramework,
                    buildConfigurations: [
                        TestBuildConfiguration("Debug", buildSettings: [
                            "SWIFT_INSTALL_MODULE": "NO",
                        ]),
                    ],
                    buildPhases: [
                        TestSourcesBuildPhase([
                            "main.swift",
                        ]),
                    ]
                ),
            ])
        let tester = try await TaskConstructionTester(getCore(), testProject)

        let fs = PseudoFS()

        await tester.checkBuild(runDestination: .macOS, fs: fs) { results in
            // Check that dynamic and static frameworks get their header and module installed by default

            results.checkTarget("DynamicFramework") { target in
                results.checkTask(.matchTarget(target), .matchRuleType("SwiftMergeGeneratedHeaders")) { task in
                    task.checkOutputs([
                        .path("/tmp/Test/aProject/build/Debug/DynamicFramework.framework/Versions/A/Headers/DynamicFramework-Swift.h"),
                    ])
                }

                results.checkTask(.matchTarget(target), .matchRuleType("Copy"), .matchRuleItemPattern(.suffix(".swiftmodule"))) { task in
                    task.checkRuleInfo(["Copy", "/tmp/Test/aProject/build/Debug/DynamicFramework.framework/Versions/A/Modules/DynamicFramework.swiftmodule/\(results.runDestinationTargetArchitecture)-apple-macos.swiftmodule", "/tmp/Test/aProject/build/aProject.build/Debug/DynamicFramework.build/Objects-normal/\(results.runDestinationTargetArchitecture)/DynamicFramework.swiftmodule"])
                }
            }

            results.checkTarget("StaticFramework") { target in
                results.checkTask(.matchTarget(target), .matchRuleType("SwiftMergeGeneratedHeaders")) { task in
                    task.checkOutputs([
                        .path("/tmp/Test/aProject/build/Debug/StaticFramework.framework/Versions/A/Headers/StaticFramework-Swift.h"),
                    ])
                }

                results.checkTask(.matchTarget(target), .matchRuleType("Copy"), .matchRuleItemPattern(.suffix(".swiftmodule"))) { task in
                    task.checkRuleInfo(["Copy", "/tmp/Test/aProject/build/Debug/StaticFramework.framework/Versions/A/Modules/StaticFramework.swiftmodule/\(results.runDestinationTargetArchitecture)-apple-macos.swiftmodule", "/tmp/Test/aProject/build/aProject.build/Debug/StaticFramework.build/Objects-normal/\(results.runDestinationTargetArchitecture)/StaticFramework.swiftmodule"])
                }
            }

            // Check that dynamic and static frameworks don't get their header and module installed when requested

            results.checkTarget("DynamicFrameworkNoInstallHeader") { target in
                results.checkTask(.matchTarget(target), .matchRuleType("SwiftMergeGeneratedHeaders")) { task in
                    task.checkOutputs([
                        .path("/tmp/Test/aProject/build/aProject.build/Debug/DynamicFrameworkNoInstallHeader.build/DerivedSources/DynamicFrameworkNoInstallHeader-Swift.h"),
                    ])
                }
            }

            results.checkTarget("StaticFrameworkNoInstallHeader") { target in
                results.checkTask(.matchTarget(target), .matchRuleType("SwiftMergeGeneratedHeaders")) { task in
                    task.checkOutputs([
                        .path("/tmp/Test/aProject/build/aProject.build/Debug/StaticFrameworkNoInstallHeader.build/DerivedSources/StaticFrameworkNoInstallHeader-Swift.h"),
                    ])
                }
            }

            results.checkTarget("DynamicFrameworkNoInstallModule") { target in
                results.checkNoTask(.matchTarget(target), .matchRuleType("SwiftMergeGeneratedHeaders"))
                results.checkNoTask(.matchTarget(target), .matchRuleType("Copy"), .matchRuleItemPattern(.suffix(".swiftmodule")))
            }

            results.checkTarget("StaticFrameworkNoInstallModule") { target in
                results.checkNoTask(.matchTarget(target), .matchRuleType("SwiftMergeGeneratedHeaders"))
                results.checkNoTask(.matchTarget(target), .matchRuleType("Copy"), .matchRuleItemPattern(.suffix(".swiftmodule")))
            }

            // Check there are no diagnostics.
            results.checkNoDiagnostics()
        }
    }

    @Test(.requireSDKs(.macOS), .requireXcode26())
    func emitConstValues() async throws {
        let sdkRoot = "macosx"
        let swiftCompilerPath = try await self.swiftCompilerPath
        let swiftVersion = try await self.swiftVersion
        let swiftFeatures = try await self.swiftFeatures
        let testProject = TestProject(
            "ProjectName",
            groupTree: TestGroup(
                "SomeFiles", path: "Sources",
                children: [
                    TestFile("TestFile.swift"),
                ]),
            targets: [
                TestStandardTarget(
                    "TestTarget",
                    type: .framework,
                    buildConfigurations: [
                        TestBuildConfiguration("Debug", buildSettings: [
                            "CODE_SIGNING_ALLOWED": "NO",
                            "PRODUCT_NAME": "TestProduct",
                            "ARCHS": "x86_64",
                            "SWIFT_VERSION": swiftVersion,
                            "SDKROOT": sdkRoot,
                            "SWIFT_EXEC": swiftCompilerPath.str,
                            "SWIFT_ENABLE_EMIT_CONST_VALUES": "YES",
                            "SWIFT_EMIT_CONST_VALUE_PROTOCOLS": "Foo Bar",
                            "MACOSX_DEPLOYMENT_TARGET": "26.0",
                        ]),
                    ],
                    buildPhases: [
                        TestSourcesBuildPhase([
                            TestBuildFile("TestFile.swift"),
                        ]),
                    ])
            ])

        let tester = try await TaskConstructionTester(getCore(), testProject)
        let SRCROOT = tester.workspace.projects[0].sourceRoot.str
        await tester.checkBuild(runDestination: .macOS) { results in
            results.checkTarget("TestTarget") { target in
                // Check the compilation command-line effects
                results.checkTask(.matchTarget(target), .matchRuleType("SwiftDriver Compilation")) { task in
                    results.checkNoDiagnostics()
                    if swiftFeatures.has(.emitContValuesSidecar) {
                        task.checkCommandLineContains(["-emit-const-values"])
                        task.checkCommandLineMatches([.or("-const-gather-protocols-file", "-const-gather-protocols-list")])
                    } else {
                        task.checkCommandLineDoesNotContain("-emit-const-values")
                        task.checkCommandLineDoesNotContain("-const-gather-protocols-file")
                        task.checkCommandLineDoesNotContain("-const-gather-protocols-list")
                    }
                }

                if swiftFeatures.has(.emitContValuesSidecar) {
                    // Verify protocol list specification contents
                    results.checkWriteAuxiliaryFileTask(.matchTarget(target), .matchRule(["WriteAuxiliaryFile", "\(SRCROOT)/build/ProjectName.build/Debug/TestTarget.build/Objects-normal/x86_64/TestTarget_const_extract_protocols.json"])) { task, contents in
                        guard let plist = try? PropertyList.fromJSONData(contents),
                              let array = plist.arrayValue else {
                            Issue.record("could not convert output file map from JSON to plist array")
                            return
                        }
                        #expect(array.contains(.plString("Foo")))
                        #expect(array.contains(.plString("Bar")))
                    }
                }

                // Verify output file map contents
                results.checkWriteAuxiliaryFileTask(.matchTarget(target), .matchRule(["WriteAuxiliaryFile", "\(SRCROOT)/build/ProjectName.build/Debug/TestTarget.build/Objects-normal/x86_64/TestTarget-OutputFileMap.json"])) { task, contents in
                    guard let plist = try? PropertyList.fromJSONData(contents),
                          let dict = plist.dictValue else {
                        Issue.record("could not convert output file map from JSON to plist dictionary")
                        return
                    }

                    let filepath = "\(SRCROOT)/Sources/TestFile.swift"
                    let filename = Path(filepath).basenameWithoutSuffix
                    if let fileDict = dict[filepath]?.dictValue {
                        #expect(fileDict["object"]?.stringValue == "\(SRCROOT)/build/ProjectName.build/Debug/TestTarget.build/Objects-normal/x86_64/\(filename).o")
                        if swiftFeatures.has(.emitContValuesSidecar) {
                            #expect(fileDict["const-values"]?.stringValue == "\(SRCROOT)/build/ProjectName.build/Debug/TestTarget.build/Objects-normal/x86_64/\(filename).swiftconstvalues")
                        } else {
                            #expect(fileDict["const-values"] == nil)
                        }
                    }
                    else {
                        Issue.record("output file map does not contain a dictionary for '\(filename).swift'")
                    }

                }
            }
        }
    }

    @Test(.requireSDKs(.macOS), .requireXcode26())
    func autolinkingFlags() async throws {
        let testProject = try await TestProject(
            "ProjectName",
            groupTree: TestGroup(
                "SomeFiles", path: "Sources",
                children: [
                    TestFile("TestFile.swift"),
                ]),
            targets: [
                TestStandardTarget(
                    "TestTarget",
                    type: .framework,
                    buildConfigurations: [
                        TestBuildConfiguration("Debug", buildSettings: [
                            "CODE_SIGNING_ALLOWED": "NO",
                            "PRODUCT_NAME": "TestProduct",
                            "ARCHS": "x86_64",
                            "SWIFT_VERSION": swiftVersion,
                            "SDKROOT": "macosx",
                            "SWIFT_EXEC": swiftCompilerPath.str,
                            "MACOSX_DEPLOYMENT_TARGET": "26.0",
                        ]),
                    ],
                    buildPhases: [
                        TestSourcesBuildPhase([
                            TestBuildFile("TestFile.swift"),
                        ]),
                    ])
            ])

        let tester = try await TaskConstructionTester(getCore(), testProject)
        await tester.checkBuild(runDestination: .macOS) { results in
            results.checkNoDiagnostics()
            results.checkTarget("TestTarget") { target in
                results.checkTask(.matchTarget(target), .matchRuleType("SwiftDriver Compilation")) { task in
                    task.checkCommandLineDoesNotContain("-disable-all-autolinking")
                }
            }
        }
        await tester.checkBuild(BuildParameters(configuration: "Debug", overrides: ["SWIFT_MODULES_AUTOLINK": "NO"]), runDestination: .macOS) { results in
            results.checkNoDiagnostics()
            results.checkTarget("TestTarget") { target in
                results.checkTask(.matchTarget(target), .matchRuleType("SwiftDriver Compilation")) { task in
                    task.checkCommandLineContains(["-Xfrontend", "-disable-all-autolinking"])
                }
            }
        }
        await tester.checkBuild(BuildParameters(configuration: "Debug", overrides: ["SWIFT_SKIP_AUTOLINKING_ALL_FRAMEWORKS": "YES"]), runDestination: .macOS) { results in
            results.checkNoDiagnostics()
            results.checkTarget("TestTarget") { target in
                results.checkTask(.matchTarget(target), .matchRuleType("SwiftDriver Compilation")) { task in
                    task.checkCommandLineContains(["-Xfrontend", "-disable-autolink-frameworks"])
                }
            }
        }
        await tester.checkBuild(BuildParameters(configuration: "Debug", overrides: ["SWIFT_SKIP_AUTOLINKING_FRAMEWORKS": "Foundation"]), runDestination: .macOS) { results in
            results.checkNoDiagnostics()
            results.checkTarget("TestTarget") { target in
                results.checkTask(.matchTarget(target), .matchRuleType("SwiftDriver Compilation")) { task in
                    task.checkCommandLineContains(["-Xfrontend", "-disable-autolink-framework", "-Xfrontend", "Foundation"])
                }
            }
        }
        await tester.checkBuild(BuildParameters(configuration: "Debug", overrides: ["SWIFT_SKIP_AUTOLINKING_LIBRARIES": "Bar"]), runDestination: .macOS) { results in
            results.checkNoDiagnostics()
            results.checkTarget("TestTarget") { target in
                results.checkTask(.matchTarget(target), .matchRuleType("SwiftDriver Compilation")) { task in
                    task.checkCommandLineContains(["-Xfrontend", "-disable-autolink-library", "-Xfrontend", "Bar"])
                }
            }
        }
    }

    @Test(.requireSDKs(.macOS))
    func diagnosticMessageLength() async throws {
        let testProject = try await TestProject(
            "ProjectName",
            groupTree: TestGroup(
                "SomeFiles", path: "Sources",
                children: [
                    TestFile("TestFile.swift"),
                    TestFile("TestFile.c"),
                ]),
            targets: [
                TestStandardTarget(
                    "TestTarget",
                    type: .framework,
                    buildConfigurations: [
                        TestBuildConfiguration("Debug", buildSettings: [
                            "CODE_SIGNING_ALLOWED": "NO",
                            "PRODUCT_NAME": "TestProduct",
                            "ARCHS": "arm64",
                            "SWIFT_VERSION": swiftVersion,
                            "SDKROOT": "macosx",
                            "SWIFT_EXEC": swiftCompilerPath.str,
                        ]),
                    ],
                    buildPhases: [
                        TestSourcesBuildPhase([
                            TestBuildFile("TestFile.swift"),
                            TestBuildFile("TestFile.c"),
                        ]),
                    ])
            ])

        let tester = try await TaskConstructionTester(getCore(), testProject)

        // swift_clang_diagnostic_message_length defaults to diagnostic_message_length, so both get the same message length.
        await tester.checkBuild(runDestination: .macOS) { results in
            results.checkNoDiagnostics()
            results.checkTarget("TestTarget") { target in
                for ruleType in ["SwiftDriver Compilation Requirements", "SwiftDriver Compilation"] {
                    results.checkTask(.matchTarget(target), .matchRuleType(ruleType)) { task in
                        task.checkCommandLineContains(["-Xcc", "-fmessage-length=0"])
                    }
                }
                results.checkTask(.matchTarget(target), .matchRuleType("CompileC")) { task in
                    task.checkCommandLineContains(["-fmessage-length=0"])
                }
            }
        }
        await tester.checkBuild(BuildParameters(configuration: "Debug", overrides: ["diagnostic_message_length": "120"]), runDestination: .macOS) { results in
            results.checkNoDiagnostics()
            results.checkTarget("TestTarget") { target in
                for ruleType in ["SwiftDriver Compilation Requirements", "SwiftDriver Compilation"] {
                    results.checkTask(.matchTarget(target), .matchRuleType(ruleType)) { task in
                        task.checkCommandLineContains(["-Xcc", "-fmessage-length=120"])
                    }
                }
                results.checkTask(.matchTarget(target), .matchRuleType("CompileC")) { task in
                    task.checkCommandLineContains(["-fmessage-length=120"])
                }
            }
        }
        await tester.checkBuild(BuildParameters(configuration: "Debug", overrides: ["diagnostic_message_length": ""]), runDestination: .macOS) { results in
            results.checkNoDiagnostics()
            results.checkTarget("TestTarget") { target in
                for ruleType in ["SwiftDriver Compilation Requirements", "SwiftDriver Compilation", "CompileC"] {
                    results.checkTask(.matchTarget(target), .matchRuleType(ruleType)) { task in
                        task.checkCommandLineNoMatch([.anySequence, .prefix("-fmessage-length"), .anySequence])
                    }
                }
            }
        }
        await tester.checkBuild(BuildParameters(configuration: "Debug", overrides: ["swift_clang_diagnostic_message_length": "120"]), runDestination: .macOS) { results in
            results.checkNoDiagnostics()
            results.checkTarget("TestTarget") { target in
                for ruleType in ["SwiftDriver Compilation Requirements", "SwiftDriver Compilation"] {
                    results.checkTask(.matchTarget(target), .matchRuleType(ruleType)) { task in
                        task.checkCommandLineContains(["-Xcc", "-fmessage-length=120"])
                    }
                }
                results.checkTask(.matchTarget(target), .matchRuleType("CompileC")) { task in
                    task.checkCommandLineContains(["-fmessage-length=0"])
                }
            }
        }
    }

    @Test(.requireSDKs(.macOS), .requireXcode26())
    func installAPISetting() async throws {
        let sdkRoot = "macosx"
        let testProject = try await TestProject(
            "ProjectName",
            groupTree: TestGroup(
                "SomeFiles", path: "Sources",
                children: [
                    TestFile("File2.swift"),
                ]),
            targets: [
                TestStandardTarget(
                    "TargetName",
                    type: .framework,
                    buildConfigurations: [
                        TestBuildConfiguration("Debug", buildSettings: [
                            "GENERATE_INFOPLIST_FILE": "YES",
                            "PRODUCT_NAME": "ProductName",
                            "ARCHS": "x86_64",
                            "SWIFT_EXEC": swiftCompilerPath.str,
                            "SWIFT_VERSION": swiftVersion,
                            "TAPI_EXEC": tapiToolPath.str,
                            "SUPPORTS_TEXT_BASED_API": "YES",
                            "SDKROOT": sdkRoot,
                            "MACOSX_DEPLOYMENT_TARGET": "26.0",
                        ]),
                    ],
                    buildPhases: [
                        TestSourcesBuildPhase([
                            TestBuildFile("File2.swift"),
                        ]),
                    ])
            ])

        let tester = try await TaskConstructionTester(getCore(), testProject)

        let params = BuildParameters(action: .installAPI, configuration: "Debug")
        await tester.checkBuild(params, runDestination: .macOS) { results in
            results.checkTarget("TargetName") { target in
                results.checkTask(.matchTarget(target), .matchRuleType("SwiftDriver Compilation Requirements")) { task in
                    task.checkCommandLineContains(["-emit-tbd-path"])
                    task.checkCommandLineContains(["-experimental-skip-non-inlinable-function-bodies"])
                    results.checkNoDiagnostics()
                }
            }
        }

        await tester.checkBuild(runDestination: .macOS) { results in
            results.checkTarget("TargetName") { target in
                results.checkTask(.matchTarget(target), .matchRuleType("SwiftDriver Compilation Requirements")) { task in
                    task.checkCommandLineContains(["-emit-tbd-path"])
                    task.checkCommandLineDoesNotContain("-experimental-skip-non-inlinable-function-bodies")
                    results.checkNoDiagnostics()
                }
            }
        }
    }

    private func createTester(swiftVersion: String) async throws -> TaskConstructionTester {
        let testProject = try await TestProject(
            "ProjectName",
            groupTree: TestGroup(
                "SomeFiles", path: "Sources",
                children: [
                    TestFile("File1.m"),
                    TestFile("File2.swift"),
                ]),
            targets: [
                TestStandardTarget(
                    "TargetName",
                    type: .framework,
                    buildConfigurations: [
                        TestBuildConfiguration("Debug", buildSettings: [
                            "GENERATE_INFOPLIST_FILE": "YES",
                            "PRODUCT_NAME": "ProductName",
                            "ARCHS": "x86_64",
                            "SWIFT_EXEC": swiftCompilerPath.str,
                            "SWIFT_VERSION": swiftVersion,
                            "TAPI_EXEC": tapiToolPath.str,
                            "MACOSX_DEPLOYMENT_TARGET": "26.0",
                        ]),
                    ],
                    buildPhases: [
                        TestSourcesBuildPhase([
                            TestBuildFile("File1.m"),
                            TestBuildFile("File2.swift"),
                        ]),
                    ])
            ])
        return try await TaskConstructionTester(getCore(), testProject)
    }

    @Test(.requireSDKs(.macOS), .requireXcode26())
    func emptySwiftVersion() async throws {
        let tester = try await createTester(swiftVersion: "")
        await tester.checkBuild(runDestination: .macOS) { results in
            results.checkError(.prefix("SWIFT_VERSION \'\' is unsupported"))
        }
    }

    @Test(.requireSDKs(.macOS), .requireXcode26())
    func unsupportedSwiftVersion() async throws {
        let tester = try await createTester(swiftVersion: "1.1")
        await tester.checkBuild(runDestination: .macOS) { results in
            results.checkError(.prefix("SWIFT_VERSION \'1.1\' is unsupported"))
        }
    }

    @Test(.requireSDKs(.macOS), .requireXcode26())
    func unparseableSwiftVersion() async throws {
        let tester = try await createTester(swiftVersion: "test")
        await tester.checkBuild(runDestination: .macOS) { results in
            results.checkError(.prefix("SWIFT_VERSION \'test\' is unsupported"))
        }
    }

    @Test(.requireSDKs(.macOS), .requireXcode26())
    func minorSwiftVersions() async throws {
        let tester = try await createTester(swiftVersion: "4.1")
        await tester.checkBuild(BuildParameters(configuration: "Debug", overrides: ["GENERATE_INFOPLIST_FILE": "YES"]), runDestination: .macOS) { results in
            results.checkNoDiagnostics()
        }
    }

    // Checks that we pass `-add_ast_path` for each Swift module we link when linking statically.
    @Test(.requireSDKs(.macOS), .skipIfHasSwiftFeature(.debugInfoExplicitDependency))
    func swiftAstPathForStaticLibraries() async throws {
        let testProject = try await TestProject(
            "Test",
            groupTree: TestGroup(
                "SomeFiles", path: "Sources",
                children: [
                    TestFile("File1.swift"),
                    TestFile("File2.swift"),
                    TestFile("File3.swift"),
                ]),
            buildConfigurations: [
                TestBuildConfiguration("Debug", buildSettings: [
                    "SWIFT_EXEC": swiftCompilerPath.str,
                    "SWIFT_VERSION": swiftVersion,
                    "PRODUCT_NAME": "$(TARGET_NAME)",
                ]),
            ],
            targets: [
                TestStandardTarget(
                    "Executable",
                    type: .commandLineTool,
                    buildPhases: [
                        TestSourcesBuildPhase([TestBuildFile("File1.swift")]),
                        TestFrameworksBuildPhase([
                            TestBuildFile("libFirstLib.a"),
                            TestBuildFile("libSecondLib.a")])
                    ]),
                TestStandardTarget(
                    "FirstLib",
                    type: .staticLibrary,
                    buildPhases: [
                        TestSourcesBuildPhase([TestBuildFile("File2.swift")])
                    ]),
                TestStandardTarget(
                    "SecondLib",
                    type: .staticLibrary,
                    buildPhases: [
                        TestSourcesBuildPhase([TestBuildFile("File3.swift")])
                    ]),
            ])

        let tester = try await TaskConstructionTester(getCore(), testProject)
        await tester.checkBuild(runDestination: .macOS) { results in
            results.checkNoDiagnostics()
            results.checkTarget("Executable") { target in
                results.checkTask(.matchTarget(target), .matchRuleType("Ld")) { task in
                    let commandLine = task.commandLine.map { $0.asString }
                    let modules = commandLine.indices.filter { commandLine[$0] == "-add_ast_path" }.map { $0.advanced(by: 2) }.map { commandLine[$0] }
                    let expectedModules = results.workspace.projects.first?.targets.map { "/tmp/Test/Test/build/Test.build/Debug/\($0.name).build/Objects-normal/\(results.runDestinationTargetArchitecture)/\($0.name).swiftmodule" }
                    #expect(expectedModules == modules)
                }
            }
        }
    }

    // Checks that we pass `-add_ast_path` for each Swift module we link when linking statically.
    @Test(.requireSDKs(.iOS, .watchOS), .skipIfHasSwiftFeature(.debugInfoExplicitDependency))
    func swiftAstPathForStaticLibrariesMultiPlatform() async throws {
        let testProject = try await TestProject(
            "Test",
            groupTree: TestGroup(
                "SomeFiles", path: "Sources",
                children: [
                    TestFile("File1.swift"),
                    TestFile("File2.swift"),
                    TestFile("File3.swift"),
                    TestFile("SwiftyJSON.swift")
                ]),
            buildConfigurations: [
                TestBuildConfiguration("Debug", buildSettings: [
                    "GENERATE_INFOPLIST_FILE": "YES",
                    "CODE_SIGNING_ALLOWED": "NO",
                    "SWIFT_EXEC": swiftCompilerPath.str,
                    "SWIFT_VERSION": swiftVersion,
                    "PRODUCT_NAME": "$(TARGET_NAME)",
                    "SDKROOT": "auto",
                    "SDK_VARIANT": "auto",
                    "SUPPORTED_PLATFORMS": "$(AVAILABLE_PLATFORMS)",
                ]),
            ],
            targets: [
                TestStandardTarget(
                    "Executable",
                    type: .application,
                    buildConfigurations: [
                        TestBuildConfiguration("Debug", buildSettings: [
                            "SDKROOT": "iphoneos",
                            "SUPPORTED_PLATFORMS": "iphoneos iphonesimulator",
                        ])
                    ],
                    buildPhases: [
                        TestSourcesBuildPhase([TestBuildFile("File1.swift")]),
                        TestFrameworksBuildPhase([
                            TestBuildFile("libFirstLib.a"),
                            TestBuildFile("libSecondLib.a"),
                        ]),
                    ],
                    dependencies: ["WatchExecutable"]),
                TestStandardTarget(
                    "WatchExecutable",
                    type: .applicationExtension,
                    buildConfigurations: [
                        TestBuildConfiguration("Debug", buildSettings: [
                            "SDKROOT": "watchos",
                            "SUPPORTED_PLATFORMS": "watchos watchsimulator",
                        ])
                    ],
                    buildPhases: [
                        TestSourcesBuildPhase([TestBuildFile("File1.swift")]),
                        TestFrameworksBuildPhase([
                            TestBuildFile("libFirstLib.a"),
                            TestBuildFile("libSecondLib.a"),
                        ]),
                    ]),
                TestStandardTarget(
                    "FirstLib",
                    type: .staticLibrary,
                    buildPhases: [
                        TestSourcesBuildPhase([TestBuildFile("File2.swift")])
                    ]),
                TestStandardTarget(
                    "SecondLib",
                    type: .staticLibrary,
                    buildPhases: [
                        TestSourcesBuildPhase([TestBuildFile("File3.swift")])
                    ]),
            ])

        let tester = try await TaskConstructionTester(getCore(), testProject)
        await tester.checkBuild(BuildParameters(action: .build, configuration: "Debug"), runDestination: .iOSSimulator) { results in
            results.checkNoDiagnostics()
            results.checkTarget("Executable") { target in
                results.checkTask(.matchTarget(target), .matchRuleType("Ld")) { task in
                    let commandLine = task.commandLine.map { $0.asString }
                    let modules = commandLine.indices.filter { commandLine[$0] == "-add_ast_path" }.map { $0.advanced(by: 2) }.map { commandLine[$0] }
                    let expectedModules = results.workspace.projects.first?.targets.filter { $0.name != "WatchExecutable" }.map { "/tmp/Test/Test/build/Test.build/Debug-iphonesimulator/\($0.name).build/Objects-normal/\(results.runDestinationTargetArchitecture)/\($0.name.replacingOccurrences(of: ":", with: "_")).swiftmodule" }
                    #expect(expectedModules == modules)
                }
            }
            results.checkTarget("WatchExecutable") { target in
                results.checkTask(.matchTarget(target), .matchRuleType("Ld"), .matchRuleItem(results.runDestinationTargetArchitecture)) { task in
                    let commandLine = task.commandLine.map { $0.asString }
                    let modules = commandLine.indices.filter { commandLine[$0] == "-add_ast_path" }.map { $0.advanced(by: 2) }.map { commandLine[$0] }
                    let expectedModules = results.workspace.projects.first?.targets.filter { $0.name != "Executable" }.map { "/tmp/Test/Test/build/Test.build/Debug-watchsimulator/\($0.name).build/Objects-normal/\(results.runDestinationTargetArchitecture)/\($0.name.replacingOccurrences(of: ":", with: "_")).swiftmodule" }
                    #expect(expectedModules == modules)
                }
                results.checkNoTask(.matchTarget(target), .matchRuleType("Ld"), .matchRuleItem(results.runDestinationTargetArchitecture))
            }
        }
    }

    @Test(.requireSDKs(.macOS))
    func commandLineSwiftFileList() async throws {
        let testProject = try await TestProject(
            "aProject",
            groupTree: TestGroup(
                "SomeFiles",
                children: [
                    TestFile("main.swift"),
                    TestFile("foo.swift"),
                    TestFile("bar.swift"),
                ]),
            buildConfigurations: [
                TestBuildConfiguration(
                    "Debug",
                    buildSettings: [
                        "GENERATE_INFOPLIST_FILE": "YES",
                        "CODE_SIGN_IDENTITY": "",
                        "PRODUCT_NAME": "$(TARGET_NAME)",
                        "GCC_GENERATE_DEBUGGING_SYMBOLS": "NO",
                        "CURRENT_PROJECT_VERSION": "3.1",
                        "SWIFT_EXEC": swiftCompilerPath.str,
                        "SWIFT_VERSION": swiftVersion,
                        "USE_SWIFT_RESPONSE_FILE": "YES",
                        // remove in 51621328
                        "SWIFT_RESPONSE_FILE_PATH": "$(SWIFT_RESPONSE_FILE_PATH_$(variant)_$(arch))",
                    ])],
            targets: [
                TestStandardTarget(
                    "AppTarget",
                    type: .application,
                    buildConfigurations: [
                        TestBuildConfiguration("Debug",
                                               buildSettings: [
                                                "VERSIONING_SYSTEM": "apple-generic",
                                               ]),
                    ],
                    buildPhases: [
                        TestSourcesBuildPhase([
                            "main.swift",
                            "foo.swift",
                            "bar.swift",
                        ])
                    ])
            ])
        let tester = try await TaskConstructionTester(getCore(), testProject)
        let SRCROOT = tester.workspace.projects[0].sourceRoot.str

        // Check the debug build.
        try await tester.checkBuild(runDestination: .macOS) { results in
            results.checkWriteAuxiliaryFileTask(.matchRule(["WriteAuxiliaryFile", "\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/Objects-normal/\(results.runDestinationTargetArchitecture)/AppTarget.SwiftFileList"])) { task, contents in task.checkOutputs([.pathPattern(.suffix("Objects-normal/\(results.runDestinationTargetArchitecture)/AppTarget.SwiftFileList"))])

                #expect(contents.asString.components(separatedBy: .newlines).dropLast().sorted() == ["\(SRCROOT)/bar.swift", "\(SRCROOT)/foo.swift", "\(SRCROOT)/main.swift"])
            }

            try results.checkTask(.matchRule(["SwiftDriver Compilation Requirements", "AppTarget", "normal", results.runDestinationTargetArchitecture, "com.apple.xcode.tools.swift.compiler"])) { task in
                task.checkInputs(contain: [.pathPattern(.suffix("main.swift")), .pathPattern(.suffix("foo.swift")), .pathPattern(.suffix("bar.swift")), .pathPattern(.suffix("Objects-normal/\(results.runDestinationTargetArchitecture)/AppTarget.SwiftFileList"))])

                for pattern in [StringPattern.suffix("main.swift"), .suffix("foo.swift"), .contains("bar.swift")] {
                    #expect(!task.commandLineAsStrings.contains(where: { pattern ~= $0 }), "Expected that the command line for Swift compiler invocations doesn't contain input files beside the response file, but found an argument matching \(pattern).")
                }

                // Test indexing - should still contain the individual file paths!
                let indexingInfo = task.generateIndexingInfo(input: .fullInfo).sorted(by: { (lhs, rhs) in lhs.path < rhs.path })
                #expect(indexingInfo.count == 3, "Expected to get indexing info for all input files.")
                XCTAssertMatch(indexingInfo[0].path.str, .suffix("bar.swift"))
                XCTAssertMatch(indexingInfo[1].path.str, .suffix("foo.swift"))
                XCTAssertMatch(indexingInfo[2].path.str, .suffix("main.swift"))

                let swiftIndexingInfo = indexingInfo.compactMap { $0.indexingInfo as? SwiftSourceFileIndexingInfo }
                #expect(swiftIndexingInfo.count == 3, "Expected that every indexing info for a Swift file is of type \(SwiftSourceFileIndexingInfo.self)")
                XCTAssertMatch(swiftIndexingInfo[0].propertyListItem.dictValue?["outputFilePath"]?.stringValue, .suffix("bar.o"))
                XCTAssertMatch(swiftIndexingInfo[1].propertyListItem.dictValue?["outputFilePath"]?.stringValue, .suffix("foo.o"))
                XCTAssertMatch(swiftIndexingInfo[2].propertyListItem.dictValue?["outputFilePath"]?.stringValue, .suffix("main.o"))
                // The rest of the indexing info should be the same
                for info in swiftIndexingInfo {
                    let commandLine = try #require(info.propertyListItem.dictValue?["swiftASTCommandArguments"]?.stringArrayValue)

                    for pattern in [StringPattern.suffix("swiftc"), "-emit-dependencies", "-serialize-diagnostics", "-incremental", "-parseable-output", "-whole-module-optimization", "-o", "-output-file-map", .prefix("@")] {

                        #expect(!commandLine.contains(where: { pattern ~= $0 }), "Expected that \(pattern) is not included in command line arguments.")
                    }

                    // All Swift files should be included in the command line invocation
                    for inputPath in task.inputs.map({ $0.path }) where inputPath.str.hasSuffix(".swift") {
                        #expect(commandLine.contains(inputPath.str), "Expected that \(inputPath.str) is included in command line arguments.")
                    }
                }

            }
        }
    }

    @Test(.requireSDKs(.macOS))
    func swiftEnableDefaultSearchPathsInHeaderSearchPaths() async throws {
        let testProject = try await TestProject(
            "aProject",
            groupTree: TestGroup(
                "SomeFiles", path: "Sources",
                children: [
                    TestFile("bar.swift"),
                ]),
            buildConfigurations: [
                TestBuildConfiguration(
                    "Debug",
                    buildSettings: [
                        "CODE_SIGN_IDENTITY": "",
                        "PRODUCT_NAME": "$(TARGET_NAME)",
                        "SWIFT_EXEC": swiftCompilerPath.str,
                        "SWIFT_VERSION": swiftVersion,
                        // Disable Swift's default header search paths while leaving the Clang-facing setting at its default. SWIFT_ENABLE_DEFAULT_SEARCH_PATHS_IN_HEADER_SEARCH_PATHS only takes effect for Swift compile tasks.
                        "SWIFT_ENABLE_DEFAULT_SEARCH_PATHS_IN_HEADER_SEARCH_PATHS": "NO",
                    ]),
            ],
            targets: [
                TestStandardTarget(
                    "FwkTarget",
                    type: .framework,
                    buildConfigurations: [
                        TestBuildConfiguration(
                            "Debug",
                            buildSettings: [
                                "DEFINES_MODULE": "YES",
                            ]
                        ),
                    ],
                    buildPhases: [
                        TestSourcesBuildPhase(["bar.swift"]),
                    ]),
            ])
        let tester = try await TaskConstructionTester(getCore(), testProject)

        let fs = PseudoFS()

        await tester.checkBuild(runDestination: .macOS, fs: fs) { results in
            results.checkTarget("FwkTarget") { target in
                results.checkTask(.matchTarget(target), .matchRuleType("SwiftDriver Compilation")) { task in
                    // The default DerivedSources header search paths added by ENABLE_DEFAULT_SEARCH_PATHS must not be present in the Swift compiler invocation.
                    task.checkCommandLineNoMatch([.contains("/DerivedSources")])
                }
            }

            results.checkNoDiagnostics()
        }
    }

    @Test(.requireSDKs(.macOS))
    func swiftDisabledHeadermaps() async throws {
        let testProject = try await TestProject(
            "aProject",
            groupTree: TestGroup(
                "SomeFiles", path: "Sources",
                children: [
                    TestFile("bar.swift"),
                ]),
            buildConfigurations: [
                TestBuildConfiguration(
                    "Debug",
                    buildSettings: [
                        "CODE_SIGN_IDENTITY": "",
                        "PRODUCT_NAME": "$(TARGET_NAME)",
                        "SWIFT_EXEC": swiftCompilerPath.str,
                        "SWIFT_VERSION": swiftVersion,
                        "SWIFT_ENABLE_EXPLICIT_MODULES": "YES",
                        "SWIFT_DISABLE_HEADERMAPS": "YES",
                    ]),
            ],
            targets: [
                TestStandardTarget(
                    "FwkTarget",
                    type: .framework,
                    buildConfigurations: [
                        TestBuildConfiguration(
                            "Debug",
                            buildSettings: [
                                "DEFINES_MODULE": "YES",
                            ]
                        ),
                    ],
                    buildPhases: [
                        TestSourcesBuildPhase(["bar.swift"]),
                    ]),
            ])
        let tester = try await TaskConstructionTester(getCore(), testProject)

        let fs = PseudoFS()

        await tester.checkBuild(runDestination: .macOS, fs: fs) { results in
            results.checkTarget("FwkTarget") { target in
                results.checkTask(.matchTarget(target), .matchRuleType("SwiftDriver Compilation")) { task in
                    task.checkCommandLineNoMatch([.suffix("-generated-files.hmap")])
                    task.checkCommandLineNoMatch([.suffix("-own-target-headers.hmap")])
                    task.checkCommandLineNoMatch([.suffix("-all-non-framework-target-headers.hmap")])
                    task.checkCommandLineNoMatch([.suffix("all-product-headers.yaml")])
                    task.checkCommandLineNoMatch([.suffix("-project-headers.hmap")])

                    task.checkNoInputs(contain: [
                        .namePattern(.suffix(".hmap")),
                        .namePattern(.suffix("all-product-headers.yaml"))
                    ])
                }
            }

            // Check there are no diagnostics.
            results.checkNoDiagnostics()
        }
    }

    @Test(.requireSDKs(.macOS))
    func generateIndexingInfo() async throws {
        let testProject = try await TestProject(
            "aProject",
            groupTree: TestGroup(
                "SomeFiles",
                children: [
                    TestFile("main.swift"),
                    TestFile("foo.swift"),
                    TestFile("bar.swift"),
                ]),
            buildConfigurations: [
                TestBuildConfiguration(
                    "Debug",
                    buildSettings: [
                        "GENERATE_INFOPLIST_FILE": "YES",
                        "CODE_SIGN_IDENTITY": "",
                        "PRODUCT_NAME": "$(TARGET_NAME)",
                        "GCC_GENERATE_DEBUGGING_SYMBOLS": "NO",
                        "CURRENT_PROJECT_VERSION": "3.1",
                        "SWIFT_EXEC": swiftCompilerPath.str,
                        "SWIFT_VERSION": swiftVersion,
                    ])],
            targets: [
                TestStandardTarget(
                    "AppTarget",
                    type: .application,
                    buildConfigurations: [
                        TestBuildConfiguration("Debug",
                                               buildSettings: [
                                                "VERSIONING_SYSTEM": "apple-generic",
                                               ]),
                    ],
                    buildPhases: [
                        TestSourcesBuildPhase([
                            "main.swift",
                            "foo.swift",
                            "bar.swift",
                        ])
                    ])
            ])
        let tester = try await TaskConstructionTester(getCore(), testProject)
        let SRCROOT = tester.workspace.projects[0].sourceRoot.str

        // Check the debug build.
        try await tester.checkBuild(runDestination: .macOS) { results in
            try results.checkTask(.matchRule(["SwiftDriver Compilation Requirements", "AppTarget", "normal", results.runDestinationTargetArchitecture, "com.apple.xcode.tools.swift.compiler"])) { task in

                // Test full info.
                do {
                    let results = task.generateIndexingInfo(input: .fullInfo).sorted(by: { (lhs, rhs) in lhs.path < rhs.path })
                    #expect(results.count == 3, "Expected to get indexing info for all input files.")
                    XCTAssertMatch(results[0].path.str, .suffix("bar.swift"))
                    XCTAssertMatch(results[1].path.str, .suffix("foo.swift"))
                    XCTAssertMatch(results[2].path.str, .suffix("main.swift"))

                    let infoForFiles = results.map { $0.indexingInfo }
                    #expect(infoForFiles.count == 3, "Expected that every indexing info for a Swift file is of type \(SwiftSourceFileIndexingInfo.self)")
                    XCTAssertMatch(infoForFiles[0].propertyListItem.dictValue?["outputFilePath"]?.stringValue, .suffix("bar.o"))
                    XCTAssertMatch(infoForFiles[1].propertyListItem.dictValue?["outputFilePath"]?.stringValue, .suffix("foo.o"))
                    XCTAssertMatch(infoForFiles[2].propertyListItem.dictValue?["outputFilePath"]?.stringValue, .suffix("main.o"))
                    // The rest of the indexing info should be the same
                    for info in infoForFiles {
                        let commandLine = try #require(info.propertyListItem.dictValue?["swiftASTCommandArguments"]?.stringArrayValue)

                        for pattern in [StringPattern.suffix("swiftc"), "-emit-dependencies", "-serialize-diagnostics", "-incremental", "-parseable-output", "-whole-module-optimization", "-o", "-output-file-map", .prefix("@")] {

                            #expect(!commandLine.contains(where: { pattern ~= $0 }), "Expected that \(pattern) is not included in command line arguments.")
                        }

                        // All Swift files should be included in the command line invocation
                        for inputPath in task.inputs.map({ $0.path }) where inputPath.str.hasSuffix(".swift") {
                            #expect(commandLine.contains(inputPath.str), "Expected that \(inputPath.str) is included in command line arguments.")
                        }
                    }
                }
                // Test info for a single file.
                do {
                    let results = task.generateIndexingInfo(input: .init(requestedSourceFile: Path("\(SRCROOT)/foo.swift"), outputPathOnly: false))
                    let info = try #require(results.first?.indexingInfo as? SwiftSourceFileIndexingInfo)
                    #expect(results.count == 1, "Expected to get indexing info for single file.")
                    XCTAssertMatch(results[0].path.str, .suffix("foo.swift"))

                    XCTAssertMatch(info.propertyListItem.dictValue?["outputFilePath"]?.stringValue, .suffix("foo.o"))
                    // The rest of the indexing info should be the same
                    let commandLine = try #require(info.propertyListItem.dictValue?["swiftASTCommandArguments"]?.stringArrayValue)

                    for pattern in [StringPattern.suffix("swiftc"), "-emit-dependencies", "-serialize-diagnostics", "-incremental", "-parseable-output", "-whole-module-optimization", "-o", "-output-file-map", .prefix("@")] {

                        #expect(!commandLine.contains(where: { pattern ~= $0 }), "Expected that \(pattern) is not included in command line arguments.")
                    }

                    // All Swift files should be included in the command line invocation
                    for inputPath in task.inputs.map({ $0.path }) where inputPath.str.hasSuffix(".swift") {
                        #expect(commandLine.contains(inputPath.str), "Expected that \(inputPath.str) is included in command line arguments.")
                    }
                }
                // Test output path only.
                do {
                    let results = task.generateIndexingInfo(input: .outputPathInfo).sorted(by: { (lhs, rhs) in lhs.path < rhs.path })
                    #expect(results.count == 3, "Expected to get indexing info for all input files.")
                    XCTAssertMatch(results[0].path.str, .suffix("bar.swift"))
                    XCTAssertMatch(results[1].path.str, .suffix("foo.swift"))
                    XCTAssertMatch(results[2].path.str, .suffix("main.swift"))

                    let infoForFiles = results.map { $0.indexingInfo }
                    #expect(infoForFiles.count == 3, "Expected that every indexing info for a Swift file is of type \(SwiftSourceFileIndexingInfo.self)")
                    XCTAssertMatch(infoForFiles[0].propertyListItem.dictValue?["outputFilePath"]?.stringValue, .suffix("bar.o"))
                    XCTAssertMatch(infoForFiles[1].propertyListItem.dictValue?["outputFilePath"]?.stringValue, .suffix("foo.o"))
                    XCTAssertMatch(infoForFiles[2].propertyListItem.dictValue?["outputFilePath"]?.stringValue, .suffix("main.o"))
                    // The rest of the indexing info should be the same
                    for info in infoForFiles {
                        guard info.propertyListItem.dictValue?["swiftASTCommandArguments"] == nil else {
                            Issue.record("arguments included when only output path was requested")
                            break
                        }
                    }
                }
            }
        }
    }

    @Test(.requireSDKs(.macOS))
    func generateIndexingInfoWithEnableFixFor23297285() async throws {
        let testProject = try await TestProject(
            "aProject",
            groupTree: TestGroup(
                "SomeFiles",
                children: [ TestFile("main.swift") ]),
            buildConfigurations: [
                TestBuildConfiguration(
                    "Debug",
                    buildSettings: [
                        "GENERATE_INFOPLIST_FILE": "YES",
                        "CODE_SIGN_IDENTITY": "",
                        "PRODUCT_NAME": "$(TARGET_NAME)",
                        "GCC_GENERATE_DEBUGGING_SYMBOLS": "NO",
                        "CURRENT_PROJECT_VERSION": "3.1",
                        "SWIFT_EXEC": swiftCompilerPath.str,
                        "SWIFT_VERSION": swiftVersion,
                        "SWIFT_INCLUDE_PATHS": "/tmp/some-dir",
                    ])],
            targets: [
                TestStandardTarget(
                    "AppTarget",
                    type: .application,
                    buildConfigurations: [
                        TestBuildConfiguration("Debug",
                                               buildSettings: [
                                                "VERSIONING_SYSTEM": "apple-generic",
                                               ])
                    ],
                    buildPhases: [
                        TestSourcesBuildPhase([ "main.swift" ])
                    ])
            ])

        do {
            let tester = try await TaskConstructionTester(getCore(), testProject)
            try await tester.checkBuild(runDestination: .macOS) { results in
                try results.checkTask(.matchRule(["SwiftDriver Compilation Requirements", "AppTarget", "normal", results.runDestinationTargetArchitecture, "com.apple.xcode.tools.swift.compiler"])) { task in

                    let indexingInfo = task.generateIndexingInfo(input: .fullInfo).sorted(by: { (lhs, rhs) in lhs.path < rhs.path })
                    #expect(indexingInfo.count == 1)
                    let info = try #require(indexingInfo[0].indexingInfo as? SwiftSourceFileIndexingInfo)
                    let commandLine = try #require(info.propertyListItem.dictValue?["swiftASTCommandArguments"]?.stringArrayValue)
                    let ccSearchPaths = commandLine.indices.filter { commandLine[$0] == "-Xcc" && commandLine[$0.advanced(by: 1)] == "-I" }.map { $0.advanced(by: 3) }.map { commandLine[$0] }
                    #expect(["/tmp/Test/aProject/build/Debug", "/tmp/some-dir"] == ccSearchPaths)
                }
            }
        }

        try await UserDefaults.withEnvironment(["EnableFixFor23297285": "0"]) {
            let tester = try await TaskConstructionTester(getCore(), testProject)
            try await tester.checkBuild(runDestination: .macOS) { results in
                try results.checkTask(.matchRule(["SwiftDriver Compilation Requirements", "AppTarget", "normal", results.runDestinationTargetArchitecture, "com.apple.xcode.tools.swift.compiler"])) { task in

                    let indexingInfo = task.generateIndexingInfo(input: .fullInfo).sorted(by: { (lhs, rhs) in lhs.path < rhs.path })
                    #expect(indexingInfo.count == 1)
                    let info = try #require(indexingInfo[0].indexingInfo as? SwiftSourceFileIndexingInfo)
                    let commandLine = try #require(info.propertyListItem.dictValue?["swiftASTCommandArguments"]?.stringArrayValue)
                    let ccSearchPaths = commandLine.indices.filter { commandLine[$0] == "-Xcc" && commandLine[$0.advanced(by: 1)] == "-I" }.map { $0.advanced(by: 3) }.map { commandLine[$0] }
                    #expect(ccSearchPaths.isEmpty)
                }
            }
        }
    }

    @Test(.requireSDKs(.macOS))
    func emptySwiftFileListUserDefaultOn() async throws {
        let testProject = try await TestProject(
            "aProject",
            groupTree: TestGroup(
                "SomeFiles",
                children: [ TestFile("main.swift") ]),
            buildConfigurations: [
                TestBuildConfiguration(
                    "Debug",
                    buildSettings: [
                        "GENERATE_INFOPLIST_FILE": "YES",
                        "CODE_SIGN_IDENTITY": "",
                        "PRODUCT_NAME": "$(TARGET_NAME)",
                        "GCC_GENERATE_DEBUGGING_SYMBOLS": "NO",
                        "CURRENT_PROJECT_VERSION": "3.1",
                        "SWIFT_EXEC": swiftCompilerPath.str,
                        "SWIFT_VERSION": swiftVersion,
                        "SWIFT_RESPONSE_FILE_PATH": "",
                        "USE_SWIFT_RESPONSE_FILE": "YES",
                    ])],
            targets: [
                TestStandardTarget(
                    "AppTarget",
                    type: .application,
                    buildConfigurations: [
                        TestBuildConfiguration("Debug",
                                               buildSettings: [
                                                "VERSIONING_SYSTEM": "apple-generic",
                                               ])
                    ],
                    buildPhases: [
                        TestSourcesBuildPhase([ "main.swift" ])
                    ])
            ])
        let tester = try await TaskConstructionTester(getCore(), testProject)
        await tester.checkBuild(runDestination: .macOS) { results in
            results.checkError("The path for Swift input file list cannot be empty. (in target 'AppTarget' from project 'aProject')")
            results.checkNoDiagnostics()
        }
    }

    @Test(.requireSDKs(.macOS))
    func emptySwiftFileListUserDefaultOff() async throws {
        let testProject = try await TestProject(
            "aProject",
            groupTree: TestGroup(
                "SomeFiles",
                children: [ TestFile("main.swift") ]),
            buildConfigurations: [
                TestBuildConfiguration(
                    "Debug",
                    buildSettings: [
                        "GENERATE_INFOPLIST_FILE": "YES",
                        "CODE_SIGN_IDENTITY": "",
                        "PRODUCT_NAME": "$(TARGET_NAME)",
                        "GCC_GENERATE_DEBUGGING_SYMBOLS": "NO",
                        "CURRENT_PROJECT_VERSION": "3.1",
                        "SWIFT_EXEC": swiftCompilerPath.str,
                        "SWIFT_VERSION": swiftVersion,
                        "SWIFT_RESPONSE_FILE_PATH": "",
                        "USE_SWIFT_RESPONSE_FILE": "NO",
                    ])],
            targets: [
                TestStandardTarget(
                    "AppTarget",
                    type: .application,
                    buildConfigurations: [
                        TestBuildConfiguration("Debug",
                                               buildSettings: [
                                                "VERSIONING_SYSTEM": "apple-generic",
                                               ])
                    ],
                    buildPhases: [
                        TestSourcesBuildPhase([ "main.swift" ])
                    ])
            ])
        let tester = try await TaskConstructionTester(getCore(), testProject)
        await tester.checkBuild(runDestination: .macOS) { results in
            results.checkNoDiagnostics()
        }
    }

    @Test(.requireSDKs(.macOS))
    func swiftFileListFileNameWithNewLine() async throws {
        let testProject = try await TestProject(
            "aProject",
            groupTree: TestGroup(
                "SomeFiles",
                children: [ TestFile("ma\nin.swift") ]),
            buildConfigurations: [
                TestBuildConfiguration(
                    "Debug",
                    buildSettings: [
                        "GENERATE_INFOPLIST_FILE": "YES",
                        "CODE_SIGN_IDENTITY": "",
                        "PRODUCT_NAME": "$(TARGET_NAME)",
                        "GCC_GENERATE_DEBUGGING_SYMBOLS": "NO",
                        "CURRENT_PROJECT_VERSION": "3.1",
                        "SWIFT_EXEC": swiftCompilerPath.str,
                        "SWIFT_VERSION": swiftVersion,
                        "USE_SWIFT_RESPONSE_FILE": "YES",
                        // remove in 51621328
                        "SWIFT_RESPONSE_FILE_PATH": "$(SWIFT_RESPONSE_FILE_PATH_$(variant)_$(arch))",
                    ])],
            targets: [
                TestStandardTarget(
                    "AppTarget",
                    type: .application,
                    buildConfigurations: [
                        TestBuildConfiguration("Debug",
                                               buildSettings: [
                                                "VERSIONING_SYSTEM": "apple-generic",
                                               ])
                    ],
                    buildPhases: [
                        TestSourcesBuildPhase([ "ma\nin.swift" ])
                    ])
            ])
        let tester = try await TaskConstructionTester(getCore(), testProject)
        let srcroot = tester.workspace.projects[0].sourceRoot
        await tester.checkBuild(runDestination: .macOS) { results in

            results.checkWriteAuxiliaryFileTask(.matchRuleItemPattern(.suffix("AppTarget.SwiftFileList"))) { task, contents in
                task.checkRuleInfo(["WriteAuxiliaryFile", .suffix("AppTarget.SwiftFileList")])
                task.checkOutputs(contain: [.namePattern(.suffix("AppTarget.SwiftFileList"))])
                #expect(contents.asString == srcroot.join("ma\\\nin.swift\n").str)
            }

            results.checkTask(.matchRuleType("SwiftDriver Compilation")) { task in
                task.checkInputs(contain: [.namePattern(.contains("ma\nin.swift"))])
            }

            results.checkTask(.matchRuleType("SwiftDriver Compilation Requirements")) { task in
                task.checkInputs(contain: [.namePattern(.contains("ma\nin.swift"))])
            }

            results.checkNoDiagnostics()
        }
    }

    @Test(.requireSDKs(.macOS), .requireXcode26())
    func swiftLinkerSearchPaths() async throws {
        let swiftFeatures = try await self.swiftFeatures
        let testProject = try await TestProject(
            "aProject",
            groupTree: TestGroup(
                "SomeFiles",
                children: [
                    TestFile("main.swift")
                ]
            ),
            buildConfigurations: [
                TestBuildConfiguration(
                    "Debug",
                    buildSettings: [
                        "CODE_SIGNING_ALLOWED": "NO",
                        "GENERATE_INFOPLIST_FILE": "YES",
                        "PRODUCT_NAME": "$(TARGET_NAME)",
                        "SUPPORTED_PLATFORMS": "$(AVAILABLE_PLATFORMS)",
                        "SUPPORTS_MACCATALYST": "YES",
                        "SWIFT_ENABLE_EXPLICIT_MODULES": "YES",
                        "SWIFT_EXEC": swiftCompilerPath.str,
                        "SWIFT_VERSION": swiftVersion,
                        "MACOSX_DEPLOYMENT_TARGET": "26.0",
                        "IPHONEOS_DEPLOYMENT_TARGET": "26.0",
                    ]
                )
            ],
            targets: [
                TestStandardTarget(
                    "AppTarget",
                    type: .application,
                    buildConfigurations: [
                        TestBuildConfiguration(
                            "Debug"
                        )
                    ],
                    buildPhases: [
                        TestSourcesBuildPhase([
                            "main.swift"
                        ])
                    ]
                )
            ]
        )

        let core = try await getCore()
        let tester = try TaskConstructionTester(core, testProject)
        let SRCROOT = tester.workspace.projects[0].sourceRoot.str

        await tester.checkBuild(BuildParameters(action: .build, configuration: "Debug"), runDestination: .macOS) { results in
            results.checkTask(.matchRuleType("Ld")) { task in
                if swiftFeatures.has(.debugInfoExplicitDependency) {
                    task.checkCommandLine(["clang", "-Xlinker", "-reproducible", "-target", "\(results.runDestinationTargetArchitecture)-apple-macos26.0", "-isysroot", "\(core.loadSDK(.macOS).path.str)", "-Os", "-Xlinker", "-no_warn_duplicate_libraries", "-L\(SRCROOT)/build/EagerLinkingTBDs/Debug", "-L\(SRCROOT)/build/Debug", "-F\(SRCROOT)/build/EagerLinkingTBDs/Debug", "-F\(SRCROOT)/build/Debug", "-filelist", "\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/Objects-normal/\(results.runDestinationTargetArchitecture)/AppTarget.LinkFileList", "-Xlinker", "-object_path_lto", "-Xlinker", "\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/Objects-normal/\(results.runDestinationTargetArchitecture)/AppTarget_lto.o", "-Xlinker", "-dependency_info", "-Xlinker", "\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/Objects-normal/\(results.runDestinationTargetArchitecture)/AppTarget_dependency_info.dat", "-fobjc-link-runtime", "-L\(core.developerPath.path.str)/Toolchains/XcodeDefault.xctoolchain/usr/lib/swift/macosx", "-L/usr/lib/swift", "-Xlinker", "-add_ast_path", "-Xlinker", "\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/Objects-normal/\(results.runDestinationTargetArchitecture)/AppTarget.swiftmodule", "-o", "\(SRCROOT)/build/Debug/AppTarget.app/Contents/MacOS/AppTarget"])
                } else {
                    task.checkCommandLine(["clang", "-Xlinker", "-reproducible", "-target", "\(results.runDestinationTargetArchitecture)-apple-macos26.0", "-isysroot", "\(core.loadSDK(.macOS).path.str)", "-Os", "-Xlinker", "-no_warn_duplicate_libraries", "-L\(SRCROOT)/build/EagerLinkingTBDs/Debug", "-L\(SRCROOT)/build/Debug", "-F\(SRCROOT)/build/EagerLinkingTBDs/Debug", "-F\(SRCROOT)/build/Debug", "-filelist", "\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/Objects-normal/\(results.runDestinationTargetArchitecture)/AppTarget.LinkFileList", "-Xlinker", "-object_path_lto", "-Xlinker", "\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/Objects-normal/\(results.runDestinationTargetArchitecture)/AppTarget_lto.o", "-Xlinker", "-dependency_info", "-Xlinker", "\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/Objects-normal/\(results.runDestinationTargetArchitecture)/AppTarget_dependency_info.dat", "-fobjc-link-runtime", "-L\(core.developerPath.path.str)/Toolchains/XcodeDefault.xctoolchain/usr/lib/swift/macosx", "-L/usr/lib/swift", "-Xlinker", "-add_ast_path", "-Xlinker", "\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/Objects-normal/\(results.runDestinationTargetArchitecture)/AppTarget.swiftmodule", "@\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/Objects-normal/\(results.runDestinationTargetArchitecture)/AppTarget-linker-args.resp", "-o", "\(SRCROOT)/build/Debug/AppTarget.app/Contents/MacOS/AppTarget"])
                }
            }
            results.checkNoDiagnostics()
        }

        await tester.checkBuild(BuildParameters(action: .build, configuration: "Debug"), runDestination: .macCatalyst) { results in
            results.checkTask(.matchRuleType("Ld")) { task in
                let containsSubFrameworksPath = task.commandLineAsStrings.contains("\(core.loadSDK(.macOS).path.str)/System/iOSSupport/System/Library/SubFrameworks")
                let expectedCommandLine: [String] = [
                    ["clang", "-Xlinker", "-reproducible", "-target", "\(results.runDestinationTargetArchitecture)-apple-ios26.0-macabi", "-isysroot", "\(core.loadSDK(.macOS).path.str)", "-Os", "-Xlinker", "-no_warn_duplicate_libraries", "-L\(SRCROOT)/build/EagerLinkingTBDs/Debug-maccatalyst", "-L\(SRCROOT)/build/Debug\(MacCatalystInfo.publicSDKBuiltProductsDirSuffix)", "-L\(core.loadSDK(.macOS).path.str)/System/iOSSupport/usr/lib", "-L\(core.developerPath.path.str)/Toolchains/XcodeDefault.xctoolchain/usr/lib/swift/maccatalyst", "-L\(core.loadSDK(.macOS).path.str)/System/iOSSupport/usr/lib", "-L\(core.developerPath.path.str)/Toolchains/XcodeDefault.xctoolchain/usr/lib/swift/maccatalyst", "-F\(SRCROOT)/build/EagerLinkingTBDs/Debug-maccatalyst", "-F\(SRCROOT)/build/Debug\(MacCatalystInfo.publicSDKBuiltProductsDirSuffix)", "-iframework", "\(core.loadSDK(.macOS).path.str)/System/iOSSupport/System/Library/Frameworks"],
                    (containsSubFrameworksPath ? ["-iframework", "\(core.loadSDK(.macOS).path.str)/System/iOSSupport/System/Library/SubFrameworks"] : []),
                    ["-iframework", "\(core.loadSDK(.macOS).path.str)/System/iOSSupport/System/Library/Frameworks"],
                    (containsSubFrameworksPath ? ["-iframework", "\(core.loadSDK(.macOS).path.str)/System/iOSSupport/System/Library/SubFrameworks"] : []),
                    ["-filelist", "\(SRCROOT)/build/aProject.build/Debug\(MacCatalystInfo.publicSDKBuiltProductsDirSuffix)/AppTarget.build/Objects-normal/\(results.runDestinationTargetArchitecture)/AppTarget.LinkFileList", "-Xlinker", "-rpath", "-Xlinker", "@loader_path/../Frameworks", "-Xlinker", "-object_path_lto", "-Xlinker", "\(SRCROOT)/build/aProject.build/Debug\(MacCatalystInfo.publicSDKBuiltProductsDirSuffix)/AppTarget.build/Objects-normal/\(results.runDestinationTargetArchitecture)/AppTarget_lto.o", "-Xlinker", "-dependency_info", "-Xlinker", "\(SRCROOT)/build/aProject.build/Debug\(MacCatalystInfo.publicSDKBuiltProductsDirSuffix)/AppTarget.build/Objects-normal/\(results.runDestinationTargetArchitecture)/AppTarget_dependency_info.dat", "-fobjc-link-runtime", "-L\(core.developerPath.path.str)/Toolchains/XcodeDefault.xctoolchain/usr/lib/swift/macosx", "-L/System/iOSSupport/usr/lib/swift", "-L/usr/lib/swift", "-Xlinker", "-add_ast_path", "-Xlinker", "\(SRCROOT)/build/aProject.build/Debug\(MacCatalystInfo.publicSDKBuiltProductsDirSuffix)/AppTarget.build/Objects-normal/\(results.runDestinationTargetArchitecture)/AppTarget.swiftmodule"], (swiftFeatures.has(.debugInfoExplicitDependency) ? [] : ["@\(SRCROOT)/build/aProject.build/Debug-maccatalyst/AppTarget.build/Objects-normal/\(results.runDestinationTargetArchitecture)/AppTarget-linker-args.resp"]), ["-o", "\(SRCROOT)/build/Debug\(MacCatalystInfo.publicSDKBuiltProductsDirSuffix)/AppTarget.app/Contents/MacOS/AppTarget"],
                ].reduce([], +)
                task.checkCommandLine(expectedCommandLine)
            }
            results.checkNoDiagnostics()
        }

        await tester.checkBuild(BuildParameters(action: .build, configuration: "Debug", overrides: ["IS_ZIPPERED": "YES"]), runDestination: .macOS) { results in
            results.checkTask(.matchRuleType("Ld")) { task in
                if swiftFeatures.has(.debugInfoExplicitDependency) {
                    task.checkCommandLine(["clang", "-Xlinker", "-reproducible", "-target", "\(results.runDestinationTargetArchitecture)-apple-macos26.0", "-isysroot", "\(core.loadSDK(.macOS).path.str)", "-Os", "-Xlinker", "-no_warn_duplicate_libraries", "-L\(SRCROOT)/build/EagerLinkingTBDs/Debug", "-L\(SRCROOT)/build/Debug", "-F\(SRCROOT)/build/EagerLinkingTBDs/Debug", "-F\(SRCROOT)/build/Debug", "-filelist", "\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/Objects-normal/\(results.runDestinationTargetArchitecture)/AppTarget.LinkFileList", "-Xlinker", "-object_path_lto", "-Xlinker", "\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/Objects-normal/\(results.runDestinationTargetArchitecture)/AppTarget_lto.o", "-Xlinker", "-dependency_info", "-Xlinker", "\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/Objects-normal/\(results.runDestinationTargetArchitecture)/AppTarget_dependency_info.dat", "-fobjc-link-runtime", "-L\(core.developerPath.path.str)/Toolchains/XcodeDefault.xctoolchain/usr/lib/swift/macosx", "-L/usr/lib/swift", "-Xlinker", "-add_ast_path", "-Xlinker", "\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/Objects-normal/\(results.runDestinationTargetArchitecture)/AppTarget.swiftmodule", "-o", "\(SRCROOT)/build/Debug/AppTarget.app/Contents/MacOS/AppTarget"])
                } else {
                    task.checkCommandLine(["clang", "-Xlinker", "-reproducible", "-target", "\(results.runDestinationTargetArchitecture)-apple-macos26.0", "-isysroot", "\(core.loadSDK(.macOS).path.str)", "-Os", "-Xlinker", "-no_warn_duplicate_libraries", "-L\(SRCROOT)/build/EagerLinkingTBDs/Debug", "-L\(SRCROOT)/build/Debug", "-F\(SRCROOT)/build/EagerLinkingTBDs/Debug", "-F\(SRCROOT)/build/Debug", "-filelist", "\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/Objects-normal/\(results.runDestinationTargetArchitecture)/AppTarget.LinkFileList", "-Xlinker", "-object_path_lto", "-Xlinker", "\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/Objects-normal/\(results.runDestinationTargetArchitecture)/AppTarget_lto.o", "-Xlinker", "-dependency_info", "-Xlinker", "\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/Objects-normal/\(results.runDestinationTargetArchitecture)/AppTarget_dependency_info.dat", "-fobjc-link-runtime", "-L\(core.developerPath.path.str)/Toolchains/XcodeDefault.xctoolchain/usr/lib/swift/macosx", "-L/usr/lib/swift", "-Xlinker", "-add_ast_path", "-Xlinker", "\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/Objects-normal/\(results.runDestinationTargetArchitecture)/AppTarget.swiftmodule", "@\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/Objects-normal/\(results.runDestinationTargetArchitecture)/AppTarget-linker-args.resp", "-o", "\(SRCROOT)/build/Debug/AppTarget.app/Contents/MacOS/AppTarget"])
                }
            }
            results.checkNoDiagnostics()
        }

        await tester.checkBuild(BuildParameters(action: .build, configuration: "Debug", overrides: ["IS_ZIPPERED": "YES"]), runDestination: .macCatalyst) { results in
            results.checkTask(.matchRuleType("Ld")) { task in
                let containsSubFrameworksPath = task.commandLineAsStrings.contains("\(core.loadSDK(.macOS).path.str)/System/iOSSupport/System/Library/SubFrameworks")
                let expectedCommandLine: [String] = [
                    ["clang", "-Xlinker", "-reproducible", "-target", "\(results.runDestinationTargetArchitecture)-apple-ios26.0-macabi", "-isysroot", "\(core.loadSDK(.macOS).path.str)", "-Os", "-Xlinker", "-no_warn_duplicate_libraries", "-L\(SRCROOT)/build/EagerLinkingTBDs/Debug-maccatalyst", "-L\(SRCROOT)/build/Debug\(MacCatalystInfo.publicSDKBuiltProductsDirSuffix)", "-L\(core.loadSDK(.macOS).path.str)/System/iOSSupport/usr/lib", "-L\(core.developerPath.path.str)/Toolchains/XcodeDefault.xctoolchain/usr/lib/swift/maccatalyst", "-L\(core.loadSDK(.macOS).path.str)/System/iOSSupport/usr/lib", "-L\(core.developerPath.path.str)/Toolchains/XcodeDefault.xctoolchain/usr/lib/swift/maccatalyst", "-F\(SRCROOT)/build/EagerLinkingTBDs/Debug-maccatalyst", "-F\(SRCROOT)/build/Debug\(MacCatalystInfo.publicSDKBuiltProductsDirSuffix)", "-iframework", "\(core.loadSDK(.macOS).path.str)/System/iOSSupport/System/Library/Frameworks"],
                    (containsSubFrameworksPath ? ["-iframework", "\(core.loadSDK(.macOS).path.str)/System/iOSSupport/System/Library/SubFrameworks"] : []),
                    ["-iframework", "\(core.loadSDK(.macOS).path.str)/System/iOSSupport/System/Library/Frameworks"],
                    (containsSubFrameworksPath ? ["-iframework", "\(core.loadSDK(.macOS).path.str)/System/iOSSupport/System/Library/SubFrameworks"] : []),
                    ["-filelist", "\(SRCROOT)/build/aProject.build/Debug\(MacCatalystInfo.publicSDKBuiltProductsDirSuffix)/AppTarget.build/Objects-normal/\(results.runDestinationTargetArchitecture)/AppTarget.LinkFileList", "-Xlinker", "-rpath", "-Xlinker", "@loader_path/../Frameworks", "-Xlinker", "-object_path_lto", "-Xlinker", "\(SRCROOT)/build/aProject.build/Debug\(MacCatalystInfo.publicSDKBuiltProductsDirSuffix)/AppTarget.build/Objects-normal/\(results.runDestinationTargetArchitecture)/AppTarget_lto.o", "-Xlinker", "-dependency_info", "-Xlinker", "\(SRCROOT)/build/aProject.build/Debug\(MacCatalystInfo.publicSDKBuiltProductsDirSuffix)/AppTarget.build/Objects-normal/\(results.runDestinationTargetArchitecture)/AppTarget_dependency_info.dat", "-fobjc-link-runtime", "-L\(core.developerPath.path.str)/Toolchains/XcodeDefault.xctoolchain/usr/lib/swift/macosx", "-L/usr/lib/swift", "-Xlinker", "-add_ast_path", "-Xlinker", "\(SRCROOT)/build/aProject.build/Debug\(MacCatalystInfo.publicSDKBuiltProductsDirSuffix)/AppTarget.build/Objects-normal/\(results.runDestinationTargetArchitecture)/AppTarget.swiftmodule"], (swiftFeatures.has(.debugInfoExplicitDependency) ? [] : ["@\(SRCROOT)/build/aProject.build/Debug-maccatalyst/AppTarget.build/Objects-normal/\(results.runDestinationTargetArchitecture)/AppTarget-linker-args.resp"]), ["-o", "\(SRCROOT)/build/Debug\(MacCatalystInfo.publicSDKBuiltProductsDirSuffix)/AppTarget.app/Contents/MacOS/AppTarget"],
                ].reduce([], +)
                task.checkCommandLine(expectedCommandLine)
            }
            results.checkNoDiagnostics()
        }
    }

    @Test(.requireSDKs(.iOS))
    func swiftHeaderTool() async throws {
        try await withTemporaryDirectory { tmpDir in
            let sourceRoot = tmpDir.join("Project")

            let project = try await TestProject(
                "Project",
                sourceRoot: sourceRoot,
                groupTree: TestGroup(
                    "Group",
                    path: "Sources",
                    children: [
                        TestFile("Source.swift"),
                        TestFile("Header.h"),
                        TestFile("Source.m"),
                    ]
                ),
                buildConfigurations: [TestBuildConfiguration(
                    "Debug",
                    buildSettings: [
                        "GENERATE_INFOPLIST_FILE": "YES",
                        "PRODUCT_NAME": "$(TARGET_NAME)",
                        "ALWAYS_SEARCH_USER_PATHS": "false",
                        "ARCHS": "arm64 arm64e",
                        "SDKROOT": "iphoneos",
                        "SWIFT_OBJC_INTERFACE_HEADER_NAME": "Target-Swift.h",
                        "SWIFT_EXEC": swiftCompilerPath.str,
                        "SWIFT_VERSION": swiftVersion,
                    ]
                )],
                targets: [
                    TestStandardTarget("Target", type: .framework, buildPhases: [
                        TestHeadersBuildPhase([TestBuildFile("Header.h", headerVisibility: .public)]),
                        TestSourcesBuildPhase(["Source.swift", "Source.m"]),
                    ])
                ]
            )

            // Create files in the filesystem so they're known to exist.
            let fs = PseudoFS()
            try fs.createDirectory(Path("/Users/whoever/Library/MobileDevice/Provisioning Profiles"), recursive: true)
            try fs.write(Path("/Users/whoever/Library/MobileDevice/Provisioning Profiles/8db0e92c-592c-4f06-bfed-9d945841b78d.mobileprovision"), contents: "profile")

            let tester = try await TaskConstructionTester(getCore(), project)
            let parameters = BuildParameters(configuration: "Debug")
            await tester.checkBuild(parameters, runDestination: .iOS, fs: fs) { results in
                results.checkTask(.matchRuleItemPattern(.contains("swift-generated-headers"))) { gateTask in
                    results.checkTaskFollows(gateTask, .matchRuleItemPattern(.suffix("Target-Swift.h")))
                }

                results.checkNoDiagnostics()
            }
        }
    }

    /// Tests that per-file flags are not passed to the Swift compiler, because they are not supported.
    @Test(.requireSDKs(.macOS))
    func swiftPerFileFlags() async throws {
        let testProject = try await TestProject(
            "aProject",
            groupTree: TestGroup(
                "SomeFiles", path: "Sources",
                children: [
                    TestFile("Foo.swift"),
                ]),
            buildConfigurations: [
                TestBuildConfiguration(
                    "Debug",
                    buildSettings: [
                        "GENERATE_INFOPLIST_FILE": "YES",
                        "PRODUCT_NAME": "$(TARGET_NAME)",
                        "SWIFT_EXEC": swiftCompilerPath.str,
                        "SWIFT_VERSION": swiftVersion,
                        "TAPI_EXEC": tapiToolPath.str,
                    ]),
            ],
            targets: [
                TestStandardTarget(
                    "CoreFoo", type: .framework,
                    buildPhases: [
                        TestSourcesBuildPhase([
                            TestBuildFile("Foo.swift", additionalArgs: ["-customflag"])
                        ]),
                    ])
            ])

        let tester = try await TaskConstructionTester(getCore(), testProject)

        await tester.checkBuild(runDestination: .macOS) { results in
            results.checkTask(.matchRuleType("SwiftDriver Compilation")) { task in
                task.checkCommandLineDoesNotContain("-customflag")
            }
        }
    }

    @Test(.requireSDKs(.macOS), .requireLLBuild(apiVersion: 12))
    func driver_enabled() async throws {
        let testProject = try await TestProject(
            "aProject",
            groupTree: TestGroup(
                "SomeFiles", path: "Sources",
                children: [
                    TestFile("Foo.swift"),
                ]),
            buildConfigurations: [
                TestBuildConfiguration(
                    "Debug",
                    buildSettings: [
                        "GENERATE_INFOPLIST_FILE": "YES",
                        "PRODUCT_NAME": "$(TARGET_NAME)",
                        "SWIFT_EXEC": swiftCompilerPath.str,
                        "SWIFT_VERSION": swiftVersion,
                        "SWIFT_USE_INTEGRATED_DRIVER": "YES",
                        "TAPI_EXEC": tapiToolPath.str,
                    ]),
            ],
            targets: [
                TestStandardTarget(
                    "CoreFoo", type: .framework,
                    buildPhases: [
                        TestSourcesBuildPhase([
                            TestBuildFile("Foo.swift")
                        ]),
                    ])
            ])

        let tester = try await TaskConstructionTester(getCore(), testProject)

        try await tester.checkBuild(runDestination: .macOS) { results in
            try results.checkTask(.matchRuleType("SwiftDriver Compilation Requirements")) { task in
                try task.checkTaskAction(toolIdentifier: "swift-driver-compilation-requirement")
            }
        }
    }

    @Test(.requireSDKs(.macOS))
    func driver_disabled() async throws {
        let testProject = try await TestProject(
            "aProject",
            groupTree: TestGroup(
                "SomeFiles", path: "Sources",
                children: [
                    TestFile("Foo.swift"),
                ]),
            buildConfigurations: [
                TestBuildConfiguration(
                    "Debug",
                    buildSettings: [
                        "GENERATE_INFOPLIST_FILE": "YES",
                        "PRODUCT_NAME": "$(TARGET_NAME)",
                        "SWIFT_EXEC": swiftCompilerPath.str,
                        "SWIFT_VERSION": swiftVersion,
                        "SWIFT_USE_INTEGRATED_DRIVER": "NO",
                        "SWIFT_ENABLE_EXPLICIT_MODULES": "NO",
                        "_EXPERIMENTAL_SWIFT_EXPLICIT_MODULES": "NO",
                    ]),
            ],
            targets: [
                TestStandardTarget(
                    "CoreFoo", type: .framework,
                    buildPhases: [
                        TestSourcesBuildPhase([
                            TestBuildFile("Foo.swift")
                        ]),
                    ])
            ])

        let tester = try await TaskConstructionTester(getCore(), testProject)

        try await tester.checkBuild(runDestination: .macOS) { results in
            try results.checkTask(.matchRuleType("CompileSwiftSources")) { task in
                try task.checkTaskAction(toolIdentifier: nil)
            }
        }
    }

    @Test(.requireSDKs(.macOS), .requireLLBuild(apiVersion: 12))
    func colorDiagnostics_enabled() async throws {
        let testProject = try await TestProject(
            "aProject",
            groupTree: TestGroup(
                "SomeFiles", path: "Sources",
                children: [
                    TestFile("Foo.swift"),
                ]),
            buildConfigurations: [
                TestBuildConfiguration(
                    "Debug",
                    buildSettings: [
                        "GENERATE_INFOPLIST_FILE": "YES",
                        "PRODUCT_NAME": "$(TARGET_NAME)",
                        "SWIFT_EXEC": swiftCompilerPath.str,
                        "SWIFT_VERSION": swiftVersion,
                        "SWIFT_USE_INTEGRATED_DRIVER": "YES",
                        "SWIFT_COLOR_DIAGNOSTICS": "YES",
                        "TAPI_EXEC": tapiToolPath.str,
                    ]),
            ],
            targets: [
                TestStandardTarget(
                    "CoreFoo", type: .framework,
                    buildPhases: [
                        TestSourcesBuildPhase([
                            TestBuildFile("Foo.swift")
                        ]),
                    ])
            ])

        let tester = try await TaskConstructionTester(getCore(), testProject)

        await tester.checkBuild(runDestination: .macOS) { results in
            results.checkTask(.matchRuleType("SwiftDriver Compilation")) { task in
                task.checkCommandLineContains(["-color-diagnostics"])
                task.checkCommandLineDoesNotContain("-no-color-diagnostics")
            }
        }
    }

    @Test(.requireSDKs(.macOS), .requireLLBuild(apiVersion: 12))
    func colorDiagnostics_disabled() async throws {
        let testProject = try await TestProject(
            "aProject",
            groupTree: TestGroup(
                "SomeFiles", path: "Sources",
                children: [
                    TestFile("Foo.swift"),
                ]),
            buildConfigurations: [
                TestBuildConfiguration(
                    "Debug",
                    buildSettings: [
                        "GENERATE_INFOPLIST_FILE": "YES",
                        "PRODUCT_NAME": "$(TARGET_NAME)",
                        "SWIFT_EXEC": swiftCompilerPath.str,
                        "SWIFT_VERSION": swiftVersion,
                        "SWIFT_USE_INTEGRATED_DRIVER": "YES",
                        "SWIFT_COLOR_DIAGNOSTICS": "NO",
                        "TAPI_EXEC": tapiToolPath.str,
                    ]),
            ],
            targets: [
                TestStandardTarget(
                    "CoreFoo", type: .framework,
                    buildPhases: [
                        TestSourcesBuildPhase([
                            TestBuildFile("Foo.swift")
                        ]),
                    ])
            ])

        let tester = try await TaskConstructionTester(getCore(), testProject)

        await tester.checkBuild(runDestination: .macOS) { results in
            results.checkTask(.matchRuleType("SwiftDriver Compilation")) { task in
                task.checkCommandLineContains(["-no-color-diagnostics"])
                task.checkCommandLineDoesNotContain("-color-diagnostics")
            }
        }
    }

    @Test(.requireSDKs(.host), arguments: [nil, "compiler-default", "YES", "NO"])
    func crossModuleOptimization(crossModuleOptimization: String?) async throws {
        let testProject = try await TestProject(
            "aProject",
            groupTree: TestGroup(
                "SomeFiles", path: "Sources",
                children: [
                    TestFile("Foo.swift"),
                ]),
            buildConfigurations: [
                TestBuildConfiguration(
                    "Release",
                    buildSettings: [
                        "GENERATE_INFOPLIST_FILE": "YES",
                        "PRODUCT_NAME": "$(TARGET_NAME)",
                        "SWIFT_EXEC": swiftCompilerPath.str,
                        "SWIFT_VERSION": swiftVersion,
                        "SWIFT_USE_INTEGRATED_DRIVER": "YES",
                        "SWIFT_COMPILATION_MODE": "wholemodule",
                    ]),
            ],
            targets: [
                TestStandardTarget(
                    "CoreFoo", type: .dynamicLibrary,
                    buildPhases: [
                        TestSourcesBuildPhase([
                            TestBuildFile("Foo.swift")
                        ]),
                    ])
            ])

        let tester = try await TaskConstructionTester(getCore(), testProject)

        await tester.checkBuild(BuildParameters(configuration: "Release"), runDestination: .host) { results in
            results.checkTask(.matchRuleType("SwiftDriver Compilation")) { task in
                task.checkCommandLineDoesNotContain("-cross-module-optimization")
                task.checkCommandLineDoesNotContain("-disable-cmo")
            }
        }

        await tester.checkBuild(BuildParameters(configuration: "Release", overrides: ["SWIFT_CROSS_MODULE_OPTIMIZATION": "YES"]), runDestination: .host) { results in
            results.checkTask(.matchRuleType("SwiftDriver Compilation")) { task in
                task.checkCommandLineContains(["-cross-module-optimization"])
                task.checkCommandLineDoesNotContain("-disable-cmo")
            }
        }

        await tester.checkBuild(BuildParameters(configuration: "Release", overrides: ["SWIFT_CROSS_MODULE_OPTIMIZATION": "NO"]), runDestination: .host) { results in
            results.checkTask(.matchRuleType("SwiftDriver Compilation")) { task in
                task.checkCommandLineDoesNotContain("-cross-module-optimization")
                task.checkCommandLineContains(["-disable-cmo"])
            }
        }
    }

    @Test(.requireSDKs(.macOS), .requireLLBuild(apiVersion: 12))
    func eagerCompilation() async throws {
        let testProject = try await TestProject(
            "aProject",
            groupTree: TestGroup(
                "SomeFiles", path: "Sources",
                children: [
                    TestFile("Foo.swift"),
                ]),
            buildConfigurations: [
                TestBuildConfiguration(
                    "Debug",
                    buildSettings: [
                        "GENERATE_INFOPLIST_FILE": "YES",
                        "PRODUCT_NAME": "$(TARGET_NAME)",
                        "SWIFT_EXEC": swiftCompilerPath.str,
                        "SWIFT_VERSION": swiftVersion,
                        "TAPI_EXEC": tapiToolPath.str,

                        "SWIFT_USE_INTEGRATED_DRIVER": "YES",
                    ]),
            ],
            targets: [
                TestStandardTarget(
                    "CoreFoo", type: .framework,
                    buildPhases: [
                        TestSourcesBuildPhase([
                            TestBuildFile("Foo.swift")
                        ]),
                    ])
            ])

        let tester = try await TaskConstructionTester(getCore(), testProject)

        let buildParameters = BuildParameters(configuration: "Debug", overrides: ["SWIFT_USE_INTEGRATED_DRIVER": "NO", "SWIFT_ENABLE_EXPLICIT_MODULES": "NO", "_EXPERIMENTAL_SWIFT_EXPLICIT_MODULES": "NO"])
        await tester.checkBuild(buildParameters, runDestination: .macOS) { results in
            results.checkNoTask(.matchRuleType("SwiftDriver"))

            results.checkNoErrors()
        }

        try await tester.checkBuild(runDestination: .macOS) { results in
            try results.checkTask(.matchRuleType("SwiftDriver Compilation Requirements")) { task in
                try task.checkTaskAction(toolIdentifier: "swift-driver-compilation-requirement")
                task.checkCommandLineMatches(["builtin-Swift-Compilation-Requirements"])
            }

            try results.checkTask(.matchRuleType("SwiftDriver Compilation")) { task in
                try task.checkTaskAction(toolIdentifier: "swift-driver-compilation")
                task.checkCommandLineMatches(["builtin-Swift-Compilation"])
            }
        }
    }

    @Test(.requireSDKs(.macOS))
    func tBDOutput() async throws {
        let swiftFeatures = try await self.swiftFeatures
        let target = try await TestStandardTarget(
            "Core", type: .framework,
            buildConfigurations: [TestBuildConfiguration(
                "Debug",
                buildSettings: [
                    "SUPPORTS_TEXT_BASED_API": "YES",
                    "TAPI_EXEC": tapiToolPath.str,
                    "SWIFT_EXEC": swiftCompilerPath.str,
                    "SWIFT_VERSION": swiftVersion,
                    "SWIFT_USE_INTEGRATED_DRIVER": "YES",
                    "SWIFT_ENABLE_EXPLICIT_MODULES": "YES",
                    "GENERATE_INFOPLIST_FILE": "YES",
                ])],
            buildPhases: [
                TestSourcesBuildPhase(["foo.swift"])
            ])
        let testProject = TestProject(
            "aProject",
            groupTree: TestGroup("Sources", children: [
                TestFile("foo.swift")
            ]),
            buildConfigurations: [TestBuildConfiguration(
                "Debug",
                buildSettings: [
                    "PRODUCT_NAME": "$(TARGET_NAME)",
                ]
            )],
            targets: [target])
        let testWorkspace = TestWorkspace("Test", projects: [testProject])
        let tester = try await TaskConstructionTester(getCore(), testWorkspace)

        // If eager compilation is on, the tbd file is an output of the compilation requirements (module emission) step
        await tester.checkBuild(runDestination: .macOS) { results in
            results.checkTask(.matchRuleType("SwiftDriver Compilation Requirements")) { moduleTask in
                if swiftFeatures.has(.debugInfoExplicitDependency) {
                    moduleTask.checkOutputs([.pathPattern(.suffix("Core Swift Compilation Requirements Finished")),
                                             .pathPattern(.suffix("Swift-API.tbd")),
                                             .pathPattern(.suffix("Core.swiftmodule")),
                                             .pathPattern(.suffix("Core-dependency-scan.dia")),
                                             .pathPattern(.suffix("Core.swiftsourceinfo")),
                                             .pathPattern(.suffix("Core.abi.json")),
                                             .pathPattern(.suffix("Core-Swift.h")),
                                             .pathPattern(.suffix("Core.swiftdoc")),
                    ])
                } else {
                    moduleTask.checkOutputs([.pathPattern(.suffix("Core Swift Compilation Requirements Finished")),
                                             .pathPattern(.suffix("Swift-API.tbd")),
                                             .pathPattern(.suffix("Core.swiftmodule")),
                                             .pathPattern(.suffix("Core-linker-args.resp")),
                                             .pathPattern(.suffix("Core-dependency-scan.dia")),
                                             .pathPattern(.suffix("Core.swiftsourceinfo")),
                                             .pathPattern(.suffix("Core.abi.json")),
                                             .pathPattern(.suffix("Core-Swift.h")),
                                             .pathPattern(.suffix("Core.swiftdoc")),
                    ])
                }

            }
            results.checkTask(.matchRuleType("SwiftDriver Compilation")) { compileTask in
                compileTask.checkOutputs([.pathPattern(.suffix("Core Swift Compilation Finished")),
                                          .pathPattern(.suffix("foo.o")),
                                          .pathPattern(.suffix("foo.swiftconstvalues")),
                ])

            }
        }

        // If eager compilation is off, everything is an output of CompileSwiftSources.
        await tester.checkBuild(BuildParameters(configuration: "Debug", overrides: ["SWIFT_USE_INTEGRATED_DRIVER": "NO","SWIFT_ENABLE_EXPLICIT_MODULES": "NO", "_EXPERIMENTAL_SWIFT_EXPLICIT_MODULES": "NO",]), runDestination: .macOS) { results in
            results.checkTask(.matchRuleType("CompileSwiftSources")) { moduleTask in
                moduleTask.checkOutputs([.pathPattern(.suffix("foo.o")),
                                         .pathPattern(.suffix("foo.swiftconstvalues")),
                                         .pathPattern(.suffix("Swift-API.tbd")),
                                         .pathPattern(.suffix("Core.swiftmodule")),
                                         .pathPattern(.suffix("Core.swiftsourceinfo")),
                                         .pathPattern(.suffix("Core.abi.json")),
                                         .pathPattern(.suffix("Core-Swift.h")),
                                         .pathPattern(.suffix("Core.swiftdoc")),
                ])
            }

        }
    }

    /// Check that Swift Build passes -access-notes-path iff (a) `SWIFT_ACCESS_NOTES_PATH` is set and (b) it contains an accessible access notes file for the project in question.
    @Test(.requireSDKs(.macOS))
    func accessNotes() async throws {
        try await withTemporaryDirectory { tmpDir in
            let srcRoot = tmpDir.join("srcroot")

            let testProject = try await TestProject(
                "ProjectName",
                sourceRoot: srcRoot,
                groupTree: TestGroup(
                    "SomeFiles", path: "Sources",
                    children: [
                        TestFile("File1.swift"),
                    ]),
                targets: [
                    TestStandardTarget(
                        "TargetName",
                        type: .application,
                        buildConfigurations: [
                            TestBuildConfiguration("Debug", buildSettings: [
                                "GENERATE_INFOPLIST_FILE": "YES",
                                "PRODUCT_NAME": "ProductName",
                                "SWIFT_EXEC": swiftCompilerPath.str,
                                "SWIFT_VERSION": swiftVersion,
                            ]),
                        ],
                        buildPhases: [
                            TestSourcesBuildPhase([
                                TestBuildFile("File1.swift"),
                            ]),
                        ])
                ])
            let tester = try await TaskConstructionTester(getCore(), testProject)

            let fs = PseudoFS()

            // Create source file
            let path = srcRoot.join("Sources", preserveRoot: true, normalize: true)
            try fs.createDirectory(path, recursive: true)
            try fs.write(path.join("File1.swift"), contents: "// nothing")

            // Create exists.accessnotes
            let missingFile = tmpDir.join("missing.accessnotes")
            let existingFile = tmpDir.join("exists.accessnotes")
            try fs.write(existingFile, contents: "# nothing")

            // Test with no SWIFT_ACCESS_NOTES_PATH
            await tester.checkBuild(BuildParameters(configuration: "Debug", overrides: [:]), runDestination: .macOS, fs: fs) { results in
                results.checkTask(.matchRuleType("SwiftDriver Compilation")) { task in
                    task.checkCommandLineDoesNotContain("-access-notes-path")
                }
            }

            // Test with SWIFT_ACCESS_NOTES_PATH pointing to missing file
            await tester.checkBuild(BuildParameters(configuration: "Debug", overrides: ["SWIFT_ACCESS_NOTES_PATH": missingFile.str]), runDestination: .macOS, fs: fs) { results in
                results.checkTask(.matchRuleType("SwiftDriver Compilation")) { task in
                    task.checkCommandLineDoesNotContain("-access-notes-path")
                    task.checkNoInputs(contain: [.path(missingFile.str)])
                }
            }

            // Test with SWIFT_ACCESS_NOTES_PATH pointing to extant file
            await tester.checkBuild(BuildParameters(configuration: "Debug", overrides: ["SWIFT_ACCESS_NOTES_PATH": existingFile.str]), runDestination: .macOS, fs: fs) { results in
                results.checkTask(.matchRuleType("SwiftDriver Compilation")) { task in
                    task.checkCommandLineContains(["-access-notes-path", existingFile.str])
                    task.checkInputs(contain: [.path(existingFile.str)])
                }
            }
        }
    }

    @Test(.requireSDKs(.macOS))
    func enableBareSlashRegexLiterals() async throws {
        try await withTemporaryDirectory { tmpDir in
            let srcRoot = tmpDir.join("srcroot")
            let testProject = try await TestProject(
                "ProjectName",
                sourceRoot: srcRoot,
                groupTree: TestGroup(
                    "SomeFiles", path: "Sources",
                    children: [
                        TestFile("File1.swift"),
                        TestFile("File2.swift"),
                    ]),
                targets: [
                    TestStandardTarget(
                        "AppWithoutRegex",
                        type: .application,
                        buildConfigurations: [
                            TestBuildConfiguration("Debug", buildSettings: [
                                "GENERATE_INFOPLIST_FILE": "YES",
                                "PRODUCT_NAME": "ProductName",
                                "SWIFT_EXEC": swiftCompilerPath.str,
                                "SWIFT_VERSION": swiftVersion,
                                "SWIFT_ENABLE_BARE_SLASH_REGEX": "NO",
                            ]),
                        ],
                        buildPhases: [
                            TestSourcesBuildPhase([
                                TestBuildFile("File1.swift"),
                            ]),
                        ], dependencies: ["FrameworkWithRegex"]),
                    TestStandardTarget(
                        "FrameworkWithRegex",
                        type: .framework,
                        buildConfigurations: [
                            TestBuildConfiguration("Debug", buildSettings: [
                                "GENERATE_INFOPLIST_FILE": "YES",
                                "PRODUCT_NAME": "ProductName",
                                "SWIFT_EXEC": swiftCompilerPath.str,
                                "SWIFT_VERSION": "5.0",
                                "SWIFT_ENABLE_BARE_SLASH_REGEX": "YES",
                            ]),
                        ],
                        buildPhases: [
                            TestSourcesBuildPhase([
                                TestBuildFile("File2.swift"),
                            ]),
                        ])
                ])

            let tester = try await TaskConstructionTester(getCore(), testProject)
            await tester.checkBuild(BuildParameters(action: .install, configuration: "Debug"), runDestination: .macOS) { results in
                results.checkTarget("AppWithoutRegex") { target in
                    results.checkTask(.matchTarget(target), .matchRuleType("SwiftDriver Compilation")) { task in
                        task.checkCommandLineDoesNotContain("-enable-bare-slash-regex")
                        task.checkCommandLineDoesNotContain("BareSlashRegexLiterals")
                    }
                }
                results.checkTarget("FrameworkWithRegex") { target in
                    results.checkTask(.matchTarget(target), .matchRuleType("SwiftDriver Compilation")) { task in
                        task.checkCommandLineContains(["-enable-bare-slash-regex"])
                    }
                }
            }
        }
    }

    @Test(.requireSDKs(.macOS))
    func strictConcurrencyFlag() async throws {
        try await withTemporaryDirectory { tmpDir in
            let srcRoot = tmpDir.join("srcroot")
            let testProject = try await TestProject(
                "ProjectName",
                sourceRoot: srcRoot,
                groupTree: TestGroup(
                    "SomeFiles", path: "Sources",
                    children: [
                        TestFile("File1.swift"),
                        TestFile("File2.swift"),
                        TestFile("File3.swift"),
                        TestFile("File4.swift"),
                    ]),
                targets: [
                    TestStandardTarget(
                        "Default",
                        type: .framework,
                        buildConfigurations: [
                            TestBuildConfiguration("Debug", buildSettings: [
                                "GENERATE_INFOPLIST_FILE": "YES",
                                "PRODUCT_NAME": "$(TARGET_NAME)",
                                "SWIFT_EXEC": swiftCompilerPath.str,
                                "SWIFT_VERSION": "5.0",
                            ]),
                        ],
                        buildPhases: [
                            TestSourcesBuildPhase([
                                TestBuildFile("File1.swift"),
                            ]),
                        ], dependencies: ["Minimal", "Targeted", "Complete"]),
                    TestStandardTarget(
                        "Minimal",
                        type: .framework,
                        buildConfigurations: [
                            TestBuildConfiguration("Debug", buildSettings: [
                                "GENERATE_INFOPLIST_FILE": "YES",
                                "PRODUCT_NAME": "$(TARGET_NAME)",
                                "SWIFT_EXEC": swiftCompilerPath.str,
                                "SWIFT_VERSION": "5.0",
                                "SWIFT_STRICT_CONCURRENCY": "minimal",
                            ]),
                        ],
                        buildPhases: [
                            TestSourcesBuildPhase([
                                TestBuildFile("File2.swift"),
                            ]),
                        ]),
                    TestStandardTarget(
                        "Targeted",
                        type: .framework,
                        buildConfigurations: [
                            TestBuildConfiguration("Debug", buildSettings: [
                                "GENERATE_INFOPLIST_FILE": "YES",
                                "PRODUCT_NAME": "$(TARGET_NAME)",
                                "SWIFT_EXEC": swiftCompilerPath.str,
                                "SWIFT_VERSION": "5.0",
                                "SWIFT_STRICT_CONCURRENCY": "targeted",
                            ]),
                        ],
                        buildPhases: [
                            TestSourcesBuildPhase([
                                TestBuildFile("File3.swift"),
                            ]),
                        ]),
                    TestStandardTarget(
                        "Complete",
                        type: .framework,
                        buildConfigurations: [
                            TestBuildConfiguration("Debug", buildSettings: [
                                "GENERATE_INFOPLIST_FILE": "YES",
                                "PRODUCT_NAME": "$(TARGET_NAME)",
                                "SWIFT_EXEC": swiftCompilerPath.str,
                                "SWIFT_VERSION": "5.0",
                                "SWIFT_STRICT_CONCURRENCY": "complete",
                            ]),
                        ],
                        buildPhases: [
                            TestSourcesBuildPhase([
                                TestBuildFile("File4.swift"),
                            ]),
                        ]),
                ])

            let tester = try await TaskConstructionTester(getCore(), testProject)
            await tester.checkBuild(BuildParameters(action: .install, configuration: "Debug"), runDestination: .macOS) { results in
                results.checkTarget("Default") { target in
                    results.checkTask(.matchTarget(target), .matchRuleType("SwiftDriver Compilation")) { task in
                        task.checkCommandLineNoMatch([.prefix("-strict-concurrency")])
                        task.checkCommandLineNoMatch([.prefix("StrictConcurrency")])
                    }
                }
                results.checkTarget("Minimal") { target in
                    results.checkTask(.matchTarget(target), .matchRuleType("SwiftDriver Compilation")) { task in
                        task.checkCommandLineNoMatch([.prefix("-strict-concurrency")])
                        task.checkCommandLineNoMatch([.prefix("StrictConcurrency")])
                    }
                }
                results.checkTarget("Targeted") { target in
                    results.checkTask(.matchTarget(target), .matchRuleType("SwiftDriver Compilation")) { task in
                        task.checkCommandLineContains(["-strict-concurrency=targeted"])
                    }
                }
                results.checkTarget("Complete") { target in
                    results.checkTask(.matchTarget(target), .matchRuleType("SwiftDriver Compilation")) { task in
                        task.checkCommandLineContains(["-enable-upcoming-feature", "StrictConcurrency"])
                    }
                }
            }
        }
    }

    @Test(.requireSDKs(.macOS))
    func defaultIsolationFlag() async throws {
        try await withTemporaryDirectory { tmpDir in
            let srcRoot = tmpDir.join("srcroot")
            let testProject = try await TestProject(
                "ProjectName",
                sourceRoot: srcRoot,
                groupTree: TestGroup(
                    "SomeFiles", path: "Sources",
                    children: [
                        TestFile("File1.swift"),
                        TestFile("File2.swift"),
                        TestFile("File3.swift"),
                    ]),
                targets: [
                    TestStandardTarget(
                        "Default",
                        type: .framework,
                        buildConfigurations: [
                            TestBuildConfiguration("Debug", buildSettings: [
                                "GENERATE_INFOPLIST_FILE": "YES",
                                "PRODUCT_NAME": "$(TARGET_NAME)",
                                "SWIFT_EXEC": swiftCompilerPath.str,
                                "SWIFT_VERSION": "5.0",
                            ]),
                        ],
                        buildPhases: [
                            TestSourcesBuildPhase([
                                TestBuildFile("File1.swift"),
                            ]),
                        ], dependencies: ["Nonisolated", "MainActor"]),
                    TestStandardTarget(
                        "Nonisolated",
                        type: .framework,
                        buildConfigurations: [
                            TestBuildConfiguration("Debug", buildSettings: [
                                "GENERATE_INFOPLIST_FILE": "YES",
                                "PRODUCT_NAME": "$(TARGET_NAME)",
                                "SWIFT_EXEC": swiftCompilerPath.str,
                                "SWIFT_VERSION": "5.0",
                                "SWIFT_DEFAULT_ACTOR_ISOLATION": "nonisolated",
                            ]),
                        ],
                        buildPhases: [
                            TestSourcesBuildPhase([
                                TestBuildFile("File2.swift"),
                            ]),
                        ]),
                    TestStandardTarget(
                        "MainActor",
                        type: .framework,
                        buildConfigurations: [
                            TestBuildConfiguration("Debug", buildSettings: [
                                "GENERATE_INFOPLIST_FILE": "YES",
                                "PRODUCT_NAME": "$(TARGET_NAME)",
                                "SWIFT_EXEC": swiftCompilerPath.str,
                                "SWIFT_VERSION": "5.0",
                                "SWIFT_DEFAULT_ACTOR_ISOLATION": "MainActor",
                            ]),
                        ],
                        buildPhases: [
                            TestSourcesBuildPhase([
                                TestBuildFile("File3.swift"),
                            ]),
                        ]),
                ])

            let tester = try await TaskConstructionTester(getCore(), testProject)
            await tester.checkBuild(BuildParameters(action: .install, configuration: "Debug"), runDestination: .macOS) { results in
                results.checkTarget("Default") { target in
                    results.checkTask(.matchTarget(target), .matchRuleType("SwiftDriver Compilation")) { task in
                        task.checkCommandLineNoMatch([.prefix("-default-isolation")])
                    }
                }
                results.checkTarget("Nonisolated") { target in
                    results.checkTask(.matchTarget(target), .matchRuleType("SwiftDriver Compilation")) { task in
                        task.checkCommandLineNoMatch([.prefix("-default-isolation")])
                    }
                }
                results.checkTarget("MainActor") { target in
                    results.checkTask(.matchTarget(target), .matchRuleType("SwiftDriver Compilation")) { task in
                        task.checkCommandLineContains(["-default-isolation=MainActor"])
                    }
                }
            }
        }
    }

    // Test frontend flag -library-level inference from the INSTALL_PATH.
    @Test(.requireSDKs(.macOS))
    func libraryLevel() async throws {
        if try await !swiftFeatures.has(.libraryLevel) {
            try await checkLibraryLevelForConfig(targetType: .framework,
                                                 buildSettings: ["SWIFT_LIBRARY_LEVEL" : "api"]) { task in
                task.checkCommandLineDoesNotContain("-library-level")
            }
            return
        }

        // Explicit library-level build setting.
        try await checkLibraryLevelForConfig(targetType: .framework,
                                             buildSettings: ["SWIFT_LIBRARY_LEVEL" : "api"]) { task in
            task.checkCommandLineContains(["-library-level", "api"])
        }

        // Infer "api" from public install path.
        try await checkLibraryLevelForConfig(targetType: .framework,
                                             buildSettings: ["INSTALL_PATH" : "/System/Library/Frameworks/MyFramework"]) { task in
            task.checkCommandLineContains(["-library-level", "api"])
        }
        try await checkLibraryLevelForConfig(targetType: .framework,
                                             buildSettings: ["INSTALL_PATH" : "/System/Library/SubFrameworks/MyFramework"]) { task in
            task.checkCommandLineContains(["-library-level", "api"])
        }

        // Infer "api" under the Cryptex prefix.
        try await checkLibraryLevelForConfig(targetType: .framework,
                                             buildSettings: ["INSTALL_PATH" : "/System/Cryptexes/OS/System/Library/Frameworks/MyFramework"]) { task in
            task.checkCommandLineContains(["-library-level", "api"])
        }
        // Infer "api" under the iOSSupport prefix.
        try await checkLibraryLevelForConfig(targetType: .framework,
                                             buildSettings: ["INSTALL_PATH" : "/System/iOSSupport/System/Library/Frameworks/MyFramework"]) { task in
            task.checkCommandLineContains(["-library-level", "api"])
        }
        // Infer "api" under the combined Cryptex + iOSSupport prefix.
        try await checkLibraryLevelForConfig(targetType: .framework,
                                             buildSettings: ["INSTALL_PATH" : "/System/Cryptexes/OS/System/iOSSupport/System/Library/Frameworks/MyFramework"]) { task in
            task.checkCommandLineContains(["-library-level", "api"])
        }
        // Infer "api" for /usr/lib under the combined prefix.
        try await checkLibraryLevelForConfig(targetType: .dynamicLibrary,
                                             buildSettings: ["INSTALL_PATH" : "/System/Cryptexes/OS/System/iOSSupport/usr/lib"]) { task in
            task.checkCommandLineContains(["-library-level", "api"])
        }
        // Don't infer "api" for an unknown prefix.
        try await checkLibraryLevelForConfig(targetType: .framework,
                                             buildSettings: ["INSTALL_PATH" : "/Foo/System/Library/Frameworks/MyFramework"]) { task in
            task.checkCommandLineDoesNotContain("-library-level")
        }

        // Don't infer library-level from an unknown install path.
        try await checkLibraryLevelForConfig(targetType: .framework,
                                             buildSettings: [:]) { task in
            task.checkCommandLineDoesNotContain("-library-level")
        }
        try await checkLibraryLevelForConfig(targetType: .framework,
                                             buildSettings: ["INSTALL_PATH" : "/SomeOtherApp/MyFramework"]) { task in
            task.checkCommandLineDoesNotContain("-library-level")
        }

        // Don't infer library-level for a non-framework.
        try await checkLibraryLevelForConfig(targetType: .application,
                                             buildSettings: ["INSTALL_PATH" : "/System/Library/Frameworks/MyFramework"]) { task in
            task.checkCommandLineDoesNotContain("-library-level")
        }

        // Infer "ipi" from SKIP_INSTALL when SWIFT_ENABLE_IPI_LIBRARY_LEVEL is YES.
        try await checkLibraryLevelForConfig(targetType: .framework,
                                             buildSettings: ["SKIP_INSTALL" : "YES",
                                                             "SWIFT_ENABLE_IPI_LIBRARY_LEVEL" : "YES"]) { task in
            task.checkCommandLineContains(["-library-level", "ipi"])
        }

        // A known private-framework install path takes precedence over IPI inference,
        // even with SKIP_INSTALL=YES, it stays "spi" rather than being reclassified as project-internal.
        try await checkLibraryLevelForConfig(targetType: .framework,
                                             buildSettings: ["INSTALL_PATH" : "/System/Library/PrivateFrameworks/MyFramework",
                                                             "SKIP_INSTALL"  : "YES",
                                                             "SWIFT_ENABLE_IPI_LIBRARY_LEVEL" : "YES",
                                                             "__KNOWN_SPI_INSTALL_PATHS" : "/System/Library/PrivateFrameworks"]) { task in
            task.checkCommandLineContains(["-library-level", "spi"])
            task.checkCommandLineDoesNotContain("ipi")
        }

        // Don't infer "ipi" from SKIP_INSTALL when SWIFT_ENABLE_IPI_LIBRARY_LEVEL is explicitly NO.
        try await checkLibraryLevelForConfig(targetType: .framework,
                                             buildSettings: ["SKIP_INSTALL" : "YES",
                                                             "SWIFT_ENABLE_IPI_LIBRARY_LEVEL" : "NO"]) { task in
            task.checkCommandLineDoesNotContain("-library-level")
        }

        // Don't infer "ipi" when IPI library level is disabled and if SKIP_INSTALL=NO.
        // This is the corner case from rdar://176209013
        try await checkLibraryLevelForConfig(targetType: .framework,
                                             buildSettings: ["INSTALL_PATH" : "/System/Library/PrivateFrameworks/MyFramework",
                                                             "SKIP_INSTALL"  : "YES",
                                                             "SWIFT_ENABLE_IPI_LIBRARY_LEVEL" : "NO",
                                                             "__KNOWN_SPI_INSTALL_PATHS" : "/System/Library/PrivateFrameworks"]) { task in
            task.checkCommandLineContains(["-library-level", "spi"])
        }

        // Explicit SWIFT_LIBRARY_LEVEL takes precedence over SKIP_INSTALL.
        try await checkLibraryLevelForConfig(targetType: .framework,
                                             buildSettings: ["SKIP_INSTALL" : "YES",
                                                             "SWIFT_ENABLE_IPI_LIBRARY_LEVEL" : "YES",
                                                             "SWIFT_LIBRARY_LEVEL" : "spi"]) { task in
            task.checkCommandLineContains(["-library-level", "spi"])
        }

        // An explicit -library-level in OTHER_SWIFT_FLAGS also takes precedence over SKIP_INSTALL.
        try await checkLibraryLevelForConfig(targetType: .framework,
                                             buildSettings: ["SKIP_INSTALL" : "YES",
                                                             "SWIFT_ENABLE_IPI_LIBRARY_LEVEL" : "YES",
                                                             "OTHER_SWIFT_FLAGS" : "-library-level spi"]) { task in
            task.checkCommandLineContainsUninterrupted(["-library-level", "spi"])
            task.checkCommandLineDoesNotContain("ipi")
        }

        // An explicit SWIFT_LIBRARY_LEVEL has precedence over library-level.
        try await checkLibraryLevelForConfig(targetType: .framework,
                                             buildSettings: ["SWIFT_LIBRARY_LEVEL" : "api",
                                                             "OTHER_SWIFT_FLAGS" : "-library-level spi"]) { task in
            task.checkCommandLineContainsUninterrupted(["-library-level", "api"])
        }
    }

    // Test -ipi-clang-module emission for a Clang IPI (SKIP_INSTALL=YES + MODULEMAP_FILE under SRCROOT).
    @Test(.requireSDKs(.macOS), .requireSwiftFeatures(.ipiClangModule))
    func ipiClangModuleBasic() async throws {
        try await withTemporaryDirectory { tmpDir in
            let srcRoot = tmpDir.join("srcroot")
            let testProject = try await TestProject(
                "ProjectName",
                sourceRoot: srcRoot,
                groupTree: TestGroup(
                    "SomeFiles", path: "Sources",
                    children: [
                        TestFile("MainLib.swift"),
                        TestFile("InternalHelpers.h"),
                        TestFile("InternalHelpers.modulemap"),
                    ]),
                targets: [
                    TestStandardTarget(
                        "MainLib",
                        type: .framework,
                        buildConfigurations: [
                            TestBuildConfiguration("Debug", buildSettings: [
                                "GENERATE_INFOPLIST_FILE": "YES",
                                "PRODUCT_NAME": "$(TARGET_NAME)",
                                "SWIFT_EXEC": swiftCompilerPath.str,
                                "SWIFT_VERSION": "5.0",
                                "SWIFT_ENABLE_IPI_LIBRARY_LEVEL": "YES",
                            ]),
                        ],
                        buildPhases: [
                            TestSourcesBuildPhase([
                                TestBuildFile("MainLib.swift"),
                            ]),
                        ],
                        dependencies: ["InternalHelpers"]),
                    TestStandardTarget(
                        "InternalHelpers",
                        type: .framework,
                        buildConfigurations: [
                            TestBuildConfiguration("Debug", buildSettings: [
                                "GENERATE_INFOPLIST_FILE": "YES",
                                "PRODUCT_NAME": "$(TARGET_NAME)",
                                "SKIP_INSTALL": "YES",
                                "DEFINES_MODULE": "YES",
                                "MODULEMAP_FILE": "InternalHelpers.modulemap",
                            ]),
                        ],
                        buildPhases: [
                            TestHeadersBuildPhase([
                                TestBuildFile("InternalHelpers.h", headerVisibility: .public),
                            ]),
                        ]),
                ])

            let tester = try await TaskConstructionTester(getCore(), testProject)
            await tester.checkBuild(runDestination: .macOS) { results in
                results.checkTarget("MainLib") { target in
                    results.checkTask(.matchTarget(target), .matchRuleType("SwiftDriver Compilation")) { task in
                        task.checkCommandLineContains(["-ipi-clang-module", "InternalHelpers"])
                    }
                }
            }
        }
    }

    // A skip-installed target whose module the SDK already has was shipped by another alias, so it
    // must not be treated as a Clang IPI module. Until the SDK has it, it still is one.
    @Test(.requireSDKs(.macOS), .requireSwiftFeatures(.ipiClangModule))
    func ipiClangModuleNotInferredWhenInstalledInSDK() async throws {
        try await withTemporaryDirectory { tmpDir in
            let srcRoot = tmpDir.join("srcroot")
            let testProject = try await TestProject(
                "ProjectName",
                sourceRoot: srcRoot,
                groupTree: TestGroup(
                    "SomeFiles", path: "Sources",
                    children: [
                        TestFile("MainLib.swift"),
                        TestFile("InternalHelpers.h"),
                        TestFile("InternalHelpers.modulemap"),
                    ]),
                targets: [
                    TestStandardTarget(
                        "MainLib",
                        type: .framework,
                        buildConfigurations: [
                            TestBuildConfiguration("Debug", buildSettings: [
                                "GENERATE_INFOPLIST_FILE": "YES",
                                "PRODUCT_NAME": "$(TARGET_NAME)",
                                "SWIFT_EXEC": swiftCompilerPath.str,
                                "SWIFT_VERSION": "5.0",
                                "SWIFT_ENABLE_IPI_LIBRARY_LEVEL": "YES",
                            ]),
                        ],
                        buildPhases: [
                            TestSourcesBuildPhase([
                                TestBuildFile("MainLib.swift"),
                            ]),
                        ],
                        dependencies: ["InternalHelpers"]),
                    TestStandardTarget(
                        "InternalHelpers",
                        type: .framework,
                        buildConfigurations: [
                            TestBuildConfiguration("Debug", buildSettings: [
                                "GENERATE_INFOPLIST_FILE": "YES",
                                "PRODUCT_NAME": "$(TARGET_NAME)",
                                // Skip-installed in this build, like a support alias.
                                "SKIP_INSTALL": "YES",
                                "INSTALL_PATH": "/System/Library/PrivateFrameworks",
                                "DEFINES_MODULE": "YES",
                                "MODULEMAP_FILE": "InternalHelpers.modulemap",
                            ]),
                        ],
                        buildPhases: [
                            TestHeadersBuildPhase([
                                TestBuildFile("InternalHelpers.h", headerVisibility: .public),
                            ]),
                        ]),
                ])

            let core = try await getCore()
            let tester = try TaskConstructionTester(core, testProject)
            let sdkModuleMap = core.loadSDK(.macOS).path.join("System/Library/PrivateFrameworks/InternalHelpers.framework/Modules/module.modulemap")

            // Not in the SDK yet.
            await tester.checkBuild(runDestination: .macOS) { results in
                results.checkTarget("MainLib") { target in
                    results.checkTask(.matchTarget(target), .matchRuleType("SwiftDriver Compilation")) { task in
                        task.checkCommandLineContains(["-ipi-clang-module", "InternalHelpers"])
                    }
                }
                #expect(results.buildPlan.invalidationPaths.contains(sdkModuleMap))
            }

            // Already in the SDK.
            let fs = PseudoFS()
            try fs.createDirectory(sdkModuleMap.dirname, recursive: true)
            try fs.write(sdkModuleMap, contents: "")
            await tester.checkBuild(runDestination: .macOS, fs: fs) { results in
                results.checkTarget("MainLib") { target in
                    results.checkTask(.matchTarget(target), .matchRuleType("SwiftDriver Compilation")) { task in
                        task.checkCommandLineDoesNotContain("-ipi-clang-module")
                    }
                }
            }
        }
    }

    // Test -ipi-clang-module emission follows transitive deps: A → B → C where C is the Clang IPI module.
    @Test(.requireSDKs(.macOS), .requireSwiftFeatures(.ipiClangModule))
    func ipiClangModuleTransitive() async throws {
        try await withTemporaryDirectory { tmpDir in
            let srcRoot = tmpDir.join("srcroot")
            let testProject = try await TestProject(
                "ProjectName",
                sourceRoot: srcRoot,
                groupTree: TestGroup(
                    "SomeFiles", path: "Sources",
                    children: [
                        TestFile("A.swift"),
                        TestFile("B.swift"),
                        TestFile("C.h"),
                        TestFile("C.modulemap"),
                    ]),
                targets: [
                    TestStandardTarget(
                        "A",
                        type: .framework,
                        buildConfigurations: [
                            TestBuildConfiguration("Debug", buildSettings: [
                                "GENERATE_INFOPLIST_FILE": "YES",
                                "PRODUCT_NAME": "$(TARGET_NAME)",
                                "SWIFT_EXEC": swiftCompilerPath.str,
                                "SWIFT_VERSION": "5.0",
                                "SWIFT_ENABLE_IPI_LIBRARY_LEVEL": "YES",
                            ]),
                        ],
                        buildPhases: [
                            TestSourcesBuildPhase([TestBuildFile("A.swift")]),
                        ],
                        dependencies: ["B"]),
                    TestStandardTarget(
                        "B",
                        type: .framework,
                        buildConfigurations: [
                            TestBuildConfiguration("Debug", buildSettings: [
                                "GENERATE_INFOPLIST_FILE": "YES",
                                "PRODUCT_NAME": "$(TARGET_NAME)",
                                "SWIFT_EXEC": swiftCompilerPath.str,
                                "SWIFT_VERSION": "5.0",
                                "SWIFT_ENABLE_IPI_LIBRARY_LEVEL": "YES",
                            ]),
                        ],
                        buildPhases: [
                            TestSourcesBuildPhase([TestBuildFile("B.swift")]),
                        ],
                        dependencies: ["C"]),
                    TestStandardTarget(
                        "C",
                        type: .framework,
                        buildConfigurations: [
                            TestBuildConfiguration("Debug", buildSettings: [
                                "GENERATE_INFOPLIST_FILE": "YES",
                                "PRODUCT_NAME": "$(TARGET_NAME)",
                                "SKIP_INSTALL": "YES",
                                "DEFINES_MODULE": "YES",
                                "MODULEMAP_FILE": "C.modulemap",
                            ]),
                        ],
                        buildPhases: [
                            TestHeadersBuildPhase([
                                TestBuildFile("C.h", headerVisibility: .public),
                            ]),
                        ]),
                ])

            let tester = try await TaskConstructionTester(getCore(), testProject)
            await tester.checkBuild(runDestination: .macOS) { results in
                results.checkTarget("A") { target in
                    results.checkTask(.matchTarget(target), .matchRuleType("SwiftDriver Compilation")) { task in
                        task.checkCommandLineContains(["-ipi-clang-module", "C"])
                    }
                }
            }
        }
    }

    // Test -ipi-clang-module emits multiple names in alphabetical order regardless of dep declaration order.
    @Test(.requireSDKs(.macOS), .requireSwiftFeatures(.ipiClangModule))
    func ipiClangModuleAlphabeticalOrder() async throws {
        try await withTemporaryDirectory { tmpDir in
            let srcRoot = tmpDir.join("srcroot")
            let testProject = try await TestProject(
                "ProjectName",
                sourceRoot: srcRoot,
                groupTree: TestGroup(
                    "SomeFiles", path: "Sources",
                    children: [
                        TestFile("MainLib.swift"),
                        TestFile("Foo.h"),
                        TestFile("Foo.modulemap"),
                        TestFile("Bar.h"),
                        TestFile("Bar.modulemap"),
                    ]),
                targets: [
                    TestStandardTarget(
                        "MainLib",
                        type: .framework,
                        buildConfigurations: [
                            TestBuildConfiguration("Debug", buildSettings: [
                                "GENERATE_INFOPLIST_FILE": "YES",
                                "PRODUCT_NAME": "$(TARGET_NAME)",
                                "SWIFT_EXEC": swiftCompilerPath.str,
                                "SWIFT_VERSION": "5.0",
                                "SWIFT_ENABLE_IPI_LIBRARY_LEVEL": "YES",
                            ]),
                        ],
                        buildPhases: [
                            TestSourcesBuildPhase([TestBuildFile("MainLib.swift")]),
                        ],
                        dependencies: ["Foo", "Bar"]),
                    TestStandardTarget(
                        "Foo",
                        type: .framework,
                        buildConfigurations: [
                            TestBuildConfiguration("Debug", buildSettings: [
                                "GENERATE_INFOPLIST_FILE": "YES",
                                "PRODUCT_NAME": "$(TARGET_NAME)",
                                "SKIP_INSTALL": "YES",
                                "DEFINES_MODULE": "YES",
                                "MODULEMAP_FILE": "Foo.modulemap",
                            ]),
                        ],
                        buildPhases: [
                            TestHeadersBuildPhase([
                                TestBuildFile("Foo.h", headerVisibility: .public),
                            ]),
                        ]),
                    TestStandardTarget(
                        "Bar",
                        type: .framework,
                        buildConfigurations: [
                            TestBuildConfiguration("Debug", buildSettings: [
                                "GENERATE_INFOPLIST_FILE": "YES",
                                "PRODUCT_NAME": "$(TARGET_NAME)",
                                "SKIP_INSTALL": "YES",
                                "DEFINES_MODULE": "YES",
                                "MODULEMAP_FILE": "Bar.modulemap",
                            ]),
                        ],
                        buildPhases: [
                            TestHeadersBuildPhase([
                                TestBuildFile("Bar.h", headerVisibility: .public),
                            ]),
                        ]),
                ])

            let tester = try await TaskConstructionTester(getCore(), testProject)
            await tester.checkBuild(runDestination: .macOS) { results in
                results.checkTarget("MainLib") { target in
                    results.checkTask(.matchTarget(target), .matchRuleType("SwiftDriver Compilation")) { task in
                        // Bar before Foo, regardless of declaration order.
                        task.checkCommandLineContains([
                            "-ipi-clang-module", "Bar", "-ipi-clang-module", "Foo",
                        ])
                    }
                }
            }
        }
    }

    // Test -ipi-clang-module emission works across projects: consumer in project A, IPI dep in project B.
    @Test(.requireSDKs(.macOS), .requireSwiftFeatures(.ipiClangModule))
    func ipiClangModuleCrossProject() async throws {
        try await withTemporaryDirectory { tmpDir in
            let project1 = try await TestProject(
                "ProjectOne",
                groupTree: TestGroup(
                    "SomeFiles", path: "Sources",
                    children: [
                        TestFile("MainLib.swift"),
                    ]),
                targets: [
                    TestStandardTarget(
                        "MainLib",
                        type: .framework,
                        buildConfigurations: [
                            TestBuildConfiguration("Debug", buildSettings: [
                                "GENERATE_INFOPLIST_FILE": "YES",
                                "PRODUCT_NAME": "$(TARGET_NAME)",
                                "SWIFT_EXEC": swiftCompilerPath.str,
                                "SWIFT_VERSION": "5.0",
                                "SWIFT_ENABLE_IPI_LIBRARY_LEVEL": "YES",
                            ]),
                        ],
                        buildPhases: [
                            TestSourcesBuildPhase([TestBuildFile("MainLib.swift")]),
                        ],
                        dependencies: ["InternalHelpers"]),
                ])

            let project2 = TestProject(
                "ProjectTwo",
                groupTree: TestGroup(
                    "SomeFiles", path: "Sources",
                    children: [
                        TestFile("InternalHelpers.h"),
                        TestFile("InternalHelpers.modulemap"),
                    ]),
                targets: [
                    TestStandardTarget(
                        "InternalHelpers",
                        type: .framework,
                        buildConfigurations: [
                            TestBuildConfiguration("Debug", buildSettings: [
                                "GENERATE_INFOPLIST_FILE": "YES",
                                "PRODUCT_NAME": "$(TARGET_NAME)",
                                "SKIP_INSTALL": "YES",
                                "DEFINES_MODULE": "YES",
                                "MODULEMAP_FILE": "InternalHelpers.modulemap",
                            ]),
                        ],
                        buildPhases: [
                            TestHeadersBuildPhase([
                                TestBuildFile("InternalHelpers.h", headerVisibility: .public),
                            ]),
                        ]),
                ])

            let testWorkspace = TestWorkspace("Test", sourceRoot: tmpDir, projects: [project1, project2])
            let tester = try await TaskConstructionTester(getCore(), testWorkspace)
            await tester.checkBuild(runDestination: .macOS) { results in
                results.checkTarget("MainLib") { target in
                    results.checkTask(.matchTarget(target), .matchRuleType("SwiftDriver Compilation")) { task in
                        task.checkCommandLineContains(["-ipi-clang-module", "InternalHelpers"])
                    }
                }
            }
        }
    }

    // Test -ipi-clang-module IS emitted for a dep that declares no install location (empty
    // INSTALL_PATH) and keeps its MODULEMAP_FILE under SRCROOT. A framework that never installs
    // and whose modulemap is committed to the project source tree is project-internal.
    @Test(.requireSDKs(.macOS), .requireSwiftFeatures(.ipiClangModule))
    func ipiClangModuleSrcRootCondition() async throws {
        try await withTemporaryDirectory { tmpDir in
            let srcRoot = tmpDir.join("srcroot")
            let testProject = try await TestProject(
                "ProjectName",
                sourceRoot: srcRoot,
                groupTree: TestGroup(
                    "SomeFiles", path: "Sources",
                    children: [
                        TestFile("MainLib.swift"),
                        TestFile("InternalHelpers.h"),
                        TestFile("InternalHelpers.modulemap"),
                    ]),
                targets: [
                    TestStandardTarget(
                        "MainLib",
                        type: .framework,
                        buildConfigurations: [
                            TestBuildConfiguration("Debug", buildSettings: [
                                "GENERATE_INFOPLIST_FILE": "YES",
                                "PRODUCT_NAME": "$(TARGET_NAME)",
                                "SWIFT_EXEC": swiftCompilerPath.str,
                                "SWIFT_VERSION": "5.0",
                                "SWIFT_ENABLE_IPI_LIBRARY_LEVEL": "YES",
                            ]),
                        ],
                        buildPhases: [
                            TestSourcesBuildPhase([TestBuildFile("MainLib.swift")]),
                        ],
                        dependencies: ["InternalHelpers"]),
                    TestStandardTarget(
                        "InternalHelpers",
                        type: .framework,
                        buildConfigurations: [
                            TestBuildConfiguration("Debug", buildSettings: [
                                "GENERATE_INFOPLIST_FILE": "YES",
                                "PRODUCT_NAME": "$(TARGET_NAME)",
                                // Not shipped: INSTALL_PATH is empty
                                "INSTALL_PATH": "",
                                "DEFINES_MODULE": "YES",
                                "MODULEMAP_FILE": "InternalHelpers.modulemap",
                            ]),
                        ],
                        buildPhases: [
                            TestHeadersBuildPhase([
                                TestBuildFile("InternalHelpers.h", headerVisibility: .public),
                            ]),
                        ]),
                ])

            let tester = try await TaskConstructionTester(getCore(), testProject)
            await tester.checkBuild(runDestination: .macOS) { results in
                results.checkTarget("MainLib") { target in
                    results.checkTask(.matchTarget(target), .matchRuleType("SwiftDriver Compilation")) { task in
                        task.checkCommandLineContains(["-ipi-clang-module", "InternalHelpers"])
                    }
                }
            }
        }
    }

    // Test -ipi-clang-module IS emitted for a dep with SKIP_INSTALL=YES and an auto-generated modulemap
    // (DEFINES_MODULE=YES but no MODULEMAP_FILE). The SKIP_INSTALL condition covers this case regardless
    // of where the modulemap lives.
    @Test(.requireSDKs(.macOS), .requireSwiftFeatures(.ipiClangModule))
    func ipiClangModuleAutoGenerated() async throws {
        try await withTemporaryDirectory { tmpDir in
            let srcRoot = tmpDir.join("srcroot")
            let testProject = try await TestProject(
                "ProjectName",
                sourceRoot: srcRoot,
                groupTree: TestGroup(
                    "SomeFiles", path: "Sources",
                    children: [
                        TestFile("MainLib.swift"),
                        TestFile("InternalHelpers.h"),
                    ]),
                targets: [
                    TestStandardTarget(
                        "MainLib",
                        type: .framework,
                        buildConfigurations: [
                            TestBuildConfiguration("Debug", buildSettings: [
                                "GENERATE_INFOPLIST_FILE": "YES",
                                "PRODUCT_NAME": "$(TARGET_NAME)",
                                "SWIFT_EXEC": swiftCompilerPath.str,
                                "SWIFT_VERSION": "5.0",
                                "SWIFT_ENABLE_IPI_LIBRARY_LEVEL": "YES",
                            ]),
                        ],
                        buildPhases: [
                            TestSourcesBuildPhase([TestBuildFile("MainLib.swift")]),
                        ],
                        dependencies: ["InternalHelpers"]),
                    TestStandardTarget(
                        "InternalHelpers",
                        type: .framework,
                        buildConfigurations: [
                            TestBuildConfiguration("Debug", buildSettings: [
                                "GENERATE_INFOPLIST_FILE": "YES",
                                "PRODUCT_NAME": "$(TARGET_NAME)",
                                "SKIP_INSTALL": "YES",
                                "DEFINES_MODULE": "YES",
                                // No MODULEMAP_FILE — modulemap is auto-generated into DERIVED_FILE_DIR.
                            ]),
                        ],
                        buildPhases: [
                            TestHeadersBuildPhase([
                                TestBuildFile("InternalHelpers.h", headerVisibility: .public),
                            ]),
                        ]),
                ])

            let tester = try await TaskConstructionTester(getCore(), testProject)
            await tester.checkBuild(runDestination: .macOS) { results in
                results.checkTarget("MainLib") { target in
                    results.checkTask(.matchTarget(target), .matchRuleType("SwiftDriver Compilation")) { task in
                        task.checkCommandLineContains(["-ipi-clang-module", "InternalHelpers"])
                    }
                }
            }
        }
    }

    // Test -ipi-clang-module is NOT emitted when SKIP_INSTALL is NO and the modulemap is outside SRCROOT —
    // neither IPI condition is satisfied.
    @Test(.requireSDKs(.macOS), .requireSwiftFeatures(.ipiClangModule))
    func ipiClangModuleNeitherCondition() async throws {
        try await withTemporaryDirectory { tmpDir in
            let srcRoot = tmpDir.join("srcroot")
            // Modulemap path lives outside the project's SRCROOT (under tmpDir but NOT under srcRoot).
            let externalModulemap = tmpDir.join("external").join("InternalHelpers.modulemap")

            let testProject = try await TestProject(
                "ProjectName",
                sourceRoot: srcRoot,
                groupTree: TestGroup(
                    "SomeFiles", path: "Sources",
                    children: [
                        TestFile("MainLib.swift"),
                        TestFile("InternalHelpers.h"),
                    ]),
                targets: [
                    TestStandardTarget(
                        "MainLib",
                        type: .framework,
                        buildConfigurations: [
                            TestBuildConfiguration("Debug", buildSettings: [
                                "GENERATE_INFOPLIST_FILE": "YES",
                                "PRODUCT_NAME": "$(TARGET_NAME)",
                                "SWIFT_EXEC": swiftCompilerPath.str,
                                "SWIFT_VERSION": "5.0",
                                "SWIFT_ENABLE_IPI_LIBRARY_LEVEL": "YES",
                            ]),
                        ],
                        buildPhases: [
                            TestSourcesBuildPhase([TestBuildFile("MainLib.swift")]),
                        ],
                        dependencies: ["InternalHelpers"]),
                    TestStandardTarget(
                        "InternalHelpers",
                        type: .framework,
                        buildConfigurations: [
                            TestBuildConfiguration("Debug", buildSettings: [
                                "GENERATE_INFOPLIST_FILE": "YES",
                                "PRODUCT_NAME": "$(TARGET_NAME)",
                                "SKIP_INSTALL": "NO",
                                "DEFINES_MODULE": "YES",
                                "MODULEMAP_FILE": externalModulemap.str,
                            ]),
                        ],
                        buildPhases: [
                            TestHeadersBuildPhase([
                                TestBuildFile("InternalHelpers.h", headerVisibility: .public),
                            ]),
                        ]),
                ])

            let tester = try await TaskConstructionTester(getCore(), testProject)
            await tester.checkBuild(runDestination: .macOS) { results in
                results.checkTarget("MainLib") { target in
                    results.checkTask(.matchTarget(target), .matchRuleType("SwiftDriver Compilation")) { task in
                        task.checkCommandLineDoesNotContain("-ipi-clang-module")
                    }
                }
            }
        }
    }

    // Test -ipi-clang-module emission works when MODULEMAP_FILE is an absolute path through a symlink
    // to SRCROOT. The canonical location is under SRCROOT, but the path string goes through a symlink.
    @Test(.requireSDKs(.macOS), .requireSwiftFeatures(.ipiClangModule))
    func ipiClangModuleSymlink() async throws {
        try await withTemporaryDirectory { tmpDir in
            let srcRoot = tmpDir.join("srcroot")
            // Create tmpDir/srcroot-symlink → tmpDir/srcroot.
            // SRCROOT is the real path; MODULEMAP_FILE references the same location via the symlink.
            let srcRootSymlink = tmpDir.join("srcroot-symlink")
            try localFS.createDirectory(srcRoot, recursive: true)
            try localFS.symlink(srcRootSymlink, target: srcRoot)

            let testProject = try await TestProject(
                "ProjectName",
                sourceRoot: srcRoot,
                groupTree: TestGroup(
                    "SomeFiles", path: "Sources",
                    children: [
                        TestFile("MainLib.swift"),
                        TestFile("InternalHelpers.h"),
                        TestFile("InternalHelpers.modulemap"),
                    ]),
                targets: [
                    TestStandardTarget(
                        "MainLib",
                        type: .framework,
                        buildConfigurations: [
                            TestBuildConfiguration("Debug", buildSettings: [
                                "GENERATE_INFOPLIST_FILE": "YES",
                                "PRODUCT_NAME": "$(TARGET_NAME)",
                                "SWIFT_EXEC": swiftCompilerPath.str,
                                "SWIFT_VERSION": "5.0",
                                "SWIFT_ENABLE_IPI_LIBRARY_LEVEL": "YES",
                            ]),
                        ],
                        buildPhases: [
                            TestSourcesBuildPhase([TestBuildFile("MainLib.swift")]),
                        ],
                        dependencies: ["InternalHelpers"]),
                    TestStandardTarget(
                        "InternalHelpers",
                        type: .framework,
                        buildConfigurations: [
                            TestBuildConfiguration("Debug", buildSettings: [
                                "GENERATE_INFOPLIST_FILE": "YES",
                                "PRODUCT_NAME": "$(TARGET_NAME)",
                                // Not shipped: INSTALL_PATH is empty
                                "INSTALL_PATH": "",
                                "DEFINES_MODULE": "YES",
                                "MODULEMAP_FILE": srcRootSymlink.join("InternalHelpers.modulemap").str,
                            ]),
                        ],
                        buildPhases: [
                            TestHeadersBuildPhase([
                                TestBuildFile("InternalHelpers.h", headerVisibility: .public),
                            ]),
                        ]),
                ])

            let tester = try await TaskConstructionTester(getCore(), testProject)
            await tester.checkBuild(runDestination: .macOS) { results in
                results.checkTarget("MainLib") { target in
                    results.checkTask(.matchTarget(target), .matchRuleType("SwiftDriver Compilation")) { task in
                        task.checkCommandLineContains(["-ipi-clang-module", "InternalHelpers"])
                    }
                }
            }
        }
    }

    @Test(.skipHostOS(.macOS), .skipHostOS(.windows), .requireSDKs(.host))
    func autolinkExtract() async throws {
        try await withTemporaryDirectory { tmpDir in
            let srcRoot = tmpDir.join("srcroot")
            let testProject = try await TestProject(
                "ProjectName",
                sourceRoot: srcRoot,
                groupTree: TestGroup(
                    "SomeFiles", path: "Sources",
                    children: [
                        TestFile("File1.swift"),
                        TestFile("File2.swift"),
                        TestFile("File3.swift"),
                        TestFile("File4.swift"),
                    ]),
                targets: [
                    TestStandardTarget(
                        "Tool",
                        type: .commandLineTool,
                        buildConfigurations: [
                            TestBuildConfiguration("Debug", buildSettings: [
                                "PRODUCT_NAME": "Tool",
                                "SWIFT_EXEC": swiftCompilerPath.str,
                                "SWIFT_VERSION": swiftVersion,
                            ]),
                        ],
                        buildPhases: [
                            TestSourcesBuildPhase([
                                TestBuildFile("File1.swift"),
                                TestBuildFile("File2.swift"),
                            ]),
                            TestFrameworksBuildPhase([
                                "Object.o"
                            ])
                        ], dependencies: [
                            "Object"
                        ]),
                    TestStandardTarget(
                        "Object",
                        type: .objectFile,
                        buildConfigurations: [
                            TestBuildConfiguration("Debug", buildSettings: [
                                "PRODUCT_NAME": "Object",
                                "SWIFT_EXEC": swiftCompilerPath.str,
                                "SWIFT_VERSION": swiftVersion,
                            ]),
                        ],
                        buildPhases: [
                            TestSourcesBuildPhase([
                                TestBuildFile("File3.swift"),
                                TestBuildFile("File4.swift"),
                            ]),
                        ]),
                ])

            let tester = try await TaskConstructionTester(getCore(), testProject)
            await tester.checkBuild(BuildParameters(action: .install, configuration: "Debug"), runDestination: .host) { results in
                results.checkNoDiagnostics()

                results.checkTask(.matchTargetName("Tool"), .matchRuleType("SwiftAutolinkExtract")) { task in
                    task.checkCommandLineMatches([.suffix("swift-autolink-extract"), .suffix("File1.o"), .suffix("File2.o"), "-o", .suffix("Tool-swiftbuild.autolink")])
                    task.checkInputs([.pathPattern(.suffix("File1.o")), .pathPattern(.suffix("File2.o")), .any, .any, .any])
                    task.checkOutputs([.pathPattern(.suffix("Tool-swiftbuild.autolink"))])
                    results.checkTaskFollows(task, .matchTargetName("Tool"), .matchRuleType("SwiftDriver Compilation"))
                }
                results.checkTask(.matchTargetName("Tool"), .matchRuleType("Ld")) { task in
                    results.checkTaskFollows(task, .matchRuleType("SwiftAutolinkExtract"))
                    task.checkInputs(contain: [.pathPattern(.suffix("Tool-swiftbuild.autolink"))])
                }

                results.checkNoTask(.matchTargetName("Object"), .matchRuleType("SwiftAutolinkExtract"))
                results.checkTask(.matchTargetName("Object"), .matchRuleType("Ld")) { task in
                    task.checkNoInputs(contain: [.pathPattern(.suffix(".autolink"))])
                }
            }
        }
    }

    /// Each variant must get its own autolink extract task, which the link of that variant consumes.
    @Test(.requireSDKs(.macOS))
    func autolinkExtractWithMultipleBuildVariants() async throws {
        try await withTemporaryDirectory { tmpDir in
            let srcRoot = tmpDir.join("srcroot")
            let testProject = try await TestProject(
                "ProjectName",
                sourceRoot: srcRoot,
                groupTree: TestGroup(
                    "SomeFiles", path: "Sources",
                    children: [
                        TestFile("File1.swift"),
                    ]),
                buildConfigurations: [
                    TestBuildConfiguration("Debug", buildSettings: [
                        "PRODUCT_NAME": "$(TARGET_NAME)",
                        "SDKROOT": "macosx",
                        "SWIFT_EXEC": swiftCompilerPath.str,
                        "SWIFT_VERSION": swiftVersion,
                        "BUILD_VARIANTS": "normal profile",
                        // Force the behavior of platforms which need autolink extraction (e.g. Linux), so this can be tested on any host.
                        "PLATFORM_REQUIRES_SWIFT_AUTOLINK_EXTRACT": "YES",
                    ]),
                ],
                targets: [
                    TestStandardTarget(
                        "Tool",
                        type: .commandLineTool,
                        buildPhases: [
                            TestSourcesBuildPhase([
                                TestBuildFile("File1.swift"),
                            ]),
                        ]),
                ])

            let tester = try await TaskConstructionTester(getCore(), testProject)
            let fs = PseudoFS()
            try await fs.writeFileContents(swiftCompilerPath) { $0 <<< "binary" }
            await tester.checkBuild(BuildParameters(action: .build, configuration: "Debug"), runDestination: .macOS, fs: fs) { results in
                results.checkNoDiagnostics()

                for variant in ["normal", "profile"] {
                    let autolinkTasks = results.getTasks(.matchTargetName("Tool"), .matchRuleType("SwiftAutolinkExtract")).filter { $0.ruleInfo.contains(variant) }
                    let linkTasks = results.getTasks(.matchTargetName("Tool"), .matchRuleType("Ld")).filter { $0.ruleInfo.contains(variant) }
                    #expect(autolinkTasks.count == 1, "variant \(variant)")
                    #expect(linkTasks.count == 1, "variant \(variant)")
                    guard let autolinkTask = autolinkTasks.only, let linkTask = linkTasks.only else { continue }

                    autolinkTask.checkOutputs([.pathPattern(.suffix("Objects-\(variant)/\(results.runDestinationTargetArchitecture)/Tool-swiftbuild.autolink"))])
                    linkTask.checkInputs(contain: [.path(autolinkTask.execTask.outputPaths.only?.str ?? "")])
                }
            }
        }
    }

    @Test(.requireSDKs(.host), .requireHostOS(.linux))
    func linuxFallbackSystemToolchainDoesNotPassSDKOrSysrootArg() async throws {
        try await withTemporaryDirectory { tmpDir in
            let srcRoot = tmpDir.join("srcroot")
            let testProject = try await TestProject(
                "ProjectName",
                sourceRoot: srcRoot,
                groupTree: TestGroup(
                    "SomeFiles", path: "Sources",
                    children: [
                        TestFile("File1.swift"),
                    ]),
                targets: [
                    TestStandardTarget(
                        "Tool",
                        type: .commandLineTool,
                        buildConfigurations: [
                            TestBuildConfiguration("Debug", buildSettings: [
                                "PRODUCT_NAME": "Tool",
                                "SWIFT_EXEC": swiftCompilerPath.str,
                                "SWIFT_VERSION": swiftVersion,
                            ]),
                        ],
                        buildPhases: [
                            TestSourcesBuildPhase([
                                TestBuildFile("File1.swift"),
                            ]),
                        ]),
                ])

            let tester = try await TaskConstructionTester(getCore(), testProject)
            await tester.checkBuild(BuildParameters(action: .install, configuration: "Debug"), runDestination: .host) { results in
                results.checkNoDiagnostics()

                results.checkTask(.matchRuleType("SwiftDriver Compilation")) { task in
                    task.checkCommandLineDoesNotContain("-sdk")
                    task.checkCommandLineDoesNotContain("-sysroot")
                }
            }
        }
    }

    @Test(.requireSDKs(.host), .requireHostOS(.linux))
    func moduleWrapOutputUnderExplicitModules() async throws {
        try await withTemporaryDirectory { tmpDir in
            let srcRoot = tmpDir.join("srcroot")
            let testProject = try await TestProject(
                "ProjectName",
                sourceRoot: srcRoot,
                groupTree: TestGroup(
                    "SomeFiles", path: "Sources",
                    children: [
                        TestFile("File1.swift"),
                    ]),
                targets: [
                    TestStandardTarget(
                        "Tool",
                        type: .commandLineTool,
                        buildConfigurations: [
                            TestBuildConfiguration("Debug", buildSettings: [
                                "PRODUCT_NAME": "Tool",
                                "SWIFT_EXEC": swiftCompilerPath.str,
                                "SWIFT_VERSION": swiftVersion,
                                "GCC_GENERATE_DEBUGGING_SYMBOLS": "YES",
                            ]),
                        ],
                        buildPhases: [
                            TestSourcesBuildPhase([
                                TestBuildFile("File1.swift"),
                            ]),
                        ]),
                ])

            let tester = try await TaskConstructionTester(getCore(), testProject)
            let swiftFeatures = try await self.swiftFeatures

            func checkModuleWrapOutput(explicitModules: String, expected: Bool) async {
                let parameters = BuildParameters(configuration: "Debug", overrides: ["SWIFT_ENABLE_EXPLICIT_MODULES": explicitModules])
                await tester.checkBuild(parameters, runDestination: .host) { results in
                    results.checkNoDiagnostics()

                    results.checkTask(.matchTargetName("Tool"), .matchRuleType("SwiftDriver Compilation")) { task in
                        let wrappedModule = NodePattern.pathPattern(.suffix("Objects-normal/\(results.runDestinationTargetArchitecture)/Modules/Tool.o"))
                        if expected {
                            task.checkOutputs(contain: [wrappedModule])
                        } else {
                            task.checkNoOutputs(contain: [wrappedModule])
                        }
                    }
                }
            }

            await checkModuleWrapOutput(explicitModules: "NO", expected: true)
            // Explicitly built modules are recorded via -debug-module-path
            // instead, so the driver does not produce the wrapped object.
            await checkModuleWrapOutput(explicitModules: "YES", expected: !swiftFeatures.has(.debugInfoExplicitDependency))
        }
    }

    private func checkLibraryLevelForConfig(targetType: TestStandardTarget.TargetType,
                                            buildSettings: [String:String],
                                            body: (any PlannedTask) -> Void) async throws {
        try await withTemporaryDirectory { tmpDir in
            let srcRoot = tmpDir.join("srcroot")
            let testProject = try await TestProject(
                "ProjectName",
                sourceRoot: srcRoot,
                groupTree: TestGroup(
                    "SomeFiles", path: "Sources",
                    children: [
                        TestFile("File1.swift"),
                    ]),
                targets: [
                    TestStandardTarget(
                        "TargetName",
                        type: targetType,
                        buildConfigurations: [
                            TestBuildConfiguration("Debug", buildSettings: [
                                "GENERATE_INFOPLIST_FILE": "YES",
                                "PRODUCT_NAME": "ProductName",
                                "SWIFT_EXEC": swiftCompilerPath.str,
                                "SWIFT_VERSION": swiftVersion,
                            ].addingContents(of: buildSettings)),
                        ],
                        buildPhases: [
                            TestSourcesBuildPhase([
                                TestBuildFile("File1.swift"),
                            ]),
                        ])
                ])

            let tester = try await TaskConstructionTester(getCore(), testProject)
            await tester.checkBuild(BuildParameters(action: .install, configuration: "Debug"), runDestination: .macOS) { results in
                results.checkTarget("TargetName") { target in
                    results.checkTask(.matchTarget(target), .matchRuleType("SwiftDriver Compilation"), body: body)
                }
            }
        }
    }

    @Test(.requireSDKs(.macOS))
    func validateClangModulesOnce() async throws {
        try await withTemporaryDirectory { tmpDir in
            let srcRoot = tmpDir.join("srcroot")
            let testProject = try await TestProject(
                "ProjectName",
                sourceRoot: srcRoot,
                groupTree: TestGroup(
                    "SomeFiles", path: "Sources",
                    children: [
                        TestFile("File1.swift"),
                    ]),
                targets: [
                    TestStandardTarget(
                        "TargetName",
                        type: .framework,
                        buildConfigurations: [
                            TestBuildConfiguration("Debug", buildSettings: [
                                "GENERATE_INFOPLIST_FILE": "YES",
                                "PRODUCT_NAME": "ProductName",
                                "SWIFT_EXEC": swiftCompilerPath.str,
                                "SWIFT_VERSION": swiftVersion,
                            ]),
                        ],
                        buildPhases: [
                            TestSourcesBuildPhase([
                                TestBuildFile("File1.swift"),
                            ]),
                        ])
                ])

            let tester = try await TaskConstructionTester(getCore(), testProject)
            await tester.checkBuild(BuildParameters(configuration: "Debug", overrides: ["SWIFT_VALIDATE_CLANG_MODULES_ONCE_PER_BUILD_SESSION":"YES"]), runDestination: .macOS) { results in
                results.checkTarget("TargetName") { target in
                    results.checkTask(.matchTarget(target), .matchRuleType("SwiftDriver Compilation")) { task in
                        task.checkCommandLineContains(["-validate-clang-modules-once", "-clang-build-session-file"])
                    }
                }
            }

            await tester.checkBuild(BuildParameters(configuration: "Debug", overrides: ["SWIFT_VALIDATE_CLANG_MODULES_ONCE_PER_BUILD_SESSION":"NO"]), runDestination: .macOS) { results in
                results.checkTarget("TargetName") { target in
                    results.checkTask(.matchTarget(target), .matchRuleType("SwiftDriver Compilation")) { task in
                        task.checkCommandLineDoesNotContain("-validate-clang-modules-once")
                        task.checkCommandLineDoesNotContain("-clang-build-session-file")
                    }
                }
            }
        }
    }

    @Test(.requireSDKs(.macOS))
    func skipABIDescriptorInstall() async throws {
        try await withTemporaryDirectory { tmpDir in
            let srcRoot = tmpDir.join("srcroot")
            let testProject = try await TestProject(
                "ProjectName",
                sourceRoot: srcRoot,
                groupTree: TestGroup(
                    "SomeFiles", path: "Sources",
                    children: [
                        TestFile("File1.swift"),
                    ]),
                targets: [
                    TestStandardTarget(
                        "TargetName",
                        type: .framework,
                        buildConfigurations: [
                            TestBuildConfiguration("Debug", buildSettings: [
                                "GENERATE_INFOPLIST_FILE": "YES",
                                "PRODUCT_NAME": "ProductName",
                                "SWIFT_EXEC": swiftCompilerPath.str,
                                "SWIFT_VERSION": swiftVersion,
                            ]),
                        ],
                        buildPhases: [
                            TestSourcesBuildPhase([
                                TestBuildFile("File1.swift"),
                            ]),
                        ])
                ])

            let tester = try await TaskConstructionTester(getCore(), testProject)
            await tester.checkBuild(runDestination: .macOS) { results in
                results.checkTarget("TargetName") { target in
                    results.checkTask(.matchTarget(target), .matchRuleType("SwiftDriver Compilation Requirements")) { task in
                        task.checkOutputs(contain: [.namePattern(.suffix(".abi.json"))])
                    }
                    results.checkTaskExists(.matchRulePattern(["Copy", .suffix(".abi.json"), .suffix(".abi.json")]))
                }
            }

            await tester.checkBuild(BuildParameters(configuration: "Debug", overrides: ["SWIFT_INSTALL_MODULE_ABI_DESCRIPTOR": "NO"]), runDestination: .macOS) { results in
                results.checkTarget("TargetName") { target in
                    results.checkTask(.matchTarget(target), .matchRuleType("SwiftDriver Compilation Requirements")) { task in
                        task.checkNoOutputs(contain: [.namePattern(.suffix(".abi.json"))])
                    }
                    results.checkNoTask(.matchRulePattern(["Copy", .suffix(".abi.json"), .suffix(".abi.json")]))
                }
            }
        }
    }

        @Test(.requireSDKs(.macOS))
        func workingDirectoryOverride() async throws {
        try await withTemporaryDirectory { tmpDir in
            let srcRoot = tmpDir.join("srcroot")
            let testProject = try await TestProject(
                "ProjectName",
                sourceRoot: srcRoot,
                groupTree: TestGroup(
                    "SomeFiles", path: "Sources",
                    children: [
                        TestFile("File1.swift"),
                    ]),
                targets: [
                    TestStandardTarget(
                        "TargetName",
                        type: .framework,
                        buildConfigurations: [
                            TestBuildConfiguration("Debug", buildSettings: [
                                "GENERATE_INFOPLIST_FILE": "YES",
                                "PRODUCT_NAME": "ProductName",
                                "SWIFT_EXEC": swiftCompilerPath.str,
                                "SWIFT_VERSION": swiftVersion,
                            ]),
                        ],
                        buildPhases: [
                            TestSourcesBuildPhase([
                                TestBuildFile("File1.swift"),
                            ]),
                        ])
                ])

            let tester = try await TaskConstructionTester(getCore(), testProject)
            await tester.checkBuild(runDestination: .macOS) { results in
                results.checkTarget("TargetName") { target in
                    results.checkTask(.matchTarget(target), .matchRuleType("SwiftDriver Compilation")) { task in
                        task.checkCommandLineContains(["-working-directory", srcRoot.str])
                        #expect(task.workingDirectory == srcRoot)
                    }
                }
            }

            await tester.checkBuild(BuildParameters(configuration: "Debug", overrides: ["COMPILER_WORKING_DIRECTORY": "/foo/bar"]), runDestination: .macOS) { results in
                results.checkTarget("TargetName") { target in
                    results.checkTask(.matchTarget(target), .matchRuleType("SwiftDriver Compilation")) { task in
                        task.checkCommandLineContains(["-working-directory", "/foo/bar"])
                        #expect(task.workingDirectory == Path("/foo/bar"))
                    }
                }
            }
        }
    }

    @Test(.requireSDKs(.macOS))
    func userModuleVersion() async throws {
        func checkUserModuleVersionForConfig(targetType: TestStandardTarget.TargetType,
                                             buildSettings: [String:String],
                                             body: (any PlannedTask) -> Void) async throws {
            try await withTemporaryDirectory { tmpDir in
                let srcRoot = tmpDir.join("srcroot")
                let testProject = try await TestProject(
                    "ProjectName",
                    sourceRoot: srcRoot,
                    groupTree: TestGroup(
                        "SomeFiles", path: "Sources",
                        children: [
                            TestFile("File1.swift"),
                        ]),
                    targets: [
                        TestStandardTarget(
                            "TargetName",
                            type: targetType,
                            buildConfigurations: [
                                TestBuildConfiguration("Debug", buildSettings: [
                                    "GENERATE_INFOPLIST_FILE": "YES",
                                    "PRODUCT_NAME": "ProductName",
                                    "SWIFT_EXEC": swiftCompilerPath.str,
                                    "SWIFT_VERSION": swiftVersion,
                                ].addingContents(of: buildSettings)),
                            ],
                            buildPhases: [
                                TestSourcesBuildPhase([
                                    TestBuildFile("File1.swift"),
                                ]),
                            ])
                    ])

                let tester = try await TaskConstructionTester(getCore(), testProject)
                await tester.checkBuild(BuildParameters(action: .install, configuration: "Debug"), runDestination: .macOS) { results in
                    results.checkTarget("TargetName") { target in
                        results.checkTask(.matchTarget(target), .matchRuleType("SwiftDriver Compilation"), body: body)
                    }
                }
            }
        }

        try await checkUserModuleVersionForConfig(targetType: .framework,
                                                  buildSettings: [:]) { task in
            task.checkCommandLineDoesNotContain("-user-module-version")
        }

        try await checkUserModuleVersionForConfig(targetType: .framework,
                                                  buildSettings: ["SWIFT_USER_MODULE_VERSION": ""]) { task in
            task.checkCommandLineDoesNotContain("-user-module-version")
        }

        try await checkUserModuleVersionForConfig(targetType: .framework,
                                                  buildSettings: ["SWIFT_USER_MODULE_VERSION": "22"]) { task in
            task.checkCommandLineContains(["-user-module-version", "22"])
        }

        try await checkUserModuleVersionForConfig(targetType: .framework,
                                                  buildSettings: ["SWIFT_USER_MODULE_VERSION": "22",
                                                                  "OTHER_SWIFT_FLAGS": "-user-module-version 42"]) { task in
            task.checkCommandLineContains(["-user-module-version", "42", "-user-module-version", "22"])
        }
    }

    @Test(.requireSDKs(.macOS))
    func swiftTakesCxxFlagsIfCxxInteropEnabled() async throws {

        func setupInteropTest(_ tmpDir: Path, enableInterop: Bool,
            cxxLangStandard: String = "gnu++20",
            inlinesArePrivateExtern: Bool = true
        ) async throws -> TaskConstructionTester {
            let testProject = try await TestProject(
                "TestProject",
                sourceRoot: tmpDir,
                groupTree: TestGroup(
                    "SomeFiles",
                    children: [
                        TestFile("source.swift"),
                        TestFile("source.cpp")
                    ]),
                targets: [
                    TestStandardTarget(
                        "testFramework", type: .framework,
                        buildConfigurations: [
                            TestBuildConfiguration("Debug", buildSettings: [
                                "GENERATE_INFOPLIST_FILE": "YES",
                                "PRODUCT_NAME": "$(TARGET_NAME)",
                                "SWIFT_EXEC": swiftCompilerPath.str,
                                "SWIFT_VERSION": swiftVersion,
                                "SWIFT_OBJC_INTEROP_MODE": enableInterop ? "objcxx" : "objc",
                                "CLANG_CXX_LANGUAGE_STANDARD": cxxLangStandard,
                                "GCC_INLINES_ARE_PRIVATE_EXTERN": inlinesArePrivateExtern ? "YES" : "NO",
                            ]),
                        ],
                        buildPhases: [
                            TestSourcesBuildPhase(["source.swift", "source.cpp"])
                        ]
                    )
                ])
            let tester = try await TaskConstructionTester(getCore(), testProject)
            return tester
        }

        try await withTemporaryDirectory { tmpDir in
            let tester = try await setupInteropTest(tmpDir, enableInterop: true)
            await tester.checkBuild(runDestination: .macOS) { results in
                results.checkTask(.matchRuleType("SwiftDriver Compilation")) { task in
                    task.checkCommandLineContainsUninterrupted(["-Xcc", "-std=gnu++20"])
                    task.checkCommandLineContainsUninterrupted(["-Xcc", "-fvisibility-inlines-hidden"])
                }
                results.checkTask(.matchRuleType("CompileC"), .matchRuleItemBasename("source.cpp")) { task in
                    task.checkCommandLineContains(["-fvisibility-inlines-hidden"])
                }
            }
        }

        // C++14 and earlier language standards don't have to be passed to the clang
        // importer.
        try await withTemporaryDirectory { tmpDir in
            let tester = try await setupInteropTest(tmpDir, enableInterop: true, cxxLangStandard: "gnu++14")
            await tester.checkBuild(runDestination: .macOS) { results in
                results.checkTask(.matchRuleType("SwiftDriver Compilation")) { task in
                    task.checkCommandLineNoMatch([.prefix("-std=")])
                }
            }
        }

        // Verify that we don't pass C++ settings to Swift compilations when C++
        // interoperability is disabled.
        try await withTemporaryDirectory { tmpDir in
            let tester = try await setupInteropTest(tmpDir, enableInterop: false)
            await tester.checkBuild(runDestination: .macOS) { results in
                results.checkTask(.matchRuleType("SwiftDriver Compilation")) { task in
                    task.checkCommandLineNoMatch([.prefix("-std=")])
                    task.checkCommandLineNoMatch([.equal("-fvisibility-inlines-hidden")])
                }
            }
        }

        // Verify that we don't hide inline functions in Swift compilations when GCC_INLINES_ARE_PRIVATE_EXTERN is disabled.
        try await withTemporaryDirectory { tmpDir in
            let tester = try await setupInteropTest(tmpDir, enableInterop: true, inlinesArePrivateExtern: false)
            await tester.checkBuild(runDestination: .macOS) { results in
                results.checkTask(.matchRuleType("SwiftDriver Compilation")) { task in
                    task.checkCommandLineNoMatch([.equal("-fvisibility-inlines-hidden")])
                }
            }
        }
    }

    @Test(.requireSDKs(.macOS))
    func enableHardeningInSwift() async throws {

        func setupHardeningTest(_ tmpDir: Path,
                              hardeningMode: String) async throws -> TaskConstructionTester {
            let testProject = try await TestProject(
                "TestProject",
                sourceRoot: tmpDir,
                groupTree: TestGroup(
                    "SomeFiles",
                    children: [
                        TestFile("source.swift"),
                        TestFile("source.cpp")
                    ]),
                targets: [
                    TestStandardTarget(
                        "testFramework", type: .framework,
                        buildConfigurations: [
                            TestBuildConfiguration("Debug", buildSettings: [
                                "GENERATE_INFOPLIST_FILE": "YES",
                                "PRODUCT_NAME": "$(TARGET_NAME)",
                                "SWIFT_EXEC": swiftCompilerPath.str,
                                "SWIFT_VERSION": swiftVersion,
                                "CLANG_CXX_STANDARD_LIBRARY_HARDENING": hardeningMode
                            ]),
                        ],
                        buildPhases: [
                            TestSourcesBuildPhase(["source.swift", "source.cpp"])
                        ]
                    )
                ])
            let tester = try await TaskConstructionTester(getCore(), testProject)
            return tester
        }

        // Verify that we don't enable hardening in Swift compilations when C++
        // hardening is none.
        try await withTemporaryDirectory { tmpDir in
            let tester = try await setupHardeningTest(tmpDir, hardeningMode: "none")
            await tester.checkBuild(runDestination: .macOS) { results in
                results.checkTask(.matchRuleType("SwiftDriver Compilation")) { task in
                    task.checkCommandLineContainsUninterrupted(["-Xcc", "-D_LIBCPP_HARDENING_MODE=_LIBCPP_HARDENING_MODE_NONE"])
                }
            }
        }

        try await withTemporaryDirectory { tmpDir in
            let tester = try await setupHardeningTest(tmpDir, hardeningMode: "fast")
            await tester.checkBuild(runDestination: .macOS) { results in
                results.checkTask(.matchRuleType("SwiftDriver Compilation")) { task in
                    task.checkCommandLineContainsUninterrupted(["-Xcc", "-D_LIBCPP_HARDENING_MODE=_LIBCPP_HARDENING_MODE_FAST"])
                }
            }
        }

        try await withTemporaryDirectory { tmpDir in
            let tester = try await setupHardeningTest(tmpDir, hardeningMode: "extensive")
            await tester.checkBuild(runDestination: .macOS) { results in
                results.checkTask(.matchRuleType("SwiftDriver Compilation")) { task in
                    task.checkCommandLineContainsUninterrupted(["-Xcc", "-D_LIBCPP_HARDENING_MODE=_LIBCPP_HARDENING_MODE_EXTENSIVE"])
                }
            }
        }

        try await withTemporaryDirectory { tmpDir in
            let tester = try await setupHardeningTest(tmpDir, hardeningMode: "debug")
            await tester.checkBuild(runDestination: .macOS) { results in
                results.checkTask(.matchRuleType("SwiftDriver Compilation")) { task in
                    task.checkCommandLineContainsUninterrupted(["-Xcc", "-D_LIBCPP_HARDENING_MODE=_LIBCPP_HARDENING_MODE_DEBUG"])
                }
            }
        }

        // Verify that we don't enable hardening in Swift compilations when C++
        // hardening mode is garbage.
        try await withTemporaryDirectory { tmpDir in
            let tester = try await setupHardeningTest(tmpDir, hardeningMode: "unexpected")
            await tester.checkBuild(runDestination: .macOS) { results in
                results.checkTask(.matchRuleType("SwiftDriver Compilation")) { task in
                    task.checkCommandLineNoMatch([.prefix("-D_LIBCPP_HARDENING_MODE=")])
                }
            }
        }

        // Verify that we don't enable hardening in Swift compilations when C++
        // hardening mode is empty.
        try await withTemporaryDirectory { tmpDir in
            let tester = try await setupHardeningTest(tmpDir, hardeningMode: "")
            await tester.checkBuild(runDestination: .macOS) { results in
                results.checkTask(.matchRuleType("SwiftDriver Compilation")) { task in
                    task.checkCommandLineNoMatch([.prefix("-D_LIBCPP_HARDENING_MODE=")])
                }
            }
        }
    }

    @Test(.requireSDKs(.macOS))
    func cxxInteropLinkerArgGeneration() async throws {
        // When Swift is generating additional linker args, we should not try to inject the response file when a target is a dependent of a cxx-interop target but has no Swift source of its own.
        let testProject = try await TestProject(
            "Test",
            groupTree: TestGroup(
                "SomeFiles", path: "Sources",
                children: [
                    TestFile("File1.swift"),
                    TestFile("File2.c"),
                ]),
            buildConfigurations: [
                TestBuildConfiguration("Debug", buildSettings: [
                    "GENERATE_INFOPLIST_FILE": "YES",
                    "SWIFT_EXEC": swiftCompilerPath.str,
                    "LIBTOOL": libtoolPath.str,
                    "SWIFT_VERSION": swiftVersion,
                    "SWIFT_ENABLE_EXPLICIT_MODULES": "YES",
                    "PRODUCT_NAME": "$(TARGET_NAME)",
                ]),
            ],
            targets: [
                TestStandardTarget(
                    "Framework",
                    type: .framework,
                    buildPhases: [
                        TestSourcesBuildPhase([TestBuildFile("File2.c")]),
                        TestFrameworksBuildPhase(["libStaticLib.a"])
                    ], dependencies: ["StaticLib"]),
                TestStandardTarget(
                    "StaticLib",
                    type: .staticLibrary,
                    buildConfigurations: [
                        TestBuildConfiguration("Debug", buildSettings: [
                            "SWIFT_OBJC_INTEROP_MODE": "objcxx"
                        ])
                    ],
                    buildPhases: [
                        TestSourcesBuildPhase([TestBuildFile("File1.swift")])
                    ]),
            ])

        let tester = try await TaskConstructionTester(getCore(), testProject)
        await tester.checkBuild(runDestination: .macOS) { results in
            results.checkNoDiagnostics()
            results.checkTarget("Framework") { target in
                results.checkTask(.matchTarget(target), .matchRuleType("Ld")) { task in
                    task.checkCommandLineNoMatch([.suffix("-linker-args.resp")])
                }
            }
        }
    }

    @Test(.requireSDKs(.macOS))
    func upcomingFeatures() async throws {
        try await withTemporaryDirectory { tmpDir in
            let testProject = try await TestProject(
                "ProjectName",
                sourceRoot: tmpDir.join("srcroot"),
                groupTree: TestGroup(
                    "SomeFiles",
                    children: [
                        TestFile("File1.swift"),
                    ]),
                targets: [
                    TestStandardTarget(
                        "TargetName",
                        type: .framework,
                        buildConfigurations: [
                            TestBuildConfiguration("Debug", buildSettings: [
                                "SWIFT_UPCOMING_FEATURE_CONCISE_MAGIC_FILE": "YES",
                                "PRODUCT_NAME": "$(TARGET_NAME)",
                                "SWIFT_EXEC": swiftCompilerPath.str,
                                "CODE_SIGN_IDENTITY": "",
                            ]),
                        ],
                        buildPhases: [
                            TestSourcesBuildPhase([
                                TestBuildFile("File1.swift"),
                            ]),
                        ])
                ])

            let tester = try await TaskConstructionTester(getCore(), testProject)
            await tester.checkBuild(BuildParameters(configuration: "Debug", overrides: ["SWIFT_VERSION": "5.0"]), runDestination: .macOS) { results in
                results.checkTarget("TargetName") { target in
                    results.checkTask(.matchTarget(target), .matchRuleType("SwiftDriver Compilation")) { task in
                        task.checkCommandLineContains(["-enable-upcoming-feature", "ConciseMagicFile"])
                    }
                }
            }

            await tester.checkBuild(BuildParameters(configuration: "Debug", overrides: ["SWIFT_VERSION": "6.0"]), runDestination: .macOS) { results in
                results.checkTarget("TargetName") { target in

                    results.checkTask(.matchTarget(target), .matchRuleType("SwiftDriver Compilation")) { task in
                        task.checkCommandLineDoesNotContain("ConciseMagicFile")
                    }
                }
            }
        }
    }

    @Test(.requireSDKs(.host))
    func swiftDisableParseAsLibrarySettings() async throws {
        let targetName = "targetName"
        try await withTemporaryDirectory { tmpDir in
            let testProject = try await TestProject(
                "ProjectName",
                sourceRoot: tmpDir.join("srcroot"),
                groupTree: TestGroup(
                    "SomeFiles",
                    children: [
                        TestFile("File1.swift"),
                    ]),
                targets: [
                    TestStandardTarget(
                        targetName,
                        type: .framework,
                        buildConfigurations: [
                            TestBuildConfiguration("Debug", buildSettings: [
                                "PRODUCT_NAME": "$(TARGET_NAME)",
                                "SWIFT_EXEC": swiftCompilerPath.str,
                                "CODE_SIGN_IDENTITY": "",
                                "SWIFT_VERSION": swiftVersion,
                            ]),
                        ],
                        buildPhases: [
                            TestSourcesBuildPhase([
                                TestBuildFile("File1.swift"),
                            ]),
                        ])
                ])

            let tester = try await TaskConstructionTester(getCore(), testProject)
            await tester.checkBuild(
                BuildParameters(configuration: "Debug", overrides: ["SWIFT_DISABLE_PARSE_AS_LIBRARY": "YES"]),
                runDestination: .host,
            ) { results in
                results.checkTarget(targetName) { target in
                    results.checkTask(.matchTarget(target), .matchRuleType("SwiftDriver Compilation")) { task in
                        task.checkCommandLineDoesNotContain("-parse-as-library")
                    }
                }
            }

            await tester.checkBuild(
                BuildParameters(configuration: "Debug", overrides: ["SWIFT_DISABLE_PARSE_AS_LIBRARY": "NO"]),
                runDestination: .host,
            ) { results in
                results.checkTarget(targetName) { target in
                    results.checkTask(.matchTarget(target), .matchRuleType("SwiftDriver Compilation")) { task in
                        task.checkCommandLineContains(["-parse-as-library"])
                    }
                }
            }


        }
    }

    @Test(
        .requireSDKs(.host),
    )
    func swiftcDisableSandboxSetting() async throws {
        let targetName = "targetName"
        let swiftCompilerPath = try await self.swiftCompilerPath
        let swiftVersion = try await self.swiftVersion
        let libtoolPath = try await self.libtoolPath
        try await withTemporaryDirectory { tmpDir in
            let testProject = TestProject(
                "ProjectName",
                sourceRoot: tmpDir.join("srcroot"),
                groupTree: TestGroup(
                    "SomeFiles",
                    children: [
                        TestFile("File1.swift"),
                    ],
                ),
                targets: [
                    TestStandardTarget(
                        targetName,
                        type: .staticLibrary,
                        buildConfigurations: [
                            TestBuildConfiguration(
                                "Debug",
                                buildSettings: [
                                    "PRODUCT_NAME": "$(TARGET_NAME)",
                                    "SWIFT_EXEC": swiftCompilerPath.str,
                                    "LIBTOOL": libtoolPath.str,
                                    "SWIFT_VERSION": swiftVersion,
                                ],
                            ),
                        ],
                        buildPhases: [
                            TestSourcesBuildPhase(
                                [
                                    TestBuildFile("File1.swift"),
                                ],
                            ),
                        ],
                    ),
                ],
            )

            let tester = try await TaskConstructionTester(getCore(), testProject)

            // Default (setting unset) should not pass -disable-sandbox.
            await tester.checkBuild(
                BuildParameters(configuration: "Debug"),
                runDestination: .host,
            ) { results in
                results.checkTarget(targetName) { target in
                    results.checkTask(.matchTarget(target), .matchRuleType("SwiftDriver Compilation")) { task in
                        task.checkCommandLineDoesNotContain("-disable-sandbox")
                    }
                }
            }

            await tester.checkBuild(
                BuildParameters(configuration: "Debug", overrides: ["SWIFTC_DISABLE_SANDBOX": "YES"]),
                runDestination: .host,
            ) { results in
                results.checkTarget(targetName) { target in
                    results.checkTask(.matchTarget(target), .matchRuleType("SwiftDriver Compilation")) { task in
                        task.checkCommandLineContains(["-disable-sandbox"])
                    }
                }
            }

            await tester.checkBuild(
                BuildParameters(configuration: "Debug", overrides: ["SWIFTC_DISABLE_SANDBOX": "NO"]),
                runDestination: .host,
            ) { results in
                results.checkTarget(targetName) { target in
                    results.checkTask(.matchTarget(target), .matchRuleType("SwiftDriver Compilation")) { task in
                        task.checkCommandLineDoesNotContain("-disable-sandbox")
                    }
                }
            }
        }
    }

    @Test(.requireSDKs(.macOS))
    func layoutStringValueWitnesses() async throws {
        try await withTemporaryDirectory { tmpDir in
            let testProject = try await TestProject(
                "ProjectName",
                sourceRoot: tmpDir.join("srcroot"),
                groupTree: TestGroup(
                    "SomeFiles",
                    children: [
                        TestFile("File1.swift"),
                    ]),
                targets: [
                    TestStandardTarget(
                        "TargetName",
                        type: .framework,
                        buildConfigurations: [
                            TestBuildConfiguration("Debug", buildSettings: [
                                "PRODUCT_NAME": "$(TARGET_NAME)",
                                "SWIFT_EXEC": swiftCompilerPath.str,
                                "CODE_SIGN_IDENTITY": "",
                                "SWIFT_VERSION": swiftVersion,
                            ]),
                        ],
                        buildPhases: [
                            TestSourcesBuildPhase([
                                TestBuildFile("File1.swift"),
                            ]),
                        ])
                ])

            let tester = try await TaskConstructionTester(getCore(), testProject)
            await tester.checkBuild(BuildParameters(configuration: "Debug", overrides: ["SWIFT_ENABLE_LAYOUT_STRING_VALUE_WITNESSES": "NO"]), runDestination: .macOS) { results in
                results.checkTarget("TargetName") { target in
                    results.checkTask(.matchTarget(target), .matchRuleType("SwiftDriver Compilation")) { task in
                        task.checkCommandLineDoesNotContain("LayoutStringValueWitnesses")
                        task.checkCommandLineDoesNotContain("LayoutStringValueWitnessesInstantiation")
                        task.checkCommandLineDoesNotContain("-enable-layout-string-value-witnesses")
                        task.checkCommandLineDoesNotContain("-enable-layout-string-value-witnesses-instantiation")
                    }
                }
            }

            await tester.checkBuild(BuildParameters(configuration: "Debug", overrides: ["SWIFT_ENABLE_LAYOUT_STRING_VALUE_WITNESSES": "YES"]), runDestination: .macOS) { results in
                results.checkTarget("TargetName") { target in
                    results.checkTask(.matchTarget(target), .matchRuleType("SwiftDriver Compilation")) { task in
                        task.checkCommandLineContainsUninterrupted(["-enable-experimental-feature", "LayoutStringValueWitnesses"])
                        task.checkCommandLineContainsUninterrupted(["-enable-experimental-feature", "LayoutStringValueWitnessesInstantiation"])
                        task.checkCommandLineContainsUninterrupted(["-Xfrontend", "-enable-layout-string-value-witnesses"])
                        task.checkCommandLineContainsUninterrupted(["-Xfrontend", "-enable-layout-string-value-witnesses-instantiation"])
                    }
                }
            }
        }
    }
    @Test(.requireSDKs(.host))
    func nonConformantPathsCauseDiagnostics() async throws {
        let destination: RunDestinationInfo = .host
        let testFilename = (destination == .windows) ? "main\t\n.swift": "main\u{0}.swift"
        let testProject = try await TestProject(
            "aProject",
            groupTree: TestGroup(
                "SomeFiles", path: "Sources",
                children: [
                    TestFile(testFilename),
                ]),
            buildConfigurations: [
                TestBuildConfiguration(
                    "Debug",
                    buildSettings: [
                        "PRODUCT_NAME": "$(TARGET_NAME)",
                        "SWIFT_ENABLE_EXPLICIT_MODULES": "YES",
                    ]),
            ],
            targets: [
                TestStandardTarget(
                    "Exec", type: .commandLineTool,
                    buildConfigurations: [
                        TestBuildConfiguration("Debug",
                                               buildSettings: [
                                                "SWIFT_EXEC": swiftCompilerPath.str,
                                                "SWIFT_VERSION": swiftVersion,
                                               ]),
                    ],
                    buildPhases: [
                        TestSourcesBuildPhase([
                            TestBuildFile(testFilename),
                        ]),
                    ])
            ])
        let tester = try await TaskConstructionTester(getCore(), testProject)
        await tester.checkBuild(runDestination: .host) { results in
            results.checkError(.regex(#/Input .* is non-conformant to path conventions on this platform/#))
            results.checkError(.regex(#/Response file input .* is non-conformant to path conventions on this platform/#))
            results.checkNoDiagnostics()
        }
    }

    @Test(.requireSDKs(.host))
    func warningAsWarningsGroups() async throws {
        try await withTemporaryDirectory { tmpDir in
            let testProject = try await TestProject(
                "ProjectName",
                sourceRoot: tmpDir.join("srcroot"),
                groupTree: TestGroup(
                    "SomeFiles",
                    children: [
                        TestFile("File1.swift"),
                    ]),
                targets: [
                    TestStandardTarget(
                        "TargetName",
                        type: .dynamicLibrary,
                        buildConfigurations: [
                            TestBuildConfiguration("Debug", buildSettings: [
                                "SWIFT_WARNINGS_AS_WARNINGS_GROUPS": "Unsafe DeprecatedDeclaration",
                                "SWIFT_EXEC": swiftCompilerPath.str,
                                "SDKROOT": "$(HOST_PLATFORM)",
                                "SUPPORTED_PLATFORMS": "$(HOST_PLATFORM)",
                            ]),
                        ],
                        buildPhases: [
                            TestSourcesBuildPhase([
                                TestBuildFile("File1.swift"),
                            ]),
                        ])
                ])

            let tester = try await TaskConstructionTester(getCore(), testProject)

            try await tester.checkBuild(BuildParameters(configuration: "Debug", overrides: ["SWIFT_VERSION": swiftVersion]), runDestination: .host) { results in
                results.checkTarget("TargetName") { target in
                    results.checkTask(.matchTarget(target), .matchRuleType("SwiftDriver Compilation")) { task in
                        task.checkCommandLineContains([
                            "-Wwarning", "Unsafe",
                            "-Wwarning", "DeprecatedDeclaration"
                        ])
                    }
                }
            }
        }
    }

    @Test(.requireSDKs(.host))
    func registeredModuleDependencies() async throws {
        try await withTemporaryDirectory { tmpDir in
            let testProject = try await TestProject(
                "ProjectName",
                sourceRoot: tmpDir.join("srcroot"),
                groupTree: TestGroup(
                    "SomeFiles",
                    children: [
                        TestFile("File1.swift"),
                    ]),
                targets: [
                    TestStandardTarget(
                        "TargetName",
                        type: .dynamicLibrary,
                        buildConfigurations: [
                            TestBuildConfiguration("Debug", buildSettings: [
                                "SWIFT_REGISTERED_MODULE_DEPENDENCIES": "FooModule BarModule",
                                "SWIFT_EXEC": swiftCompilerPath.str,
                                "SDKROOT": "$(HOST_PLATFORM)",
                                "SUPPORTED_PLATFORMS": "$(HOST_PLATFORM)",
                            ]),
                        ],
                        buildPhases: [
                            TestSourcesBuildPhase([
                                TestBuildFile("File1.swift"),
                            ]),
                        ])
                ])

            let tester = try await TaskConstructionTester(getCore(), testProject)

            try await tester.checkBuild(BuildParameters(configuration: "Debug", overrides: ["SWIFT_VERSION": swiftVersion]), runDestination: .host) { results in
                results.checkTarget("TargetName") { target in
                    results.checkTask(.matchTarget(target), .matchRuleType("SwiftDriver Compilation")) { task in
                        task.checkCommandLineContains([
                            "-register-module-dependency", "FooModule",
                            "-register-module-dependency", "BarModule"
                        ])
                    }
                }
            }
        }
    }

    @Test(.requireSDKs(.host))
    func warningAsErrorsGroups() async throws {
        try await withTemporaryDirectory { tmpDir in
            let testProject = try await TestProject(
                "ProjectName",
                sourceRoot: tmpDir.join("srcroot"),
                groupTree: TestGroup(
                    "SomeFiles",
                    children: [
                        TestFile("File1.swift"),
                    ]),
                targets: [
                    TestStandardTarget(
                        "TargetName",
                        type: .dynamicLibrary,
                        buildConfigurations: [
                            TestBuildConfiguration("Debug", buildSettings: [
                                "SWIFT_WARNINGS_AS_ERRORS_GROUPS": "UnknownWarningGroup PreconcurrencyImport",
                                "SWIFT_EXEC": swiftCompilerPath.str,
                                "SDKROOT": "$(HOST_PLATFORM)",
                                "SUPPORTED_PLATFORMS": "$(HOST_PLATFORM)",
                            ]),
                        ],
                        buildPhases: [
                            TestSourcesBuildPhase([
                                TestBuildFile("File1.swift"),
                            ]),
                        ])
                ])

            let tester = try await TaskConstructionTester(getCore(), testProject)

            try await tester.checkBuild(BuildParameters(configuration: "Debug", overrides: ["SWIFT_VERSION": swiftVersion]), runDestination: .host) { results in
                results.checkTarget("TargetName") { target in
                    results.checkTask(.matchTarget(target), .matchRuleType("SwiftDriver Compilation")) { task in
                        task.checkCommandLineContains([
                            "-Werror", "UnknownWarningGroup",
                            "-Werror","PreconcurrencyImport"
                        ])
                    }
                }
            }
        }
    }

    @Test(.requireSDKs(.host))
    func indexOptions() async throws {
        try await withTemporaryDirectory { tmpDir in
            let testProject = try await TestProject(
                "ProjectName",
                sourceRoot: tmpDir,
                groupTree: TestGroup(
                    "SomeFiles",
                    children: [
                        TestFile("File1.swift")
                    ]),
                targets: [
                    TestStandardTarget(
                        "Test",
                        type: .dynamicLibrary,
                        buildConfigurations: [
                            TestBuildConfiguration(
                                "Debug",
                                buildSettings: [
                                    "SWIFT_EXEC": swiftCompilerPath.str,
                                    "SWIFT_VERSION": swiftVersion,
                                    "COMPILER_INDEX_STORE_ENABLE": "YES",
                                    "INDEX_DATA_STORE_DIR": tmpDir.join("index").str,
                                    "INDEX_STORE_COMPRESS": "YES",
                                    "INDEX_STORE_ONLY_PROJECT_FILES": "YES"
                                ]
                            ),
                        ],
                        buildPhases: [
                            TestSourcesBuildPhase(["File1.swift"]),
                        ]
                    )
                ])

            let core = try await getCore()
            let tester = try TaskConstructionTester(core, testProject)
            await tester.checkBuild(BuildParameters(configuration: "Debug", commandLineOverrides: ["INDEX_ENABLE_DATA_STORE": "YES"]), runDestination: .host) { results in
                results.checkTask(.matchRuleType("SwiftDriver Compilation")) { compileTask in
                    compileTask.checkCommandLineContains(["-index-store-path"])
                    compileTask.checkCommandLineContains(["-Xfrontend", "-index-store-compress"])
                    compileTask.checkCommandLineContains(["-index-ignore-clang-modules"])
                    compileTask.checkCommandLineContains(["-index-ignore-system-modules"])
                }
            }
            // Check that we don't emit any index-related options when INDEX_ENABLE_DATA_STORE is not enabled
            await tester.checkBuild(BuildParameters(configuration: "Debug", commandLineOverrides: [:]), runDestination: .host) { results in
                results.checkTask(.matchRuleType("SwiftDriver Compilation")) { compileTask in
                    compileTask.checkCommandLineDoesNotContain("-index-store-path")
                    compileTask.checkCommandLineDoesNotContain("-index-store-compress")
                    compileTask.checkCommandLineDoesNotContain("-index-ignore-clang-modules")
                    compileTask.checkCommandLineDoesNotContain("-index-ignore-system-modules")
                }
            }
        }
    }

    @Test(.requireSDKs(.host))
    func statsOutputDir() async throws {
        try await withTemporaryDirectory { tmpDir in
            let statsDir = tmpDir.join("stats")
            let testProject = try await TestProject(
                "ProjectName",
                sourceRoot: tmpDir,
                groupTree: TestGroup(
                    "SomeFiles",
                    children: [
                        TestFile("File1.swift")
                    ]),
                targets: [
                    TestStandardTarget(
                        "Test",
                        type: .dynamicLibrary,
                        buildConfigurations: [
                            TestBuildConfiguration(
                                "Debug",
                                buildSettings: [
                                    "SWIFT_EXEC": swiftCompilerPath.str,
                                    "SWIFT_VERSION": swiftVersion,
                                ]
                            ),
                        ],
                        buildPhases: [
                            TestSourcesBuildPhase(["File1.swift"]),
                        ]
                    )
                ])

            let core = try await getCore()
            let tester = try TaskConstructionTester(core, testProject)

            await tester.checkBuild(BuildParameters(configuration: "Debug", overrides: ["SWIFT_STATS_OUTPUT_DIR": statsDir.str]), runDestination: .host) { results in
                results.checkTask(.matchRuleType("SwiftDriver Compilation")) { compileTask in
                    compileTask.checkCommandLineContains(["-stats-output-dir", statsDir.str])
                }
                results.checkTask(.matchRule(["CreateBuildDirectory", statsDir.str])) { _ in }
            }

            await tester.checkBuild(BuildParameters(configuration: "Debug"), runDestination: .host) { results in
                results.checkTask(.matchRuleType("SwiftDriver Compilation")) { compileTask in
                    compileTask.checkCommandLineDoesNotContain("-stats-output-dir")
                }
            }
        }
    }

    @Test(.requireSDKs(.host))
    func indexOptionsNotAddedIfIndexingIsDisabled() async throws {
        try await withTemporaryDirectory { tmpDir in
            let testProject = try await TestProject(
                "ProjectName",
                sourceRoot: tmpDir,
                groupTree: TestGroup(
                    "SomeFiles",
                    children: [
                        TestFile("File1.swift")
                    ]),
                targets: [
                    TestStandardTarget(
                        "Test",
                        type: .dynamicLibrary,
                        buildConfigurations: [
                            TestBuildConfiguration(
                                "Debug",
                                buildSettings: [
                                    "SWIFT_EXEC": swiftCompilerPath.str,
                                    "SWIFT_VERSION": swiftVersion,
                                    "COMPILER_INDEX_STORE_ENABLE": "NO",
                                    "INDEX_DATA_STORE_DIR": tmpDir.join("index").str,
                                    "INDEX_STORE_COMPRESS": "YES",
                                    "INDEX_STORE_ONLY_PROJECT_FILES": "YES"
                                ]
                            ),
                        ],
                        buildPhases: [
                            TestSourcesBuildPhase(["File1.swift"]),
                        ]
                    )
                ])

            let core = try await getCore()
            let tester = try TaskConstructionTester(core, testProject)
            await tester.checkBuild(BuildParameters(configuration: "Debug", commandLineOverrides: ["INDEX_ENABLE_DATA_STORE": "YES"]), runDestination: .host) { results in
                results.checkTask(.matchRuleType("SwiftDriver Compilation")) { compileTask in
                    compileTask.checkCommandLineDoesNotContain("-index-store-path")
                    compileTask.checkCommandLineDoesNotContain("-index-store-compress")
                    compileTask.checkCommandLineDoesNotContain("-index-ignore-clang-modules")
                    compileTask.checkCommandLineDoesNotContain("-index-ignore-system-modules")
                }
            }
        }
    }

    @Test(.requireSDKs(.macOS))
    func swiftOptimizationRecords() async throws {
        let swiftCompilerPath = try await self.swiftCompilerPath
        let swiftVersion = try await self.swiftVersion

        let testProject = TestProject(
            "aProject",
            groupTree: TestGroup(
                "SomeFiles",
                children: [
                    TestFile("File1.swift"),
                    TestFile("File2.swift"),
                ]
            ),
            buildConfigurations: [
                TestBuildConfiguration(
                    "Debug",
                    buildSettings: [
                        "GENERATE_INFOPLIST_FILE": "YES",
                        "PRODUCT_NAME": "$(TARGET_NAME)",
                        "SWIFT_EXEC": swiftCompilerPath.str,
                        "SWIFT_VERSION": swiftVersion,
                        "SWIFT_EMIT_OPT_RECORDS": "YES",
                    ]
                )
            ],
            targets: [
                TestStandardTarget(
                    "AppTarget",
                    type: .application,
                    buildPhases: [
                        TestSourcesBuildPhase(["File1.swift", "File2.swift"]),
                    ]
                )
            ]
        )

        let core = try await getCore()
        let tester = try TaskConstructionTester(core, testProject)
        let SRCROOT = tester.workspace.projects[0].sourceRoot.str

        await tester.checkBuild(runDestination: .macOS) { results in
            results.checkTarget("AppTarget") { target in
                results.checkTask(.matchTarget(target), .matchRuleType("SwiftDriver Compilation")) { task in
                    task.checkCommandLineContains(["-save-optimization-record"])
                }

                results.checkWriteAuxiliaryFileTask(.matchTarget(target), .matchRule(["WriteAuxiliaryFile", "\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/Objects-normal/\(results.runDestinationTargetArchitecture)/AppTarget-OutputFileMap.json"])) { task, contents in
                    guard let plist = try? PropertyList.fromJSONData(contents) else {
                        Issue.record("could not parse output file map as JSON")
                        return
                    }
                    guard let dict = plist.dictValue else {
                        Issue.record("output file map is not a dictionary")
                        return
                    }

                    for filename in ["File1", "File2"] {
                        guard let fileDict = dict["\(SRCROOT)/\(filename).swift"]?.dictValue else {
                            Issue.record("missing entry for \(filename).swift")
                            continue
                        }
                        #expect(fileDict["yaml-opt-record"]?.stringValue?.hasSuffix("\(filename).opt.yaml") == true,
                               "Expected yaml-opt-record entry for \(filename).swift")
                    }
                }
            }
        }
    }

    @Test(.requireSDKs(.macOS))
    func swiftOptimizationRecordsDisabledByDefault() async throws {
        let swiftCompilerPath = try await self.swiftCompilerPath
        let swiftVersion = try await self.swiftVersion

        let testProject = TestProject(
            "aProject",
            groupTree: TestGroup(
                "SomeFiles",
                children: [
                    TestFile("File1.swift"),
                ]
            ),
            buildConfigurations: [
                TestBuildConfiguration(
                    "Debug",
                    buildSettings: [
                        "GENERATE_INFOPLIST_FILE": "YES",
                        "PRODUCT_NAME": "$(TARGET_NAME)",
                        "SWIFT_EXEC": swiftCompilerPath.str,
                        "SWIFT_VERSION": swiftVersion,
                        // Explicitly not setting SWIFT_EMIT_OPT_RECORDS
                    ]
                )
            ],
            targets: [
                TestStandardTarget(
                    "AppTarget",
                    type: .application,
                    buildPhases: [
                        TestSourcesBuildPhase(["File1.swift"]),
                    ]
                )
            ]
        )

        let core = try await getCore()
        let tester = try TaskConstructionTester(core, testProject)
        let SRCROOT = tester.workspace.projects[0].sourceRoot.str

        await tester.checkBuild(runDestination: .macOS) { results in
            results.checkTarget("AppTarget") { target in
                results.checkTask(.matchTarget(target), .matchRuleType("SwiftDriver Compilation")) { task in
                    task.checkCommandLineDoesNotContain("-save-optimization-record")
                }

                results.checkWriteAuxiliaryFileTask(.matchTarget(target), .matchRule(["WriteAuxiliaryFile", "\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/Objects-normal/\(results.runDestinationTargetArchitecture)/AppTarget-OutputFileMap.json"])) { task, contents in
                    guard let plist = try? PropertyList.fromJSONData(contents),
                          let dict = plist.dictValue,
                          let fileDict = dict["\(SRCROOT)/File1.swift"]?.dictValue else {
                        Issue.record("could not parse output file map")
                        return
                    }

                    #expect(fileDict["yaml-opt-record"] == nil,
                           "Should not have yaml-opt-record entry when SWIFT_EMIT_OPT_RECORDS is not set")
                }
            }
        }
    }

    @Test(.requireSDKs(.macOS))
    func swiftSarifDiagnosticsEnabled() async throws {
        let swiftCompilerPath = try await self.swiftCompilerPath
        let swiftVersion = try await self.swiftVersion

        let testProject = TestProject(
            "aProject",
            groupTree: TestGroup(
                "SomeFiles",
                children: [
                    TestFile("File1.swift"),
                    TestFile("File2.swift"),
                ]
            ),
            buildConfigurations: [
                TestBuildConfiguration(
                    "Debug",
                    buildSettings: [
                        "GENERATE_INFOPLIST_FILE": "YES",
                        "PRODUCT_NAME": "$(TARGET_NAME)",
                        "SWIFT_EXEC": swiftCompilerPath.str,
                        "SWIFT_VERSION": swiftVersion,
                        "SWIFT_EMIT_SARIF_DIAGNOSTICS": "YES",
                    ]
                )
            ],
            targets: [
                TestStandardTarget(
                    "AppTarget",
                    type: .application,
                    buildPhases: [
                        TestSourcesBuildPhase(["File1.swift", "File2.swift"]),
                    ]
                )
            ]
        )

        let core = try await getCore()
        let tester = try TaskConstructionTester(core, testProject)
        let SRCROOT = tester.workspace.projects[0].sourceRoot.str

        await tester.checkBuild(runDestination: .macOS, clientDelegate: TaskPlanningRatchetDelegate(hostOS: core.hostOperatingSystem)) { results in
            results.checkTarget("AppTarget") { target in
                results.checkTask(.matchTarget(target), .matchRuleType("SwiftDriver Compilation")) { task in
                    task.checkCommandLineContains(["-serialize-diagnostics-sarif"])
                    task.checkOutputs(contain: [
                        .path("\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/Objects-normal/\(results.runDestinationTargetArchitecture)/File1.sarif"),
                        .path("\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/Objects-normal/\(results.runDestinationTargetArchitecture)/File2.sarif"),
                    ])
                }

                results.checkWriteAuxiliaryFileTask(.matchTarget(target), .matchRule(["WriteAuxiliaryFile", "\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/Objects-normal/\(results.runDestinationTargetArchitecture)/AppTarget-OutputFileMap.json"])) { task, contents in
                    guard let plist = try? PropertyList.fromJSONData(contents),
                          let dict = plist.dictValue else {
                        Issue.record("could not parse output file map")
                        return
                    }

                    for filename in ["File1", "File2"] {
                        guard let fileDict = dict["\(SRCROOT)/\(filename).swift"]?.dictValue else {
                            Issue.record("missing entry for \(filename).swift")
                            continue
                        }
                        #expect(fileDict["sarif-diagnostics"]?.stringValue?.hasSuffix("\(filename).sarif") == true,
                               "Expected sarif-diagnostics entry for \(filename).swift")
                        // The binary diagnostics file must still be emitted alongside SARIF.
                        #expect(fileDict["diagnostics"]?.stringValue?.hasSuffix("\(filename).dia") == true)
                    }

                    // The global entry carries the emit-module SARIF log.
                    #expect(dict[""]?.dictValue?["emit-module-sarif-diagnostics"]?.stringValue?.hasSuffix("-emit-module.sarif") == true,
                           "Expected emit-module-sarif-diagnostics entry in the global entry")
                }
            }
        }
    }

    @Test(.requireSDKs(.macOS))
    func swiftSarifDiagnosticsExplicitPath() async throws {
        let swiftCompilerPath = try await self.swiftCompilerPath
        let swiftVersion = try await self.swiftVersion

        let testProject = TestProject(
            "aProject",
            groupTree: TestGroup(
                "SomeFiles",
                children: [
                    TestFile("File1.swift"),
                                    ]
            ),
            buildConfigurations: [
                TestBuildConfiguration(
                    "Debug",
                    buildSettings: [
                        "GENERATE_INFOPLIST_FILE": "YES",
                        "PRODUCT_NAME": "$(TARGET_NAME)",
                        "SWIFT_EXEC": swiftCompilerPath.str,
                        "SWIFT_VERSION": swiftVersion,
                        "SWIFT_EMIT_SARIF_DIAGNOSTICS": "YES",
                        "SWIFT_SERIALIZE_DIAGNOSTICS_SARIF_PATH": "/tmp/out/diag.sarif",
                    ]
                )
            ],
            targets: [
                TestStandardTarget(
                    "AppTarget",
                    type: .application,
                    buildPhases: [
                        TestSourcesBuildPhase(["File1.swift"]),
                    ]
                )
            ]
        )

        let core = try await getCore()
        let tester = try TaskConstructionTester(core, testProject)
        let SRCROOT = tester.workspace.projects[0].sourceRoot.str

        await tester.checkBuild(runDestination: .macOS, clientDelegate: TaskPlanningRatchetDelegate(hostOS: core.hostOperatingSystem)) { results in
            results.checkTarget("AppTarget") { target in
                results.checkTask(.matchTarget(target), .matchRuleType("SwiftDriver Compilation")) { task in
                    task.checkCommandLineContains(["-serialize-diagnostics-sarif-path", "/tmp/out/diag.sarif"])
                    task.checkOutputs(contain: [.path("/tmp/out/diag.sarif")])
                }

                results.checkWriteAuxiliaryFileTask(.matchTarget(target), .matchRule(["WriteAuxiliaryFile", "\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/Objects-normal/\(results.runDestinationTargetArchitecture)/AppTarget-OutputFileMap.json"])) { task, contents in
                    guard let plist = try? PropertyList.fromJSONData(contents),
                          let dict = plist.dictValue else {
                        Issue.record("could not parse output file map")
                        return
                    }

                    // The explicit path takes precedence over the derived per-file path.
                    #expect(dict["\(SRCROOT)/File1.swift"]?.dictValue?["sarif-diagnostics"] == nil)
                }
            }
        }
    }

    @Test(.requireSDKs(.macOS))
    func swiftSarifDiagnosticsDisabledByDefault() async throws {
        let swiftCompilerPath = try await self.swiftCompilerPath
        let swiftVersion = try await self.swiftVersion

        let testProject = TestProject(
            "aProject",
            groupTree: TestGroup(
                "SomeFiles",
                children: [
                    TestFile("File1.swift"),
                    TestFile("File2.swift"),
                ]
            ),
            buildConfigurations: [
                TestBuildConfiguration(
                    "Debug",
                    buildSettings: [
                        "GENERATE_INFOPLIST_FILE": "YES",
                        "PRODUCT_NAME": "$(TARGET_NAME)",
                        "SWIFT_EXEC": swiftCompilerPath.str,
                        "SWIFT_VERSION": swiftVersion,
                        // Explicitly not setting SWIFT_EMIT_SARIF_DIAGNOSTICS
                    ]
                )
            ],
            targets: [
                TestStandardTarget(
                    "AppTarget",
                    type: .application,
                    buildPhases: [
                        TestSourcesBuildPhase(["File1.swift", "File2.swift"]),
                    ]
                )
            ]
        )

        let core = try await getCore()
        let tester = try TaskConstructionTester(core, testProject)
        let SRCROOT = tester.workspace.projects[0].sourceRoot.str

        await tester.checkBuild(runDestination: .macOS) { results in
            results.checkTarget("AppTarget") { target in
                results.checkTask(.matchTarget(target), .matchRuleType("SwiftDriver Compilation")) { task in
                    task.checkCommandLineDoesNotContain("-serialize-diagnostics-sarif")
                    #expect(!task.outputs.contains(where: { $0.path.fileExtension == "sarif" }))
                }

                results.checkWriteAuxiliaryFileTask(.matchTarget(target), .matchRule(["WriteAuxiliaryFile", "\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/Objects-normal/\(results.runDestinationTargetArchitecture)/AppTarget-OutputFileMap.json"])) { task, contents in
                    guard let plist = try? PropertyList.fromJSONData(contents),
                          let dict = plist.dictValue else {
                        Issue.record("could not parse output file map")
                        return
                    }

                    for fileDict in dict.values.compactMap({ $0.dictValue }) {
                        #expect(fileDict["sarif-diagnostics"] == nil,
                               "Should not have sarif-diagnostics entry when SWIFT_EMIT_SARIF_DIAGNOSTICS is not set")
                    }
                }
            }
        }
    }

    @Test(.requireSDKs(.macOS))
    func swiftSupplementaryOutputs() async throws {
        let swiftCompilerPath = try await self.swiftCompilerPath
        let swiftVersion = try await self.swiftVersion

        let testProject = TestProject(
            "aProject",
            groupTree: TestGroup(
                "SomeFiles",
                children: [
                    TestFile("File1.swift"),
                    TestFile("File2.swift"),
                ]
            ),
            buildConfigurations: [
                TestBuildConfiguration(
                    "Debug",
                    buildSettings: [
                        "GENERATE_INFOPLIST_FILE": "YES",
                        "PRODUCT_NAME": "$(TARGET_NAME)",
                        "SWIFT_EXEC": swiftCompilerPath.str,
                        "SWIFT_VERSION": swiftVersion,
                        "SWIFT_EMIT_SIL_FILES": "YES",
                        "SWIFT_EMIT_IR_FILES": "YES",
                        "SWIFT_EMIT_OPT_RECORDS": "YES",
                    ]
                )
            ],
            targets: [
                TestStandardTarget(
                    "AppTarget",
                    type: .application,
                    buildPhases: [
                        TestSourcesBuildPhase(["File1.swift", "File2.swift"]),
                    ]
                )
            ]
        )

        let core = try await getCore()
        let tester = try TaskConstructionTester(core, testProject)
        let SRCROOT = tester.workspace.projects[0].sourceRoot.str

        await tester.checkBuild(runDestination: .macOS) { results in
            results.checkTarget("AppTarget") { target in
                results.checkTask(.matchTarget(target), .matchRuleType("SwiftDriver Compilation")) { task in
                    task.checkCommandLineContains(["-save-optimization-record"])
                }

                results.checkWriteAuxiliaryFileTask(.matchTarget(target), .matchRule(["WriteAuxiliaryFile", "\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/Objects-normal/\(results.runDestinationTargetArchitecture)/AppTarget-OutputFileMap.json"])) { task, contents in
                    guard let plist = try? PropertyList.fromJSONData(contents) else {
                        Issue.record("could not parse output file map as JSON")
                        return
                    }
                    guard let dict = plist.dictValue else {
                        Issue.record("output file map is not a dictionary")
                        return
                    }

                    for filename in ["File1", "File2"] {
                        guard let fileDict = dict["\(SRCROOT)/\(filename).swift"]?.dictValue else {
                            Issue.record("missing entry for \(filename).swift")
                            continue
                        }
                        #expect(fileDict["sil"]?.stringValue?.hasSuffix("\(filename).sil") == true,
                               "Expected sil entry for \(filename).swift")
                        #expect(fileDict["llvm-ir"]?.stringValue?.hasSuffix("\(filename).ll") == true,
                               "Expected llvm-ir entry for \(filename).swift")
                        #expect(fileDict["yaml-opt-record"]?.stringValue?.hasSuffix("\(filename).opt.yaml") == true,
                               "Expected yaml-opt-record entry for \(filename).swift")
                    }
                }
            }
        }
    }

    @Test(.requireSDKs(.macOS))
    func swiftSupplementaryOutputsWithCustomDirectories() async throws {
        let swiftCompilerPath = try await self.swiftCompilerPath
        let swiftVersion = try await self.swiftVersion

        let testProject = TestProject(
            "aProject",
            groupTree: TestGroup(
                "SomeFiles",
                children: [
                    TestFile("File1.swift"),
                ]
            ),
            buildConfigurations: [
                TestBuildConfiguration(
                    "Debug",
                    buildSettings: [
                        "GENERATE_INFOPLIST_FILE": "YES",
                        "PRODUCT_NAME": "$(TARGET_NAME)",
                        "SWIFT_EXEC": swiftCompilerPath.str,
                        "SWIFT_VERSION": swiftVersion,
                        "SWIFT_EMIT_SIL_FILES": "YES",
                        "SWIFT_EMIT_IR_FILES": "YES",
                        "SWIFT_EMIT_OPT_RECORDS": "YES",
                        "SWIFT_SIL_OUTPUT_DIR": "/tmp/Test/sil",
                        "SWIFT_IR_OUTPUT_DIR": "/tmp/Test/ir",
                        "SWIFT_OPT_RECORD_OUTPUT_DIR": "/tmp/Test/opt",
                    ]
                )
            ],
            targets: [
                TestStandardTarget(
                    "AppTarget",
                    type: .application,
                    buildPhases: [
                        TestSourcesBuildPhase(["File1.swift"]),
                    ]
                )
            ]
        )

        let core = try await getCore()
        let tester = try TaskConstructionTester(core, testProject)
        let SRCROOT = tester.workspace.projects[0].sourceRoot.str

        await tester.checkBuild(runDestination: .macOS) { results in
            results.checkTarget("AppTarget") { target in
                results.checkTask(.matchTarget(target), .matchRuleType("SwiftDriver Compilation")) { task in
                    task.checkCommandLineContains(["-save-optimization-record"])
                }

                results.checkWriteAuxiliaryFileTask(.matchTarget(target), .matchRule(["WriteAuxiliaryFile", "\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/Objects-normal/\(results.runDestinationTargetArchitecture)/AppTarget-OutputFileMap.json"])) { task, contents in
                    guard let plist = try? PropertyList.fromJSONData(contents),
                          let dict = plist.dictValue,
                          let fileDict = dict["\(SRCROOT)/File1.swift"]?.dictValue else {
                        Issue.record("could not parse output file map")
                        return
                    }

                    #expect(fileDict["sil"]?.stringValue?.hasPrefix("/tmp/Test/sil/") == true,
                           "Expected sil output in custom directory")
                    #expect(fileDict["llvm-ir"]?.stringValue?.hasPrefix("/tmp/Test/ir/") == true,
                           "Expected llvm-ir output in custom directory")
                    #expect(fileDict["yaml-opt-record"]?.stringValue?.hasPrefix("/tmp/Test/opt/") == true,
                           "Expected yaml-opt-record output in custom directory")
                }
            }
        }
    }

    @Test(.requireSDKs(.macOS))
    func swiftSupplementaryOutputsWMO() async throws {
        let swiftCompilerPath = try await self.swiftCompilerPath
        let swiftVersion = try await self.swiftVersion

        let testProject = TestProject(
            "aProject",
            groupTree: TestGroup(
                "SomeFiles",
                children: [
                    TestFile("File1.swift"),
                    TestFile("File2.swift"),
                ]
            ),
            buildConfigurations: [
                TestBuildConfiguration(
                    "Release",  // WMO is typically used in Release
                    buildSettings: [
                        "GENERATE_INFOPLIST_FILE": "YES",
                        "PRODUCT_NAME": "$(TARGET_NAME)",
                        "SWIFT_EXEC": swiftCompilerPath.str,
                        "SWIFT_VERSION": swiftVersion,
                        "SWIFT_OPTIMIZATION_LEVEL": "-O",
                        "SWIFT_COMPILATION_MODE": "wholemodule",
                        "SWIFT_USE_PARALLEL_WHOLE_MODULE_OPTIMIZATION": "NO",
                        "SWIFT_EMIT_SIL_FILES": "YES",
                        "SWIFT_EMIT_IR_FILES": "YES",
                        "SWIFT_EMIT_OPT_RECORDS": "YES",
                    ]
                )
            ],
            targets: [
                TestStandardTarget(
                    "AppTarget",
                    type: .application,
                    buildPhases: [
                        TestSourcesBuildPhase(["File1.swift", "File2.swift"]),
                    ]
                )
            ]
        )

        let core = try await getCore()
        let tester = try TaskConstructionTester(core, testProject)
        let SRCROOT = tester.workspace.projects[0].sourceRoot.str

        await tester.checkBuild(runDestination: .macOS) { results in
            results.checkTarget("AppTarget") { target in
                results.checkTask(.matchTarget(target), .matchRuleType("SwiftDriver Compilation")) { task in
                    task.checkCommandLineContains(["-save-optimization-record"])
                    task.checkCommandLineContains(["-whole-module-optimization"])
                }

                results.checkWriteAuxiliaryFileTask(.matchTarget(target), .matchRule(["WriteAuxiliaryFile", "\(SRCROOT)/build/aProject.build/Release/AppTarget.build/Objects-normal/\(results.runDestinationTargetArchitecture)/AppTarget-OutputFileMap.json"])) { task, contents in
                    guard let plist = try? PropertyList.fromJSONData(contents) else {
                        Issue.record("could not parse output file map as JSON")
                        return
                    }
                    guard let dict = plist.dictValue else {
                        Issue.record("output file map is not a dictionary")
                        return
                    }

                    // In single-threaded WMO, module-level entries are in the global "" entry
                    guard let globalDict = dict[""]?.dictValue else {
                        Issue.record("missing global entry in output file map")
                        return
                    }

                    #expect(globalDict["sil"]?.stringValue?.hasSuffix("AppTarget.sil") == true,
                           "Expected module-level sil entry in WMO mode")
                    #expect(globalDict["llvm-ir"]?.stringValue?.hasSuffix("AppTarget.ll") == true,
                           "Expected module-level llvm-ir entry in WMO mode")
                    #expect(globalDict["yaml-opt-record"]?.stringValue?.hasSuffix("AppTarget.opt.yaml") == true,
                           "Expected module-level yaml-opt-record entry in WMO mode")

                    for filename in ["File1", "File2"] {
                        if let fileDict = dict["\(SRCROOT)/\(filename).swift"]?.dictValue {
                            #expect(fileDict["sil"] == nil,
                                   "Should not have per-file sil entry for \(filename).swift in WMO (SIL is always module-level)")
                        }
                    }
                }
            }
        }
    }

    @Test(.requireSDKs(.macOS))
    func swiftSupplementaryOutputsWMOParallel() async throws {
        let swiftCompilerPath = try await self.swiftCompilerPath
        let swiftVersion = try await self.swiftVersion

        let testProject = TestProject(
            "aProject",
            groupTree: TestGroup(
                "SomeFiles",
                children: [
                    TestFile("File1.swift"),
                    TestFile("File2.swift"),
                ]
            ),
            buildConfigurations: [
                TestBuildConfiguration(
                    "Release",
                    buildSettings: [
                        "GENERATE_INFOPLIST_FILE": "YES",
                        "PRODUCT_NAME": "$(TARGET_NAME)",
                        "SWIFT_EXEC": swiftCompilerPath.str,
                        "SWIFT_VERSION": swiftVersion,
                        "SWIFT_OPTIMIZATION_LEVEL": "-O",
                        "SWIFT_COMPILATION_MODE": "wholemodule",
                        "SWIFT_USE_PARALLEL_WHOLE_MODULE_OPTIMIZATION": "YES",
                        "SWIFT_EMIT_SIL_FILES": "YES",
                        "SWIFT_EMIT_IR_FILES": "YES",
                        "SWIFT_EMIT_OPT_RECORDS": "YES",
                    ]
                )
            ],
            targets: [
                TestStandardTarget(
                    "AppTarget",
                    type: .application,
                    buildPhases: [
                        TestSourcesBuildPhase(["File1.swift", "File2.swift"]),
                    ]
                )
            ]
        )

        let core = try await getCore()
        let tester = try TaskConstructionTester(core, testProject)
        let SRCROOT = tester.workspace.projects[0].sourceRoot.str

        await tester.checkBuild(runDestination: .macOS) { results in
            results.checkTarget("AppTarget") { target in
                results.checkTask(.matchTarget(target), .matchRuleType("SwiftDriver Compilation")) { task in
                    task.checkCommandLineContains(["-save-optimization-record"])
                    task.checkCommandLineContains(["-whole-module-optimization"])
                }

                results.checkWriteAuxiliaryFileTask(.matchTarget(target), .matchRule(["WriteAuxiliaryFile", "\(SRCROOT)/build/aProject.build/Release/AppTarget.build/Objects-normal/\(results.runDestinationTargetArchitecture)/AppTarget-OutputFileMap.json"])) { task, contents in
                    guard let plist = try? PropertyList.fromJSONData(contents) else {
                        Issue.record("could not parse output file map as JSON")
                        return
                    }
                    guard let dict = plist.dictValue else {
                        Issue.record("output file map is not a dictionary")
                        return
                    }

                    guard let globalDict = dict[""]?.dictValue else {
                        Issue.record("missing global entry in output file map")
                        return
                    }

                    // SIL is always module-level in WMO, even with multiple threads
                    #expect(globalDict["sil"]?.stringValue?.hasSuffix("AppTarget.sil") == true,
                           "Expected module-level sil entry in multi-threaded WMO (SIL is always module-level)")

                    #expect(globalDict["llvm-ir"] == nil,
                           "Should not have module-level llvm-ir in multi-threaded WMO")
                    #expect(globalDict["yaml-opt-record"] == nil,
                           "Should not have module-level yaml-opt-record in multi-threaded WMO")

                    for filename in ["File1", "File2"] {
                        guard let fileDict = dict["\(SRCROOT)/\(filename).swift"]?.dictValue else {
                            Issue.record("missing entry for \(filename).swift in multi-threaded WMO")
                            continue
                        }

                        #expect(fileDict["sil"] == nil,
                               "Should not have per-file sil entry for \(filename).swift in WMO (SIL is module-level)")

                        #expect(fileDict["llvm-ir"]?.stringValue?.hasSuffix("\(filename).ll") == true,
                               "Expected per-file llvm-ir entry for \(filename).swift in multi-threaded WMO")
                        #expect(fileDict["yaml-opt-record"]?.stringValue?.hasSuffix("\(filename).opt.yaml") == true,
                               "Expected per-file yaml-opt-record entry for \(filename).swift in multi-threaded WMO")
                    }
                }
            }
        }
    }

    @Test(.requireSDKs(.macOS))
    func swiftCodesizeProfileBuildSetting() async throws {
        let swiftCompilerPath = try await self.swiftCompilerPath
        let swiftVersion = try await self.swiftVersion

        let testProject = TestProject(
            "aProject",
            groupTree: TestGroup(
                "SomeFiles",
                children: [
                    TestFile("File1.swift"),
                    TestFile("File2.swift"),
                ]
            ),
            buildConfigurations: [
                TestBuildConfiguration(
                    "Debug",
                    buildSettings: [
                        "GENERATE_INFOPLIST_FILE": "YES",
                        "PRODUCT_NAME": "$(TARGET_NAME)",
                        "SWIFT_EXEC": swiftCompilerPath.str,
                        "SWIFT_VERSION": swiftVersion,
                        "ENABLE_CODESIZE_PROFILE": "YES",
                        "CODESIZE_PROFILE_OUTPUT_DIR": "/tmp/codesize-test",
                    ]
                )
            ],
            targets: [
                TestStandardTarget(
                    "AppTarget",
                    type: .application,
                    buildPhases: [
                        TestSourcesBuildPhase(["File1.swift", "File2.swift"]),
                    ]
                )
            ]
        )

        let core = try await getCore()
        let tester = try TaskConstructionTester(core, testProject)
        let SRCROOT = tester.workspace.projects[0].sourceRoot.str

        await tester.checkBuild(runDestination: .macOS) { results in
            results.checkTarget("AppTarget") { target in
                results.checkTask(.matchTarget(target), .matchRuleType("SwiftDriver Compilation")) { task in
                    task.checkCommandLineContains(["-save-optimization-record"])
                }

                results.checkWriteAuxiliaryFileTask(.matchTarget(target), .matchRule(["WriteAuxiliaryFile", "\(SRCROOT)/build/aProject.build/Debug/AppTarget.build/Objects-normal/\(results.runDestinationTargetArchitecture)/AppTarget-OutputFileMap.json"])) { task, contents in
                    guard let plist = try? PropertyList.fromJSONData(contents) else {
                        Issue.record("could not parse output file map as JSON")
                        return
                    }
                    guard let dict = plist.dictValue else {
                        Issue.record("output file map is not a dictionary")
                        return
                    }

                    for filename in ["File1", "File2"] {
                        guard let fileDict = dict["\(SRCROOT)/\(filename).swift"]?.dictValue else {
                            Issue.record("missing entry for \(filename).swift")
                            continue
                        }

                        #expect(fileDict["sil"]?.stringValue?.hasPrefix("/tmp/codesize-test/") == true,
                               "Expected sil entry in unified output directory for \(filename).swift")
                        #expect(fileDict["llvm-ir"]?.stringValue?.hasPrefix("/tmp/codesize-test/") == true,
                               "Expected llvm-ir entry in unified output directory for \(filename).swift")
                        #expect(fileDict["yaml-opt-record"]?.stringValue?.hasPrefix("/tmp/codesize-test/") == true,
                               "Expected yaml-opt-record entry in unified output directory for \(filename).swift")
                    }
                }
            }
        }
    }

    /// Verify that enabling embedded Swift (either via `SWIFT_ENABLE_EMBEDDED` or by
    /// passing `-enable-experimental-feature Embedded` directly via `OTHER_SWIFT_FLAGS`)
    /// implicitly enables whole module optimization, which embedded Swift requires.
    @Test(.requireSDKs(.host))
    func embeddedSwiftEnablesWMO() async throws {
        let swiftCompilerPath = try await self.swiftCompilerPath
        let swiftVersion = try await self.swiftVersion
        let libtoolPath = try await self.libtoolPath

        func makeTestProject(buildSettings: [String: String]) -> TestProject {
            var settings = buildSettings
            settings["PRODUCT_NAME"] = "$(TARGET_NAME)"
            settings["SWIFT_EXEC"] = swiftCompilerPath.str
            settings["SWIFT_VERSION"] = swiftVersion
            settings["LIBTOOL"] = libtoolPath.str
            return TestProject(
                "aProject",
                groupTree: TestGroup(
                    "SomeFiles",
                    children: [
                        TestFile("File1.swift"),
                        TestFile("File2.swift"),
                    ]
                ),
                buildConfigurations: [
                    TestBuildConfiguration("Debug", buildSettings: settings),
                ],
                targets: [
                    TestStandardTarget(
                        "Lib",
                        type: .staticLibrary,
                        buildPhases: [
                            TestSourcesBuildPhase(["File1.swift", "File2.swift"]),
                        ]
                    )
                ]
            )
        }

        let core = try await getCore()

        do {
            let testProject = makeTestProject(buildSettings: [
                "SWIFT_ENABLE_EMBEDDED": "YES",
            ])
            let tester = try TaskConstructionTester(core, testProject)
            await tester.checkBuild(runDestination: .host) { results in
                results.checkTarget("Lib") { target in
                    results.checkTask(.matchTarget(target), .matchRuleType("SwiftDriver Compilation")) { task in
                        task.checkCommandLineContains(["-whole-module-optimization"])
                        task.checkCommandLineContains(["-enable-experimental-feature", "Embedded"])
                    }
                }
                results.checkNoDiagnostics()
            }
        }

        do {
            let testProject = makeTestProject(buildSettings: [
                "OTHER_SWIFT_FLAGS": "-enable-experimental-feature Embedded",
            ])
            let tester = try TaskConstructionTester(core, testProject)
            await tester.checkBuild(runDestination: .host) { results in
                results.checkTarget("Lib") { target in
                    results.checkTask(.matchTarget(target), .matchRuleType("SwiftDriver Compilation")) { task in
                        task.checkCommandLineContains(["-whole-module-optimization"])
                        task.checkCommandLineContains(["-enable-experimental-feature", "Embedded"])
                    }
                }
                results.checkNoDiagnostics()
            }
        }

        do {
            let testProject = makeTestProject(buildSettings: [:])
            let tester = try TaskConstructionTester(core, testProject)
            await tester.checkBuild(runDestination: .host) { results in
                results.checkTarget("Lib") { target in
                    results.checkTask(.matchTarget(target), .matchRuleType("SwiftDriver Compilation")) { task in
                        task.checkCommandLineDoesNotContain("-whole-module-optimization")
                    }
                }
                results.checkNoDiagnostics()
            }
        }
    }

    /// Verify that enabling embedded Swift (either via `SWIFT_ENABLE_EMBEDDED` or by
    /// passing `-enable-experimental-feature Embedded` directly via `OTHER_SWIFT_FLAGS`)
    /// compiles the module into a single object file, so that LLVM can optimize the
    /// entire module at once.
    @Test(.requireSDKs(.host))
    func embeddedSwiftEmitsSingleObjectFile() async throws {
        let swiftCompilerPath = try await self.swiftCompilerPath
        let swiftVersion = try await self.swiftVersion
        let libtoolPath = try await self.libtoolPath

        func makeTestProject(buildSettings: [String: String]) -> TestProject {
            var settings = buildSettings
            settings["PRODUCT_NAME"] = "$(TARGET_NAME)"
            settings["SWIFT_EXEC"] = swiftCompilerPath.str
            settings["SWIFT_VERSION"] = swiftVersion
            settings["LIBTOOL"] = libtoolPath.str
            return TestProject(
                "aProject",
                groupTree: TestGroup(
                    "SomeFiles",
                    children: [
                        TestFile("File1.swift"),
                        TestFile("File2.swift"),
                    ]
                ),
                buildConfigurations: [
                    TestBuildConfiguration("Debug", buildSettings: settings),
                ],
                targets: [
                    TestStandardTarget(
                        "Lib",
                        type: .staticLibrary,
                        buildPhases: [
                            TestSourcesBuildPhase(["File1.swift", "File2.swift"]),
                        ]
                    )
                ]
            )
        }

        let core = try await getCore()

        do {
            let testProject = makeTestProject(buildSettings: [
                "SWIFT_ENABLE_EMBEDDED": "YES",
            ])
            let tester = try TaskConstructionTester(core, testProject)
            await tester.checkBuild(runDestination: .host) { results in
                results.checkTarget("Lib") { target in
                    results.checkTask(.matchTarget(target), .matchRuleType("SwiftDriver Compilation")) { task in
                        task.checkCommandLineDoesNotContain("-num-threads")
                    }
                    results.checkTask(.matchTarget(target), .matchRuleType("Libtool")) { task in
                        let objects = Set(task.inputs.map(\.path.basename))
                        #expect(objects.contains("Lib-primary.o"))
                        #expect(!objects.contains("File1.o") && !objects.contains("File2.o"))
                    }
                }
                results.checkNoDiagnostics()
            }
        }

        do {
            let testProject = makeTestProject(buildSettings: [
                "OTHER_SWIFT_FLAGS": "-enable-experimental-feature Embedded",
            ])
            let tester = try TaskConstructionTester(core, testProject)
            await tester.checkBuild(runDestination: .host) { results in
                results.checkTarget("Lib") { target in
                    results.checkTask(.matchTarget(target), .matchRuleType("SwiftDriver Compilation")) { task in
                        task.checkCommandLineDoesNotContain("-num-threads")
                    }
                    results.checkTask(.matchTarget(target), .matchRuleType("Libtool")) { task in
                        let objects = Set(task.inputs.map(\.path.basename))
                        #expect(objects.contains("Lib-primary.o"))
                        #expect(!objects.contains("File1.o") && !objects.contains("File2.o"))
                    }
                }
                results.checkNoDiagnostics()
            }
        }

        // Embedded Swift normally produces a single object file, but indexing while building needs an output per source file, so keep per-file objects.
        do {
            let testProject = makeTestProject(buildSettings: [
                "SWIFT_ENABLE_EMBEDDED": "YES",
                "COMPILER_INDEX_STORE_ENABLE": "YES",
            ])
            let tester = try TaskConstructionTester(core, testProject)
            await tester.checkBuild(BuildParameters(configuration: "Debug", commandLineOverrides: ["INDEX_ENABLE_DATA_STORE": "YES"]), runDestination: .host) { results in
                results.checkTarget("Lib") { target in
                    results.checkTask(.matchTarget(target), .matchRuleType("SwiftDriver Compilation")) { task in
                        task.checkCommandLineContains(["-index-store-path"])
                        task.checkCommandLineContains(["-num-threads"])
                    }
                    results.checkTask(.matchTarget(target), .matchRuleType("Libtool")) { task in
                        let objects = Set(task.inputs.map(\.path.basename))
                        #expect(objects.isSuperset(of: ["File1.o", "File2.o"]))
                        #expect(!objects.contains("Lib-primary.o"))
                    }
                }
                results.checkNoDiagnostics()
            }
        }

        do {
            let testProject = makeTestProject(buildSettings: [:])
            let tester = try TaskConstructionTester(core, testProject)
            await tester.checkBuild(runDestination: .host) { results in
                results.checkTarget("Lib") { target in
                    results.checkTask(.matchTarget(target), .matchRuleType("Libtool")) { task in
                        let objects = Set(task.inputs.map(\.path.basename))
                        #expect(objects.isSuperset(of: ["File1.o", "File2.o"]))
                        #expect(!objects.contains("Lib-primary.o"))
                    }
                }
                results.checkNoDiagnostics()
            }
        }
    }
}

private func XCTAssertEqual(_ lhs: EnvironmentBindings, _ rhs: [String: String], file: StaticString = #filePath, line: UInt = #line) {
    #expect(lhs.bindingsDictionary == rhs)
}
