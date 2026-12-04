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
import SWBUtil

import SWBTaskConstruction
import SWBProtocol

@Suite
fileprivate struct SwiftABICheckerTaskConstructionTests: CoreBasedTests {
    @Test(.requireSDKs(.iOS))
    func swiftABICheckerBasic() async throws {
        let testProject = try await TestProject(
            "aProject",
            sourceRoot: Path("/TEST"),
            groupTree: TestGroup(
                "SomeFiles", path: "Sources",
                children: [
                    TestFile("Fwk.swift"),
                ]),
            buildConfigurations: [
                TestBuildConfiguration("Debug", buildSettings: [
                    "ARCHS": "arm64 arm64e",
                    "SDKROOT": "iphoneos",
                    "PRODUCT_NAME": "$(TARGET_NAME)",
                    "RUN_SWIFT_ABI_CHECKER_TOOL": "YES",
                    "SWIFT_VERSION": swiftVersion,
                    "FRAMEWORK_SEARCH_PATHS": "/Target/Framework/Search/Path/A",
                    "SYSTEM_FRAMEWORK_SEARCH_PATHS": "/Target/System/Framework/Search/Path/A",
                    "SWIFT_INCLUDE_PATHS": "/Target/Import/Search/Path/A",
                    "SWIFT_SYSTEM_INCLUDE_PATHS": "/Target/System/Import/Search/Path/A",
                    "CODE_SIGNING_ALLOWED": "NO",
                    "BUILD_LIBRARY_FOR_DISTRIBUTION": "YES",
                    "TAPI_EXEC": tapiToolPath.str,
                    "SWIFT_EXEC": swiftCompilerPath.str,
                ])],
            targets: [
                TestStandardTarget(
                    "Fwk",
                    type: .framework,
                    buildPhases: [
                        TestSourcesBuildPhase(["Fwk.swift"])
                    ]),
            ])
        let core = try await getCore()
        let tester = try TaskConstructionTester(core, testProject)
        // Check the `Debug` build.
        await tester.checkBuild(BuildParameters(action: .build, configuration: "Debug"), runDestination: .anyiOSDevice) { results in
            results.checkNoDiagnostics()
            results.consumeTasksMatchingRuleTypes(["Gate", "SymLink", "CpHeader", "MkDir", "Touch"])
            results.checkTasks(.matchRuleType("SwiftDriver Compilation")) { #expect($0.count > 0) }
            for arch in ["arm64e", "arm64"] {
                results.checkTask(.matchRule(["CheckSwiftABI", "normal", arch])) { task in
                    task.checkCommandLineContains([
                        "swift-api-digester",
                        "-diagnose-sdk",
                        "-target", "\(arch)-apple-ios\(core.loadSDK(.iOS).defaultDeploymentTarget)",
                        "-F", "/TEST/build/Debug-iphoneos",
                        "-Fsystem", "/Target/System/Framework/Search/Path/A",
                        "-Isystem", "/Target/System/Import/Search/Path/A",
                        "-module", "Fwk",
                        "-I", "/Target/Import/Search/Path/A",
                    ])
                }
            }
            results.checkNoTask(.matchRuleType("SwiftDriver"))
        }
    }
    @Test(.requireSDKs(.iOS))
    func swiftABIBaselineGenerationBasic() async throws {
        let testProject = try await TestProject(
            "aProject",
            sourceRoot: Path("/TEST"),
            groupTree: TestGroup(
                "SomeFiles", path: "Sources",
                children: [
                    TestFile("Fwk.swift"),
                ]),
            buildConfigurations: [
                TestBuildConfiguration("Debug", buildSettings: [
                    "ARCHS": "arm64 arm64e",
                    "SDKROOT": "iphoneos",
                    "PRODUCT_NAME": "$(TARGET_NAME)",
                    "RUN_SWIFT_ABI_GENERATION_TOOL": "YES",
                    "SWIFT_ABI_GENERATION_TOOL_OUTPUT_DIR": "/tmp/user_given_generated_baseline",
                    "SWIFT_EXEC": swiftCompilerPath.str,
                    "SWIFT_VERSION": swiftVersion,
                    "FRAMEWORK_SEARCH_PATHS": "/Target/Framework/Search/Path/A",
                    "SYSTEM_FRAMEWORK_SEARCH_PATHS": "/Target/System/Framework/Search/Path/A",
                    "CODE_SIGNING_ALLOWED": "NO",
                    "BUILD_LIBRARY_FOR_DISTRIBUTION": "YES",
                    "TAPI_EXEC": tapiToolPath.str,
                ])],
            targets: [
                TestStandardTarget(
                    "Fwk",
                    type: .framework,
                    buildPhases: [
                        TestSourcesBuildPhase(["Fwk.swift"])
                    ]),
            ])
        let core = try await getCore()
        let tester = try TaskConstructionTester(core, testProject)
        // Check the `Debug` build.
        await tester.checkBuild(BuildParameters(action: .build, configuration: "Debug"), runDestination: .anyiOSDevice) { results in
            results.checkNoDiagnostics()
            results.consumeTasksMatchingRuleTypes(["Gate", "SymLink", "CpHeader", "Touch"])
            results.checkTasks(.matchRuleType("SwiftDriver Compilation")) { #expect($0.count > 0) }
            for arch in ["arm64", "arm64e"] {
                results.checkTask(.matchRule(["GenerateSwiftABIBaseline", "normal", arch])) { task in
                    task.checkCommandLineContains([
                        "swift-api-digester",
                        "-dump-sdk", "-target", "\(arch)-apple-ios\(core.loadSDK(.iOS).defaultDeploymentTarget)",
                        "-F", "/TEST/build/Debug-iphoneos",
                        "-Fsystem", "/Target/System/Framework/Search/Path/A",
                        "-module", "Fwk", "-o",
                    ])
                    // Ensure SWIFT_ABI_GENERATION_TOOL_OUTPUT_DIR is used.
                    task.checkOutputs([
                        .pathPattern(.contains("user_given_generated_baseline"))
                    ])
                }
            }
            results.checkNoTask(.matchRuleType("SwiftDriver"))
        }
    }

    @Test(.requireSDKs(.host))
    func swiftAPIBaselineGenerationClangImporterConfiguration() async throws {
        let testProject = try await TestProject(
            "aProject",
            sourceRoot: Path.root.join("TEST"),
            groupTree: TestGroup(
                "SomeFiles", path: "Sources",
                children: [
                    TestFile("file.swift"),
                ]),
            buildConfigurations: [
                TestBuildConfiguration("Debug", buildSettings: [
                    "PRODUCT_NAME": "$(TARGET_NAME)",
                    "RUN_SWIFT_ABI_GENERATION_TOOL": "YES",
                    "SWIFT_ABI_GENERATION_TOOL_OUTPUT_DIR": Path.root.join("tmp").join("baseline").str,
                    "SWIFT_EXEC": swiftCompilerPath.str,
                    "SWIFT_VERSION": swiftVersion,
                    "HEADER_SEARCH_PATHS": Path.root.join("header_search_path").strWithPosixSlashes,
                    "OTHER_SWIFT_FLAGS": "-Xcc -fmodule-map-file -Xcc \(Path.root.join("module.modulemap").strWithPosixSlashes)",
                    "CODE_SIGNING_ALLOWED": "NO",
                    "BUILD_LIBRARY_FOR_DISTRIBUTION": "YES",
                ])],
            targets: [
                TestStandardTarget(
                    "Library",
                    type: .dynamicLibrary,
                    buildPhases: [
                        TestSourcesBuildPhase(["file.swift"])
                    ]),
            ])
        let core = try await getCore()
        let tester = try TaskConstructionTester(core, testProject)
        try await tester.checkBuild(BuildParameters(action: .build, configuration: "Debug"), runDestination: .host) { results in
            results.checkNoDiagnostics()
            if try await self.swiftFeatures.has(.apiDigesterXcc) {
                results.checkTask(.matchRuleType("GenerateSwiftABIBaseline")) { task in
                    task.checkCommandLineContains([
                        "-Xcc", "-fmodule-map-file", "-Xcc", Path.root.join("module.modulemap").strWithPosixSlashes
                    ])
                    task.checkCommandLineContains([
                        "-Xcc", "-I\(Path.root.join("header_search_path").str)"
                    ])
                }
            }
        }
    }

    @Test(.requireSDKs(.host))
    func swiftAPIDigesterCxxInteroperability() async throws {
        let testProject = try await TestProject(
            "aProject",
            sourceRoot: Path.root.join("TEST"),
            groupTree: TestGroup(
                "SomeFiles", path: "Sources",
                children: [
                    TestFile("file.swift"),
                ]),
            buildConfigurations: [
                TestBuildConfiguration("Debug", buildSettings: [
                    "PRODUCT_NAME": "$(TARGET_NAME)",
                    "SWIFT_ABI_GENERATION_TOOL_OUTPUT_DIR": Path.root.join("tmp").join("baseline").str,
                    "SWIFT_EXEC": swiftCompilerPath.str,
                    "SWIFT_VERSION": swiftVersion,
                    "CODE_SIGNING_ALLOWED": "NO",
                    "BUILD_LIBRARY_FOR_DISTRIBUTION": "YES",
                ])],
            targets: [
                TestStandardTarget(
                    "Library",
                    type: .dynamicLibrary,
                    buildPhases: [
                        TestSourcesBuildPhase(["file.swift"])
                    ]),
            ])
        let core = try await getCore()
        let tester = try TaskConstructionTester(core, testProject)
        let supportsCxxInterop = try await self.swiftFeatures.has(.apiDigesterCxxInterop)

        // `expectedMode` checks the compile, so the comparison can't pass with C++ interoperability off on both sides.
        let configurations: [(settings: [String: String], expectedMode: String?)] = [
            (["OTHER_SWIFT_FLAGS": "-cxx-interoperability-mode=default -Xcc -std=c++17", "SWIFT_API_DIGESTER_MODE": "api", "BUILD_LIBRARY_FOR_DISTRIBUTION": "NO"], "default"),
            (["OTHER_SWIFT_FLAGS": "-cxx-interoperability-mode=upcoming-swift"], "upcoming-swift"),
            // Conflicting definitions must keep the compiler's order.
            (["SWIFT_OBJC_INTEROP_MODE": "objcxx", "CLANG_CXX_LANGUAGE_STANDARD": "c++20", "CLANG_CXX_STANDARD_LIBRARY_HARDENING": "fast", "GCC_INLINES_ARE_PRIVATE_EXTERN": "YES", "GCC_PREPROCESSOR_DEFINITIONS": "_LIBCPP_HARDENING_MODE=_LIBCPP_HARDENING_MODE_NONE"], "default"),
            // SWIFT_OBJC_INTEROP_MODE takes precedence over OTHER_SWIFT_FLAGS.
            (["SWIFT_OBJC_INTEROP_MODE": "objcxx", "CLANG_CXX_LANGUAGE_STANDARD": "c++20", "OTHER_SWIFT_FLAGS": "-cxx-interoperability-mode=off -Xcc -std=c++17"], "default"),
            (["OTHER_SWIFT_FLAGS": "-cxx-interoperability-mode=default -cxx-interoperability-mode=off"], nil),
            ([:], nil),
        ]
        let tasks: [(ruleType: String, settings: [String: String])] = [
            ("GenerateSwiftABIBaseline", ["RUN_SWIFT_ABI_GENERATION_TOOL": "YES"]),
            ("CheckSwiftABI", ["RUN_SWIFT_ABI_CHECKER_TOOL": "YES"]),
        ]
        for (settings, expectedMode) in configurations {
            for (ruleType, taskSettings) in tasks {
                let overrides = settings.merging(taskSettings) { $1 }
                try await tester.checkBuild(BuildParameters(action: .build, configuration: "Debug", overrides: overrides), runDestination: .host) { results in
                    results.checkNoDiagnostics()
                    var compilerConfiguration: CxxConfiguration?
                    results.checkTask(.matchRuleType("SwiftDriver Compilation")) { task in
                        compilerConfiguration = CxxConfiguration(task.commandLine.map(\.asString))
                    }
                    #expect(compilerConfiguration?.mode == expectedMode, "\(settings)")
                    results.checkTask(.matchRuleType(ruleType)) { task in
                        let digesterConfiguration = CxxConfiguration(task.commandLine.map(\.asString))
                        if supportsCxxInterop {
                            #expect(digesterConfiguration == compilerConfiguration, "\(ruleType) \(settings)")
                        } else {
                            // Older digesters must not get the mode, or C++ arguments from other build settings.
                            #expect(digesterConfiguration.mode == nil, "\(ruleType) \(settings)")
                            let allowedArguments = (settings["OTHER_SWIFT_FLAGS"]?.split(separator: " ").map(String.init) ?? [])
                                + (settings["GCC_PREPROCESSOR_DEFINITIONS"]?.split(separator: " ").map { "-D\($0)" } ?? [])
                            #expect(digesterConfiguration.clangImporterArguments.allSatisfy { allowedArguments.contains($0) }, "\(ruleType) \(settings)")
                        }
                    }
                }
            }
        }
    }

    private struct CxxConfiguration: Equatable {
        var mode: String?
        var clangImporterArguments: [String]

        init(_ arguments: [String]) {
            let flagPrefix = "-cxx-interoperability-mode="
            let mode = arguments.last(where: { $0.hasPrefix(flagPrefix) }).map { String($0.dropFirst(flagPrefix.count)) }
            self.mode = mode == "off" ? nil : mode
            self.clangImporterArguments = arguments.filter {
                $0.hasPrefix("-std=") || $0.hasPrefix("-D_LIBCPP_HARDENING_MODE=") || $0 == "-fvisibility-inlines-hidden"
            }
        }
    }

    @Test(.requireSDKs(.iOS))
    func swiftABIBaselineGenerationModes() async throws {
        let testProject = try await TestProject(
            "aProject",
            sourceRoot: Path("/TEST"),
            groupTree: TestGroup(
                "SomeFiles", path: "Sources",
                children: [
                    TestFile("Fwk.swift"),
                ]),
            buildConfigurations: [
                TestBuildConfiguration("Debug", buildSettings: [
                    "ARCHS": "arm64",
                    "SDKROOT": "iphoneos",
                    "PRODUCT_NAME": "$(TARGET_NAME)",
                    "RUN_SWIFT_ABI_GENERATION_TOOL": "YES",
                    "SWIFT_ABI_GENERATION_TOOL_OUTPUT_DIR": "/tmp/user_given_generated_baseline",
                    "SWIFT_EXEC": swiftCompilerPath.str,
                    "SWIFT_VERSION": swiftVersion,
                    "CODE_SIGNING_ALLOWED": "NO",
                    "TAPI_EXEC": tapiToolPath.str,
                ])],
            targets: [
                TestStandardTarget(
                    "Fwk",
                    type: .framework,
                    buildPhases: [
                        TestSourcesBuildPhase(["Fwk.swift"])
                    ]),
            ])
        let core = try await getCore()
        let tester = try TaskConstructionTester(core, testProject)
        await tester.checkBuild(BuildParameters(action: .build, configuration: "Debug", overrides: ["SWIFT_API_DIGESTER_MODE": "abi"]), runDestination: .anyiOSDevice) { results in
            results.checkError(.contains("Swift ABI checker is only functional when BUILD_LIBRARY_FOR_DISTRIBUTION = YES"))
        }

        await tester.checkBuild(BuildParameters(action: .build, configuration: "Debug", overrides: ["SWIFT_API_DIGESTER_MODE": "abi", "BUILD_LIBRARY_FOR_DISTRIBUTION": "YES"]), runDestination: .anyiOSDevice) { results in
            results.checkNoDiagnostics()
            results.checkTask(.matchRuleType("GenerateSwiftABIBaseline")) { task in
                task.checkCommandLineContains(["-abi"])
                task.checkCommandLineContains(["-use-interface-for-module"])
            }
        }

        await tester.checkBuild(BuildParameters(action: .build, configuration: "Debug", overrides: ["SWIFT_API_DIGESTER_MODE": "api"]), runDestination: .anyiOSDevice) { results in
            results.checkNoDiagnostics()
            results.checkTask(.matchRuleType("GenerateSwiftABIBaseline")) { task in
                task.checkCommandLineDoesNotContain("-abi")
                task.checkCommandLineDoesNotContain("-use-interface-for-module")
            }
        }
    }

    @Test(.requireSDKs(.iOS))
    func swiftABICheckerUsingSpecifiedBaseline() async throws {
        let testProject = try await TestProject(
            "aProject",
            sourceRoot: Path("/TEST"),
            groupTree: TestGroup(
                "SomeFiles", path: "Sources",
                children: [
                    TestFile("Fwk.swift"),
                ]),
            buildConfigurations: [
                TestBuildConfiguration("Debug", buildSettings: [
                    "ARCHS": "arm64e",
                    "SDKROOT": "iphoneos",
                    "PRODUCT_NAME": "$(TARGET_NAME)",
                    "RUN_SWIFT_ABI_CHECKER_TOOL": "YES",
                    "SWIFT_EXEC": swiftCompilerPath.str,
                    "SWIFT_VERSION": swiftVersion,
                    "FRAMEWORK_SEARCH_PATHS": "/Target/Framework/Search/Path/A",
                    "CODE_SIGNING_ALLOWED": "NO",
                    "BUILD_LIBRARY_FOR_DISTRIBUTION": "YES",
                    "SWIFT_ABI_CHECKER_BASELINE_DIR": "/tmp/mybaseline",
                    "SWIFT_ABI_CHECKER_EXCEPTIONS_FILE": "/tmp/allow.txt",
                    "TAPI_EXEC": tapiToolPath.str,
                ])],
            targets: [
                TestStandardTarget(
                    "Fwk",
                    type: .framework,
                    buildPhases: [
                        TestSourcesBuildPhase(["Fwk.swift"])
                    ]),
            ])
        let core = try await getCore()
        let tester = try TaskConstructionTester(core, testProject)

        let fs = PseudoFS()
        try fs.createDirectory(.root.join("tmp"))
        try fs.write(.root.join("tmp").join("allow.txt"), contents: "")
        try await fs.writeJSON(.root.join("tmp/mybaseline/ABI/arm64e-ios.json"), .plDict([:]))

        // Check the `Debug` build.
        await tester.checkBuild(BuildParameters(action: .build, configuration: "Debug"), runDestination: .iOS, fs: fs) { results in
            results.checkNoDiagnostics()
            results.consumeTasksMatchingRuleTypes(["Gate", "SymLink", "CpHeader", "MkDir", "Touch"])
            results.checkTasks(.matchRuleType("SwiftDriver Compilation")) { #expect($0.count > 0) }
            results.checkTask(.matchRuleType("CheckSwiftABI")) { task in
                task.checkCommandLineContains([
                    "swift-api-digester",
                    "-diagnose-sdk",
                    "-abort-on-module-fail",
                    "-compiler-style-diags",
                    "-target",
                    "arm64e-apple-ios\(core.loadSDK(.iOS).version)",
                    "-F",
                    "/TEST/build/Debug-iphoneos",
                    "-F",
                    "/Target/Framework/Search/Path/A",
                    "-sdk",
                    "\(core.loadSDK(.iOS).path.str)",
                    "-module",
                    "Fwk",
                    "-abi",
                    "-use-interface-for-module",
                    "-serialize-diagnostics-path",
                    "/TEST/build/aProject.build/Debug-iphoneos/Fwk.build/Fwk/SwiftABIChecker/normal/arm64e-ios.dia",
                    "-baseline-path",
                    "/tmp/mybaseline/ABI/arm64e-ios.json",
                    "-breakage-allowlist-path",
                    "/tmp/allow.txt",
                    "-I",
                    "/TEST/build/Debug-iphoneos"
                ])
            }
            results.checkNoTask(.matchRuleType("SwiftDriver"))
        }
    }

    @Test(.requireSDKs(.iOS))
    func swiftABICheckerModes() async throws {
        let testProject = try await TestProject(
            "aProject",
            sourceRoot: Path("/TEST"),
            groupTree: TestGroup(
                "SomeFiles", path: "Sources",
                children: [
                    TestFile("Fwk.swift"),
                ]),
            buildConfigurations: [
                TestBuildConfiguration("Debug", buildSettings: [
                    "ARCHS": "arm64e",
                    "SDKROOT": "iphoneos",
                    "PRODUCT_NAME": "$(TARGET_NAME)",
                    "RUN_SWIFT_ABI_CHECKER_TOOL": "YES",
                    "SWIFT_EXEC": swiftCompilerPath.str,
                    "SWIFT_VERSION": swiftVersion,
                    "FRAMEWORK_SEARCH_PATHS": "/Target/Framework/Search/Path/A",
                    "CODE_SIGNING_ALLOWED": "NO",
                    "BUILD_LIBRARY_FOR_DISTRIBUTION": "YES",
                    "SWIFT_ABI_CHECKER_BASELINE_DIR": "/tmp/mybaseline",
                    "SWIFT_ABI_CHECKER_EXCEPTIONS_FILE": "/tmp/allow.txt",
                    "TAPI_EXEC": tapiToolPath.str,
                ])],
            targets: [
                TestStandardTarget(
                    "Fwk",
                    type: .framework,
                    buildPhases: [
                        TestSourcesBuildPhase(["Fwk.swift"])
                    ]),
            ])
        let core = try await getCore()
        let tester = try TaskConstructionTester(core, testProject)

        let fs = PseudoFS()
        try fs.createDirectory(.root.join("tmp"))
        try fs.write(.root.join("tmp").join("allow.txt"), contents: "")
        try await fs.writeJSON(.root.join("tmp/mybaseline/ABI/arm64e-ios.json"), .plDict([:]))

        await tester.checkBuild(BuildParameters(action: .build, configuration: "Debug", overrides: ["SWIFT_API_DIGESTER_MODE": "abi"]), runDestination: .iOS, fs: fs) { results in
            results.checkNoDiagnostics()
            results.checkTask(.matchRuleType("CheckSwiftABI")) { task in
                task.checkCommandLineContains(["-abi"])
                task.checkCommandLineContains(["-use-interface-for-module"])
            }
        }

        await tester.checkBuild(BuildParameters(action: .build, configuration: "Debug", overrides: ["SWIFT_API_DIGESTER_MODE": "api"]), runDestination: .iOS, fs: fs) { results in
            results.checkNoDiagnostics()
            results.checkTask(.matchRuleType("CheckSwiftABI")) { task in
                task.checkCommandLineDoesNotContain("-abi")
                task.checkCommandLineDoesNotContain("-use-interface-for-module")
            }
        }
    }

    @Test(.requireSDKs(.iOS))
    func swiftABICheckerTaskSequence() async throws {
        let testProject = try await TestProject(
            "aProject",
            sourceRoot: Path("/TEST"),
            groupTree: TestGroup(
                "SomeFiles", path: "Sources",
                children: [
                    TestFile("Fwk.swift"),
                ]),
            buildConfigurations: [
                TestBuildConfiguration("Debug", buildSettings: [
                    "ARCHS": "arm64 arm64e",
                    "SDKROOT": "iphoneos",
                    "PRODUCT_NAME": "$(TARGET_NAME)",
                    "RUN_SWIFT_ABI_CHECKER_TOOL": "YES",
                    "RUN_SWIFT_ABI_GENERATION_TOOL": "YES",
                    "SWIFT_EXEC": swiftCompilerPath.str,
                    "SWIFT_VERSION": swiftVersion,
                    "CODE_SIGNING_ALLOWED": "NO",
                    "BUILD_LIBRARY_FOR_DISTRIBUTION": "YES",
                    "TAPI_EXEC": tapiToolPath.str,
                ])],
            targets: [
                TestStandardTarget(
                    "Fwk",
                    type: .framework,
                    buildPhases: [
                        TestSourcesBuildPhase(["Fwk.swift"])
                    ]),
            ])
        let tester = try await TaskConstructionTester(getCore(), testProject)
        // Check the `Debug` build.
        await tester.checkBuild(BuildParameters(action: .build, configuration: "Debug"), runDestination: .iOS) { results in
            results.checkNoDiagnostics()
            // Check CheckSwiftABI is always after GenerateSwiftABIBaseline
            results.checkTasks(.matchRuleType("CheckSwiftABI")) { tasks in
                for task in tasks {
                    let variant = task.ruleInfo[1] // "normal"
                    let arch = task.ruleInfo[2] // "arm64" or "arm64e"
                    results.checkTaskFollows(task, .matchRule(["GenerateSwiftABIBaseline", variant, arch]))
                }
            }
        }
    }

    private func targetEndOrderingProject(_ buildSettings: [String: String] = [:]) async throws -> TestProject {
        let baseSettings = try await [
            "ARCHS": "arm64",
            "SDKROOT": "iphoneos",
            "PRODUCT_NAME": "$(TARGET_NAME)",
            "RUN_SWIFT_ABI_CHECKER_TOOL": "YES",
            "SWIFT_EXEC": swiftCompilerPath.str,
            "SWIFT_VERSION": swiftVersion,
            "CODE_SIGNING_ALLOWED": "NO",
            "BUILD_LIBRARY_FOR_DISTRIBUTION": "YES",
            "TAPI_EXEC": tapiToolPath.str,
        ]
        return try await TestProject(
            "aProject",
            sourceRoot: Path("/TEST"),
            groupTree: TestGroup(
                "SomeFiles", path: "Sources",
                children: [
                    TestFile("Fwk.swift"),
                    TestFile("Downstream.swift"),
                ]),
            buildConfigurations: [
                TestBuildConfiguration("Debug", buildSettings: baseSettings.merging(buildSettings) { _, override in override })
            ],
            targets: [
                TestStandardTarget(
                    "Fwk",
                    type: .framework,
                    buildPhases: [
                        TestSourcesBuildPhase(["Fwk.swift"])
                    ]),
                TestStandardTarget(
                    "Downstream",
                    type: .framework,
                    buildPhases: [
                        TestSourcesBuildPhase(["Downstream.swift"])
                    ],
                    dependencies: ["Fwk"]),
            ])
    }

    /// Whether nothing consumes the task's outputs or must follow it, which makes it a root of the build description.
    private func isBuildRoot(_ task: any PlannedTask, in results: TaskConstructionTester.PlanningResults) -> Bool {
        return task.mustPrecede.isEmpty && !results.buildPlan.tasks.contains { other in
            other.inputs.contains { input in task.outputs.contains { $0 === input } }
        }
    }

    /// Checks that each of Fwk's `abiCheckCount` CheckSwiftABI tasks is ordered before Fwk's `-end` gate and Downstream's `-entry` gate when `blocksTargetEnd`, and is a root of the build description otherwise.
    private func checkTargetEndOrdering(_ results: TaskConstructionTester.PlanningResults, abiCheckCount: Int, blocksTargetEnd: Bool, sourceLocation: SourceLocation = #_sourceLocation) {
        results.checkTask(.gateTask("Fwk", suffix: "end")) { targetEnd in
            results.checkTask(.gateTask("Downstream", suffix: "entry")) { downstreamEntry in
                results.checkTasks(.matchTargetName("Fwk"), .matchRuleType("CheckSwiftABI")) { abiChecks in
                    #expect(abiChecks.count == abiCheckCount, sourceLocation: sourceLocation)
                    for abiCheck in abiChecks {
                        #expect(isBuildRoot(abiCheck, in: results) == !blocksTargetEnd, sourceLocation: sourceLocation)
                        if blocksTargetEnd {
                            results.checkTaskFollows(targetEnd, antecedent: abiCheck, sourceLocation: sourceLocation)
                            results.checkTaskFollows(downstreamEntry, antecedent: abiCheck, sourceLocation: sourceLocation)
                        } else {
                            results.checkTaskDoesNotFollow(targetEnd, antecedent: abiCheck, sourceLocation: sourceLocation)
                            results.checkTaskDoesNotFollow(downstreamEntry, antecedent: abiCheck, sourceLocation: sourceLocation)
                        }
                    }
                }
            }
        }
    }

    @Test(.requireSDKs(.iOS))
    func swiftABICheckerDoesNotBlockTargetEnd() async throws {
        let testProject = try await targetEndOrderingProject(["ARCHS": "arm64 arm64e"])
        let tester = try await TaskConstructionTester(getCore(), testProject)
        await tester.checkBuild(BuildParameters(action: .build, configuration: "Debug"), runDestination: .anyiOSDevice, targetName: "Downstream") { results in
            results.checkNoDiagnostics()
            checkTargetEndOrdering(results, abiCheckCount: 2, blocksTargetEnd: false)
        }
    }

    @Test(.requireSDKs(.iOS))
    func swiftABICheckerBlocksTargetEndWhenTargetsBuildSerially() async throws {
        let testProject = try await targetEndOrderingProject()
        let tester = try await TaskConstructionTester(getCore(), testProject)
        let parameters = BuildParameters(action: .build, configuration: "Debug")
        let downstream = try #require(tester.workspace.projects[0].targets.first { $0.name == "Downstream" })
        let buildRequest = BuildRequest(parameters: parameters, buildTargets: [BuildRequest.BuildTargetInfo(parameters: parameters, target: downstream)], continueBuildingAfterErrors: true, useParallelTargets: false, useImplicitDependencies: false, useDryRun: false)
        await tester.checkBuild(parameters, runDestination: .anyiOSDevice, buildRequest: buildRequest) { results in
            checkTargetEndOrdering(results, abiCheckCount: 1, blocksTargetEnd: true)
        }
    }

    @Test(.requireSDKs(.iOS))
    func swiftABICheckerBlocksTargetEndInSingleTargetSerialBuilds() async throws {
        let testProject = try await targetEndOrderingProject()
        let tester = try await TaskConstructionTester(getCore(), testProject)
        let parameters = BuildParameters(action: .build, configuration: "Debug")
        let framework = try #require(tester.workspace.projects[0].targets.first { $0.name == "Fwk" })
        let buildRequest = BuildRequest(parameters: parameters, buildTargets: [BuildRequest.BuildTargetInfo(parameters: parameters, target: framework)], continueBuildingAfterErrors: true, useParallelTargets: false, useImplicitDependencies: false, useDryRun: false)
        await tester.checkBuild(parameters, runDestination: .anyiOSDevice, buildRequest: buildRequest) { results in
            results.checkTask(.matchTargetName("Fwk"), .matchRuleType("CheckSwiftABI")) { abiCheck in
                #expect(!isBuildRoot(abiCheck, in: results))
                results.checkTask(.gateTask("Fwk", suffix: "end")) { targetEnd in
                    results.checkTaskFollows(targetEnd, antecedent: abiCheck)
                }
            }
        }
    }

    @Test(.requireSDKs(.iOS), .userDefaults(["EnableSwiftABICheckOutsideTargetEnd": "0"]))
    func swiftABICheckerBlocksTargetEndWhenFlagIsDisabled() async throws {
        let testProject = try await targetEndOrderingProject(["ARCHS": "arm64 arm64e"])
        let tester = try await TaskConstructionTester(getCore(), testProject)
        await tester.checkBuild(BuildParameters(action: .build, configuration: "Debug"), runDestination: .anyiOSDevice, targetName: "Downstream") { results in
            results.checkNoDiagnostics()
            checkTargetEndOrdering(results, abiCheckCount: 2, blocksTargetEnd: true)
        }
    }

    /// Checks that, in an install build, the CheckSwiftABI task follows the swiftmodule and swiftinterface copies into the product, and that CodeSign, Strip and GenerateTAPI follow it exactly when `blocksPostprocessing`.
    private func checkInstallOrdering(blocksPostprocessing: Bool) async throws {
        let testProject = try await targetEndOrderingProject([
            "DEPLOYMENT_POSTPROCESSING": "YES",
            "CODE_SIGNING_ALLOWED": "YES",
            "GENERATE_INFOPLIST_FILE": "YES",
            "CODE_SIGN_IDENTITY": "-",
            "AD_HOC_CODE_SIGNING_ALLOWED": "YES",
            "STRIP_INSTALLED_PRODUCT": "YES",
            "GENERATE_TEXT_BASED_STUBS": "YES",
        ])
        let tester = try await TaskConstructionTester(getCore(), testProject)
        await tester.checkBuild(BuildParameters(action: .install, configuration: "Debug"), runDestination: .anyiOSDevice, targetName: "Fwk") { results in
            results.checkNoDiagnostics()
            results.checkTask(.matchTargetName("Fwk"), .matchRuleType("CheckSwiftABI")) { abiCheck in
                #expect(isBuildRoot(abiCheck, in: results) == !blocksPostprocessing)
                for copy in ["arm64-apple-ios.swiftmodule", "arm64-apple-ios.swiftinterface"] {
                    results.checkTask(.matchTargetName("Fwk"), .matchRuleType("Copy"), .matchRuleItemBasename(copy)) { copyTask in
                        results.checkTaskFollows(abiCheck, antecedent: copyTask)
                    }
                }
                for ruleType in ["CodeSign", "Strip", "GenerateTAPI"] {
                    results.checkTasks(.matchTargetName("Fwk"), .matchRuleType(ruleType)) { postprocessingTasks in
                        #expect(!postprocessingTasks.isEmpty, "no \(ruleType) task")
                        for postprocessingTask in postprocessingTasks {
                            if blocksPostprocessing {
                                results.checkTaskFollows(postprocessingTask, antecedent: abiCheck)
                            } else {
                                results.checkTaskDoesNotFollow(postprocessingTask, antecedent: abiCheck)
                            }
                        }
                    }
                }
            }
        }
    }

    @Test(.requireSDKs(.iOS))
    func swiftABICheckerDoesNotBlockInstallPostprocessing() async throws {
        try await checkInstallOrdering(blocksPostprocessing: false)
    }

    @Test(.requireSDKs(.iOS), .userDefaults(["EnableSwiftABICheckOutsideTargetEnd": "0"]))
    func swiftABICheckerBlocksInstallPostprocessingWhenFlagIsDisabled() async throws {
        try await checkInstallOrdering(blocksPostprocessing: true)
    }

    @Test(.requireSDKs(.iOS))
    func swiftABICheckerDriverNoBaseline() async throws {
        let fs = PseudoFS()
        let tmp = try fs.createTemporaryDirectory(parent: fs.realpath(Path.root.join("tmp")))
        let testProject = try await TestProject(
            "aProject",
            sourceRoot: Path("/TEST"),
            groupTree: TestGroup(
                "SomeFiles", path: "Sources",
                children: [
                    TestFile("Fwk.swift"),
                ]),
            buildConfigurations: [
                TestBuildConfiguration("Debug", buildSettings: [
                    "ARCHS": "arm64",
                    "SDKROOT": "iphoneos",
                    "PRODUCT_NAME": "$(TARGET_NAME)",
                    "RUN_SWIFT_ABI_CHECKER_TOOL_DRIVER": "YES",
                    "SWIFT_EXEC": swiftCompilerPath.str,
                    "SWIFT_VERSION": swiftVersion,
                    "CODE_SIGNING_ALLOWED": "NO",
                    "BUILD_LIBRARY_FOR_DISTRIBUTION": "YES",
                    "SWIFT_ABI_CHECKER_BASELINE_DIR": tmp.str,
                    "TAPI_EXEC": tapiToolPath.str,
                ])],
            targets: [
                TestStandardTarget(
                    "Fwk",
                    type: .framework,
                    buildPhases: [
                        TestSourcesBuildPhase(["Fwk.swift"])
                    ]),
            ])
        let tester = try await TaskConstructionTester(getCore(), testProject)
        // Check the `Debug` build.
        await tester.checkBuild(BuildParameters(action: .build, configuration: "Debug"), runDestination: .iOS, fs: fs) { results in
            results.checkWarning(.prefix("cannot find Swift ABI baseline"))
        }
    }
    @Test(.requireSDKs(.iOS))
    func swiftABICheckerDriver() async throws {
        let fs = PseudoFS()
        let tmp = try fs.createTemporaryDirectory(parent: fs.realpath(Path.root.join("tmp")))
        try fs.write(Path("\(tmp.str)/arm64-apple-ios.abi.json"), contents: "[]")
        try fs.write(Path("\(tmp.str)/arm64e-apple-ios.abi.json"), contents: "[]")
        let swiftCompilerPath = try await self.swiftCompilerPath
        let testProject = try await TestProject(
            "aProject",
            sourceRoot: Path("/TEST"),
            groupTree: TestGroup(
                "SomeFiles", path: "Sources",
                children: [
                    TestFile("Fwk.swift"),
                ]),
            buildConfigurations: [
                TestBuildConfiguration("Debug", buildSettings: [
                    "ARCHS": "arm64 arm64e",
                    "SDKROOT": "iphoneos",
                    "PRODUCT_NAME": "$(TARGET_NAME)",
                    "RUN_SWIFT_ABI_CHECKER_TOOL_DRIVER": "YES",
                    "SWIFT_EXEC": swiftCompilerPath.str,
                    "SWIFT_VERSION": swiftVersion,
                    "CODE_SIGNING_ALLOWED": "NO",
                    "BUILD_LIBRARY_FOR_DISTRIBUTION": "YES",
                    "SWIFT_ABI_CHECKER_BASELINE_DIR": tmp.str,
                    "TAPI_EXEC": tapiToolPath.str,
                ])],
            targets: [
                TestStandardTarget(
                    "Fwk",
                    type: .framework,
                    buildPhases: [
                        TestSourcesBuildPhase(["Fwk.swift"])
                    ]),
            ])
        let tester = try await TaskConstructionTester(getCore(), testProject)
        // Check the `Debug` build.
        await tester.checkBuild(BuildParameters(action: .build, configuration: "Debug"), runDestination: .iOS, fs: fs) { results in
            results.checkNoDiagnostics()
            results.checkTasks(.matchRuleType("SwiftDriver Compilation")) { tasks in
                #expect(tasks.count > 0)
                for task in tasks {
                    task.checkCommandLineContains([swiftCompilerPath.str,
                                                   "-digester-mode", "abi",
                                                   "-compare-to-baseline-path"
                                                  ])
                }
            }
        }
    }
}
