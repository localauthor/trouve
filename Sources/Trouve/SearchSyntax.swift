import SwiftUI

/// The search syntax cheat sheet: a small popover of examples, opened from the search box's
/// magnifying-glass menu or Help ▸ Search Syntax. Clicking an example puts it in the search box.
/// The syntax itself is in TrouveCore/QueryParser.swift; keep the two in step.
struct SearchSyntaxSheet: View {
    @Environment(WindowState.self) private var state
    @Environment(\.dismiss) private var dismiss

    struct Example: Identifiable {
        let query: String
        let meaning: String
        var id: String { query }
    }

    struct Group: Identifiable {
        let title: String
        let examples: [Example]
        var id: String { title }
    }

    /// Also listed in the help window (HelpWindow.swift).
    static let groups: [Group] = [
        Group(title: "Words", examples: [
            Example(query: "kafka prague", meaning: "both words"),
            Example(query: "kafka OR kleist", meaning: "either word"),
            Example(query: "kafka -draft", meaning: "leave out files with “draft”"),
            Example(query: "\"short story\"", meaning: "exact phrase"),
            Example(query: "transl*", meaning: "words starting with “transl”"),
            Example(query: "(kafka OR kleist) prague", meaning: "group with parentheses"),
        ]),
        Group(title: "Nearby", examples: [
            Example(query: "kafka NEAR prague", meaning: "within 10 words, either order"),
            Example(query: "kafka NEAR/3 prague", meaning: "within 3 words"),
            Example(query: "\"short story\" NEAR/5 kafka", meaning: "phrases work too"),
        ]),
        Group(title: "Where", examples: [
            Example(query: "name:report", meaning: "file name"),
            Example(query: "tag:urgent", meaning: "Finder tag"),
            Example(query: "text:kafka", meaning: "document text only"),
            Example(query: "comment:walden", meaning: "Finder comment"),
            Example(query: "path:teaching", meaning: "folder path"),
        ]),
        Group(title: "Type and date", examples: [
            Example(query: "type:pdf", meaning: "PDFs (also org, epub, word, md…)"),
            Example(query: "type:bookorbit", meaning: "BookOrbit ebooks on your shelves"),
            Example(query: "-type:epub", meaning: "anything but EPUBs"),
            Example(query: "folder:reading", meaning: "folders (not files) with \"reading\" in their name or path"),
            Example(query: "after:30d", meaning: "changed in the last 30 days (d w m y)"),
            Example(query: "before:2023-06", meaning: "changed before June 2023"),
        ]),
    ]

    static let note = "Operators (AND, OR, NOT, NEAR) must be in capitals. Accents don't matter."

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Self.groups) { group in
                VStack(alignment: .leading, spacing: 2) {
                    Text(group.title)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    ForEach(group.examples) { example in
                        exampleRow(example)
                    }
                }
            }
            Divider()
            Text(Self.note)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(width: 400)
    }

    private func exampleRow(_ example: Example) -> some View {
        Button {
            state.searchText = example.query
            state.requestFocus(.search)
            dismiss()
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(example.query)
                    .font(.system(.body, design: .monospaced))
                    .frame(width: 190, alignment: .leading)
                Text(example.meaning)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Search for \(example.query)")
        .accessibilityLabel("\(example.query): \(example.meaning)")
    }
}

/// Lets Help ▸ Search Syntax open the cheat sheet in the window in front.
struct SearchSyntaxShownKey: FocusedValueKey {
    typealias Value = Binding<Bool>
}

extension FocusedValues {
    var searchSyntaxShown: Binding<Bool>? {
        get { self[SearchSyntaxShownKey.self] }
        set { self[SearchSyntaxShownKey.self] = newValue }
    }
}

/// Help ▸ Search Syntax.
struct SearchSyntaxCommand: View {
    @FocusedBinding(\.searchSyntaxShown) private var shown

    var body: some View {
        Button("Search Syntax") { shown = true }
            .disabled(shown == nil)
    }
}
