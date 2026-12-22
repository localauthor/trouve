import Foundation
import TrouveCore

/// `folder:reading`: finds folders by name or path. Folders aren't in the index, so this
/// walks the watched folders on disk (skipping hidden folders, packages and excluded folders).
enum FolderSearch {
    /// Folders inside `roots` whose path (from the watched folder's own name down) has every word.
    /// Those with the words in their own name come first. `rest` is what was typed besides folder:.
    /// Stops early, finding nothing, once `isCancelled` says the search is out of date.
    static func find(_ rest: String, watched: [String], inside roots: [String]?, excluded: [String],
                     limit: Int = 2000, isCancelled: () -> Bool = { false }) -> [FileItem] {
        var include: [String] = []
        var leave: [String] = []
        for token in rest.split(whereSeparator: \.isWhitespace) {
            var word = String(token)
            let negated = word.hasPrefix("-")
            if negated { word.removeFirst() }
            // Keep it simple: no operators or fields, just words (and "quoted words" as words).
            if let colon = word.firstIndex(of: ":") { word = String(word[word.index(after: colon)...]) }
            word = word.trimmingCharacters(in: CharacterSet(charactersIn: "\"()*"))
            if word.isEmpty || ["AND", "OR", "NOT", "NEAR"].contains(word) { continue }
            if negated { leave.append(fold(word)) } else { include.append(fold(word)) }
        }

        let keys: [URLResourceKey] = [.isDirectoryKey, .isPackageKey, .contentModificationDateKey, .creationDateKey]
        var found: [(item: FileItem, inName: Bool)] = []
        var seen = Set<String>()
        for base in roots ?? watched {
            guard let top = watched.first(where: { base == $0 || base.hasPrefix($0 + "/") }) else { continue }
            let shown = (top as NSString).deletingLastPathComponent.count
            guard let walk = FileManager.default.enumerator(
                at: URL(fileURLWithPath: base, isDirectory: true), includingPropertiesForKeys: keys,
                options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
            for case let url as URL in walk {
                if isCancelled() { return [] }
                guard let values = try? url.resourceValues(forKeys: Set(keys)), values.isDirectory == true,
                      values.isPackage != true else { continue }
                let path = url.path
                if excluded.contains(path) { walk.skipDescendants(); continue }
                guard seen.insert(path).inserted else { continue }
                let name = fold(url.lastPathComponent)
                let within = fold(String(path.dropFirst(shown)))
                guard include.allSatisfy({ within.contains($0) }), !leave.contains(where: { within.contains($0) }) else { continue }
                let modified = values.contentModificationDate ?? .distantPast
                let item = FileItem(id: -(Int64(abs(path.hashValue) % 1_000_000_000) + 1_000_000_000), path: path,
                                    name: url.lastPathComponent, kind: FileItem.folderKind, size: 0,
                                    modified: modified, added: values.creationDate ?? modified, pages: 0, tags: [])
                found.append((item, include.allSatisfy { name.contains($0) }))
            }
        }
        let sorted = found.sorted { ($0.inName ? 0 : 1, $0.item.path) < ($1.inName ? 0 : 1, $1.item.path) }
        return sorted.prefix(limit).map(\.item)
    }

    private static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }
}
