import Foundation
import UniformTypeIdentifiers

/// Keeps a file's extension when it's renamed to a name typed without one.
public enum RenamedName {
    /// Extensions written by hand that the system may not know.
    private static let textExtensions: Set<String> = ["bib", "markdown", "md", "org", "tex", "txt"]

    /// `typed`, with the extension of `original` added if it was left off. A dot alone doesn't
    /// make an extension ("Vol. 2", "J.Smith"): it has to be the old one or a known file type.
    public static func keepingExtension(of original: String, in typed: String) -> String {
        guard let old = ending(of: original) else { return typed }
        if let new = ending(of: typed),
           new.caseInsensitiveCompare(old) == .orderedSame || isKnown(new) {
            return typed
        }
        var base = typed
        while base.hasSuffix(".") { base.removeLast() }
        return base.isEmpty ? typed : "\(base).\(old)"
    }

    /// What follows the last dot, if it could be an extension: letters and digits, with at
    /// least one letter.
    private static func ending(of name: String) -> String? {
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return nil }
        let ending = name[name.index(after: dot)...]
        guard ending.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }),
              ending.contains(where: \.isLetter) else { return nil }
        return String(ending)
    }

    private static func isKnown(_ ending: String) -> Bool {
        textExtensions.contains(ending.lowercased())
            || UTType(filenameExtension: ending)?.isDeclared == true
    }
}
