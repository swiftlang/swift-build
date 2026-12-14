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
import SWBProtocol
import SWBTestSupport
import SWBUtil

import SWBTaskConstruction

@Suite
fileprivate struct BareMetalMachOTaskConstructionTests: CoreBasedTests {
    /// Only a none-macho triple uses the bare-metal Mach-O platform; every other bare-metal triple keeps the generic one.
    @Test(.requireHostOS(.macOS))
    func onlyNoneMachOTriplesUseTheBareMetalMachOPlatform() async throws {
        let core = try await getCore()

        let machO = try core.buildTargetInfo(triple: "armv7em-apple-none-macho")
        #expect(machO.platformName == "none-macho")

        let appleWithoutMachO = try core.buildTargetInfo(triple: "armv7em-apple-none")
        #expect(appleWithoutMachO.platformName == "none")

        let elf = try core.buildTargetInfo(triple: "riscv32-unknown-none-elf")
        #expect(elf.platformName == "none")
    }

    /// The bare-metal Mach-O platform takes the Darwin specs, so Mach-O images get the Darwin compiler and linker behavior
    /// without the generic Unix specs having to know about it.
    @Test(.requireSDKs(.host), .requirePlatform("none-macho"))
    func bareMetalMachOPlatformUsesDarwinSpecs() async throws {
        let swiftCompilerPath = try await self.swiftCompilerPath
        let swiftVersion = try await self.swiftVersion
        let testProject = TestProject(
            "aProject",
            groupTree: TestGroup(
                "SomeFiles", path: "Sources",
                children: [
                    TestFile("SwiftFile.swift"),
                    TestFile("CFile.c"),
                ]),
            targets: [
                TestStandardTarget(
                    "MyTool",
                    type: .commandLineTool,
                    buildConfigurations: [
                        TestBuildConfiguration("Debug",
                                               buildSettings: [
                                                "PRODUCT_NAME": "$(TARGET_NAME)",
                                                "SDKROOT": "none-macho",
                                                "SUPPORTED_PLATFORMS": "$(AVAILABLE_PLATFORMS)",
                                                "ARCHS": "armv7em",
                                                "VALID_ARCHS": "armv7em",
                                                "LLVM_TARGET_TRIPLE_VENDOR": "apple",
                                                "LLVM_TARGET_TRIPLE_SUFFIX": "-macho",
                                                "DEAD_CODE_STRIPPING": "YES",
                                                "ENABLE_TESTABILITY": "YES",
                                                "SWIFT_EXEC": swiftCompilerPath.str,
                                                "SWIFT_VERSION": swiftVersion,
                                               ]),
                    ],
                    buildPhases: [
                        TestSourcesBuildPhase([TestBuildFile("SwiftFile.swift"), TestBuildFile("CFile.c")]),
                    ]),
            ])
        let core = try await getCore()
        let tester = try TaskConstructionTester(core, testProject)

        let destination = RunDestinationInfo(
            platform: "none-macho",
            sdk: "none-macho",
            sdkVariant: nil,
            targetArchitecture: "armv7em",
            supportedArchitectures: ["armv7em"],
            disableOnlyActiveArch: false
        )
        let parameters = BuildParameters(configuration: "Debug", activeRunDestination: destination)

        await tester.checkBuild(parameters, runDestination: nil) { results in
            // swift-autolink-extract only understands ELF objects.
            results.checkNoTask(.matchTargetName("MyTool"), .matchRuleType("SwiftAutolinkExtract"))

            results.checkTask(.matchTargetName("MyTool"), .matchRuleType("CompileC")) { task in
                task.checkCommandLineContains(["-target", "armv7em-apple-none-macho"])
                task.checkCommandLineDoesNotContain("--sysroot")
            }

            results.checkTask(.matchTargetName("MyTool"), .matchRuleType("Ld")) { task in
                task.checkCommandLineDoesNotContain("--gc-sections")
                task.checkCommandLineDoesNotContain("-rdynamic")
            }

            results.checkNoDiagnostics()
        }
    }

    /// The driver plans no ABI descriptor for a none-macho triple, so no task may declare or copy `<Module>.abi.json`
    /// into the library module's `.swiftmodule`; otherwise the build fails copying a file that was never produced.
    @Test(.requireSDKs(.host), .requirePlatform("none-macho"))
    func bareMetalMachOLibraryModuleHasNoABIDescriptor() async throws {
        let swiftCompilerPath = try await self.swiftCompilerPath
        let swiftVersion = try await self.swiftVersion
        let settings: [String: String] = [
            "PRODUCT_NAME": "$(TARGET_NAME)",
            "SDKROOT": "none-macho",
            "SUPPORTED_PLATFORMS": "$(AVAILABLE_PLATFORMS)",
            "ARCHS": "armv7em",
            "VALID_ARCHS": "armv7em",
            "LLVM_TARGET_TRIPLE_VENDOR": "apple",
            "LLVM_TARGET_TRIPLE_SUFFIX": "-macho",
            "DEAD_CODE_STRIPPING": "YES",
            "ENABLE_TESTABILITY": "YES",
            "SWIFT_EXEC": swiftCompilerPath.str,
            "SWIFT_VERSION": swiftVersion,
        ]
        let testProject = TestProject(
            "aProject",
            groupTree: TestGroup(
                "SomeFiles", path: "Sources",
                children: [
                    TestFile("Support.swift"),
                    TestFile("main.swift"),
                ]),
            targets: [
                TestStandardTarget(
                    "Support",
                    type: .swiftPMStaticTarget,
                    buildConfigurations: [TestBuildConfiguration("Debug", buildSettings: settings)],
                    buildPhases: [TestSourcesBuildPhase([TestBuildFile("Support.swift")])],
                    productReferenceName: "$(EXECUTABLE_NAME)"),
                TestStandardTarget(
                    "MyTool",
                    type: .commandLineTool,
                    buildConfigurations: [TestBuildConfiguration("Debug", buildSettings: settings)],
                    buildPhases: [
                        TestSourcesBuildPhase([TestBuildFile("main.swift")]),
                        TestFrameworksBuildPhase([TestBuildFile(.target("Support"))]),
                    ],
                    dependencies: ["Support"]),
            ])
        let core = try await getCore()
        let tester = try TaskConstructionTester(core, testProject)

        let destination = RunDestinationInfo(
            platform: "none-macho",
            sdk: "none-macho",
            sdkVariant: nil,
            targetArchitecture: "armv7em",
            supportedArchitectures: ["armv7em"],
            disableOnlyActiveArch: false
        )
        let parameters = BuildParameters(configuration: "Debug", activeRunDestination: destination)

        await tester.checkBuild(parameters, runDestination: nil, targetName: "MyTool") { results in
            results.checkNoTask(.matchTargetName("Support"), .matchRuleType("Copy"), .matchRuleItemPattern(.suffix(".abi.json")))
            results.checkNoDiagnostics()
        }
    }

    /// Library modules on bare-metal Mach-O are assembled into object libraries instead of being prelinked with
    /// `ld -r`, and the executable's link takes each library's objects through its response file.
    @Test(.requireSDKs(.host), .requirePlatform("none-macho"))
    func bareMetalMachOLibraryModuleIsAnObjectLibrary() async throws {
        let swiftCompilerPath = try await self.swiftCompilerPath
        let swiftVersion = try await self.swiftVersion
        let settings: [String: String] = [
            "PRODUCT_NAME": "$(TARGET_NAME)",
            "SDKROOT": "none-macho",
            "SUPPORTED_PLATFORMS": "$(AVAILABLE_PLATFORMS)",
            "ARCHS": "armv7em",
            "VALID_ARCHS": "armv7em",
            "LLVM_TARGET_TRIPLE_VENDOR": "apple",
            "LLVM_TARGET_TRIPLE_SUFFIX": "-macho",
            "DEAD_CODE_STRIPPING": "YES",
            "ENABLE_TESTABILITY": "YES",
            "SWIFT_EXEC": swiftCompilerPath.str,
            "SWIFT_VERSION": swiftVersion,
        ]
        let testProject = TestProject(
            "aProject",
            groupTree: TestGroup(
                "SomeFiles", path: "Sources",
                children: [
                    TestFile("Support.swift"),
                    TestFile("main.swift"),
                ]),
            targets: [
                TestStandardTarget(
                    "Support",
                    type: .swiftPMStaticTarget,
                    buildConfigurations: [TestBuildConfiguration("Debug", buildSettings: settings)],
                    buildPhases: [TestSourcesBuildPhase([TestBuildFile("Support.swift")])],
                    // The test harness names product references of this type like object files (`Support.o`), which is
                    // right on Apple platforms. SwiftPM names the product `$(EXECUTABLE_NAME)`, which resolves per
                    // platform (an object library, `Support.objlib`, on bare-metal Mach-O), so name it that way here.
                    productReferenceName: "$(EXECUTABLE_NAME)"),
                TestStandardTarget(
                    "MyTool",
                    type: .commandLineTool,
                    buildConfigurations: [TestBuildConfiguration("Debug", buildSettings: settings)],
                    buildPhases: [
                        TestSourcesBuildPhase([TestBuildFile("main.swift")]),
                        TestFrameworksBuildPhase([TestBuildFile(.target("Support"))]),
                    ],
                    dependencies: ["Support"]),
            ])
        let core = try await getCore()
        let tester = try TaskConstructionTester(core, testProject)

        let destination = RunDestinationInfo(
            platform: "none-macho",
            sdk: "none-macho",
            sdkVariant: nil,
            targetArchitecture: "armv7em",
            supportedArchitectures: ["armv7em"],
            disableOnlyActiveArch: false
        )
        let parameters = BuildParameters(configuration: "Debug", activeRunDestination: destination)

        await tester.checkBuild(parameters, runDestination: nil, targetName: "MyTool") { results in
            // The library module is assembled into an object library, not prelinked into one object.
            results.checkNoTask(.matchTargetName("Support"), .matchRuleType("Ld"))
            results.checkTask(.matchTargetName("Support"), .matchRuleType("AssembleObjectLibrary")) { task in
                task.checkCommandLineContains(["builtin-ObjectLibraryAssembler"])
                #expect(task.outputs.contains { $0.path.basename == "Support.objlib" }, "AssembleObjectLibrary outputs: \(task.outputs.map(\.path.str))")
            }

            // The executable's link takes the library's objects through its response file.
            results.checkTask(.matchTargetName("MyTool"), .matchRuleType("Ld")) { task in
                task.checkCommandLineDoesNotContain("-r")
                let objectLibrary = task.inputs.map(\.path).first { $0.basename == "Support.objlib" }
                #expect(objectLibrary != nil, "Ld inputs: \(task.inputs.map(\.path.str))")
                if let objectLibrary {
                    #expect(task.commandLine.map(\.asString).contains("@" + objectLibrary.join("args.resp").str), "Ld command line: \(task.commandLine.map(\.asString))")
                }
            }

            results.checkNoDiagnostics()
        }
    }
}
