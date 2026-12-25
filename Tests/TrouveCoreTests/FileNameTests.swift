import XCTest
@testable import TrouveCore

final class FileNameTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: folder)
    }

    private func file(_ name: String, _ text: String = "") throws -> URL {
        let url = folder.appendingPathComponent(name)
        try text.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    private func names() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
    }

    func testChangesCapitals() throws {
        let old = try file("notes.txt")
        try FileName.move(old, to: folder.appendingPathComponent("Notes.txt"))
        XCTAssertEqual(try names(), ["Notes.txt"])
        // The old spelling is gone, though the disk may still find the file by it.
        XCTAssertFalse(FileName.isRecapitalized(folder.appendingPathComponent("Notes.txt").path))
        if FileManager.default.fileExists(atPath: old.path) {
            XCTAssertTrue(FileName.isRecapitalized(old.path))
        }
    }

    func testRenames() throws {
        try FileName.move(try file("a.txt"), to: folder.appendingPathComponent("b.txt"))
        XCTAssertEqual(try names(), ["b.txt"])
    }

    func testNeverReplacesAnotherFile() throws {
        let a = try file("a.txt", "a")
        let b = try file("b.txt", "b")
        XCTAssertThrowsError(try FileName.move(a, to: b))
        XCTAssertEqual(try String(contentsOf: b, encoding: .utf8), "b")
        XCTAssertEqual(try names(), ["a.txt", "b.txt"])
    }
}
