import Foundation

/// Reading the small JSON files Trouvé keeps: a database's settings, the shelves, the ebooks
/// on them. One that's there but can't be read (damaged, or made by a newer Trouvé) isn't the
/// same as none: the next save would write over it. So it can be set aside first.
public enum KeptFile {
    /// What `decode` makes of the file; nil if there's no file, or it can't be read.
    /// - Parameter setAside: if given, a file that can't be read is first renamed
    ///   ("settings-unreadable.json", say, keeping any set aside before), and this is told where
    ///   it is now and what was wrong. If not given, the file stays as it is.
    public static func load<T>(_ url: URL, setAside: ((URL, Error) -> Void)? = nil, decode: (Data) throws -> T) -> T? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        do {
            return try decode(Data(contentsOf: url))
        } catch {
            if let setAside { setAside(rename(url), error) }
            return nil
        }
    }

    /// Returns the file's new place, or where it still is if it couldn't be renamed (saving,
    /// which replaces the file in the same folder, fails then too).
    private static func rename(_ url: URL) -> URL {
        let folder = url.deletingLastPathComponent()
        let name = url.deletingPathExtension().lastPathComponent
        var target = folder.appendingPathComponent("\(name)-unreadable.\(url.pathExtension)")
        var number = 2
        while FileManager.default.fileExists(atPath: target.path) {
            target = folder.appendingPathComponent("\(name)-unreadable \(number).\(url.pathExtension)")
            number += 1
        }
        do {
            try FileManager.default.moveItem(at: url, to: target)
            return target
        } catch {
            return url
        }
    }
}
