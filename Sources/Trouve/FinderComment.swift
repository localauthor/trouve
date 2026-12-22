import AppKit
import Foundation

/// A file's Finder comment (Get Info ▸ Comments).
///
/// Finder keeps the comment in its own .DS_Store file and also copies it to the file's
/// "com.apple.metadata:kMDItemFinderComment" extended attribute, which is what's read here.
/// Writing goes through Finder itself, so Get Info shows the new comment too; the first
/// time, macOS asks whether Trouvé may control Finder.
enum FinderComment {
    private static let attribute = "com.apple.metadata:kMDItemFinderComment"

    /// The comment, or "" if there is none.
    nonisolated static func read(_ url: URL) -> String {
        let size = getxattr(url.path, attribute, nil, 0, 0, 0)
        guard size > 0 else { return "" }
        var data = Data(count: size)
        let read = data.withUnsafeMutableBytes { getxattr(url.path, attribute, $0.baseAddress, size, 0, 0) }
        guard read == size else { return "" }
        // A property list holding one string (Finder's way), or plain UTF-8 text.
        if let string = try? PropertyListSerialization.propertyList(from: data, format: nil) as? String {
            return string
        }
        return String(data: data, encoding: .utf8) ?? ""
    }

    /// Asks Finder to set the comment. Returns an error message if it couldn't.
    ///
    /// The Apple event to Finder waits for its answer (and, the first time, for you to allow
    /// it), so it's sent from a queue of its own, one at a time, never from the main thread.
    nonisolated static func write(_ comment: String, to url: URL) async -> String? {
        await withCheckedContinuation { done in
            appleScriptQueue.async { done.resume(returning: send(comment, to: url)) }
        }
    }

    private static let appleScriptQueue = DispatchQueue(label: "Trouve.FinderComment", qos: .userInitiated)

    private nonisolated static func send(_ comment: String, to url: URL) -> String? {
        let source = """
            tell application "Finder" to set comment of (POSIX file \(quoted(url.path)) as alias) to \(quoted(comment))
            """
        var error: NSDictionary?
        NSAppleScript(source: source)?.executeAndReturnError(&error)
        guard let error else { return nil }
        if (error[NSAppleScript.errorNumber] as? Int) == -1743 {
            return "Trouvé isn't allowed to control Finder. Allow it in System Settings ▸ Privacy & Security ▸ Automation."
        }
        return error[NSAppleScript.errorMessage] as? String ?? "Finder couldn't save the comment."
    }

    /// `text` as an AppleScript string.
    private nonisolated static func quoted(_ text: String) -> String {
        "\"" + text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }
}
