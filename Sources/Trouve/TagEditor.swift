import AppKit
import SwiftUI
import TrouveCore

/// Adding and removing Finder tags. The tags are written to the files themselves,
/// exactly as Finder does, so Finder (and Spotlight) see the same tags.
extension WindowState {
    /// Opens the tag editor for these files.
    func beginEditingTags(_ ids: Set<Int64>) {
        let targets = displayed.filter { ids.contains($0.id) && !EbookShelves.isEbook($0) && !$0.isFolder }
        guard !targets.isEmpty else { return }
        tagEditTarget = TagEdit(items: targets)
    }

    /// Turns tags on (true) or off (false) on each file. Tags not mentioned stay as they are.
    func applyTags(_ changes: [String: Bool], to items: [FileItem], done: (@MainActor @Sendable () -> Void)? = nil) {
        rewriteTags(of: items, done: done) { current in
            var tags = current.filter { changes[$0] != false }
            for (tag, on) in changes.sorted(by: { $0.key < $1.key }) where on && !tags.contains(tag) {
                tags.append(tag)
            }
            return tags
        }
    }

    /// Gives each file new tags: `transform` gets the tags the file has now and returns its new ones.
    /// `done` runs on the main thread once the index has caught up.
    func rewriteTags(of items: [FileItem], done: (@MainActor @Sendable () -> Void)? = nil, _ transform: ([String]) -> [String]) {
        var failed: [String] = []
        var updated: [String: [String]] = [:]
        for item in items where !EbookShelves.isEbook(item) {
            // Start from the tags the file has right now, not the ones in the index:
            // tags added in Finder since the file was last indexed must not be lost.
            // (A file with no tags has no tag list at all, hence `?? []`.)
            let onDisk = try? item.url.resourceValues(forKeys: [.tagNamesKey])
            let current = onDisk.map { $0.tagNames ?? [] } ?? item.tags
            var tags: [String] = []
            for tag in transform(current) where !tags.contains(tag) { tags.append(tag) }
            guard tags != current else { continue }
            do {
                try (item.url as NSURL).setResourceValue(tags, forKey: .tagNamesKey)
                updated[item.path] = tags
            } catch {
                failed.append(item.name)
            }
        }
        session.indexer.updateTags(updated.map { (path: $0.key, tags: $0.value) }, then: done)
        // Show the new tags right away; the index catches up in the background.
        if !updated.isEmpty {
            displayed = displayed.map { item in
                guard let tags = updated[item.path] else { return item }
                return item.withTags(tags)
            }
            for (id, item) in itemsByID { if let tags = updated[item.path] { itemsByID[id] = item.withTags(tags) } }
        }
        if !failed.isEmpty {
            let names = failed.prefix(5).map { "“\($0)”" }.joined(separator: ", ")
            errorMessage = "Couldn't change the tags of " + names + (failed.count > 5 ? " and \(failed.count - 5) more." : ".")
        }
    }

    // MARK: Whole tags (the sidebar's Tags rows)

    /// Renames a tag on every file that has it. Renaming to a tag that exists merges the two.
    func renameTag(_ old: String, to typed: String) {
        let cleaned = DatabaseSession.cleanedTag(typed)
        guard !cleaned.isEmpty, cleaned != old else { return }
        // Reuse an existing tag if only the capitals differ.
        let name = session.sidebarTags.first { $0 != old && $0.caseInsensitiveCompare(cleaned) == .orderedSame } ?? cleaned
        let viewing = sidebarSelection.contains(.tag(old))
        rewriteTags(of: session.filesTagged(old), done: { [weak self] in
            if viewing { self?.selectSidebar(.tag(name)) } else { self?.reload() }
        }) { current in
            current.map { $0 == old ? name : $0 }   // keeps the tag's place; a duplicate is dropped
        }
    }

    /// Takes a tag off every file that has it. The files are otherwise left alone.
    func deleteTag(_ tag: String) {
        let viewing = sidebarSelection.contains(.tag(tag))
        rewriteTags(of: session.filesTagged(tag), done: { [weak self] in
            if viewing { self?.selectSidebar(.allFiles) } else { self?.reload() }
        }) { current in
            current.filter { $0 != tag }
        }
    }

    /// Files dropped on a tag in the sidebar get that tag. Files that aren't indexed are left
    /// alone, and you're told so.
    func addTag(_ tag: String, toFilesAt urls: [URL]) -> Bool {
        let urls = urls.filter(\.isFileURL)
        // Looked up however the path is spelled (see IndexDatabase.files(at:)).
        let found = session.db.files(at: urls)
        explainSkipped(zip(urls, found).filter { $0.1 == nil }.map(\.0), placedOn: "tagged “\(tag)”")
        let items = found.compactMap { $0 }
        guard !items.isEmpty else { return false }
        let viewing = sidebarSelection.contains(.tag(tag))
        applyTags([tag: true], to: items, done: viewing ? { [weak self] in self?.reload() } as @MainActor @Sendable () -> Void : nil)
        return true
    }
}

