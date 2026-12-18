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

public import SWBUtil

public struct FileContentsInput: Input {
    public let path: Path

    public init(path: Path) {
        self.path = path
    }

    public func ingest(_ context: InputContext) throws -> ByteString {
        try context.fileSystem.read(path)
    }
}

public struct FileExistsInput: Input {
    public let path: Path

    public init(path: Path) {
        self.path = path
    }

    public func ingest(_ context: InputContext) -> Bool {
        context.fileSystem.exists(path)
    }
}
