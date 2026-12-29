import SwiftUI
import TrouveCore
import UniformTypeIdentifiers

/// The sidebar sections under All Files, which you can put in any order:
/// drag a section's header onto another, or right-click a header for Move Up / Move Down.
enum SidebarSection: String, CaseIterable, Identifiable {
    case reading, bookOrbit, smartFolders, tags, folders, savedSearches

    var id: String { rawValue }

    var title: String {
        switch self {
        case .reading: return "Reading"
        case .bookOrbit: return "BookOrbit"
        case .smartFolders: return "Smart Folders"
        case .tags: return "Tags"
        case .folders: return "Folders"
        case .savedSearches: return "Saved Searches"
        }
    }

    /// What a dragged header carries, so a dropped file or text is never taken for a section.
    static let dragPrefix = "trouve-sidebar-section:"

    /// The saved order (comma-separated). A section missing from it (one added since) goes
    /// where it is in `allCases`: Reading, new with the shelves, starts at the top.
    static func order(from saved: String) -> [SidebarSection] {
        var order = saved.split(separator: ",").compactMap { SidebarSection(rawValue: String($0)) }
        for (index, section) in allCases.enumerated() where !order.contains(section) {
            order.insert(section, at: min(index, order.count))
        }
        return order
    }
}

extension DatabaseSession {
    /// Sections that have something to show (Tags and Saved Searches hide while empty).
    func isShown(_ section: SidebarSection) -> Bool {
        switch section {
        case .reading, .smartFolders, .folders: return true
        case .bookOrbit: return showsBookOrbit && BookOrbit.shared.isSetUp   // both in Settings ▸ BookOrbit
        case .tags: return !sidebarTags.isEmpty
        case .savedSearches: return !savedSearches.isEmpty
        }
    }

    /// The selectable rows of a section, top to bottom (for the arrow keys).
    func sidebarItems(in section: SidebarSection) -> [SidebarItem] {
        switch section {
        case .reading: return ShelfSettings.shared.usable.map { .tag($0.tag) }
        case .bookOrbit: return !showsBookOrbit ? [] : BookOrbit.shared.visibleLists.map { .bookOrbit($0.id) }
        case .smartFolders: return smartSidebarItems
        case .tags: return tagSidebarItems
        case .folders: return folderRows.map { .folder($0.path) }
        case .savedSearches: return []
        }
    }
}

/// A section header you can drag onto another header, or move with its right-click menu.
struct MovableSectionHeader<Accessory: View>: View {
    let section: SidebarSection
    @Binding var orderRaw: String
    /// Sections currently in the sidebar, in order (hidden ones can't be swapped with).
    let visible: [SidebarSection]
    /// For a section that remembers whether it's folded: a click on the header folds or unfolds it.
    var isExpanded: Binding<Bool>?
    @ViewBuilder var accessory: Accessory
    @State private var targeted = false

    var body: some View {
        HStack {
            Text(section.title)
            // Next to the title, not at the right edge: the fold arrow that appears there on
            // hover pushed buttons around.
            accessory
            if let isExpanded {
                Image(systemName: "chevron.right")
                    .imageScale(.small)
                    .rotationEffect(.degrees(isExpanded.wrappedValue ? 90 : 0))
                    .accessibilityHidden(true)
            }
            Spacer()
        }
        .contentShape(Rectangle())
        // Only where we do the folding: macOS handles clicks on the other headers itself.
        .gesture(isExpanded.map { expanded in TapGesture().onEnded { expanded.wrappedValue.toggle() } })
        .accessibilityActions {
            if let isExpanded {
                Button(isExpanded.wrappedValue ? "Fold" : "Unfold") { isExpanded.wrappedValue.toggle() }
            }
        }
        .overlay(alignment: .top) {
            if targeted {
                Rectangle().fill(Color.accentColor).frame(height: 2).offset(y: -3)
            }
        }
        .draggable(SidebarSection.dragPrefix + section.rawValue) {
            Text(section.title).padding(4)
        }
        .dropDestination(for: String.self) { items, _ in
            guard let raw = items.first, raw.hasPrefix(SidebarSection.dragPrefix),
                  let dragged = SidebarSection(rawValue: String(raw.dropFirst(SidebarSection.dragPrefix.count))),
                  dragged != section else { return false }
            move(dragged, before: section)
            return true
        } isTargeted: { targeted = $0 }
        .contextMenu {
            Button("Move Section Up") { step(-1) }
                .disabled(visible.first == section)
            Button("Move Section Down") { step(1) }
                .disabled(visible.last == section)
        }
        .accessibilityAction(named: "Move Section Up") { step(-1) }
        .accessibilityAction(named: "Move Section Down") { step(1) }
    }

    private var order: [SidebarSection] { SidebarSection.order(from: orderRaw) }

    private func save(_ order: [SidebarSection]) {
        orderRaw = order.map(\.rawValue).joined(separator: ",")
    }

    /// Puts `dragged` just above `target` (dropping on the header below it moves it down one).
    private func move(_ dragged: SidebarSection, before target: SidebarSection) {
        var order = self.order
        let from = order.firstIndex(of: dragged)!
        var to = order.firstIndex(of: target)!
        // Dropping on the next visible header means "below it".
        if let i = visible.firstIndex(of: dragged), i + 1 < visible.count, visible[i + 1] == target {
            to += 1
        }
        order.remove(at: from)
        if from < to { to -= 1 }
        order.insert(dragged, at: min(to, order.count))
        save(order)
    }

    /// Swaps this section with the visible one above (-1) or below (+1).
    private func step(_ direction: Int) {
        guard let i = visible.firstIndex(of: section), visible.indices.contains(i + direction) else { return }
        let other = visible[i + direction]
        var order = self.order
        let a = order.firstIndex(of: section)!, b = order.firstIndex(of: other)!
        order.swapAt(a, b)
        save(order)
    }
}
