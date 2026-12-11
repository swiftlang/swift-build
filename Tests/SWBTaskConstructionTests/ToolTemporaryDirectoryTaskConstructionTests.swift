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

import Testing

import SWBCore
import SWBTaskConstruction
import SWBTestSupport
import SWBUtil

@Suite
fileprivate struct ToolTemporaryDirectoryTaskConstructionTests: CoreBasedTests {
    /// The Swift compiler and the linker are given a temporary directory inside the build directory on every host.
    @Test(.requireSDKs(.host))
    func compilerAndLinkerUseTheBuildDirectoryForTemporaryFiles() async throws {
        let testProject = TestProject(
            "aProject",
            groupTree: TestGroup(
                "SomeFiles",
                children: [
                    TestFile("main.swift"),
                ]),
            buildConfigurations: [
                TestBuildConfiguration(
                    "Debug",
                    buildSettings: [
                        "PRODUCT_NAME": "$(TARGET_NAME)",
                        "CODE_SIGNING_ALLOWED": "NO",
                        "SWIFT_EXEC": try await swiftCompilerPath.str,
                        "SWIFT_VERSION": try await swiftVersion,
                    ])
            ],
            targets: [
                TestStandardTarget(
                    "tool",
                    type: .commandLineTool,
                    buildPhases: [
                        TestSourcesBuildPhase(["main.swift"])
                    ]
                )
            ])
        let tester = try await TaskConstructionTester(getCore(), testProject)
        let objroot = tester.workspace.projects[0].sourceRoot.join("build").str

        await tester.checkBuild(BuildParameters(configuration: "Debug"), runDestination: .host) { results in
            results.checkNoDiagnostics()
            for ruleType in ["SwiftDriver Compilation", "Ld"] {
                results.checkTask(.matchRuleType(ruleType)) { task in
                    task.checkEnvironment([
                        "TMP": .equal(objroot),
                        "TEMP": .equal(objroot),
                        "TMPDIR": .equal(objroot),
                    ])
                }
            }
        }
    }
}
