// swift-tools-version:6.4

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

import PackageDescription

let package = Package(
    name: "buildbench",
    platforms: [
        .macOS(.v27),
    ],
    products: [
        .executable(name: "buildbench", targets: ["buildbench"]),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-argument-parser.git", from: "1.5.0"),
        .package(url: "https://github.com/swiftlang/swift-subprocess.git", from: "1.0.1"),
        .package(url: "https://github.com/apple/swift-system.git", from: "1.7.3"),
    ],
    targets: [
        .executableTarget(
            name: "buildbench",
            dependencies: [
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
                .product(name: "Subprocess", package: "swift-subprocess"),
                // Apple platforms use the System framework; elsewhere Subprocess's FileDescriptor/FilePath come from SystemPackage.
                .product(name: "SystemPackage", package: "swift-system", condition: .when(platforms: [.linux, .windows, .android, .openbsd, .custom("freebsd")])),
            ]
        ),
    ]
)
