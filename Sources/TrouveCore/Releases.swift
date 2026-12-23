import Foundation

/// Trouvé's releases on GitHub, for Check for Updates (see UpdateCheck.swift in the app).
public enum Releases {
    /// The list of releases, newest first. Not GitHub's "releases/latest", which leaves out
    /// prereleases, and Trouvé's early releases are all marked as such.
    public static let list = URL(string: "https://api.github.com/repos/localauthor/trouve/releases?per_page=100")!

    public struct Version: Comparable, CustomStringConvertible, Sendable {
        public let description: String
        private let parts: [Int]

        /// From "0.2", or a tag like "v0.2.1". Nil for anything else.
        public init?(_ text: String) {
            let number = text.hasPrefix("v") ? String(text.dropFirst()) : text
            let pieces = number.split(separator: ".", omittingEmptySubsequences: false)
            let parts = pieces.compactMap { Int($0) }
            guard (2...3).contains(pieces.count), parts.count == pieces.count,
                  number.allSatisfy({ "0123456789.".contains($0) }) else { return nil }
            description = number
            // "0.2" and "0.2.0" are the same version.
            self.parts = parts.count == 2 ? parts + [0] : parts
        }

        /// The web page of this version's release, with its download.
        public var page: URL {
            URL(string: "https://github.com/localauthor/trouve/releases/tag/v\(description)")!
        }

        public static func == (a: Version, b: Version) -> Bool { a.parts == b.parts }
        public static func < (a: Version, b: Version) -> Bool { a.parts.lexicographicallyPrecedes(b.parts) }
    }

    private struct Release: Decodable {
        let tag_name: String
        let draft: Bool
    }

    /// The highest version among the releases GitHub sent (the data at `list`), leaving out
    /// drafts and tags that aren't version numbers. Nil if there's none; throws if the data
    /// isn't a list of releases.
    public static func newest(in data: Data) throws -> Version? {
        try JSONDecoder().decode([Release].self, from: data)
            .filter { !$0.draft }
            .compactMap { Version($0.tag_name) }
            .max()
    }
}
