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

import Foundation
import Testing
import SWBTestSupport
import SWBUtil

@Suite fileprivate struct ResponseFileTests {
    @Test(arguments: ResponseFileFormat.allCases)
    func responseFileRoundTripping(format: ResponseFileFormat) throws {
        try assertRoundTrip(args: ["foo", "bar"], format: format)
        try assertRoundTrip(args: ["foo bar"], format: format)
        try assertRoundTrip(args: ["foo bar", "baz"], format: format)
        try assertRoundTrip(args: ["/this/is/a/path", "-bar"], format: format)

        try assertRoundTrip(args: [#"'"#], format: format)
        try assertRoundTrip(args: [#"""#], format: format)
        try assertRoundTrip(args: [#" a b '"#], format: format)
        try assertRoundTrip(args: [#"' a b "#], format: format)
        try assertRoundTrip(args: [#"start foo "bar baz's slash\" end"#], format: format)
    }

    @Test
    func responseFileContentUnix() throws {
        try assertContents(args: ["foo", "bar"], "foo bar", format: .unixShellQuotedSpaceSeparated)
        try assertContents(args: ["foo bar"], "'foo bar'", format: .unixShellQuotedSpaceSeparated)
        try assertContents(args: ["foo bar", "baz"], "'foo bar' baz", format: .unixShellQuotedSpaceSeparated)
        try assertContents(args: ["/this/is/a/path", "-bar"], "/this/is/a/path -bar", format: .unixShellQuotedSpaceSeparated)

        try assertContents(args: [#"'"#], #"\'"#, format: .unixShellQuotedSpaceSeparated)
        try assertContents(args: [#"""#], #"'"'"#, format: .unixShellQuotedSpaceSeparated)
        try assertContents(args: [#" a b '"#], #"' a b '\'"#, format: .unixShellQuotedSpaceSeparated)
        try assertContents(args: [#"' a b "#], #"\'' a b '"#, format: .unixShellQuotedSpaceSeparated)
        try assertContents(args: [#"start foo "bar baz's slash\" end"#], #"'start foo "bar baz'\''s slash\" end'"#, format: .unixShellQuotedSpaceSeparated)
    }

    @Test
    func responseFileContentWindows() throws {
        try assertContents(args: ["foo", "bar"], "foo\r\nbar\r\n", format: .windowsShellQuotedNewlineSeparated)
        try assertContents(args: ["foo bar"], "\"foo bar\"\r\n", format: .windowsShellQuotedNewlineSeparated)
        try assertContents(args: ["foo bar", "baz"], "\"foo bar\"\r\nbaz\r\n", format: .windowsShellQuotedNewlineSeparated)
        try assertContents(args: ["/this/is/a/path", "-bar"], "/this/is/a/path\r\n-bar\r\n", format: .windowsShellQuotedNewlineSeparated)
    }

    @Test
    func responseFileExpansion() throws {
        try withTemporaryDirectory { tmpDir in
            try localFS.write(tmpDir.join("a.resp"), contents: "-foo -bar -baz")
            try localFS.write(tmpDir.join("b.resp"), contents: "-b @a.resp")
            try localFS.write(tmpDir.join("c.resp"), contents: "-foo @c.resp")
            try localFS.write(tmpDir.join("d.resp"), contents: """
            // comment
            -foo -bar -baz
            // comment two
            -path '/path/with space' @b.resp
            """)
            try #expect(ResponseFiles.expandResponseFiles(["-first", "@a.resp", "-last"], fileSystem: localFS, relativeTo: tmpDir, format: .unixShellQuotedSpaceSeparated) == ["-first", "-foo", "-bar", "-baz", "-last"])
            try #expect(ResponseFiles.expandResponseFiles(["-first", "@b.resp", "-last"], fileSystem: localFS, relativeTo: tmpDir, format: .unixShellQuotedSpaceSeparated) == ["-first", "-b", "-foo", "-bar", "-baz", "-last"])
            #expect(throws: (any Error).self) {
                try ResponseFiles.expandResponseFiles(["-first", "@c.resp", "-last"], fileSystem: localFS, relativeTo: tmpDir, format: .unixShellQuotedSpaceSeparated)
            }
            try #expect(ResponseFiles.expandResponseFiles(["-first", "@d.resp", "-last"], fileSystem: localFS, relativeTo: tmpDir, format: .unixShellQuotedSpaceSeparated) == ["-first", "-foo", "-bar", "-baz", "-path", "/path/with space", "-b", "-foo", "-bar", "-baz", "-last"])
        }
    }

    @Test(arguments: ResponseFileFormat.allCases)
    func responseFileExpansionReusesNormalizedPaths(format: ResponseFileFormat) throws {
        try withTemporaryDirectory { tmpDir in
            try localFS.createDirectory(tmpDir.join("sub"))
            try localFS.write(tmpDir.join("a.resp"), contents: ByteString(encodingAsUTF8: ResponseFiles.responseFileContents(args: ["-foo", "-bar"], format: format)))

            for arguments in [
                ["@./a.resp", "@a.resp"],
                ["@sub/../a.resp", "@a.resp"],
                ["@./a.resp", "@./a.resp"],
                ["@a.resp", "@./a.resp", "@a.resp"],
            ] {
                let expanded = try ResponseFiles.expandResponseFiles(arguments, fileSystem: localFS, relativeTo: tmpDir, format: format)
                #expect(expanded == arguments.flatMap { _ in ["-foo", "-bar"] })
            }
        }
    }

    @Test(arguments: ResponseFileFormat.allCases)
    func responseFileExpansionReusesNestedNormalizedPaths(format: ResponseFileFormat) throws {
        try withTemporaryDirectory { tmpDir in
            for (name, arguments) in [
                ("a.resp", ["-a", "@./shared.resp"]),
                ("b.resp", ["-b", "@shared.resp"]),
                ("shared.resp", ["-shared"]),
            ] {
                try localFS.write(tmpDir.join(name), contents: ByteString(encodingAsUTF8: ResponseFiles.responseFileContents(args: arguments, format: format)))
            }

            let expanded = try ResponseFiles.expandResponseFiles(["@a.resp", "@b.resp"], fileSystem: localFS, relativeTo: tmpDir, format: format)
            #expect(expanded == ["-a", "-shared", "-b", "-shared"])
        }
    }

    @Test(arguments: ResponseFileFormat.allCases)
    func responseFileExpansionRejectsNormalizedCycles(format: ResponseFileFormat) throws {
        try withTemporaryDirectory { tmpDir in
            try localFS.write(tmpDir.join("a.resp"), contents: ByteString(encodingAsUTF8: ResponseFiles.responseFileContents(args: ["@./b.resp"], format: format)))
            try localFS.write(tmpDir.join("b.resp"), contents: ByteString(encodingAsUTF8: ResponseFiles.responseFileContents(args: ["@./a.resp"], format: format)))

            #expect(throws: StubError.error("Attempted to recursively expand '\(tmpDir.join("./a.resp").str)'")) {
                try ResponseFiles.expandResponseFiles(["@a.resp"], fileSystem: localFS, relativeTo: tmpDir, format: format)
            }
        }
    }

    private func assertRoundTrip(args: [String], format: ResponseFileFormat, sourceLocation: SourceLocation = #_sourceLocation) throws {
        let actualContents = ResponseFiles.responseFileContents(args: args, format: format)

        let fs = PseudoFS()
        try fs.write(Path.root.join("a.resp"), contents: ByteString(encodingAsUTF8: actualContents))
        try #expect(ResponseFiles.expandResponseFiles(["@a.resp"], fileSystem: fs, relativeTo: .root, format: format) == args, sourceLocation: sourceLocation)
    }

    private func assertContents(args: [String], _ contents: String, format: ResponseFileFormat, sourceLocation: SourceLocation = #_sourceLocation) throws {
        let actualContents = ResponseFiles.responseFileContents(args: args, format: format)
        #expect(actualContents == contents, sourceLocation: sourceLocation)
    }
}
