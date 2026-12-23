import Foundation
import Testing
@testable import TrouveCore

@Suite struct DropActionTests {
    @Test func heldKeys() {
        #expect(DropAction(option: false, command: false) == .automatic)
        #expect(DropAction(option: true, command: false) == .copy)
        #expect(DropAction(option: false, command: true) == .move)
    }

    @Test func movesOnTheSameDiskAndCopiesFromAnother() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("DropActionTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let here = folder.appendingPathComponent("a.txt")
        try Data().write(to: here)
        let elsewhere = URL(fileURLWithPath: "/dev/null")   // /dev is a disk of its own

        #expect(!DropAction.automatic.copies(here, to: folder))
        #expect(DropAction.automatic.copies(elsewhere, to: folder))
        #expect(DropAction.copy.copies(here, to: folder))
        #expect(!DropAction.move.copies(elsewhere, to: folder))
        // Not known where it is: the original is left alone.
        #expect(DropAction.automatic.copies(folder.appendingPathComponent("missing"), to: folder))
    }
}
