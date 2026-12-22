import Foundation
import TrouveCore

/// Remembers the file list's sort (the column and its direction) across relaunches.
///
/// `KeyPathComparator` isn't Codable, so only the first comparator is saved, as a column
/// name and a direction. Only the sortable columns below are saved; the Hits column sorts
/// search results, which aren't kept.
@MainActor
enum FileListSort {
    private static let columns: [(name: String, keyPath: PartialKeyPath<FileItem>)] = [
        ("name", \FileItem.name), ("folder", \FileItem.place), ("kind", \FileItem.shortKind), ("modified", \FileItem.modified),
        ("added", \FileItem.added), ("tags", \FileItem.tagsText),
    ]

    static let byName = [KeyPathComparator(\FileItem.name, comparator: .localizedStandard)]

    /// The sort saved last, or by name when there's none.
    static func saved() -> [KeyPathComparator<FileItem>] {
        guard let stored = UserDefaults.standard.dictionary(forKey: DefaultsKey.fileListSort),
              let column = stored["column"] as? String,
              let ascending = stored["ascending"] as? Bool
        else { return byName }
        let order: SortOrder = ascending ? .forward : .reverse
        switch column {
        case "name": return [KeyPathComparator(\FileItem.name, comparator: .localizedStandard, order: order)]
        case "folder": return [KeyPathComparator(\FileItem.place, comparator: .localizedStandard, order: order)]
        case "kind": return [KeyPathComparator(\FileItem.shortKind, comparator: .localizedStandard, order: order)]
        case "modified": return [KeyPathComparator(\FileItem.modified, order: order)]
        case "added": return [KeyPathComparator(\FileItem.added, order: order)]
        case "tags": return [KeyPathComparator(\FileItem.tagsText, comparator: .localizedStandard, order: order)]
        default: return byName
        }
    }

    /// Saves the first comparator, if it sorts one of the saved columns.
    static func save(_ sortOrder: [KeyPathComparator<FileItem>]) {
        guard let first = sortOrder.first,
              let column = columns.first(where: { $0.keyPath == first.keyPath })
        else { return }
        UserDefaults.standard.set(["column": column.name, "ascending": first.order == .forward],
                                  forKey: DefaultsKey.fileListSort)
    }
}
