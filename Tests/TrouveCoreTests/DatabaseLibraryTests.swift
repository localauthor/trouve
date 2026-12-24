import Foundation
import Testing
@testable import TrouveCore

/// Listing, making, renaming and deleting databases.
struct DatabaseLibraryTests {
    let library: DatabaseLibrary

    init() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("trouve-library-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        library = DatabaseLibrary(folder: folder)
    }

    /// Deletes for real in tests, instead of filling the Trash.
    private func delete(_ location: DatabaseLocation) throws {
        try library.delete(location) { try FileManager.default.removeItem(at: $0) }
    }

    private func names() -> [String] { library.all().map { library.displayName(of: $0) } }

    @Test func listsMainFirstThenByName() throws {
        _ = try library.create(named: "Teaching")
        _ = try library.create(named: "research")
        _ = try library.create(named: "Default")
        try "not a database".write(to: library.folder.appendingPathComponent("notes.txt"), atomically: true, encoding: .utf8)
        #expect(names() == ["Default", "research", "Teaching"])
    }

    @Test func showsBookOrbitUnlessTurnedOff() throws {
        let made = try library.create(named: "Teaching")
        #expect(made.showsBookOrbit)
        try #"{"showBookOrbit": false}"#.write(to: made.settingsURL, atomically: true, encoding: .utf8)
        #expect(!made.showsBookOrbit)
        try library.rename(made, to: "Classes")   // other settings are kept
        #expect(!made.showsBookOrbit)
    }

    @Test func createWritesTheNameAndNoIndex() throws {
        let made = try library.create(named: "  Test  ")
        #expect(made.name == "Test")
        #expect(library.displayName(of: made) == "Test")
        #expect(!FileManager.default.fileExists(atPath: made.indexURL.path))
    }

    @Test func aFolderWithoutANameShowsItsFolderName() throws {
        let old = library.location(named: "Default")
        try FileManager.default.createDirectory(at: old.url, withIntermediateDirectories: true)
        try "{}".write(to: old.settingsURL, atomically: true, encoding: .utf8)   // made before names
        #expect(library.displayName(of: old) == "Default")
    }

    @Test func refusesBadOrTakenNames() throws {
        _ = try library.create(named: "Test")
        #expect(throws: DatabaseLibrary.Problem.emptyName) { try library.create(named: "   ") }
        #expect(throws: DatabaseLibrary.Problem.badCharacters) { try library.create(named: "a/b") }
        #expect(throws: DatabaseLibrary.Problem.badCharacters) { try library.create(named: ".hidden") }
        #expect(throws: DatabaseLibrary.Problem.exists("Test")) { try library.create(named: "test") }
    }

    @Test func renameChangesOnlyTheNameAndKeepsSettings() throws {
        let made = try library.create(named: "Test")
        // Some settings, as the app writes them.
        try #"{"displayName":"Test","recentDays":7,"watchedFolders":[]}"#.write(to: made.settingsURL, atomically: true, encoding: .utf8)
        try library.rename(made, to: "Archive")
        #expect(names() == ["Archive"])
        #expect(library.all() == [made])   // same folder
        let saved = try JSONSerialization.jsonObject(with: Data(contentsOf: made.settingsURL)) as? [String: Any]
        #expect(saved?["recentDays"] as? Int == 7)
        try library.rename(made, to: "ARCHIVE")   // only the capitals change: allowed
        #expect(names() == ["ARCHIVE"])
    }

    @Test func renameNeverWritesOverSettingsItCannotRead() throws {
        let made = try library.create(named: "Test")
        let damaged = Data(#"{"displayName":"Test","watchedFolders":[{"#.utf8)
        try damaged.write(to: made.settingsURL)
        #expect(throws: DatabaseLibrary.Problem.unreadableSettings("Test")) { try library.rename(made, to: "Archive") }
        #expect(try Data(contentsOf: made.settingsURL) == damaged)
    }

    @Test func theMainDatabaseCanBeRenamedAndStaysMain() throws {
        let main = try library.create(named: "Default")
        _ = try library.create(named: "Teaching")
        try library.rename(main, to: "Research")
        #expect(library.main == main)
        #expect(library.all().first == main)   // still listed first
        #expect(names() == ["Research", "Teaching"])
        // trouve-search still finds its index in the same place.
        #expect(main.url.lastPathComponent == "Default.trouvedb")
        #expect(throws: DatabaseLibrary.Problem.isMain) { try delete(main) }
    }

    @Test func renameRefusesTakenNames() throws {
        let a = try library.create(named: "A")
        _ = try library.create(named: "B")
        #expect(throws: DatabaseLibrary.Problem.exists("B")) { try library.rename(a, to: "b") }
    }

    @Test func aNewDatabaseDoesNotTakeTheFolderOfARenamedOne() throws {
        let first = try library.create(named: "Test")
        try library.rename(first, to: "Old")
        let second = try library.create(named: "Test")
        #expect(second.name == "Test 2")
        #expect(names() == ["Old", "Test"])
    }

    @Test func deleteRemovesOnlyThatDatabase() throws {
        let test = try library.create(named: "Test")
        let standard = try library.create(named: "Default")
        try delete(test)
        #expect(library.all().map(\.name) == ["Default"])
        #expect(throws: DatabaseLibrary.Problem.isMain) { try delete(standard) }
        #expect(throws: DatabaseLibrary.Problem.missing("Test")) { try delete(test) }
    }
}

/// Closing an index: anything that tries to use it afterwards gets an error, not a crash,
/// and the database's folder can then be moved.
struct IndexCloseTests {
    @Test func closedConnectionRefusesWork() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("trouve-close-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: url) }
        let connection = try SQLiteConnection(path: url.path)
        try connection.execute("CREATE TABLE t (x)")
        connection.close()
        connection.close()   // twice is fine
        #expect(throws: (any Error).self) { try connection.execute("INSERT INTO t VALUES (1)") }
        #expect(throws: (any Error).self) { _ = try connection.query("SELECT x FROM t") { $0.string(0) } }
        #expect(connection.lastInsertedID == 0)
    }

    @Test func closedIndexCanBeReopenedAfterARename() throws {
        let library = DatabaseLibrary(folder: FileManager.default.temporaryDirectory
            .appendingPathComponent("trouve-library-\(UUID().uuidString)", isDirectory: true))
        try FileManager.default.createDirectory(at: library.folder, withIntermediateDirectories: true)
        let made = try library.create(named: "Test")
        let index = try IndexDatabase(fileURL: made.indexURL)
        index.close()
        try library.rename(made, to: "Renamed")
        _ = try IndexDatabase(fileURL: made.indexURL)   // opens again: the folder didn't move
        #expect(library.all().map { library.displayName(of: $0) } == ["Renamed"])
    }
}

/// trouve-search reads the main database however it has been renamed.
struct SearchFindsRenamedMainTests {
    @Test func searchFindsTheMainDatabaseAfterARename() throws {
        let support = FileManager.default.temporaryDirectory
            .appendingPathComponent("trouve-support-\(UUID().uuidString)", isDirectory: true)
        let library = DatabaseLibrary(folder: support.appendingPathComponent("Databases", isDirectory: true))
        try FileManager.default.createDirectory(at: library.folder, withIntermediateDirectories: true)
        let main = try library.create(named: "Default")
        _ = try IndexDatabase(fileURL: main.indexURL)
        try library.rename(main, to: "Research")
        #expect(DatabaseLocation.indexForSearch(supportFolder: support) == main.indexURL)
    }
}
