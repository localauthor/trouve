import Foundation

/// One line in the sidebar's folder tree.
struct SidebarRow: Identifiable, Hashable {
    let rootPath: String   // the watched folder this row belongs to
    let path: String
    let name: String
    let depth: Int         // 0 = a watched folder, 1 = its subfolder, …
    let hasChildren: Bool
    let isExpanded: Bool

    var id: String { rootPath + "|" + path }
    var isRoot: Bool { depth == 0 }
    var parentPath: String { (path as NSString).deletingLastPathComponent }
}

/// Knows which subfolders each folder has (read from disk when needed)
/// and which folders are unfolded. Used only on the main thread.
final class FolderTree {
    /// Excluded folders don't appear in the tree.
    var excluded: [String] = []

    private(set) var expanded: Set<String>
    private var childrenCache: [String: [String]] = [:]
    /// Where the unfolded folders are remembered.
    private let settings: DatabaseSettingsStore

    init(settings: DatabaseSettingsStore) {
        self.settings = settings
        expanded = Set(settings.current.expandedFolders)
    }

    /// The visible rows: every watched folder, plus the subfolders of unfolded folders.
    func rows(for roots: [WatchedFolder]) -> [SidebarRow] {
        var rows: [SidebarRow] = []
        func add(_ path: String, name: String, depth: Int, root: String) {
            let children = self.children(of: path)
            let open = expanded.contains(path) && !children.isEmpty
            rows.append(SidebarRow(rootPath: root, path: path, name: name, depth: depth,
                                   hasChildren: !children.isEmpty, isExpanded: open))
            if open {
                for child in children {
                    add(child, name: (child as NSString).lastPathComponent, depth: depth + 1, root: root)
                }
            }
        }
        for root in roots {
            add(root.path, name: root.name, depth: 0, root: root.path)
        }
        return rows
    }

    /// The subfolders directly inside `path`, sorted like Finder sorts them.
    func children(of path: String) -> [String] {
        if let cached = childrenCache[path] { return cached }
        let children = readChildren(of: path)
        childrenCache[path] = children
        return children
    }

    func setExpanded(_ path: String, _ open: Bool) {
        if open { expanded.insert(path) } else { expanded.remove(path) }
        save()
    }

    /// Unfolds a folder and everything inside it (stops after `limit` folders, for huge trees).
    func expandAll(under path: String, limit: Int = 2000) {
        var toVisit = [path]
        var count = 0
        while let next = toVisit.popLast(), count < limit {
            expanded.insert(next)
            count += 1
            toVisit.append(contentsOf: children(of: next))
        }
        save()
    }

    /// Folds a folder and everything inside it.
    func collapseAll(under path: String) {
        expanded = expanded.filter { $0 != path && !$0.hasPrefix(path + "/") }
        save()
    }

    /// Something changed at these paths: forget what we know about them and their parent folders.
    func invalidate(paths: [String]) {
        for path in paths {
            childrenCache[path] = nil
            childrenCache[(path as NSString).deletingLastPathComponent] = nil
        }
    }

    func invalidateAll() {
        childrenCache.removeAll()
    }

    // MARK: - Helpers

    private func readChildren(of path: String) -> [String] {
        let keys: [URLResourceKey] = [.isDirectoryKey, .isPackageKey, .isSymbolicLinkKey, .isHiddenKey]
        guard let items = try? FileManager.default.contentsOfDirectory(
            at: URL(fileURLWithPath: path, isDirectory: true),
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles]
        ) else { return [] }

        let folders: [String] = items.compactMap { item in
            guard let values = try? item.resourceValues(forKeys: Set(keys)),
                  values.isDirectory == true,
                  values.isPackage != true,       // .app, .rtfd… count as files
                  values.isSymbolicLink != true,
                  values.isHidden != true else { return nil }
            let name = item.lastPathComponent
            guard !Indexer.skippedFolderNames.contains(name) else { return nil }
            let childPath = (path as NSString).appendingPathComponent(name)
            guard !excluded.contains(where: { childPath == $0 || childPath.hasPrefix($0 + "/") }) else { return nil }
            return childPath
        }
        return folders.sorted {
            ($0 as NSString).lastPathComponent.localizedStandardCompare(($1 as NSString).lastPathComponent) == .orderedAscending
        }
    }

    private func save() {
        let folders = expanded.sorted()
        settings.update { $0.expandedFolders = folders }
    }
}
