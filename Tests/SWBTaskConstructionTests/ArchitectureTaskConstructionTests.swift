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
import SWBProtocol
import SWBTaskConstruction
import SWBTestSupport
import SWBUtil

@Suite
fileprivate struct ArchitectureTaskConstructionTests: CoreBasedTests {
    @Test(.requireSDKs(.macOS), .requireMinimumSDKBuildVersion(sdkName: "macosx", requiredVersion: "26A1"))
    func macOSX86BackDeployment() async throws {
        try await withTemporaryDirectory { tmpDir in
            let testProject = try await TestProject(
                "aProject",
                sourceRoot: tmpDir,
                groupTree: TestGroup(
                    "SomeFiles",
                    children: [
                        TestFile("a.c"),
                    ]),
                buildConfigurations: [
                    TestBuildConfiguration(
                        "Debug",
                        buildSettings: [
                            "PRODUCT_NAME": "$(TARGET_NAME)",
                            "GENERATE_INFOPLIST_FILE": "YES",
                            "CC": clangCompilerPath.str,
                            "SDKROOT": "macosx",
                        ]),
                ],
                targets: [
                    TestStandardTarget(
                        "Test",
                        type: .framework,
                        buildPhases: [
                            TestSourcesBuildPhase(["a.c"]),
                        ]
                    )
                ])

            let core = try await getCore()
            let tester = try TaskConstructionTester(core, testProject)
            await tester.checkBuild(BuildParameters(configuration: "Debug", overrides: ["MACOSX_DEPLOYMENT_TARGET": "26.0"]), runDestination: .anyMac) { results in
                results.checkTaskExists(.matchRuleType("CompileC"), .matchRuleItem("arm64"))
                results.checkTaskExists(.matchRuleType("CompileC"), .matchRuleItem("x86_64"))
            }
            await tester.checkBuild(BuildParameters(configuration: "Debug", overrides: ["MACOSX_DEPLOYMENT_TARGET": "27.0"]), runDestination: .anyMac) { results in
                results.checkTaskExists(.matchRuleType("CompileC"), .matchRuleItem("arm64"))
                results.checkNoTask(.matchRuleType("CompileC"), .matchRuleItem("x86_64"))
            }
        }
    }

    /// The 32-bit iOS architectures build for deployment targets that can run them, and are an error for later ones.
    @Test(.requireSDKs(.iOS))
    func iOS32BitDeploymentTargetRange() async throws {
        try await withTemporaryDirectory { tmpDir in
            let testProject = try await TestProject(
                "aProject",
                sourceRoot: tmpDir,
                groupTree: TestGroup(
                    "SomeFiles",
                    children: [
                        TestFile("a.c"),
                    ]),
                buildConfigurations: [
                    TestBuildConfiguration(
                        "Debug",
                        buildSettings: [
                            "PRODUCT_NAME": "$(TARGET_NAME)",
                            "GENERATE_INFOPLIST_FILE": "YES",
                            "CC": clangCompilerPath.str,
                            "SDKROOT": "iphoneos",
                            "ONLY_ACTIVE_ARCH": "NO",
                            "CODE_SIGNING_ALLOWED": "NO",
                            // Current SDKs no longer list a deployment target old enough for 32-bit iOS.
                            "__DIAGNOSE_INVALID_DEPLOYMENT_TARGET_AS_ERROR": "NO",
                        ]),
                ],
                targets: [
                    TestStandardTarget(
                        "Test",
                        type: .framework,
                        buildPhases: [
                            TestSourcesBuildPhase(["a.c"]),
                        ]
                    )
                ])

            let core = try await getCore()
            let tester = try TaskConstructionTester(core, testProject)
            for arch in ["armv7", "armv7s"] {
                let archOverrides = ["ARCHS": "arm64 \(arch)", "VALID_ARCHS": "arm64 \(arch)"]

                await tester.checkBuild(BuildParameters(configuration: "Debug", overrides: archOverrides.addingContents(of: ["IPHONEOS_DEPLOYMENT_TARGET": "10.0"])), runDestination: .anyiOSDevice) { results in
                    results.checkTaskExists(.matchRuleType("CompileC"), .matchRuleItem("arm64"))
                    results.checkTaskExists(.matchRuleType("CompileC"), .matchRuleItem(arch))
                    results.checkWarning(.contains("The iOS deployment target 'IPHONEOS_DEPLOYMENT_TARGET' is set to 10.0"))
                    results.checkNoDiagnostics()
                }

                await tester.checkBuild(BuildParameters(configuration: "Debug", overrides: archOverrides.addingContents(of: ["IPHONEOS_DEPLOYMENT_TARGET": "15.0"])), runDestination: .anyiOSDevice) { results in
                    results.checkTaskExists(.matchRuleType("CompileC"), .matchRuleItem("arm64"))
                    results.checkNoTask(.matchRuleType("CompileC"), .matchRuleItem(arch))
                    results.checkError(.prefix("The \(arch) architecture is deprecated for your deployment target (iOS 15.0)"))
                }
            }
        }
    }

    // We must check the SDK version (e.g. 26.0) here rather than the build version (e.g. 26A1) because DriverKit SDKs do not provide the latter.
    @Test(.requireSDKs(.driverKit), .requireMinimumSDKVersion(sdkName: "driverkit", requiredVersion: Version(27, 0)))
    func driverKitX86BackDeployment() async throws {
        try await withTemporaryDirectory { tmpDir in
            let testProject = try await TestProject(
                "aProject",
                sourceRoot: tmpDir,
                groupTree: TestGroup(
                    "SomeFiles",
                    children: [
                        TestFile("a.c"),
                    ]),
                buildConfigurations: [
                    TestBuildConfiguration(
                        "Debug",
                        buildSettings: [
                            "PRODUCT_NAME": "$(TARGET_NAME)",
                            "GENERATE_INFOPLIST_FILE": "YES",
                            "CC": clangCompilerPath.str,
                            "SDKROOT": "driverkit",
                        ]),
                ],
                targets: [
                    TestStandardTarget(
                        "Test",
                        type: .framework,
                        buildPhases: [
                            TestSourcesBuildPhase(["a.c"]),
                        ]
                    )
                ])

            let fs = PseudoFS()
            try fs.writeSimulatedProvisioningProfile(uuid: "8db0e92c-592c-4f06-bfed-9d945841b78d")

            let core = try await getCore()
            let tester = try TaskConstructionTester(core, testProject)
            await tester.checkBuild(BuildParameters(configuration: "Debug", overrides: ["DRIVERKIT_DEPLOYMENT_TARGET": "25.0"]), runDestination: .anyDriverKit, fs: fs) { results in
                results.checkTaskExists(.matchRuleType("CompileC"), .matchRuleItem("arm64"))
                results.checkTaskExists(.matchRuleType("CompileC"), .matchRuleItem("x86_64"))
            }
            await tester.checkBuild(BuildParameters(configuration: "Debug", overrides: ["DRIVERKIT_DEPLOYMENT_TARGET": "27.0"]), runDestination: .anyDriverKit, fs: fs) { results in
                results.checkTaskExists(.matchRuleType("CompileC"), .matchRuleItem("arm64"))
                results.checkNoTask(.matchRuleType("CompileC"), .matchRuleItem("x86_64"))
            }
        }
    }
}
