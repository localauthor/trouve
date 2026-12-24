import Foundation

/// The databases in ~/Library/Application Support/Trouve/Databases: listing, making,
/// renaming and deleting them. (What's inside one is `DatabaseLocation`'s business.)
///
/// A database's folder never changes name: it's how Trouvé (and trouve-search) knows the
/// database. The name you see is kept in its settings.json as "displayName", so renaming,
/// even the main database, only changes that.
public struct DatabaseLibrary: Sendable {
    public enum Problem: Error, LocalizedError, Equatable {
        case emptyName
        case badCharacters
        case tooLong
        case exists(String)
        case isMain
        case missing(String)
        case unreadableSettings(String)
        /// No database has that name; `available` are the names there are.
        case unknown(String, available: [String])

        public var errorDescription: String? {
            switch self {
            case .emptyName: return "A database needs a name."
            case .badCharacters: return "A database name can't contain “/” or “:”, or start with a dot."
            case .tooLong: return "That name is too long."
            case .exists(let name): return "There is already a database called “\(name)”."
            case .isMain: return "The main database can't be deleted."
            case .missing(let name): return "The database “\(name)” isn't there any more."
            case .unreadableSettings(let name):
                return "The settings of “\(name)” can't be read. Open the database first, then rename it."
            case let .unknown(name, available):
                return "No database is called “\(name)”. The databases are: \(available.joined(separator: ", "))."
            }
        }
    }

    /// The key in settings.json that holds the name you see.
    public static let displayNameKey = "displayName"

    /// The Databases folder.
    public let folder: URL

    public init(folder: URL = DatabaseLocation.databasesFolder) {
        self.folder = folder
    }

    /// The database whose folder is "<name>.trouvedb" (`name` is its folder name, not
    /// necessarily the name you see).
    public func location(named name: String) -> DatabaseLocation {
        DatabaseLocation(name: name, in: folder)
    }

    /// The main database: always indexed, can't be deleted, and the one trouve-search reads.
    public var main: DatabaseLocation { location(named: DatabaseLocation.defaultName) }

    /// The name you see: settings.json's "displayName", else the folder's name.
    public func displayName(of location: DatabaseLocation) -> String {
        guard let data = try? Data(contentsOf: location.settingsURL),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let name = object[Self.displayNameKey] as? String,
              !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return location.name }
        return name
    }

    /// The database called `name`: the name you see, ignoring case, or else its folder's name.
    /// Throws `.missing` naming the databases there are.
    public func find(named name: String) throws -> DatabaseLocation {
        let databases = all()
        let wanted = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if let found = databases.first(where: { displayName(of: $0).caseInsensitiveCompare(wanted) == .orderedSame })
            ?? databases.first(where: { $0.name.caseInsensitiveCompare(wanted) == .orderedSame }) {
            return found
        }
        throw Problem.unknown(wanted, available: databases.map { displayName(of: $0) })
    }

    /// Every database, the main one first, then the others by the name you see.
    public func all() -> [DatabaseLocation] {
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? []
        let found = urls
            .filter { $0.pathExtension == DatabaseLocation.fileExtension }
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true }
            .map { url -> (location: DatabaseLocation, name: String) in
                let location = DatabaseLocation(url: url)
                return (location, displayName(of: location))
            }
        return found.sorted { a, b in
            if a.location.isDefault != b.location.isDefault { return a.location.isDefault }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }.map(\.location)
    }

    /// The name as it will be used (trimmed), or the reason it can't be.
    public func checkedName(_ typed: String, renaming: DatabaseLocation? = nil) throws -> String {
        let name = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw Problem.emptyName }
        guard !name.contains("/"), !name.contains(":"), !name.hasPrefix("."),
              !name.contains(where: \.isNewline) else { throw Problem.badCharacters }
        guard name.count <= 100 else { throw Problem.tooLong }
        // Names that differ only in capitals would be too easy to mix up.
        for other in all() where other != renaming {
            let otherName = displayName(of: other)
            if otherName.caseInsensitiveCompare(name) == .orderedSame { throw Problem.exists(otherName) }
        }
        return name
    }

    /// Makes a new, empty database. Its index is made when it's first opened. Its folder is
    /// named after it, or "<name> 2"… if that folder is taken (by a database renamed since).
    public func create(named typed: String) throws -> DatabaseLocation {
        let name = try checkedName(typed)
        let taken = Set(all().map { $0.name.lowercased() })
        var location = location(named: name)
        var number = 2
        while taken.contains(location.name.lowercased()) || FileManager.default.fileExists(atPath: location.url.path) {
            location = self.location(named: "\(name) \(number)")
            number += 1
        }
        try FileManager.default.createDirectory(at: location.url, withIntermediateDirectories: true)
        let settings = try JSONSerialization.data(withJSONObject: [Self.displayNameKey: name], options: [.prettyPrinted])
        try settings.write(to: location.settingsURL, options: .atomic)
        return location
    }

    /// Renames a database that isn't open, by changing the name in its settings.json (its other
    /// settings are kept). An open database is renamed through its settings store instead, so
    /// that the store doesn't write the old name back.
    public func rename(_ location: DatabaseLocation, to typed: String) throws {
        guard FileManager.default.fileExists(atPath: location.url.path) else {
            throw Problem.missing(displayName(of: location))
        }
        let name = try checkedName(typed, renaming: location)
        var object: [String: Any] = [:]
        if FileManager.default.fileExists(atPath: location.settingsURL.path) {
            // Never written over if it can't be read: opening the database sets it aside.
            guard let data = try? Data(contentsOf: location.settingsURL),
                  let existing = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw Problem.unreadableSettings(displayName(of: location))
            }
            object = existing
        }
        object[Self.displayNameKey] = name
        let data = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: location.settingsURL, options: .atomic)
    }

    /// Deletes a database (never the main one): `remove` gets its folder. The app moves it to
    /// the Trash, so it can be put back. Don't delete a database that's open.
    public func delete(_ location: DatabaseLocation,
                       remove: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }) throws {
        guard !location.isDefault else { throw Problem.isMain }
        guard FileManager.default.fileExists(atPath: location.url.path) else {
            throw Problem.missing(displayName(of: location))
        }
        try remove(location.url)
    }
}

extension DatabaseLocation {
    /// Whether the database shows BookOrbit and its ebooks: settings.json's "showBookOrbit",
    /// on unless turned off.
    public var showsBookOrbit: Bool {
        guard let data = try? Data(contentsOf: settingsURL),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return true }
        return object["showBookOrbit"] as? Bool ?? true
    }

    /// The main database (its folder is "Default.trouvedb", whatever it's called now):
    /// always indexed, can't be deleted, and the one trouve-search reads.
    public var isDefault: Bool { name == Self.defaultName }
}
