import Foundation
import Testing
@testable import TrouveCore

@Suite struct FileNameTests {
    /// A folder of its own for one test, removed afterwards.
    private func inFolder(_ test: (URL) throws -> Void) throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try test(folder)
    }

    private func names(in folder: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
    }

    @Test func changesCapitals() throws {
        try inFolder { folder in
            let old = folder.appendingPathComponent("notes.txt")
            let new = folder.appendingPathComponent("Notes.txt")
            try "x".write(to: old, atomically: true, encoding: .utf8)
            try FileName.move(old, to: new)
            #expect(try names(in: folder) == ["Notes.txt"])
            #expect(!FileName.isRecapitalized(new.path))
            // The disk may still find the file by its old spelling, which is gone all the same.
            if FileManager.default.fileExists(atPath: old.path) {
                #expect(FileName.isRecapitalized(old.path))
            }
        }
    }

    @Test func neverReplacesAnotherFile() throws {
        try inFolder { folder in
            let a = folder.appendingPathComponent("a.txt")
            let b = folder.appendingPathComponent("b.txt")
            try "a".write(to: a, atomically: true, encoding: .utf8)
            try "b".write(to: b, atomically: true, encoding: .utf8)
            #expect(throws: (any Error).self) { try FileName.move(a, to: b) }
            #expect(try String(contentsOf: b, encoding: .utf8) == "b")
            #expect(try names(in: folder) == ["a.txt", "b.txt"])
        }
    }
}
