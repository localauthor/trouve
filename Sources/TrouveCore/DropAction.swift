import Foundation

/// What to do with files dropped into a folder, as Finder does it.
public enum DropAction: Equatable, Sendable {
    /// Moved from the same disk, copied from another one.
    case automatic
    /// ⌥ was held.
    case copy
    /// ⌘ was held.
    case move

    public init(option: Bool, command: Bool) {
        self = option ? .copy : command ? .move : .automatic
    }

    /// Whether this file is copied into `folder` (else it's moved).
    public func copies(_ file: URL, to folder: URL) -> Bool {
        switch self {
        case .copy: return true
        case .move: return false
        case .automatic: return !Self.sameDisk(file, folder)
        }
    }

    /// False too if it can't be told: a copy leaves the original alone.
    static func sameDisk(_ file: URL, _ folder: URL) -> Bool {
        var from = stat(), to = stat()
        // lstat: a link is moved itself, wherever it points.
        guard lstat(file.path, &from) == 0, stat(folder.path, &to) == 0 else { return false }
        return from.st_dev == to.st_dev
    }
}
