import SwiftUI

/// Help ▸ Trouvé Help: the search syntax and the keyboard shortcuts, in a window of their own.
/// The search examples are those of the cheat sheet (SearchSyntax.swift). The shortcuts you can
/// change come from Settings; the fixed ones are listed here, so keep them in step with the menus.
struct HelpView: View {
    static let sceneID = "help"

    private enum Topic: String, CaseIterable, Identifiable {
        case search = "Search"
        case shortcuts = "Keyboard Shortcuts"
        var id: Self { self }
    }

    private struct Row: Identifiable {
        let keys: String
        let meaning: String
        var id: String { meaning }
    }

    /// Shortcuts that can't be changed in Settings.
    private static let fixed: [(title: String, rows: [Row])] = [
        ("Files", [
            Row(keys: "⌘N", meaning: "New window"),
            Row(keys: "⇧⌘O", meaning: "Add folder"),
            Row(keys: "⌘O", meaning: "Open"),
            Row(keys: "⇧⌘R", meaning: "Reveal in Finder"),
            Row(keys: "⌘Y", meaning: "Quick Look"),
            Row(keys: "⌘T", meaning: "Tags"),
            Row(keys: "⌃1, ⌃2…", meaning: "Put on a reading shelf, in shelf order"),
            Row(keys: "⌘Z", meaning: "Undo a move, rename or trashing"),
            Row(keys: "⌘[  ⌘]", meaning: "Back and forward between files"),
            Row(keys: "⌃⌘1…9", meaning: "Switch database"),
        ]),
        ("Search", [
            Row(keys: "⌘F", meaning: "Search, or find in the preview you clicked into"),
            Row(keys: "⌘L", meaning: "Go to the search box"),
            Row(keys: "⌥⌘F", meaning: "Search all databases"),
            Row(keys: "⌘S", meaning: "Save search"),
            Row(keys: "Esc", meaning: "Clear the search (in the search box)"),
        ]),
        ("Preview", [
            Row(keys: "⌘G  ⇧⌘G", meaning: "Next and previous match"),
            Row(keys: "⌥⌘G", meaning: "Go to page in a PDF"),
            Row(keys: "⌥⌘←  ⌥⌘→", meaning: "Back and forward inside a PDF"),
            Row(keys: "⌃U", meaning: "Highlight the selected text"),
            Row(keys: "⌥⌘P", meaning: "Preview below the list or beside it"),
        ]),
    ]

    @Environment(AppPreferences.self) private var preferences
    @State private var topic = Topic.search

    var body: some View {
        VStack(spacing: 0) {
            Picker("Topic", selection: $topic) {
                ForEach(Topic.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .padding(10)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    switch topic {
                    case .search: search
                    case .shortcuts: shortcuts
                    }
                    Divider()
                    Link("Full guide on GitHub",
                         destination: URL(string: "https://github.com/localauthor/trouve#readme")!)
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .id(topic)   // each topic starts at the top
        }
        .frame(minWidth: 480, minHeight: 360)
    }

    @ViewBuilder
    private var search: some View {
        note("Type in the search box (⌘F). Results update as you type, and every word must appear in "
             + "the file's name, folder path, tags, comment or text.")
        ForEach(SearchSyntaxSheet.groups) { group in
            section(group.title, rows: group.examples.map { Row(keys: $0.query, meaning: $0.meaning) },
                    keyWidth: 220)
        }
        note(SearchSyntaxSheet.note)
    }

    @ViewBuilder
    private var shortcuts: some View {
        ForEach(ShortcutAction.groups, id: \.title) { group in
            section(group.title, rows: group.actions.map { action in
                let keys = preferences.shortcuts(for: action).map(\.display).joined(separator: "  ")
                return Row(keys: keys.isEmpty ? "none" : keys, meaning: action.title)
            })
        }
        note("The shortcuts above can be changed in Settings ▸ Shortcuts. Those below are fixed.")
        ForEach(Self.fixed, id: \.title) { group in
            section(group.title, rows: group.rows)
        }
    }

    private func section(_ title: String, rows: [Row], keyWidth: CGFloat = 110) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            ForEach(rows) { row in
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(row.keys)
                        .font(.system(.body, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(width: keyWidth, alignment: .leading)
                    Text(row.meaning)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}
