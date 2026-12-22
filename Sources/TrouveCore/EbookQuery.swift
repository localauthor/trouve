import Foundation

/// What a search box text means for BookOrbit ebooks, which have no text in the index, only a
/// title and authors: plain words (title or authors contain every one), `name:` / `title:` and
/// `author:` words, and `type:bookorbit` (or `ebook`). Capitals and accents don't matter, except
/// that operators are in capitals, as in file searches: "crime and punishment" is three words.
///
/// A search that uses anything else (other operators, AND/OR/NOT/NEAR, `-word`, paths) finds no
/// ebooks, rather than ignoring the parts it doesn't understand and matching nearly everything.
/// The app and trouve-search use this, so both find the same books.
public struct EbookQuery: Sendable, Equatable {
    private var anywhere: [String] = []
    private var inTitle: [String] = []
    private var inAuthors: [String] = []

    /// nil when the text can't be applied to ebooks (see above), or says nothing to look for.
    public init?(typed text: String) {
        var types: [String] = []
        for token in text.split(separator: " ") {
            let typed = token.trimmingCharacters(in: CharacterSet(charactersIn: "\"()"))
            if typed.isEmpty { continue }
            if ["AND", "OR", "NOT", "NEAR"].contains(typed) || typed.hasPrefix("-") || typed.hasPrefix("NEAR/") { return nil }
            let word = Self.fold(typed)
            if let colon = word.firstIndex(of: ":") {
                let value = String(word[word.index(after: colon)...]).trimmingCharacters(in: CharacterSet(charactersIn: "\""))
                guard !value.isEmpty, !value.contains(":"), !value.contains("/") else { return nil }
                switch word[..<colon] {
                case "name", "title": inTitle.append(value)
                case "author", "authors": inAuthors.append(value)
                case "type", "ext":
                    types += value.split(separator: ",").map { $0.hasPrefix(".") ? String($0.dropFirst()) : String($0) }
                default: return nil
                }
            } else if word.contains("/") {
                return nil
            } else {
                anywhere.append(word)
            }
        }
        guard !(anywhere + inTitle + inAuthors + types).isEmpty else { return nil }
        guard types.isEmpty || types.contains(where: { $0 == "bookorbit" || $0 == "ebook" }) else { return nil }
    }

    public func matches(title: String, authors: [String]) -> Bool {
        let title = Self.fold(title), authors = Self.fold(authors.joined(separator: " "))
        let both = title + " " + authors
        return anywhere.allSatisfy { both.contains($0) } && inTitle.allSatisfy { title.contains($0) }
            && inAuthors.allSatisfy { authors.contains($0) }
    }

    /// Whether the title alone has every word looked for, each at the start of a word ("art" is
    /// in "The Art of War", not in "Heart of Darkness"). Words asked for in `author:` don't count,
    /// and a search without any others (`type:bookorbit`) isn't about the title.
    /// Books like this are listed before the files, the other matches after them.
    public func titleHasEveryWord(_ title: String) -> Bool {
        let wanted = (anywhere + inTitle).flatMap(Self.words)
        let inTheTitle = Self.words(Self.fold(title))
        return !wanted.isEmpty && wanted.allSatisfy { word in inTheTitle.contains { $0.hasPrefix(word) } }
    }

    private static func words(_ text: String) -> [String] {
        text.split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    private static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }
}
