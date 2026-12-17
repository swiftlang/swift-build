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
import SWBTestSupport
import SWBCore
@_spi(Testing) import SWBUtil

@Suite
fileprivate struct CompilationCachingTaskConstructionTests: CoreBasedTests {
    @Test(.requireSDKs(.macOS, comment: "Caching requires explicit modules, which requires libclang and is only available on macOS"))
    func settingRemoteCacheSupportedLanguages() async throws {
        let testProject = try await TestProject(
            "aProject",
            groupTree: TestGroup(
                "SomeFiles",
                children: [
                    TestFile("SourceFile.m"),
                    TestFile("Another.swift"),
                ]),
            buildConfigurations: [
                TestBuildConfiguration("Debug", buildSettings: [
                    "PRODUCT_NAME": "$(TARGET_NAME)",
                    "CC": clangCompilerPath.str,
                    "SWIFT_EXEC": swiftCompilerPath.str,
                    "SWIFT_VERSION": swiftVersion,
                    "CLANG_ENABLE_MODULES": "YES",
                    "SWIFT_ENABLE_EXPLICIT_MODULES": "YES",
                    "CLANG_ENABLE_COMPILE_CACHE": "YES",
                    "SWIFT_ENABLE_COMPILE_CACHE": "YES",
                    "COMPILATION_CACHE_ENABLE_PLUGIN": "YES",
                    "COMPILATION_CACHE_REMOTE_SERVICE_PATH": "/tmp/cc",
                ]),
            ],
            targets: [
                TestStandardTarget(
                    "Tool",
                    type: .commandLineTool,
                    buildConfigurations: [TestBuildConfiguration("Debug")],
                    buildPhases: [TestSourcesBuildPhase(["SourceFile.m", "Another.swift"])],
                    dependencies: [
                        "ToolRemoteObjC",
                        "ToolRemoteSwift",
                        "ToolRemoteBoth",
                    ]
                ),
                TestStandardTarget(
                    "ToolRemoteObjC",
                    type: .commandLineTool,
                    buildConfigurations: [
                        TestBuildConfiguration("Debug", buildSettings: [
                            "COMPILATION_CACHE_REMOTE_SUPPORTED_LANGUAGES": "objective-c",
                        ])
                    ],
                    buildPhases: [TestSourcesBuildPhase(["SourceFile.m", "Another.swift"])]
                ),
                TestStandardTarget(
                    "ToolRemoteSwift",
                    type: .commandLineTool,
                    buildConfigurations: [
                        TestBuildConfiguration("Debug", buildSettings: [
                            "COMPILATION_CACHE_REMOTE_SUPPORTED_LANGUAGES": "swift",
                        ])
                    ],
                    buildPhases: [TestSourcesBuildPhase(["SourceFile.m", "Another.swift"])]
                ),
                TestStandardTarget(
                    "ToolRemoteBoth",
                    type: .commandLineTool,
                    buildConfigurations: [
                        TestBuildConfiguration("Debug", buildSettings: [
                            "COMPILATION_CACHE_REMOTE_SUPPORTED_LANGUAGES": "swift objective-c",
                        ])
                    ],
                    buildPhases: [TestSourcesBuildPhase(["SourceFile.m", "Another.swift"])]
                ),
            ])
        let testWorkspace = TestWorkspace("aWorkspace", projects: [testProject])
        let tester = try await TaskConstructionTester(getCore(), testWorkspace)

        try await tester.checkBuild(runDestination: .macOS) { results in
            try results.checkTarget("Tool") { target in
                try results.checkTask(.matchTarget(target), .matchRuleType("CompileC")) { task in
                    let casOpts = try #require((task.execTask.payload as? ClangTaskPayload)?.explicitModulesPayload?.casOptions)
                    #expect(casOpts.remoteServicePath == Path("/tmp/cc"))
                }
                try results.checkTask(.matchTarget(target), .matchRuleType("SwiftDriver Compilation")) { task in
                    let casOpts = try #require((task.execTask.payload as? SwiftTaskPayload)?.driverPayload?.casOptions)
                    #expect(casOpts.remoteServicePath == Path("/tmp/cc"))
                }
            }

            try results.checkTarget("ToolRemoteObjC") { target in
                try results.checkTask(.matchTarget(target), .matchRuleType("CompileC")) { task in
                    let casOpts = try #require((task.execTask.payload as? ClangTaskPayload)?.explicitModulesPayload?.casOptions)
                    #expect(casOpts.remoteServicePath == Path("/tmp/cc"))
                }
                try results.checkTask(.matchTarget(target), .matchRuleType("SwiftDriver Compilation")) { task in
                    let casOpts = try #require((task.execTask.payload as? SwiftTaskPayload)?.driverPayload?.casOptions)
                    #expect(casOpts.remoteServicePath == nil)
                }
            }

            try results.checkTarget("ToolRemoteSwift") { target in
                try results.checkTask(.matchTarget(target), .matchRuleType("CompileC")) { task in
                    let casOpts = try #require((task.execTask.payload as? ClangTaskPayload)?.explicitModulesPayload?.casOptions)
                    #expect(casOpts.remoteServicePath == nil)
                }
                try results.checkTask(.matchTarget(target), .matchRuleType("SwiftDriver Compilation")) { task in
                    let casOpts = try #require((task.execTask.payload as? SwiftTaskPayload)?.driverPayload?.casOptions)
                    #expect(casOpts.remoteServicePath == Path("/tmp/cc"))
                }
            }

            try results.checkTarget("ToolRemoteBoth") { target in
                try results.checkTask(.matchTarget(target), .matchRuleType("CompileC")) { task in
                    let casOpts = try #require((task.execTask.payload as? ClangTaskPayload)?.explicitModulesPayload?.casOptions)
                    #expect(casOpts.remoteServicePath == Path("/tmp/cc"))
                }
                try results.checkTask(.matchTarget(target), .matchRuleType("SwiftDriver Compilation")) { task in
                    let casOpts = try #require((task.execTask.payload as? SwiftTaskPayload)?.driverPayload?.casOptions)
                    #expect(casOpts.remoteServicePath == Path("/tmp/cc"))
                }
            }
        }
    }

    @Test(.requireSDKs(.macOS, comment: "Caching requires explicit modules, which requires libclang and is only available on macOS"))
    func casConfigFileContainsRemoteServiceAsPluginOption() async throws {
        let testProject = try await TestProject(
            "aProject",
            groupTree: TestGroup(
                "SomeFiles",
                children: [
                    TestFile("SourceFile.m"),
                ]),
            buildConfigurations: [
                TestBuildConfiguration("Debug", buildSettings: [
                    "PRODUCT_NAME": "$(TARGET_NAME)",
                    "CC": clangCompilerPath.str,
                    "CLANG_ENABLE_MODULES": "YES",
                    "CLANG_ENABLE_COMPILE_CACHE": "YES",
                    "COMPILATION_CACHE_ENABLE_PLUGIN": "YES",
                    "COMPILATION_CACHE_REMOTE_SERVICE_PATH": "/tmp/cc",
                ]),
            ],
            targets: [
                TestStandardTarget(
                    "Tool",
                    type: .commandLineTool,
                    buildConfigurations: [TestBuildConfiguration("Debug")],
                    buildPhases: [TestSourcesBuildPhase(["SourceFile.m"])]
                ),
            ])
        let testWorkspace = TestWorkspace("aWorkspace", projects: [testProject])
        let tester = try await TaskConstructionTester(getCore(), testWorkspace)

        await tester.checkBuild(runDestination: .macOS) { results in
            // The `.cas-config` file should carry the remote service path as a
            // plugin option so external tools (e.g. dsymutil, lldb) can connect
            // to the same remote cache.
            results.checkWriteAuxiliaryFileTask(.matchRuleType("WriteCASConfig")) { _, contents in
                #expect(contents.asString.contains(#""remote-service-path":"/tmp/cc""#))
            }
        }
    }

    @Test(.requireSDKs(.macOS, comment: "Caching requires explicit modules, which requires libclang and is only available on macOS"))
    func casConfigFileWithoutRemoteService() async throws {
        let testProject = try await TestProject(
            "aProject",
            groupTree: TestGroup(
                "SomeFiles",
                children: [
                    TestFile("SourceFile.m"),
                ]),
            buildConfigurations: [
                TestBuildConfiguration("Debug", buildSettings: [
                    "PRODUCT_NAME": "$(TARGET_NAME)",
                    "CC": clangCompilerPath.str,
                    "CLANG_ENABLE_MODULES": "YES",
                    "CLANG_ENABLE_COMPILE_CACHE": "YES",
                    "COMPILATION_CACHE_ENABLE_PLUGIN": "YES",
                ]),
            ],
            targets: [
                TestStandardTarget(
                    "Tool",
                    type: .commandLineTool,
                    buildConfigurations: [TestBuildConfiguration("Debug")],
                    buildPhases: [TestSourcesBuildPhase(["SourceFile.m"])]
                ),
            ])
        let testWorkspace = TestWorkspace("aWorkspace", projects: [testProject])
        let tester = try await TaskConstructionTester(getCore(), testWorkspace)

        await tester.checkBuild(runDestination: .macOS) { results in
            // With no remote service configured, `PluginOptions` should be empty.
            results.checkWriteAuxiliaryFileTask(.matchRuleType("WriteCASConfig")) { _, contents in
                #expect(contents.asString.contains(#""PluginOptions":[]"#))
                #expect(!contents.asString.contains("remote-service-path"))
            }
        }
    }

    @Test(.requireSDKs(.macOS, comment: "Caching requires explicit modules, which requires libclang and is only available on macOS"))
    func remoteServiceWithoutPluginEmitsWarning() async throws {
        let testProject = try await TestProject(
            "aProject",
            groupTree: TestGroup(
                "SomeFiles",
                children: [
                    TestFile("SourceFile.m"),
                ]),
            buildConfigurations: [
                TestBuildConfiguration("Debug", buildSettings: [
                    "PRODUCT_NAME": "$(TARGET_NAME)",
                    "CC": clangCompilerPath.str,
                    "CLANG_ENABLE_MODULES": "YES",
                    "CLANG_ENABLE_COMPILE_CACHE": "YES",
                    // Remote service is set but the plugin is not enabled.
                    "COMPILATION_CACHE_REMOTE_SERVICE_PATH": "/tmp/cc",
                ]),
            ],
            targets: [
                TestStandardTarget(
                    "Tool",
                    type: .commandLineTool,
                    buildConfigurations: [TestBuildConfiguration("Debug")],
                    buildPhases: [TestSourcesBuildPhase(["SourceFile.m"])]
                ),
            ])
        let testWorkspace = TestWorkspace("aWorkspace", projects: [testProject])
        let tester = try await TaskConstructionTester(getCore(), testWorkspace)

        await tester.checkBuild(runDestination: .macOS) { results in
            results.checkWarning(.contains("COMPILATION_CACHE_REMOTE_SERVICE_PATH is set but COMPILATION_CACHE_ENABLE_PLUGIN is not enabled"))
        }
    }

    @Test(.requireSDKs(.host))
    func imageFormatMCCASSupport() async throws {
        let core = try await getCore()
        let testProject = try await TestProject(
            "aProject",
            groupTree: TestGroup(
                "SomeFiles",
                children: [
                    TestFile("SourceFile.c"),
                ]),
            buildConfigurations: [
                TestBuildConfiguration("Debug", buildSettings: [
                    "PRODUCT_NAME": "$(TARGET_NAME)",
                    "CC": clangCompilerPath.str,
                    "CLANG_ENABLE_MODULES": "YES",
                    "CLANG_ENABLE_COMPILE_CACHE": "YES",
                    "CLANG_CACHE_FINE_GRAINED_OUTPUTS": "YES",
                ]),
            ],
            targets: [
                TestStandardTarget(
                    "Tool",
                    type: .commandLineTool,
                    buildConfigurations: [TestBuildConfiguration("Debug")],
                    buildPhases: [TestSourcesBuildPhase(["SourceFile.c"])]
                ),
            ])
        let testWorkspace = TestWorkspace("aWorkspace", projects: [testProject])
        let tester = try TaskConstructionTester(core, testWorkspace)

        await tester.checkBuild(runDestination: .host) { results in
            results.checkTarget("Tool") { target in
                results.checkTask(.matchTarget(target), .matchRuleType("CompileC")) { task in
                    if core.hostOperatingSystem == .macOS {
                        task.checkCommandLineContainsUninterrupted(["-Xclang", "-fcas-backend"])
                    } else {
                        task.checkCommandLineDoesNotContain("-fcas-backend")
                    }
                }
            }
        }
    }

    @Test(.skipHostOS(.windows, "Windows platform has no CAS support yet"), .requireSDKs(.host), .requireDependencyScannerPlusCaching, .requireXcode26(), .requireClangFeatures(.depscanPrefixMap))
    func clangPrefixMappingImposedOnPackageDependencies() async throws {
        let commonBuildSettings: [String: String] = try await [
            "SDKROOT": "auto",
            "SDK_VARIANT": "auto",
            "SUPPORTED_PLATFORMS": "$(AVAILABLE_PLATFORMS)",
            "PRODUCT_NAME": "$(TARGET_NAME)",
            "CODE_SIGNING_ALLOWED": "NO",
            "CC": clangCompilerPath.str,
            "LIBTOOL": libtoolPath.str,
            "CLANG_USE_RESPONSE_FILE": "NO",
        ]

        let package = TestPackageProject(
            "aPackage",
            groupTree: TestGroup("Sources", children: [TestFile("foo.c")]),
            buildConfigurations: [TestBuildConfiguration("Debug", buildSettings: commonBuildSettings)],
            targets: [
                TestPackageProductTarget(
                    "FooProduct",
                    frameworksBuildPhase: TestFrameworksBuildPhase([TestBuildFile(.target("Foo"))]),
                    dependencies: ["Foo"]),
                TestStandardTarget(
                    "Foo",
                    type: .staticLibrary,
                    buildConfigurations: [TestBuildConfiguration("Debug", buildSettings: ["PRODUCT_NAME": "Foo"])],
                    buildPhases: [TestSourcesBuildPhase(["foo.c"])])])

        let project = TestProject(
            "aProject",
            groupTree: TestGroup("Sources", children: [TestFile("lib.c")]),
            buildConfigurations: [TestBuildConfiguration("Debug", buildSettings: commonBuildSettings.addingContents(of: [
                "CLANG_ENABLE_COMPILE_CACHE": "YES",
                "CLANG_ENABLE_PREFIX_MAPPING": "YES",
                "COMPILATION_CACHE_CAS_PATH": Path.root.join("tmp/CompilationCache").str]))],
            targets: [
                TestStandardTarget(
                    "Lib",
                    type: .dynamicLibrary,
                    buildPhases: [
                        TestSourcesBuildPhase(["lib.c"]),
                        TestFrameworksBuildPhase([TestBuildFile(.target("FooProduct"))])],
                    dependencies: ["FooProduct"])])

        let testWorkspace = TestWorkspace("aWorkspace", projects: [project, package])
        let tester = try await TaskConstructionTester(getCore(), testWorkspace)

        await tester.checkBuild(runDestination: .host) { results in
            for targetName in ["Lib", "Foo"] {
                results.checkTarget(targetName) { target in
                    results.checkTask(.matchTarget(target), .matchRuleType("CompileC")) { task in
                        task.checkCommandLineContains(["-fdepscan-prefix-map-sdk=/^sdk"])
                    }
                }
            }
            results.checkNoDiagnostics()
        }
    }

    @Test(.requireSDKs(.macOS), .skipIfEnvironmentVariableSet(key: .externalToolchainsDir))
    func swiftCASSandboxEscapesExternalToolchainDir() async throws {
        try await withTemporaryDirectory { tmpDirPath in
            let fs = localFS
            let toolchainsDir = tmpDirPath.join("Toolchains")
            let extraToolchainPath = toolchainsDir.join("Extra.xctoolchain")
            try fs.createDirectory(extraToolchainPath, recursive: true)
            try await fs.writePlist(extraToolchainPath.join("ToolchainInfo.plist"), [
                "CFBundleIdentifier": "com.example.ExtraToolchain",
            ])

            let core = try await Self.makeCore(environment: [EnvironmentKey.externalToolchainsDir.rawValue: toolchainsDir.str])
            let developerDir = core.developerPath.path
            let defaultToolchain = try #require(core.toolchainRegistry.defaultToolchain)
            #expect(developerDir.isAncestor(of: defaultToolchain.path))
            #expect(!developerDir.isAncestorOrEqual(of: extraToolchainPath))

            let testProject = try await TestProject(
                "aProject",
                groupTree: TestGroup(
                    "SomeFiles",
                    children: [
                        TestFile("main.swift"),
                    ]),
                buildConfigurations: [
                    TestBuildConfiguration("Debug", buildSettings: [
                        "PRODUCT_NAME": "$(TARGET_NAME)",
                        "SWIFT_EXEC": swiftCompilerPath.str,
                        "SWIFT_VERSION": swiftVersion,
                        "SWIFT_ENABLE_EXPLICIT_MODULES": "YES",
                        "SWIFT_ENABLE_COMPILE_CACHE": "YES",
                        "SWIFT_ENABLE_CAS_SANDBOX": "YES",
                        "COMPILATION_CACHE_CAS_PATH": tmpDirPath.join("CompilationCache").str,
                    ]),
                ],
                targets: [
                    TestStandardTarget(
                        "Tool",
                        type: .commandLineTool,
                        buildConfigurations: [TestBuildConfiguration("Debug")],
                        buildPhases: [TestSourcesBuildPhase(["main.swift"])]
                    ),
                ])
            let testWorkspace = TestWorkspace("aWorkspace", projects: [testProject])
            let tester = try TaskConstructionTester(core, testWorkspace)

            func casFSEscapedPaths(in task: any PlannedTask) -> [String] {
                let args = Array(task.commandLineAsStrings)
                return zip(args, args.dropFirst()).filter { $0.0 == "-cas-fs-escape" }.map(\.1)
            }

            // Default toolchain under DEVELOPER_DIR should not emit a duplicate -cas-fs-escape.
            await tester.checkBuild(runDestination: .macOS) { results in
                results.checkTarget("Tool") { target in
                    results.checkTask(.matchTarget(target), .matchRuleType("SwiftDriver Compilation")) { task in
                        task.checkCommandLineContainsUninterrupted(["-cas-fs-escape", developerDir.str])
                        #expect(!casFSEscapedPaths(in: task).contains(defaultToolchain.path.str))
                    }
                }
                results.checkNoDiagnostics()
            }

            // A toolchain outside DEVELOPER_DIR selected via TOOLCHAINS must be escaped.
            let customToolchainParams = BuildParameters(configuration: "Debug", overrides: ["TOOLCHAINS": "com.example.ExtraToolchain"])
            await tester.checkBuild(customToolchainParams, runDestination: .macOS) { results in
                results.checkTarget("Tool") { target in
                    results.checkTask(.matchTarget(target), .matchRuleType("SwiftDriver Compilation")) { task in
                        task.checkCommandLineContainsUninterrupted(["-cas-fs-escape", developerDir.str])
                        task.checkCommandLineContainsUninterrupted(["-cas-fs-escape", extraToolchainPath.str])
                        #expect(!casFSEscapedPaths(in: task).contains(defaultToolchain.path.str))
                    }
                }
                results.checkNoDiagnostics()
            }
        }
    }
}
