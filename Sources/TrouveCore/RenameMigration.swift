import Foundation

/// The app used to be called Trouver. These are the names it used then, and the code that
/// carries everything over to the names it uses now. The old data is only ever read: it is
/// copied, never moved or deleted, so it stays behind as a backup.
public enum RenameMigration {
    public static let oldBundleID = "local.trouver.app"
    public static let oldFolderName = "Trouver"
    public static let folderName = "Trouve"
    public static let oldDatabaseExtension = "trouverdb"

    public static var applicationSupport: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    }

    /// The folder to read from without changing anything (trouve-search): the new one, or the
    /// old one while the app hasn't copied it yet.
    public static func folderForReading(in applicationSupport: URL = applicationSupport) -> URL {
        let new = applicationSupport.appendingPathComponent(folderName, isDirectory: true)
        let old = applicationSupport.appendingPathComponent(oldFolderName, isDirectory: true)
        let manager = FileManager.default
        return !manager.fileExists(atPath: new.path) && manager.fileExists(atPath: old.path) ? old : new
    }

    /// Whether `copyFolder` has something to do.
    public static func needsFolderCopy(in applicationSupport: URL = applicationSupport) -> Bool {
        folderForReading(in: applicationSupport).lastPathComponent == oldFolderName
    }

    /// Copies Application Support/Trouver to Application Support/Trouve, once, and renames the
    /// ".trouverdb" folders in the copy to ".trouvedb". (On APFS the copy is a clone: it takes
    /// no time and no extra room.) The copy is made under another name and renamed when it's
    /// complete, so one that's interrupted is started again instead of being used half done.
    /// Call it only while the old app isn't running, so the index isn't being written.
    public static func copyFolder(in applicationSupport: URL = applicationSupport) throws {
        guard needsFolderCopy(in: applicationSupport) else { return }
        let manager = FileManager.default
        let old = applicationSupport.appendingPathComponent(oldFolderName, isDirectory: true)
        let new = applicationSupport.appendingPathComponent(folderName, isDirectory: true)
        let staging = applicationSupport.appendingPathComponent("\(folderName).copying", isDirectory: true)
        if manager.fileExists(atPath: staging.path) { try manager.removeItem(at: staging) }
        try manager.copyItem(at: old, to: staging)

        let databases = staging.appendingPathComponent("Databases", isDirectory: true)
        let found = (try? manager.contentsOfDirectory(at: databases, includingPropertiesForKeys: nil)) ?? []
        for database in found where database.pathExtension == oldDatabaseExtension {
            let renamed = database.deletingPathExtension()
                .appendingPathExtension(DatabaseLocation.fileExtension)
            try manager.moveItem(at: database, to: renamed)
        }
        try manager.moveItem(at: staging, to: new)
    }

    /// Copies the settings saved under the old app's ID (macOS keeps them per ID), once.
    /// Settings already made under the new ID are kept.
    public static func copySettings(to defaults: UserDefaults = .standard, from oldID: String = oldBundleID) {
        let done = "copiedSettingsFromTrouver"
        guard !defaults.bool(forKey: done) else { return }
        // Marked done only after copying: a launch interrupted halfway copies the rest next time
        // (keys already there are kept).
        if let old = defaults.persistentDomain(forName: oldID) {
            for (key, value) in old where defaults.object(forKey: key) == nil {
                defaults.set(value, forKey: key)
            }
        }
        defaults.set(true, forKey: done)
    }

    /// What reading a saved secret found.
    public enum Secret: Equatable {
        case found(String)
        case missing
        /// It may be there, but macOS didn't hand it over (Deny was clicked, say).
        case unreadable
    }

    /// The BookOrbit API key, carried over from the old keychain item the first time it's
    /// needed. `settled` records that the old item needs no more looking at, so a key you
    /// remove later doesn't come back. A refusal doesn't settle it: it's asked for again.
    public static func secret(current: () -> Secret, old: () -> Secret, save: (String) -> Bool,
                              defaults: UserDefaults = .standard,
                              settled: String = secretSettledKey) -> String {
        switch current() {
        case .found(let value):
            defaults.set(true, forKey: settled)
            return value
        case .unreadable:
            return ""
        case .missing:
            break
        }
        guard !defaults.bool(forKey: settled) else { return "" }
        switch old() {
        case .found(let value):
            if save(value) { defaults.set(true, forKey: settled) }
            return value
        case .missing:
            defaults.set(true, forKey: settled)
            return ""
        case .unreadable:
            return ""
        }
    }

    public static let secretSettledKey = "carriedOverBookOrbitKey"
}
