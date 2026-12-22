import Foundation
import Testing
@testable import TrouveCore

/// Moving the index and settings from before databases into Databases/Default.trouvedb.
struct DatabaseMigrationTests {
    let support: URL
    var database: DatabaseLocation {
        DatabaseLocation(name: "Default", in: support.appendingPathComponent("Databases"))
    }

    init() throws {
        support = FileManager.default.temporaryDirectory
            .appendingPathComponent("trouve-migration-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
    }

    private func write(_ text: String, _ url: URL) throws {
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    private func read(_ url: URL) -> String? {
        try? String(contentsOf: url, encoding: .utf8)
    }

    private func exists(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path)
    }

    @Test func freshInstallMakesAnEmptyDatabase() throws {
        let outcome = try DatabaseMigration.run(supportFolder: support) { Data("{}".utf8) }
        #expect(outcome == .migrated)
        #expect(read(database.settingsURL) == "{}")
        #expect(!exists(database.indexURL))   // the app makes a new index when it opens it
    }

    @Test func movesTheOldIndexAndWritesSettings() throws {
        for name in ["index.sqlite", "index.sqlite-wal", "index.sqlite-shm", "reading-now.txt"] {
            try write(name, support.appendingPathComponent(name))
        }
        let outcome = try DatabaseMigration.run(supportFolder: support) { Data("settings".utf8) }
        #expect(outcome == .migrated)
        #expect(read(database.settingsURL) == "settings")
        for name in ["index.sqlite", "index.sqlite-wal", "index.sqlite-shm", "reading-now.txt"] {
            #expect(read(database.url.appendingPathComponent(name)) == name)   // moved, unchanged
            #expect(!exists(support.appendingPathComponent(name)))
        }
    }

    @Test func runsOnlyOnce() throws {
        try write("old index", support.appendingPathComponent("index.sqlite"))
        try DatabaseMigration.run(supportFolder: support) { Data("first".utf8) }
        var asked = false
        let outcome = try DatabaseMigration.run(supportFolder: support) { asked = true; return Data("second".utf8) }
        #expect(outcome == .nothingToDo)
        #expect(!asked)
        #expect(read(database.settingsURL) == "first")
    }

    @Test func finishesAHalfDoneMove() throws {
        // Interrupted after settings.json and the -wal file were moved, before index.sqlite.
        try FileManager.default.createDirectory(at: database.url, withIntermediateDirectories: true)
        try write("kept", database.settingsURL)
        try write("wal", database.url.appendingPathComponent("index.sqlite-wal"))
        try write("index", support.appendingPathComponent("index.sqlite"))
        try write("shm", support.appendingPathComponent("index.sqlite-shm"))

        var asked = false
        let outcome = try DatabaseMigration.run(supportFolder: support) { asked = true; return Data() }
        #expect(outcome == .migrated)
        #expect(!asked)                                   // settings.json is never written twice
        #expect(read(database.settingsURL) == "kept")
        #expect(read(database.indexURL) == "index")
        #expect(read(database.url.appendingPathComponent("index.sqlite-shm")) == "shm")
        #expect(read(database.url.appendingPathComponent("index.sqlite-wal")) == "wal")
    }

    @Test func neverMovesOneIndexOverAnother() throws {
        try FileManager.default.createDirectory(at: database.url, withIntermediateDirectories: true)
        try write("settings", database.settingsURL)
        try write("new", database.indexURL)
        try write("old", support.appendingPathComponent("index.sqlite"))   // e.g. made by an older Trouvé
        let outcome = try DatabaseMigration.run(supportFolder: support) { Data() }
        #expect(outcome == .nothingToDo)
        #expect(read(database.indexURL) == "new")
        #expect(read(support.appendingPathComponent("index.sqlite")) == "old")
    }

    @Test func trouveSearchFindsTheIndexBeforeAndAfter() throws {
        let old = support.appendingPathComponent("index.sqlite")
        #expect(DatabaseLocation.indexForSearch(supportFolder: support) == old)
        try write("index", old)
        try DatabaseMigration.run(supportFolder: support) { Data() }
        #expect(DatabaseLocation.indexForSearch(supportFolder: support).path == database.indexURL.path)
    }
}
