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

import SWBCore
import SWBTestSupport
import SwiftBuildTestSupport
import SWBUtil
import SWBProtocol

/// Test suite for tests specifically examining rebuilding projects in interesting scenarios.
@Suite
fileprivate struct RebuildTests: CoreBasedTests {
    /// Tests building a target switching between two different architectures.
    ///
    /// This is primarily to test the behavior for <rdar://problem/63196141>, which requires:
    /// - To alternate building for a different architecture for each build;
    /// - To only build for a single architecture for each build, and
    /// - For the binary to have mutating tasks, such as code signing.
    @Test(.requireSDKs(.iOS))
    func architectureSwitching() async throws {
        try await withTemporaryDirectory { tmpDirPath async throws -> Void in
            let testWorkspace = try await TestWorkspace(
                "Test",
                sourceRoot: tmpDirPath.join("Test"),
                projects: [
                    TestProject(
                        "aProject",
                        groupTree: TestGroup(
                            "Sources", path: "Sources", children: [
                                TestFile("ClassOne.swift"),
                                TestFile("ClassTwo.swift"),
                            ]),
                        buildConfigurations: [TestBuildConfiguration(
                            "Debug",
                            buildSettings: [
                                "SDKROOT": "iphoneos",
                                "PRODUCT_NAME": "$(TARGET_NAME)",
                                "INFOPLIST_FILE": "Sources/Info.plist",
                                "SWIFT_VERSION": swiftVersion,
                                "CODE_SIGN_IDENTITY": "-",
                                "AD_HOC_CODE_SIGNING_ALLOWED": "YES",
                                "EAGER_LINKING": "NO",
                            ]
                        )],
                        targets: [
                            TestStandardTarget(
                                "Framework", type: .framework,
                                buildPhases: [
                                    TestSourcesBuildPhase([
                                        "ClassOne.swift",
                                        "ClassTwo.swift",
                                    ]),
                                    TestFrameworksBuildPhase(),
                                ]
                            )
                        ])
                ])
            let tester = try await BuildOperationTester(getCore(), testWorkspace, simulated: false)
            let SRCROOT = testWorkspace.sourceRoot.join("aProject")

            // Write out the files we need.
            try await tester.fs.writeFileContents(SRCROOT.join("Sources/ClassOne.swift")) { contents in
                contents <<< "public class ClassOne {\n"
                contents <<< "    public init() {}\n"
                contents <<< "    public func printIt() { print(\"ClassOne\") }\n"
                contents <<< "}\n"
            }
            try await tester.fs.writeFileContents(SRCROOT.join("Sources/ClassTwo.swift")) { contents in
                contents <<< "public class ClassTwo {\n"
                contents <<< "    public init() {}\n"
                contents <<< "    public func printIt() { print(\"ClassTwo\") }\n"
                contents <<< "}\n"
            }
            try await tester.fs.writePlist(testWorkspace.sourceRoot.join("aProject/Sources/Info.plist"), .plDict(["CFBundleExecutable": .plString("$(EXECUTABLE_NAME)")]))

            // Configure the provisioning inputs.
            let provisioningInputs = ["Framework": ProvisioningTaskInputs(identityHash: "-", signedEntitlements: .plDict([:]), simulatedEntitlements: .plDict([:]))]

            // Check the initial build for arm64.
            var arch = "arm64"
            try await tester.checkBuild(parameters: BuildParameters(action: .build, configuration: "Debug", overrides: ["ARCHS": arch]), runDestination: .iOS, persistent: true, serial: true, signableTargets: Set(provisioningInputs.keys), signableTargetInputs: provisioningInputs) { results in
                results.consumeTasksMatchingRuleTypes(["CreateBuildDirectory", "Copy", "Gate", "MkDir", "RegisterExecutionPolicyException", "WriteAuxiliaryFile", "Touch", "SwiftDriver", "SwiftDriver Compilation", "SwiftDriver Compilation Requirements", "SwiftMergeGeneratedHeaders", "ExtractAppIntentsMetadata", "AppIntentsSSUTraining", "ClangStatCache", "SwiftExplicitDependencyCompileModuleFromInterface", "SwiftExplicitDependencyGeneratePcm", "ProcessSDKImports"])
                results.checkTask(.matchRuleItem("ProcessInfoPlistFile")) { _ in }
                results.checkTasks(.matchRuleItem("SwiftCompile")) { #expect($0.count == 2) }
                results.checkTask(.matchRuleItem("SwiftEmitModule")) { _ in }
                results.checkTask(.matchRuleItem("Ld"), .matchRuleItem("\(tmpDirPath.str)/Test/aProject/build/Debug-iphoneos/Framework.framework/Framework")) { _ in }
                results.checkTask(.matchRuleItem("GenerateTAPI")) { _ in }
                results.checkTask(.matchRuleItem("CodeSign"), .matchRuleItem("\(tmpDirPath.str)/Test/aProject/build/Debug-iphoneos/Framework.framework")) { _ in }
                results.checkTask(.matchRuleItem("GenerateDSYMFile"), .matchRuleItem("\(tmpDirPath.str)/Test/aProject/build/Debug-iphoneos/Framework.framework.dSYM")) { _ in }
                results.checkNoTask()
                results.checkWarning(.contains("mismatching function effects"), failIfNotFound: false)
                results.checkWarning(.contains("mismatching function effects"), failIfNotFound: false)
                results.checkNoDiagnostics()
            }

            // Check the rebuild for arm64e.
            arch = "arm64e"
            try await tester.checkBuild(parameters: BuildParameters(action: .build, configuration: "Debug", overrides: ["ARCHS": arch]), runDestination: .iOS, persistent: true, serial: true, signableTargets: Set(provisioningInputs.keys), signableTargetInputs: provisioningInputs) { results in
                results.consumeTasksMatchingRuleTypes(["CreateBuildDirectory", "Copy", "Gate", "MkDir", "RegisterExecutionPolicyException", "WriteAuxiliaryFile", "Touch", "SwiftDriver", "SwiftDriver Compilation", "SwiftDriver Compilation Requirements", "SwiftMergeGeneratedHeaders", "ExtractAppIntentsMetadata", "AppIntentsSSUTraining", "ClangStatCache", "SwiftExplicitDependencyCompileModuleFromInterface", "SwiftExplicitDependencyGeneratePcm", "ProcessSDKImports"])
                // I think the Info.plist gets reprocessed because we force it to re-run when certain build settings change to facilitate build setting expansion even if the source file doesn't change.
                results.checkTask(.matchRuleItem("ProcessInfoPlistFile")) { _ in }
                results.checkTasks(.matchRuleItem("SwiftCompile")) { #expect($0.count == 2) }
                results.checkTask(.matchRuleItem("SwiftEmitModule")) { _ in }
                results.checkTask(.matchRuleItem("Ld"), .matchRuleItem("\(tmpDirPath.str)/Test/aProject/build/Debug-iphoneos/Framework.framework/Framework")) { _ in }
                results.checkTask(.matchRuleItem("GenerateTAPI")) { _ in }
                results.checkTask(.matchRuleItem("CodeSign"), .matchRuleItem("\(tmpDirPath.str)/Test/aProject/build/Debug-iphoneos/Framework.framework")) { _ in }
                results.checkTask(.matchRuleItem("GenerateDSYMFile"), .matchRuleItem("\(tmpDirPath.str)/Test/aProject/build/Debug-iphoneos/Framework.framework.dSYM")) { _ in }
                results.checkNoTask()
                results.checkWarning(.contains("mismatching function effects"), failIfNotFound: false)
                results.checkWarning(.contains("mismatching function effects"), failIfNotFound: false)
                results.checkNoDiagnostics()
            }

            // Now rebuild again for arm64 and make sure we re-link.
            arch = "arm64"
            try await tester.checkBuild(parameters: BuildParameters(action: .build, configuration: "Debug", overrides: ["ARCHS": arch]), runDestination: .iOS, persistent: true, serial: true, signableTargets: Set(provisioningInputs.keys), signableTargetInputs: provisioningInputs) { results in
                results.consumeTasksMatchingRuleTypes(["CreateBuildDirectory", "Copy", "Gate", "MkDir", "RegisterExecutionPolicyException", "WriteAuxiliaryFile", "Touch", "SwiftDriver", "SwiftDriver Compilation", "SwiftDriver Compilation Requirements", "SwiftMergeGeneratedHeaders", "ExtractAppIntentsMetadata", "AppIntentsSSUTraining", "ClangStatCache", "ProcessSDKImports"])
                results.checkTask(.matchRuleItem("ProcessInfoPlistFile")) { _ in }
                results.checkTask(.matchRuleItem("Ld"), .matchRuleItem("\(tmpDirPath.str)/Test/aProject/build/Debug-iphoneos/Framework.framework/Framework")) { _ in }
                results.checkTask(.matchRuleItem("GenerateTAPI")) { _ in }
                results.checkTask(.matchRuleItem("CodeSign"), .matchRuleItem("\(tmpDirPath.str)/Test/aProject/build/Debug-iphoneos/Framework.framework")) { _ in }
                results.checkTask(.matchRuleItem("GenerateDSYMFile"), .matchRuleItem("\(tmpDirPath.str)/Test/aProject/build/Debug-iphoneos/Framework.framework.dSYM")) { _ in }
                results.checkNoTask()
                results.checkNoDiagnostics()
            }

            // Now back to arm64e once more.
            arch = "arm64e"
            try await tester.checkBuild(parameters: BuildParameters(action: .build, configuration: "Debug", overrides: ["ARCHS": arch]), runDestination: .iOS, persistent: true, serial: true, signableTargets: Set(provisioningInputs.keys), signableTargetInputs: provisioningInputs) { results in
                results.consumeTasksMatchingRuleTypes(["CreateBuildDirectory", "Copy", "Gate", "MkDir", "RegisterExecutionPolicyException", "WriteAuxiliaryFile", "Touch", "SwiftDriver", "SwiftDriver Compilation", "SwiftDriver Compilation Requirements", "SwiftMergeGeneratedHeaders", "ExtractAppIntentsMetadata", "AppIntentsSSUTraining", "ClangStatCache", "ProcessSDKImports"])
                results.checkTask(.matchRuleItem("ProcessInfoPlistFile")) { _ in }
                results.checkTask(.matchRuleItem("Ld"), .matchRuleItem("\(tmpDirPath.str)/Test/aProject/build/Debug-iphoneos/Framework.framework/Framework")) { _ in }
                results.checkTask(.matchRuleItem("GenerateTAPI")) { _ in }
                results.checkTask(.matchRuleItem("CodeSign"), .matchRuleItem("\(tmpDirPath.str)/Test/aProject/build/Debug-iphoneos/Framework.framework")) { _ in }
                results.checkTask(.matchRuleItem("GenerateDSYMFile"), .matchRuleItem("\(tmpDirPath.str)/Test/aProject/build/Debug-iphoneos/Framework.framework.dSYM")) { _ in }
                results.checkNoTask()
                results.checkNoDiagnostics()
            }

            // And a second consecutive build for arm64e to make sure it's a null build.
            arch = "arm64e"
            try await tester.checkNullBuild(parameters: BuildParameters(action: .build, configuration: "Debug", overrides: ["ARCHS": arch]), runDestination: .iOS, persistent: true, serial: true, signableTargets: Set(provisioningInputs.keys), signableTargetInputs: provisioningInputs)

            // Finally, for good measure, do a multi-arch build.
            try await tester.checkBuild(parameters: BuildParameters(action: .build, configuration: "Debug", overrides: ["ARCHS": "arm64 arm64e"]), runDestination: .anyiOSDevice, persistent: true, serial: true, signableTargets: Set(provisioningInputs.keys), signableTargetInputs: provisioningInputs) { results in
                results.consumeTasksMatchingRuleTypes(["CreateBuildDirectory", "Copy", "Gate", "MkDir", "RegisterExecutionPolicyException", "SwiftMergeGeneratedHeaders", "WriteAuxiliaryFile", "Touch", "SwiftDriver", "SwiftDriver Compilation", "SwiftDriver Compilation Requirements", "ExtractAppIntentsMetadata", "AppIntentsSSUTraining", "ClangStatCache", "ProcessSDKImports"])
                results.checkTask(.matchRuleItem("ProcessInfoPlistFile")) { _ in }
                results.checkTask(.matchRuleItem("Ld"), .matchRuleItem("\(tmpDirPath.str)/Test/aProject/build/aProject.build/Debug-iphoneos/Framework.build/Objects-normal/arm64/Binary/Framework"), .matchRuleItem("arm64")) { _ in }
                results.checkTask(.matchRuleItem("Ld"), .matchRuleItem("\(tmpDirPath.str)/Test/aProject/build/aProject.build/Debug-iphoneos/Framework.build/Objects-normal/arm64e/Binary/Framework"), .matchRuleItem("arm64e")) { _ in }
                results.checkTask(.matchRuleItem("CreateUniversalBinary"), .matchRuleItem("\(tmpDirPath.str)/Test/aProject/build/Debug-iphoneos/Framework.framework/Framework")) { _ in }
                results.checkTask(.matchRuleItem("GenerateTAPI")) { _ in }
                results.checkTask(.matchRuleItem("CodeSign"), .matchRuleItem("\(tmpDirPath.str)/Test/aProject/build/Debug-iphoneos/Framework.framework")) { _ in }
                results.checkTask(.matchRuleItem("GenerateDSYMFile"), .matchRuleItem("\(tmpDirPath.str)/Test/aProject/build/Debug-iphoneos/Framework.framework.dSYM")) { _ in }
                results.checkNoTask()
                results.checkNoDiagnostics()
            }
        }
    }

    /// When a change rebuilds every target a target depends on, those targets rebuild in parallel in the incremental build, as they do in a clean build.
    ///
    /// "LibA" and "LibB" each mark that their script started and then wait for the other's, so the build only succeeds if both run at once. The build checks its root nodes in name order and so reaches App's start gates first, which wait for both libraries.
    @Test(.requireSDKs(.host), .skipHostOS(.windows), .requireLLBuild(apiVersion: 23))
    func upstreamTargetsRebuildInParallel() async throws {
        try await withTemporaryDirectory { tmpDirPath async throws -> Void in
            let markers = tmpDirPath.join("markers")
            let waitAttempts = 300
            let pollInterval = 0.1
            func waitingScript(_ name: String, waitingFor other: String) -> String {
                """
                touch "\(markers.str)/\(name)"
                for attempt in $(seq \(waitAttempts)); do
                  if [ -f "\(markers.str)/\(other)" ]; then
                    mkdir -p "$(dirname "$SCRIPT_OUTPUT_FILE_0")"
                    touch "$SCRIPT_OUTPUT_FILE_0"
                    exit 0
                  fi
                  sleep \(pollInterval)
                done
                echo "error: \(other) did not start while \(name) was running"
                exit 1
                """
            }
            func waitingTarget(_ name: String, waitingFor other: String) -> TestAggregateTarget {
                TestAggregateTarget(name, buildPhases: [
                    TestShellScriptBuildPhase(name: name, originalObjectID: name, contents: waitingScript(name, waitingFor: other), inputs: ["$(SRCROOT)/Sources/shared.txt"], outputs: ["$(BUILT_PRODUCTS_DIR)/\(name).txt"]),
                ])
            }
            let testWorkspace = TestWorkspace(
                "Test",
                sourceRoot: tmpDirPath.join("Test"),
                projects: [
                    TestProject(
                        "aProject",
                        groupTree: TestGroup("Sources", path: "Sources", children: [TestFile("shared.txt")]),
                        buildConfigurations: [
                            TestBuildConfiguration("Debug", buildSettings: ["ENABLE_USER_SCRIPT_SANDBOXING": "NO"])
                        ],
                        targets: [
                            TestAggregateTarget("App", dependencies: ["LibA", "LibB"]),
                            waitingTarget("LibA", waitingFor: "LibB"),
                            waitingTarget("LibB", waitingFor: "LibA"),
                        ])
                ])
            let tester = try await BuildOperationTester(getCore(), testWorkspace, simulated: false, fileSystem: localFS)
            let parameters = BuildParameters(configuration: "Debug")
            let app = try #require(tester.workspace.projects[0].targets.first { $0.name == "App" })
            // Enough lanes for both scripts at once, whatever the host's core count.
            let laneWidth: UInt32 = 4
            let buildRequest = BuildRequest(parameters: parameters, buildTargets: [BuildRequest.BuildTargetInfo(parameters: parameters, target: app)], continueBuildingAfterErrors: false, useParallelTargets: true, useImplicitDependencies: false, useDryRun: false, schedulerLaneWidthOverride: laneWidth)
            let shared = testWorkspace.sourceRoot.join("aProject/Sources/shared.txt")

            for contents in ["1", "2"] {
                try localFS.removeDirectory(markers)
                try localFS.createDirectory(markers, recursive: true)
                try await tester.fs.writeFileContents(shared, waitForNewTimestamp: true) { $0 <<< contents }
                try await tester.checkBuild(runDestination: .host, buildRequest: buildRequest, persistent: true) { results in
                    results.checkTasks(.matchRuleType("PhaseScriptExecution")) { tasks in
                        #expect(tasks.count == 2)
                    }
                    results.checkNoDiagnostics()
                }
            }

            try await tester.checkNullBuild(runDestination: .host, buildRequest: buildRequest, persistent: true)
        }
    }

    /// When a target waits for the targets it depends on to finish, the xcframework it links is copied after they finish, so an incremental build copies the new contents even if one of them changes the xcframework without declaring it as an output.
    @Test(.requireSDKs(.macOS))
    func xcframeworkChangedByDependencyIsCopiedAfterIt() async throws {
        try await withTemporaryDirectory { tmpDirPath async throws -> Void in
            let libraryIdentifier = "x86_64-apple-macos10.15"
            // The sleep lets App check its copy of the xcframework before Gen changes it, if App didn't wait for Gen.
            let genScript = """
                sleep 2
                cp "$SRCROOT/header.h" "$SRCROOT/libsample.xcframework/\(libraryIdentifier)/Headers/header.h"
                mkdir -p "$(dirname "$SCRIPT_OUTPUT_FILE_0")"
                touch "$SCRIPT_OUTPUT_FILE_0"
                """
            let testProject = TestProject(
                "aProject",
                sourceRoot: tmpDirPath,
                groupTree: TestGroup("Sources", children: [TestFile("file.c"), TestFile("libsample.xcframework")]),
                // Without eager compilation, App's compiling, linking and immediate gates also wait for Gen and Lib to finish.
                buildConfigurations: [TestBuildConfiguration("Debug", buildSettings: ["PRODUCT_NAME": "$(TARGET_NAME)", "ENABLE_USER_SCRIPT_SANDBOXING": "NO", "EAGER_COMPILATION_DISABLE": "YES"])],
                targets: [
                    TestStandardTarget("App", type: .staticLibrary, buildPhases: [
                        TestSourcesBuildPhase(["file.c"]),
                        TestFrameworksBuildPhase(["libsample.xcframework"]),
                    ], dependencies: ["Gen", "Lib"]),
                    TestAggregateTarget("Gen", buildPhases: [
                        TestShellScriptBuildPhase(name: "Gen", originalObjectID: "Gen", contents: genScript, inputs: ["$(SRCROOT)/header.h"], outputs: ["$(DERIVED_FILE_DIR)/gen.stamp"]),
                    ]),
                    TestAggregateTarget("Lib"),
                ])
            let tester = try await BuildOperationTester(getCore(), testProject, simulated: false, fileSystem: localFS)
            try await localFS.writeFileContents(tmpDirPath.join("file.c")) { $0 <<< "int app(void) { return 0; }\n" }

            let xcframeworkPath = tmpDirPath.join("libsample.xcframework")
            let xcframework = try XCFramework(version: Version(1, 0), libraries: [
                XCFramework.Library(libraryIdentifier: libraryIdentifier, supportedPlatform: "macos", supportedArchitectures: ["x86_64"], platformVariant: nil, libraryPath: Path("libsample.a"), binaryPath: Path("libsample.a"), headersPath: Path("Headers")),
            ])
            try localFS.createDirectory(xcframeworkPath, recursive: true)
            try await XCFrameworkTestSupport.writeXCFramework(xcframework, fs: localFS, path: xcframeworkPath, infoLookup: getCore())
            try await localFS.writeFileContents(xcframeworkPath.join("\(libraryIdentifier)/Headers/header.h")) { $0 <<< "#define VERSION 1\n" }

            for contents in ["#define VERSION 1\n", "#define VERSION 2\n"] {
                try await localFS.writeFileContents(tmpDirPath.join("header.h"), waitForNewTimestamp: true) { $0 <<< contents }
                try await tester.checkBuild(runDestination: .macOSIntel, persistent: true) { results in
                    results.checkNoErrors()
                }
                #expect(try localFS.read(tmpDirPath.join("build/Debug/include/header.h")).asString == contents)
            }
        }
    }
}
