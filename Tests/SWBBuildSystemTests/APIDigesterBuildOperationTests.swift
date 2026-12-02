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

import SWBBuildSystem
import SWBCore
import SWBTestSupport
import SWBTaskExecution
import SWBUtil
import SWBProtocol

@Suite
fileprivate struct APIDigesterBuildOperationTests: CoreBasedTests {
    @Test(.requireSDKs(.host), .skipHostOS(.windows, "Windows toolchains are missing swift-api-digester"))
    func apiDigesterDisableFailOnError() async throws {
        try await checkAPIDigesterDisableFailOnError(buildVariants: "normal")
    }

    /// Only the normal variant's module files are installed, so the ABI baseline generation and checking should only run for it.
    @Test(.requireSDKs(.host), .skipHostOS(.windows, "Windows toolchains are missing swift-api-digester"))
    func apiDigesterWithMultipleBuildVariants() async throws {
        try await checkAPIDigesterDisableFailOnError(buildVariants: "normal profile")
    }

    private func checkAPIDigesterDisableFailOnError(buildVariants: String) async throws {
        try await withTemporaryDirectory { (tmpDir: Path) in
            let testProject = try await TestProject(
                "TestProject",
                sourceRoot: tmpDir,
                groupTree: TestGroup(
                    "SomeFiles",
                    children: [
                        TestFile("foo.swift"),
                    ]),
                buildConfigurations: [
                    TestBuildConfiguration("Debug", buildSettings: [
                        "ARCHS": "$(ARCHS_STANDARD)",
                        "PRODUCT_NAME": "$(TARGET_NAME)",
                        "SDKROOT": "$(HOST_PLATFORM)",
                        "SUPPORTED_PLATFORMS": "$(HOST_PLATFORM)",
                        "SWIFT_VERSION": swiftVersion,
                        "CODE_SIGNING_ALLOWED": "NO",
                    ])
                ],
                targets: [
                    TestStandardTarget(
                        "foo",
                        type: .dynamicLibrary,
                        buildConfigurations: [
                            TestBuildConfiguration("Debug", buildSettings: [:])
                        ],
                        buildPhases: [
                            TestSourcesBuildPhase(["foo.swift"]),
                        ]
                    ),
                ])
            let core = try await getCore()
            let tester = try await BuildOperationTester(core, testProject, simulated: false)

            let projectDir = tester.workspace.projects[0].sourceRoot

            try await tester.fs.writeFileContents(projectDir.join("foo.swift")) { stream in
                stream <<< "public func foo() -> Int { 42 }"
            }

            try await tester.checkBuild(parameters: BuildParameters(configuration: "Debug", overrides: [
                "BUILD_VARIANTS": buildVariants,
                "RUN_SWIFT_ABI_GENERATION_TOOL": "YES",
                "SWIFT_API_DIGESTER_MODE": "api",
                "SWIFT_ABI_GENERATION_TOOL_OUTPUT_DIR": tmpDir.join("baseline").join("ABI").str,
            ]), runDestination: .host) { results in
                results.checkNoErrors()
            }

            try await tester.fs.writeFileContents(projectDir.join("foo.swift")) { stream in
                stream <<< "public func foo() -> String { \"hello, world!\" }"
            }

            try await tester.checkBuild(parameters: BuildParameters(configuration: "Debug", overrides: [
                "BUILD_VARIANTS": buildVariants,
                "RUN_SWIFT_ABI_CHECKER_TOOL": "YES",
                "SWIFT_API_DIGESTER_MODE": "api",
                "SWIFT_ABI_CHECKER_BASELINE_DIR": tmpDir.join("baseline").str,
                "SWIFT_ABI_CHECKER_DOWNGRADE_ERRORS": "YES",
            ]), runDestination: .host) { results in
                results.checkWarning(.contains("func foo() has return type change from Swift.Int to Swift.String"))
                results.checkNoDiagnostics()
            }
        }
    }

    /// With "Continue building after errors" on, a failing check fails the build, and Client's script phase, which waits for Fwk's target end, still runs.
    @Test(.requireSDKs(.macOS))
    func apiDigesterBreakageDoesNotStopDownstreamTargets() async throws {
        try await withTemporaryDirectory { (tmpDir: Path) in
            let testProject = try await TestProject(
                "TestProject",
                sourceRoot: tmpDir,
                groupTree: TestGroup(
                    "SomeFiles",
                    children: [
                        TestFile("Fwk.swift"),
                        TestFile("Client.swift"),
                    ]),
                buildConfigurations: [
                    TestBuildConfiguration("Debug", buildSettings: [
                        "ARCHS": "$(ARCHS_STANDARD)",
                        "PRODUCT_NAME": "$(TARGET_NAME)",
                        "SDKROOT": "macosx",
                        "SUPPORTED_PLATFORMS": "macosx",
                        "SWIFT_VERSION": swiftVersion,
                        "CODE_SIGNING_ALLOWED": "NO",
                        "BUILD_LIBRARY_FOR_DISTRIBUTION": "YES",
                    ])
                ],
                targets: [
                    TestStandardTarget(
                        "Client",
                        type: .framework,
                        buildConfigurations: [
                            TestBuildConfiguration("Debug", buildSettings: ["ENABLE_USER_SCRIPT_SANDBOXING": "NO"])
                        ],
                        buildPhases: [
                            TestShellScriptBuildPhase(name: "Client Script", originalObjectID: "Client Script", contents: "true", alwaysOutOfDate: true),
                            TestSourcesBuildPhase(["Client.swift"]),
                            TestFrameworksBuildPhase(["Fwk.framework"]),
                        ],
                        dependencies: ["Fwk"]
                    ),
                    TestStandardTarget(
                        "Fwk",
                        type: .framework,
                        buildConfigurations: [
                            TestBuildConfiguration("Debug", buildSettings: [
                                "RUN_SWIFT_ABI_GENERATION_TOOL": "$(GENERATE_BASELINE)",
                                "RUN_SWIFT_ABI_CHECKER_TOOL": "$(CHECK_ABI)",
                                "SWIFT_API_DIGESTER_MODE": "abi",
                                "SWIFT_ABI_GENERATION_TOOL_OUTPUT_DIR": tmpDir.join("baseline").join("ABI").str,
                                "SWIFT_ABI_CHECKER_BASELINE_DIR": tmpDir.join("baseline").str,
                                "OTHER_SWIFT_ABI_CHECKER_FLAGS": "-error-on-abi-breakage",
                            ])
                        ],
                        buildPhases: [
                            TestSourcesBuildPhase(["Fwk.swift"]),
                        ]
                    ),
                ])
            let core = try await getCore()
            let tester = try await BuildOperationTester(core, testProject, simulated: false)
            let projectDir = tester.workspace.projects[0].sourceRoot

            try await tester.fs.writeFileContents(projectDir.join("Fwk.swift")) { stream in
                stream <<< "public func kept() {}\npublic func removed() {}"
            }
            try await tester.fs.writeFileContents(projectDir.join("Client.swift")) { stream in
                stream <<< "import Fwk\npublic func client() { kept() }"
            }
            try await tester.checkBuild(parameters: BuildParameters(configuration: "Debug", overrides: ["GENERATE_BASELINE": "YES"]), runDestination: .macOS) { results in
                results.checkNoErrors()
            }

            try await tester.fs.writeFileContents(projectDir.join("Fwk.swift")) { stream in
                stream <<< "public func kept() {}"
            }
            try await tester.fs.writeFileContents(projectDir.join("Client.swift")) { stream in
                stream <<< "import Fwk\npublic func client() { kept(); kept() }"
            }
            let parameters = BuildParameters(configuration: "Debug", overrides: ["CHECK_ABI": "YES"])
            try await tester.checkBuild(parameters: parameters, runDestination: .macOS) { results in
                results.checkTask(.matchTargetName("Fwk"), .matchRuleType("CheckSwiftABI")) { abiCheck in
                    results.checkTaskResult(abiCheck, expected: .exit(exitStatus: .exit(1), metrics: nil))
                }
                results.checkError(.contains("func removed() has been removed"))
                results.checkError(.prefix("Command CheckSwiftABI failed."))
                results.checkTask(.matchTargetName("Client"), .matchRuleType("PhaseScriptExecution")) { clientScript in
                    results.checkTaskResult(clientScript, expected: .succeeded())
                }
            }
        }
    }
}
