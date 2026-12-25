import Foundation

/// A file's name as the rename window sees it: the part you edit, and the extension, which
/// stays as it is.
public struct RenamedName: Equatable, Sendable {
    public let base: String
    /// Without its dot; nil if the whole name can be edited (folders, files without one).
    public let ending: String?

    /// An extension is letters and digits after the last dot, with at least one letter, so
    /// the dot in "Vol. 2" or ".profile" doesn't make one. `isFolder` isn't true for a
    /// package (a Pages document, say), which is a file to you.
    public init(_ name: String, isFolder: Bool = false) {
        if !isFolder, let dot = name.lastIndex(of: "."), dot != name.startIndex {
            let after = name[name.index(after: dot)...]
            if after.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }),
               after.contains(where: \.isLetter) {
                base = String(name[..<dot])
                ending = String(after)
                return
            }
        }
        base = name
        ending = nil
    }

    /// The whole name, with `typed` in place of the base. Empty if nothing was typed.
    public func name(with typed: String) -> String {
        var new = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let ending else { return new }
        // The extension typed too: don't add it twice.
        if new.lowercased().hasSuffix(".\(ending.lowercased())") { new.removeLast(ending.count + 1) }
        while new.hasSuffix(".") { new.removeLast() }
        return new.isEmpty ? "" : "\(new).\(ending)"
    }
}
