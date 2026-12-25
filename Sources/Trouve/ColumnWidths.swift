import AppKit
import SwiftUI
import TrouveCore

/// The file list's column widths until you drag them. Name gets the room that's left. Hits, Kind
/// and the dates always hold about the same, so theirs is also their largest width.
enum ColumnDefaults {
    static let name: CGFloat = 300
    static let folder: CGFloat = 150
    static let hits: CGFloat = 44   // "1234"
    static let kind: CGFloat = 60   // "epub", "folder"
    static let date: CGFloat = 96   // "Aug 24, 2020"
    static let tags: CGFloat = 90

    static let byTitle: [String: CGFloat] = [
        "Folder": folder, "Hits": hits, "Kind": kind, "Date Modified": date, "Date Added": date, "Tags": tags
    ]
}

/// Remembers the file list's column widths across relaunches.
///
/// SwiftUI's `TableColumnCustomization` saves which columns show and their order, but not
/// their widths, and `Table` has no API to read or set a width. So this finds the
/// `NSTableView` behind the `Table` and puts back the saved widths (keyed by column title).
/// Widths are saved only when the user drags a column divider. A window too narrow for them
/// squeezes the columns in proportion, and they spring back to the saved widths when it widens.
struct ColumnWidthKeeper: NSViewRepresentable {
    /// Passed in only so a change of shown columns calls `updateNSView`, which re-applies widths.
    let customization: TableColumnCustomization<FileItem>
    /// Told which table it is, once found.
    let found: (NSTableView) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async {
            context.coordinator.attach(near: view)
            if let table = context.coordinator.table { found(table) }
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async { context.coordinator.applySavedWidths() }
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.detach()
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    @MainActor
    final class Coordinator {
        private(set) weak var table: NSTableView?
        private var observers: [NSObjectProtocol] = []
        /// True while widths are being set from the saved ones, so those changes aren't saved.
        private var applying = false

        func attach(near view: NSView) {
            guard let table = Self.findTable(near: view) else { return }
            self.table = table
            applySavedWidths()
            let center = NotificationCenter.default
            observers.append(center.addObserver(
                forName: NSTableView.columnDidResizeNotification, object: table, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.saveIfUserResized() }
            })
            // When the list gets narrower or wider (a window resize), fit the saved widths again.
            if let clip = table.enclosingScrollView?.contentView {
                clip.postsFrameChangedNotifications = true
                observers.append(center.addObserver(
                    forName: NSView.frameDidChangeNotification, object: clip, queue: .main
                ) { [weak self] _ in
                    MainActor.assumeIsolated {
                        DispatchQueue.main.async { self?.applySavedWidths() }
                    }
                })
            }
        }

        func detach() {
            for observer in observers { NotificationCenter.default.removeObserver(observer) }
            observers = []
        }

        /// Sets the saved widths (the default ones for columns never dragged), squeezed in
        /// proportion when the list is too narrow for them.
        func applySavedWidths() {
            guard let table, !applying else { return }
            let saved = Self.savedWidths()
            let columns = table.tableColumns.filter { !$0.isHidden }
            guard !columns.isEmpty else { return }
            let clipWidth = table.enclosingScrollView?.contentView.bounds.width ?? 0
            let available = clipWidth - table.intercellSpacing.width * CGFloat(columns.count)
            var wanted: [CGFloat] = []
            var spare: CGFloat = 0   // saved before the column had a largest width: goes to Name
            for column in columns {
                let width = saved[column.title].map { CGFloat($0) } ?? ColumnDefaults.byTitle[column.title]
                    ?? (column.title == "Name" ? 0 : column.width)   // Name: worked out below
                wanted.append(min(width, column.maxWidth))
                spare += width - wanted[wanted.count - 1]
            }
            if let name = columns.firstIndex(where: { $0.title == "Name" }) {
                if saved["Name"] == nil {
                    wanted[name] = max(ColumnDefaults.name, available - wanted.reduce(0, +))
                } else {
                    wanted[name] += spare
                }
            }
            let total = wanted.reduce(0, +)
            let scale = available > 0 && total > available ? available / total : 1
            applying = true
            defer { applying = false }
            for (column, width) in zip(columns, wanted) {
                let fitted = min(max(width * scale, column.minWidth), column.maxWidth)
                if abs(column.width - fitted) > 0.5 { column.width = fitted }
            }
        }

        /// Saves the widths, but only when the user drags a column divider, not on a window resize.
        private func saveIfUserResized() {
            guard !applying, let table, let header = table.headerView, header.resizedColumn >= 0 else { return }
            var widths = Self.savedWidths()   // keep widths of hidden columns
            for column in table.tableColumns where !column.isHidden && !column.title.isEmpty {
                widths[column.title] = Double(column.width)
            }
            UserDefaults.standard.set(widths, forKey: DefaultsKey.fileListColumnWidths)
        }

        private static func savedWidths() -> [String: Double] {
            UserDefaults.standard.dictionary(forKey: DefaultsKey.fileListColumnWidths) as? [String: Double] ?? [:]
        }

        /// The nearest table with a header around `view` (the sidebar is an outline view, so skip those).
        private static func findTable(near view: NSView) -> NSTableView? {
            var ancestor = view.superview
            while let current = ancestor {
                if let table = firstTable(in: current) { return table }
                ancestor = current.superview
            }
            return nil
        }

        private static func firstTable(in view: NSView) -> NSTableView? {
            if let table = view as? NSTableView, !(table is NSOutlineView), table.headerView != nil {
                return table
            }
            for subview in view.subviews {
                if let table = firstTable(in: subview) { return table }
            }
            return nil
        }
    }
}
