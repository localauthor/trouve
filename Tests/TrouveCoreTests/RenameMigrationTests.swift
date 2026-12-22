import Foundation
import Testing
@testable import TrouveCore

/// Carrying over what the app kept when it was called Trouver.
struct RenameMigrationTests {
    let support: URL

    init() throws {
        support = FileManager.default.temporaryDirectory
            .appendingPathComponent("trouve-rename-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
    }

    private var old: URL { support.appendingPathComponent("Trouver", isDirectory: true) }
    private var new: URL { support.appendingPathComponent("Trouve", isDirectory: true) }

    private func write(_ text: String, _ path: String) throws {
        let url = support.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    private func read(_ path: String) -> String? {
        try? String(contentsOf: support.appendingPathComponent(path), encoding: .utf8)
    }

    private func makeOldData() throws {
        try write("index", "Trouver/Databases/Default.trouverdb/index.sqlite")
        try write("wal", "Trouver/Databases/Default.trouverdb/index.sqlite-wal")
        try write("teaching", "Trouver/Databases/Teaching.trouverdb/settings.json")
        try write("shelves", "Trouver/shelves.json")
        try write("ebooks", "Trouver/bookorbit-shelf.json")
        try write("copy", "Trouver/Backups/a.pdf")
    }

    @Test func copiesEverythingAndLeavesTheOldFolderAlone() throws {
        try makeOldData()
        try RenameMigration.copyFolder(in: support)

        #expect(read("Trouve/Databases/Default.trouvedb/index.sqlite") == "index")
        #expect(read("Trouve/Databases/Default.trouvedb/index.sqlite-wal") == "wal")
        #expect(read("Trouve/Databases/Teaching.trouvedb/settings.json") == "teaching")
        #expect(read("Trouve/shelves.json") == "shelves")
        #expect(read("Trouve/bookorbit-shelf.json") == "ebooks")
        #expect(read("Trouve/Backups/a.pdf") == "copy")
        #expect(read("Trouver/Databases/Default.trouverdb/index.sqlite") == "index")
        #expect(read("Trouver/shelves.json") == "shelves")
    }

    @Test func copiesOnlyOnce() throws {
        try makeOldData()
        try RenameMigration.copyFolder(in: support)
        try write("newer", "Trouve/shelves.json")
        try RenameMigration.copyFolder(in: support)
        #expect(read("Trouve/shelves.json") == "newer")
    }

    @Test func startsAgainAfterAnInterruptedCopy() throws {
        try makeOldData()
        try write("half", "Trouve.copying/shelves.json")
        try RenameMigration.copyFolder(in: support)
        #expect(read("Trouve/shelves.json") == "shelves")
    }

    @Test func doesNothingWithoutOldData() throws {
        try RenameMigration.copyFolder(in: support)
        #expect(!FileManager.default.fileExists(atPath: new.path))
    }

    @Test func searchReadsTheOldFolderUntilItIsCopied() throws {
        try makeOldData()
        let before = RenameMigration.folderForReading(in: support)
        #expect(before.lastPathComponent == "Trouver")
        let library = DatabaseLibrary(folder: before.appendingPathComponent("Databases"))
        #expect(library.all().map(\.name) == ["Default", "Teaching"])
        #expect(DatabaseLocation.indexForSearch(supportFolder: before).path
            .hasSuffix("Trouver/Databases/Default.trouverdb/index.sqlite"))

        try RenameMigration.copyFolder(in: support)
        let after = RenameMigration.folderForReading(in: support)
        #expect(after.lastPathComponent == "Trouve")
        #expect(DatabaseLocation.indexForSearch(supportFolder: after).path
            .hasSuffix("Trouve/Databases/Default.trouvedb/index.sqlite"))
    }

    @Test func settingsAreCopiedOnceAndNewOnesKept() throws {
        // Fixed names, so test runs don't pile up files in ~/Library/Preferences.
        let oldID = "trouve-tests.settings-old"
        let newID = "trouve-tests.settings-new"
        let defaults = try #require(UserDefaults(suiteName: newID))
        defaults.removePersistentDomain(forName: newID)
        defer {
            defaults.removePersistentDomain(forName: newID)
            defaults.removePersistentDomain(forName: oldID)
        }
        defaults.setPersistentDomain(["recentSearches": ["kafka"], "bookOrbitServer": "old"], forName: oldID)
        defaults.set("mine", forKey: "bookOrbitServer")

        RenameMigration.copySettings(to: defaults, from: oldID)
        #expect(defaults.stringArray(forKey: "recentSearches") == ["kafka"])
        #expect(defaults.string(forKey: "bookOrbitServer") == "mine")

        defaults.removeObject(forKey: "recentSearches")
        RenameMigration.copySettings(to: defaults, from: oldID)
        #expect(defaults.stringArray(forKey: "recentSearches") == nil)
    }

    @Test func keyIsCarriedOverOnce() throws {
        let id = "trouve-tests.key"
        let defaults = try #require(UserDefaults(suiteName: id))
        defaults.removePersistentDomain(forName: id)
        defer { defaults.removePersistentDomain(forName: id) }
        var saved: String?
        func read(old: RenameMigration.Secret) -> String {
            RenameMigration.secret(current: { saved.map { .found($0) } ?? .missing }, old: { old },
                                   save: { saved = $0; return true }, defaults: defaults)
        }
        // Refused: nothing is settled, so it's asked for again.
        #expect(read(old: .unreadable) == "")
        #expect(read(old: .found("key")) == "key")
        #expect(saved == "key")
        // Removed later: it doesn't come back from the old item.
        saved = nil
        #expect(read(old: .found("key")) == "")
    }
}
