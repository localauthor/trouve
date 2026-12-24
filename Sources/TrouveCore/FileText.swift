import Foundation

/// Why the index doesn't have a file's current text, when Trouvé should have read it.
/// (The numbers are stored in the index: don't change them.)
public enum UnreadReason: Int64, Sendable {
    /// Its contents are only in the cloud (iCloud, Dropbox…). Reading it would download it,
    /// so it's listed by name, folder, tags and comment until something else downloads it.
    case onlineOnly = 1
    /// It couldn't be opened (no connection, no permission…). It's tried again at the next launch.
    case failed = 2
}

/// What the index has of one file's text (see `IndexDatabase.textState`).
public struct TextState: Equatable, Sendable {
    /// Nil when the text was read, or is still waiting to be.
    public var unread: UnreadReason?
    /// Whether there's any text to search (a scanned PDF has none).
    public var hasText: Bool
    /// Whether it's a PDF with no text on most of its pages (see `PageText`).
    public var mostlyMissing: Bool
    /// The date of the version that was read, slightly off if it isn't read in full yet.
    public var modified: Double

    public init(unread: UnreadReason?, hasText: Bool, mostlyMissing: Bool = false, modified: Double) {
        self.unread = unread
        self.hasText = hasText
        self.mostlyMissing = mostlyMissing
        self.modified = modified
    }
}

/// Whether a file's contents can be read without downloading it.
public enum FileContents {
    /// Why the file shouldn't or can't be read now, or nil if it can. Never downloads anything.
    public static func unreadReason(for url: URL) -> UnreadReason? {
        if isOnlineOnly(url) { return .onlineOnly }
        return canOpen(url) ? nil : .failed
    }

    /// Whether the contents are only in the cloud. macOS marks such files "dataless", whichever
    /// service they belong to; asking for the mark doesn't download them. A package (a folder
    /// that looks like one file, such as an .rtfd) is online-only if anything in it is.
    public static func isOnlineOnly(_ url: URL) -> Bool {
        #if canImport(Darwin)
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return false }
        if info.st_flags & UInt32(SF_DATALESS) != 0 { return true }
        guard info.st_mode & S_IFMT == S_IFDIR,
              let inside = FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil) else { return false }
        for case let file as URL in inside
        where lstat(file.path, &info) == 0 && info.st_flags & UInt32(SF_DATALESS) != 0 {
            return true
        }
        #endif
        return false
    }

    /// Whether the file opens and its first byte can be read (an empty file counts).
    /// Damaged files do open: they're not tried again and again.
    static func canOpen(_ url: URL) -> Bool {
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder) else { return false }
        if isFolder.boolValue { return (try? FileManager.default.contentsOfDirectory(atPath: url.path)) != nil }
        guard let file = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? file.close() }
        do { _ = try file.read(upToCount: 1); return true } catch { return false }
    }
}