/// A request to edit the tags of some files (shown as a sheet).
struct TagEdit: Identifiable {
    let id = UUID()
    let items: [FileItem]
}

extension FileItem {
    func withTags(_ tags: [String]) -> FileItem {
        FileItem(id: id, path: path, name: name, kind: kind, size: size, modified: modified, added: added, pages: pages, tags: tags, snippet: snippet)
    }
}

/// The tag editor: a checkbox for every tag, and a box to type a new one.
/// With several files selected, a "–" means some of them have the tag.
struct TagEditorSheet: View {
    @Environment(WindowState.self) private var state
    @Environment(\.dismiss) private var dismiss
    let edit: TagEdit

    /// nil = leave as it is (mixed), true = on for all, false = off for all
    @State private var choices: [String: Bool?] = [:]
    @State private var allTags: [String] = []
    @State private var newTag = ""
    @State private var filter = ""
    @FocusState private var newTagFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(edit.items.count == 1 ? "Tags for “\(edit.items[0].name)”" : "Tags for \(edit.items.count) files")
                .font(.headline)
                .lineLimit(1)

            HStack {
                TextField("New tag", text: $newTag, prompt: Text("Type a tag and press Return"))
                    .focused($newTagFocused)
                    .onSubmit(addNewTag)
                Button("Add", action: addNewTag)
                    .disabled(cleaned(newTag).isEmpty)
            }

            if allTags.isEmpty {
                Text("No tags yet.").foregroundStyle(.secondary).font(.callout)
            } else {
                List {
                    ForEach(visibleTags, id: \.self) { tag in
                        TagCheckbox(tag: tag, state: choices[tag] ?? false) { toggle(tag) }
                    }
                }
                .listStyle(.bordered(alternatesRowBackgrounds: false))
                .frame(height: min(CGFloat(visibleTags.count) * 24 + 8, 260))
            }

            HStack {
                Text("These are Finder tags: Finder sees the same ones.")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Save", action: save)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 400)
        .onAppear(perform: load)
    }

    /// Tags typed in the "New tag" box filter the list as you type.
    private var visibleTags: [String] {
        let typed = cleaned(newTag)
        guard !typed.isEmpty else { return allTags }
        return allTags.filter { $0.localizedCaseInsensitiveContains(typed) || (choices[$0] ?? false) != false }
    }

    private func load() {
        let counts = Dictionary(edit.items.flatMap(\.tags).map { ($0, 1) }, uniquingKeysWith: +)
        var tags = Set(state.session.knownTags())
        tags.formUnion(counts.keys)
        for tag in tags {
            let count = counts[tag] ?? 0
            let choice: Bool? = count == 0 ? false : (count == edit.items.count ? true : nil)
            choices.updateValue(choice, forKey: tag)   // (plain "=" with nil would remove the entry)
        }
        // Ticked tags first, then mixed, then the rest. The order is set here only,
        // so rows don't move while you click them.
        func rank(_ tag: String) -> Int {
            switch counts[tag] ?? 0 {
            case edit.items.count: 0
            case 0: 2
            default: 1
            }
        }
        allTags = tags.sorted {
            rank($0) != rank($1) ? rank($0) < rank($1) : $0.localizedStandardCompare($1) == .orderedAscending
        }
        newTagFocused = true
    }

    private func toggle(_ tag: String) {
        // mixed → on → off → on …
        let current = choices[tag] ?? false
        choices.updateValue(current == true ? false : true, forKey: tag)
    }

    private func addNewTag() {
        let tag = cleaned(newTag)
        guard !tag.isEmpty else {
            save()   // Return in an empty box saves, like the Save button
            return
        }
        // Reuse an existing tag if only the capitals differ.
        let existing = allTags.first { $0.caseInsensitiveCompare(tag) == .orderedSame }
        let name = existing ?? tag
        // A tag you type moves to the top, so you can see it's ticked.
        if (choices[name] ?? false) != true {
            allTags.removeAll { $0 == name }
            allTags.insert(name, at: 0)
        }
        choices.updateValue(true, forKey: name)
        newTag = ""
    }

    private func save() {
        // Only tags whose box you clicked change; mixed ones stay as they are on each file.
        var changes: [String: Bool] = [:]
        for (tag, choice) in choices {
            if let on = choice { changes[tag] = on }
        }
        dismiss()
        state.applyTags(changes, to: edit.items)
    }

    private func cleaned(_ text: String) -> String { DatabaseSession.cleanedTag(text) }
}

/// One row: a checkbox (✓, – or empty) and the tag's name.
private struct TagCheckbox: View {
    let tag: String
    let state: Bool?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: state == true ? "checkmark.square.fill" : state == nil ? "minus.square.fill" : "square")
                    .foregroundStyle(state == false ? Color.secondary : Color.accentColor)
                Text(tag)
                Spacer()
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(state == nil ? "Some of the selected files have this tag. Click to give it to all of them." : "")
    }
}
