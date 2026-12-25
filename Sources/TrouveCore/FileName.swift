import Foundation

/// Names on a Mac's usual disk ignore capitals: "Notes" and "notes" are one file there, which
/// `FileManager` alone can't tell from two.
public enum FileName {
    /// Renames or moves a file, never over another one. A change of capitals alone is allowed.
    public static func move(_ url: URL, to destination: URL) throws {
        guard isRecapitalizing(url, as: destination) else {
            return try FileManager.default.moveItem(at: url, to: destination)
        }
        // `moveItem` refuses, as the new name is "already there": the system's own rename doesn't.
        let failed = url.withUnsafeFileSystemRepresentation { old in
            destination.withUnsafeFileSystemRepresentation { new in
                guard let old, let new else { return true }
                return rename(old, new) != 0
            }
        }
        if failed { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }

    /// Whether `destination` is `url` itself with only the capitals of its name changed.
    public static func isRecapitalizing(_ url: URL, as destination: URL) -> Bool {
        let old = url.lastPathComponent, new = destination.lastPathComponent
        guard old != new, old.lowercased() == new.lowercased(),
              url.deletingLastPathComponent().path == destination.deletingLastPathComponent().path,
              let first = fileNumber(url), let second = fileNumber(destination) else { return false }
        return first == second
    }

    /// Whether the file at `path` is now spelled with other capitals, so that nothing goes by
    /// this exact name any more.
    public static func isRecapitalized(_ path: String) -> Bool {
        let url = URL(fileURLWithPath: path)
        guard let real = try? url.resourceValues(forKeys: [.canonicalPathKey]).canonicalPath else { return false }
        let old = url.lastPathComponent, new = (real as NSString).lastPathComponent
        return old != new && old.lowercased() == new.lowercased()
    }

    private static func fileNumber(_ url: URL) -> UInt64? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.systemFileNumber] as? UInt64
    }
}
