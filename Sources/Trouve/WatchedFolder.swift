import Foundation

/// A folder you chose to watch. Saved between launches as a "security-scoped bookmark",
/// which lets the app find the folder again (even if it's renamed or moved) and keep access to it.
struct WatchedFolder: Codable, Identifiable, Hashable {
    let id: UUID
    var bookmark: Data
    var path: String

    var name: String { (path as NSString).lastPathComponent }
    var url: URL { URL(fileURLWithPath: path, isDirectory: true) }

    /// Makes a bookmark for a folder the user just picked.
    static func make(from url: URL) -> WatchedFolder? {
        guard let bookmark = bookmarkData(for: url) else { return nil }
        return WatchedFolder(id: UUID(), bookmark: bookmark, path: url.canonicalPath)
    }

    /// Finds the folder again from its bookmark and asks macOS for access.
    /// Returns the updated folder (its path may have changed).
    func resolved() -> WatchedFolder {
        var stale = false
        let url = (try? URL(resolvingBookmarkData: bookmark, options: [.withSecurityScope], relativeTo: nil, bookmarkDataIsStale: &stale))
            ?? (try? URL(resolvingBookmarkData: bookmark, options: [], relativeTo: nil, bookmarkDataIsStale: &stale))
        guard let url else { return self }   // folder not found right now: keep the old path

        _ = url.startAccessingSecurityScopedResource()
        var copy = self
        copy.path = url.canonicalPath
        if stale, let fresh = Self.bookmarkData(for: url) {
            copy.bookmark = fresh
        }
        return copy
    }

    /// The folder at its new path, if it was renamed or moved while Trouvé watched it. Nil if it's
    /// where it was, in the Trash, or can't be found now (its drive was unplugged, say).
    func relocated() -> WatchedFolder? {
        guard !FileManager.default.fileExists(atPath: path) else { return nil }
        var stale = false
        // Without mounting: a network drive that was just disconnected stays that way.
        let quietly: URL.BookmarkResolutionOptions = [.withoutUI, .withoutMounting]
        let url = (try? URL(resolvingBookmarkData: bookmark, options: quietly.union(.withSecurityScope), relativeTo: nil, bookmarkDataIsStale: &stale))
            ?? (try? URL(resolvingBookmarkData: bookmark, options: quietly, relativeTo: nil, bookmarkDataIsStale: &stale))
        guard let url, FileManager.default.fileExists(atPath: url.path) else { return nil }
        var copy = self
        copy.path = url.canonicalPath
        guard copy.path != path, !copy.path.contains("/.Trash") else { return nil }
        if let fresh = Self.bookmarkData(for: url) { copy.bookmark = fresh }
        return copy
    }

    func stopAccessing() {
        var stale = false
        if let url = try? URL(resolvingBookmarkData: bookmark, options: [.withSecurityScope], relativeTo: nil, bookmarkDataIsStale: &stale) {
            url.stopAccessingSecurityScopedResource()
        }
    }

    private static func bookmarkData(for url: URL) -> Data? {
        (try? url.bookmarkData(options: [.withSecurityScope], includingResourceValuesForKeys: nil, relativeTo: nil))
            ?? (try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil))
    }
}

extension URL {
    /// The one true path of a file or folder, with links and "/tmp"-style shortcuts
    /// spelled out (e.g. "/tmp/x" → "/private/tmp/x"). The folder walker and FSEvents
    /// both report paths in this form, so watched and excluded folders must match it.
    var canonicalPath: String {
        guard let resolved = realpath(path, nil) else { return standardizedFileURL.path }
        defer { free(resolved) }
        return String(cString: resolved)
    }
}
