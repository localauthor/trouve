import Foundation

/// Searching several databases at once ("All Databases" in the app; trouve-search later).
///
/// Each database is searched on its own, then the results are put in one list: best match
/// first, by each file's bm25 score. Scores from different indexes aren't strictly comparable
/// (they depend on each index's word counts), but they're close enough to rank by. A file that
/// is in several databases (the same path) is listed once, with all their names.
///
/// Row ids are only unique within one index, so the merged results get ids of their own, one
/// for each path (see `PathIDs`); `origins` says where each one came from, for reading its
/// excerpt later.
public enum CrossSearch {
    /// One database to search.
    public struct Source: @unchecked Sendable {
        /// What identifies it (its folder name).
        public let key: String
        /// The name shown on its results.
        public let name: String
        public let db: IndexDatabase

        public init(key: String, name: String, db: IndexDatabase) {
            self.key = key
            self.name = name
            self.db = db
        }
    }

    /// Where a merged result came from: the database's key and the file's id in it.
    public struct Origin: Hashable, Sendable {
        public let key: String
        public let id: Int64
    }

    public struct Result: Sendable {
        /// Best match first; the ids are the paths' own (see `PathIDs`).
        public var items: [FileItem]
        /// For each of those ids, where the file was found (first the database it matched best in).
        public var origins: [Int64: [Origin]]

        public init(items: [FileItem] = [], origins: [Int64: [Origin]] = [:]) {
            self.items = items
            self.origins = origins
        }
    }

    /// Searches every source for `text` (as typed in the search box) and merges the results.
    /// A database whose search fails is skipped, unless they all fail (bad search syntax
    /// fails everywhere): then the first error is thrown.
    public static func search(typed text: String, in sources: [Source], limit: Int = 2000) throws -> Result {
        var perSource: [(source: Source, hits: [(item: FileItem, score: Double?)])] = []
        var firstError: Error?
        for source in sources {
            do {
                perSource.append((source, try source.db.scoredSearch(typed: text, limit: limit)))
            } catch {
                if firstError == nil { firstError = error }
            }
        }
        if perSource.isEmpty, let firstError { throw firstError }
        return merge(perSource.map { (key: $0.source.key, name: $0.source.name, hits: $0.hits) }, limit: limit)
    }

    /// Merged results' ids. A path keeps its id while the app runs, so when a search is done
    /// again (files change all the time), a selection or an open menu still means the same files.
    /// They're far above any index's row ids: an id from one never stands for a file in the other.
    private final class PathIDs: @unchecked Sendable {
        private let lock = NSLock()
        private var ids: [String: Int64] = [:]

        func id(for path: String) -> Int64 {
            lock.lock()
            defer { lock.unlock() }
            if let id = ids[path] { return id }
            let id = Int64(1) << 40 + Int64(ids.count)
            ids[path] = id
            return id
        }
    }
    private static let pathIDs = PathIDs()

    /// Puts several databases' results in one list (see the type's description).
    static func merge(_ lists: [(key: String, name: String, hits: [(item: FileItem, score: Double?)])],
                      limit: Int) -> Result {
        let merged = merge(lists, limit: limit, id: \.id, path: \.path) { $0.modified > $1.modified }
        var items: [FileItem] = []
        var origins: [Int64: [Origin]] = [:]
        for entry in merged {
            let old = entry.item
            let id = pathIDs.id(for: old.path)
            var item = FileItem(id: id, path: old.path, name: old.name, kind: old.kind, size: old.size,
                                modified: old.modified, added: old.added, pages: old.pages, tags: old.tags)
            item.databases = entry.names
            items.append(item)
            origins[id] = entry.origins
        }
        return Result(items: items, origins: origins)
    }

    /// One file in merged results.
    public struct Merged<Item> {
        /// The file as the database it matched best in has it.
        public var item: Item
        public var score: Double?
        /// Where it was found, the best match first.
        public var origins: [Origin]
        /// The names of the databases it was found in, in the order they were searched.
        public var names: [String]
    }

    /// The merging itself, for any kind of result: best score first (bm25 is lower for better
    /// matches), then the files with no score (only type:/after:/before:), `newer` first.
    /// Files are the same when `path` is; `id` is a result's row id in its own index.
    public static func merge<Item>(_ lists: [(key: String, name: String, hits: [(item: Item, score: Double?)])],
                                   limit: Int, id: (Item) -> Int64, path: (Item) -> String,
                                   newer: (Item, Item) -> Bool) -> [Merged<Item>] {
        var entries: [Merged<Item>] = []
        var indexByPath: [String: Int] = [:]
        for list in lists {
            for hit in list.hits {
                let origin = Origin(key: list.key, id: id(hit.item))
                if let index = indexByPath[path(hit.item)] {
                    // Already found in another database: keep the better match, list both.
                    if let score = hit.score, score < (entries[index].score ?? .infinity) {
                        entries[index].item = hit.item
                        entries[index].score = score
                        entries[index].origins.insert(origin, at: 0)
                    } else {
                        entries[index].origins.append(origin)
                    }
                    if !entries[index].names.contains(list.name) { entries[index].names.append(list.name) }
                } else {
                    indexByPath[path(hit.item)] = entries.count
                    entries.append(Merged(item: hit.item, score: hit.score, origins: [origin], names: [list.name]))
                }
            }
        }
        // Ties keep the order they were found in (each database's own order), so one
        // database's results come out exactly as it ranked them.
        let ordered = entries.enumerated().sorted { a, b in
            switch (a.element.score, b.element.score) {
            case let (x?, y?) where x != y: return x < y
            case (_?, nil): return true
            case (nil, _?): return false
            case (nil, nil):
                if newer(a.element.item, b.element.item) { return true }
                if newer(b.element.item, a.element.item) { return false }
                return a.offset < b.offset
            default: return a.offset < b.offset
            }
        }
        return ordered.prefix(limit).map(\.element)
    }

    /// The search trouve-search runs, over several databases (see `IndexDatabase.scoredHits`).
    public static func hits(for query: QueryParser.Query?, filters: QueryParser.Filters, inside folders: [String]?,
                            limit: Int, in sources: [Source]) throws -> [Merged<SearchHit>] {
        var lists: [(key: String, name: String, hits: [(item: SearchHit, score: Double?)])] = []
        for source in sources {
            lists.append((source.key, source.name,
                          try source.db.scoredHits(for: query, filters: filters, inside: folders, limit: limit)))
        }
        return merge(lists, limit: limit, id: \.id, path: \.path) { $0.modified > $1.modified }
    }
}

extension DatabaseLibrary {
    /// Opens a database's index for searching only (nothing is written, nothing is indexed),
    /// for a database that isn't open. Nil if it has no index yet. Close it when done.
    public func openForSearch(_ location: DatabaseLocation) -> IndexDatabase? {
        guard FileManager.default.fileExists(atPath: location.indexURL.path) else { return nil }
        return try? IndexDatabase(readOnlyAt: location.indexURL)
    }
}
