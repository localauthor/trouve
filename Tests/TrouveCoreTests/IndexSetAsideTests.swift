import Foundation
import Testing
@testable import TrouveCore

/// An index is set aside (and a new one made) only when SQLite says the file is damaged, and
/// a damaged index set aside before is kept.
struct IndexSetAsideTests {
    let folder: URL
    var index: URL { folder.appendingPathComponent("index.sqlite") }

    init() throws {
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("trouve-aside-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private func exists(_ name: String) -> Bool {
        FileManager.default.fileExists(atPath: folder.appendingPathComponent(name).path)
    }

    private func writeGarbage() throws {
        try Data(repeating: 0x42, count: 8192).write(to: index)
    }

    @Test func aDamagedIndexIsSetAsideAndEarlierOnesKept() throws {
        try writeGarbage()
        let first = try IndexDatabase(fileURL: index)
        first.close()
        #expect(exists("index-damaged.sqlite"))

        // Damaged again: the first copy stays, the second gets a name of its own.
        try writeGarbage()
        let second = try IndexDatabase(fileURL: index)
        second.close()
        #expect(exists("index-damaged.sqlite"))
        #expect(exists("index-damaged 2.sqlite"))
    }

    @Test func notSetAsideWhenAskedNotTo() throws {
        try writeGarbage()
        #expect(throws: (any Error).self) { try IndexDatabase(fileURL: index, setAsideIfDamaged: false) }
        #expect(try Data(contentsOf: index) == Data(repeating: 0x42, count: 8192))
        #expect(!exists("index-damaged.sqlite"))
    }

    @Test func otherErrorsLeaveTheFileAlone() throws {
        // A folder where the index should be: SQLite can't open it, but it isn't damaged.
        try FileManager.default.createDirectory(at: index, withIntermediateDirectories: false)
        #expect(throws: (any Error).self) { try IndexDatabase(fileURL: index) }
        var isFolder: ObjCBool = false
        #expect(FileManager.default.fileExists(atPath: index.path, isDirectory: &isFolder) && isFolder.boolValue)
        #expect(!exists("index-damaged.sqlite"))
    }
}
