//===----------------------------------------------------------------------===//
//
// This source file is part of the Swift open source project
//
// Copyright (c) 2027 Apple Inc. and the Swift project authors
// Licensed under Apache License v2.0 with Runtime Library Exception
//
// See http://swift.org/LICENSE.txt for license information
// See http://swift.org/CONTRIBUTORS.txt for the list of Swift project authors
//
//===----------------------------------------------------------------------===//

import Foundation
import SWBUtil
@_spi(Testing) import SWBWindowsPlatform
import Testing

@Suite fileprivate struct VSInstallationTests {
    private func installation(_ path: Path, version: String) throws -> VSInstallation {
        struct Instance: Encodable {
            let installationPath: String
            let installationVersion: String
            let packages: [String] = []
        }
        return try JSONDecoder().decode(VSInstallation.self, from: JSONEncoder().encode(Instance(installationPath: path.str, installationVersion: version)))
    }

    private func addMSVC(_ versions: [String], to installation: Path, fs: any FSProxy) throws -> Path {
        let msvcDir = installation.join("VC").join("Tools").join("MSVC")
        try fs.createDirectory(msvcDir, recursive: true)
        for version in versions {
            try fs.createDirectory(msvcDir.join(version))
        }
        return msvcDir
    }

    @Test
    func newestInstallationWithMSVC() throws {
        let fs = PseudoFS()
        let vs2022 = Path.root.join("VS2022"), vs2026 = Path.root.join("VS2026")
        _ = try addMSVC(["14.44.35207"], to: vs2022, fs: fs)
        let msvcDir = try addMSVC(["14.50.35717", "14.52.37025"], to: vs2026, fs: fs)

        let installations = try [installation(vs2022, version: "17.14.38010.16"), installation(vs2026, version: "18.13.12514.329")]
        #expect(try WindowsPlugin.latestMSVCToolsDirectory(installations: installations, fs: fs) == msvcDir.join("14.52.37025"))
    }

    /// SQL Server Management Studio is listed by `vswhere` with a higher version than Visual Studio, but has no C++ tools.
    @Test
    func skipsNewerInstallationsWithoutMSVC() throws {
        let fs = PseudoFS()
        let vs2022 = Path.root.join("VS2022"), ssms = Path.root.join("SSMS"), empty = Path.root.join("Empty")
        let msvcDir = try addMSVC(["14.44.35207"], to: vs2022, fs: fs)
        try fs.createDirectory(ssms)
        _ = try addMSVC([], to: empty, fs: fs)

        let installations = try [
            installation(ssms, version: "22.13.12514.329"),
            installation(empty, version: "18.0.0"),
            installation(vs2022, version: "17.14.38010.16"),
        ]
        #expect(try WindowsPlugin.latestMSVCToolsDirectory(installations: installations, fs: fs) == msvcDir.join("14.44.35207"))
    }

    @Test
    func noInstallationWithMSVC() throws {
        let fs = PseudoFS()
        let ssms = Path.root.join("SSMS")
        try fs.createDirectory(ssms)

        #expect(try WindowsPlugin.latestMSVCToolsDirectory(installations: [], fs: fs) == nil)
        #expect(try WindowsPlugin.latestMSVCToolsDirectory(installations: [installation(ssms, version: "22.13.12514.329")], fs: fs) == nil)
    }
}
