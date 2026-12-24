import AppKit
import SwiftUI
import TrouveCore

// MARK: - Your own smart folders

/// A smart folder you made: optional search words plus rules, such as
/// "Kind is PDF document" and "Tags include Teaching". Kept in the app's settings.
struct SmartFolder: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var words = ""            // search words, in the search box's language (may be empty)
    var matchAll = true       // all rules must match (true) or any one of them (false)
    var rules: [SmartRule] = []

    /// The rules as SQL (nil when there are no rules).
    var filter: SQLFilter? {
        let parts = rules.compactMap(\.filter)
        guard !parts.isEmpty else { return nil }
        return SQLFilter(condition: parts.map { "(\($0.condition))" }.joined(separator: matchAll ? " AND " : " OR "),
                         values: parts.flatMap(\.values))
    }
}

/// One rule of a smart folder.
struct SmartRule: Codable, Identifiable, Equatable {
    enum Field: String, Codable, CaseIterable, Identifiable {
        case kind, tags, added, modified, size, pages, name, folder, text
        var id: String { rawValue }
        var title: String {
            switch self {
            case .kind: return "Kind"
            case .tags: return "Tags"
            case .added: return "Date Added"
            case .modified: return "Date Modified"
            case .size: return "Size"
            case .pages: return "Pages"
            case .name: return "Name"
            case .folder: return "Folder"
            case .text: return "PDF Text"
            }
        }
        /// The ways this field can be compared, first one is the default.
        var ops: [Op] {
            switch self {
            case .kind: return [.is, .isNot]
            case .tags: return [.include, .exclude]
            case .added, .modified: return [.inLast, .thisYear, .after, .before]
            case .size, .pages: return [.greater, .less]
            case .name: return [.contains, .notContains]
            case .folder: return [.inside, .notInside]
            case .text: return [.missing]
            }
        }
    }

    enum Op: String, Codable, Identifiable {
        case `is`, isNot, include, exclude, inLast, thisYear, after, before, greater, less,
             contains, notContains, inside, notInside, missing
        var id: String { rawValue }
        func title(for field: Field) -> String {
            switch self {
            case .is: return "is"
            case .isNot: return "is not"
            case .include: return "include"
            case .exclude: return "don't include"
            case .inLast: return "is in the last"
            case .thisYear: return "is this year"
            case .after: return "is after"
            case .before: return "is before"
            case .greater: return field == .pages ? "is more than" : "is bigger than"
            case .less: return field == .pages ? "is fewer than" : "is smaller than"
            case .contains: return "contains"
            case .notContains: return "doesn't contain"
            case .inside: return "is inside"
            case .notInside: return "isn't inside"
            case .missing: return "is missing"
            }
        }
    }

    var id = UUID()
    var field: Field = .kind
    var op: Op = .is
    /// Depends on the rule: a kind, a tag, a number of days, a date (yyyy-MM-dd),
    /// a size in MB, a number of pages, some text, or a folder's path.
    var value = ""

    static let dayFormat: DateFormatter = {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy-MM-dd"
        return format
    }()

    /// The rule as SQL, or nil if it isn't filled in yet (such a rule is ignored).
    var filter: SQLFilter? {
        let text = value.trimmingCharacters(in: .whitespaces)
        // Only ordinary numbers: "inf", "nan" or "1e30" would crash the conversions to whole numbers below.
        let number = Double(text.replacingOccurrences(of: ",", with: ".")).flatMap { $0.isFinite && abs($0) < 1e12 ? $0 : nil }
        switch (field, op) {
        case (.kind, .is), (.kind, .isNot):
            guard !text.isEmpty else { return nil }
            return SQLFilter(condition: "f.kind \(op == .is ? "=" : "!=") ? COLLATE NOCASE", values: [text])
        case (.tags, .include), (.tags, .exclude):
            guard !text.isEmpty else { return nil }
            // Tags are stored one per line; this matches one whole tag.
            return SQLFilter(condition: "(char(10) || f.tags || char(10)) \(op == .include ? "" : "NOT ")LIKE ('%' || char(10) || ? || char(10) || '%')",
                             values: [text])
        case (.added, _), (.modified, _):
            let column = field == .added ? "f.added" : "f.modified"
            switch op {
            case .inLast:
                guard let days = number, days > 0 else { return nil }
                return SQLFilter(condition: "\(column) >= ?", values: [Date().timeIntervalSince1970 - days * 86_400])
            case .thisYear:
                let start = Calendar.current.dateInterval(of: .year, for: Date())?.start ?? Date()
                return SQLFilter(condition: "\(column) >= ?", values: [start.timeIntervalSince1970])
            case .after:
                guard let day = Self.dayFormat.date(from: text) else { return nil }
                let end = Calendar.current.date(byAdding: .day, value: 1, to: day) ?? day
                return SQLFilter(condition: "\(column) >= ?", values: [end.timeIntervalSince1970])
            case .before:
                guard let day = Self.dayFormat.date(from: text) else { return nil }
                return SQLFilter(condition: "\(column) > 0 AND \(column) < ?", values: [day.timeIntervalSince1970])
            default: return nil
            }
        case (.size, _):
            guard let megabytes = number else { return nil }
            return SQLFilter(condition: "f.size \(op == .greater ? ">" : "<") ?", values: [Int64(megabytes * 1_048_576)])
        case (.pages, _):
            guard let pages = number else { return nil }
            return SQLFilter(condition: op == .greater ? "f.pages > ?" : "f.pages > 0 AND f.pages < ?", values: [Int64(pages)])
        case (.name, _):
            guard !text.isEmpty else { return nil }
            let escaped = text.replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "%", with: "\\%").replacingOccurrences(of: "_", with: "\\_")
            return SQLFilter(condition: "f.name \(op == .contains ? "" : "NOT ")LIKE ? ESCAPE '\\'", values: ["%" + escaped + "%"])
        case (.folder, _):
            guard !text.isEmpty, let (condition, values) = IndexDatabase.pathCondition(column: "f.path", folders: [text]) else { return nil }
            return SQLFilter(condition: op == .inside ? condition : "NOT \(condition)",
                             values: values)
        case (.text, _):
            return IndexDatabase.textlessFilter
        default:
            return nil
        }
    }

    /// A sensible starting value when the field or comparison changes.
    mutating func reset(field newField: Field) {
        field = newField
        op = newField.ops[0]
        switch newField {
        case .added, .modified: value = "30"
        case .size: value = "10"
        case .pages: value = "100"
        default: value = ""
        }
    }

    mutating func reset(op newOp: Op) {
        guard newOp != op else { return }
        op = newOp
        switch newOp {
        case .inLast: value = "30"
        case .thisYear: value = ""
        case .after, .before: value = Self.dayFormat.string(from: Date())
        default: break
        }
    }
}

// MARK: - Built-in smart folders and the sidebar

extension DatabaseSession {
    static let recentDaysChoices = [7, 30, 90]

    /// The name shown in the window's title for a smart item.
    func smartTitle(_ item: SidebarItem) -> String? {
        switch item {
        case .recentlyAdded: return "Recently Added"
        case .recentlyModified: return "Recently Modified"
        case .tag(let tag): return tag
        case .smart(let id): return smartFolders.first { $0.id == id }?.name ?? "Smart Folder"
        default: return nil
        }
    }

    /// The SQL that picks a smart item's files (nil: no limit).
    func smartFilter(for item: SidebarItem) -> SQLFilter? {
        let since = Date().timeIntervalSince1970 - Double(recentDays) * 86_400
        switch item {
        case .recentlyAdded: return SQLFilter(condition: "f.added >= ?", values: [since])
        case .recentlyModified: return SQLFilter(condition: "f.modified >= ?", values: [since])
        case .tag(let tag): return SmartRule(field: .tags, op: .include, value: tag).filter
        case .smart(let id):
            return smartFolders.first { $0.id == id }?.filter ?? (smartFolders.contains { $0.id == id } ? nil : SQLFilter(condition: "0", values: []))
        default: return nil
        }
    }

    /// Every smart item in sidebar order (tags only when the Tags row is unfolded).
    var smartSidebarItems: [SidebarItem] {
        smartEntries.flatMap { entry -> [SidebarItem] in
            switch entry {
            case .recentlyAdded: return [.recentlyAdded]
            case .recentlyModified: return [.recentlyModified]
            case .tags: return []   // tags have their own section now (see tagSidebarItems)
            case .folder(let folder): return [.smart(folder.id)]
            }
        }
    }

    /// The rows of the sidebar's Tags section (none while it's folded).
    var tagSidebarItems: [SidebarItem] {
        tagSectionExpanded ? sidebarTags.map { .tag($0) } : []
    }

    /// The rows of the Smart Folders section in the order you dragged them into.
    /// (The Tags row is left out while no file has a tag.)
    var smartEntries: [SmartEntry] {
        let all: [SmartEntry] = [.recentlyAdded, .recentlyModified]
            + smartFolders.map { .folder($0) }
        let order = smartOrder
        // Entries not in the saved order (new smart folders) go to the end, in their own order.
        return all.enumerated().sorted { a, b in
            let ia = order.firstIndex(of: a.element.key) ?? order.count + a.offset
            let ib = order.firstIndex(of: b.element.key) ?? order.count + b.offset
            return ia < ib
        }.map(\.element)
    }

    func moveSmartEntries(from source: IndexSet, to destination: Int) {
        var entries = smartEntries
        entries.move(fromOffsets: source, toOffset: destination)
        var keys = entries.map(\.key)
        if !keys.contains(SmartEntry.tags.key) { keys.append(SmartEntry.tags.key) }   // hidden for now
        smartOrder = keys
    }
}

extension WindowState {
    /// The smart sidebar item being shown (Recently Added, a tag, one of yours…), if any.
    var selectedSmartItem: SidebarItem? {
        guard sidebarSelection.contains(sidebarAnchor) else { return nil }
        switch sidebarAnchor {
        case .recentlyAdded, .recentlyModified, .tag, .smart: return sidebarAnchor
        default: return nil
        }
    }

    var selectedSmartFolder: SmartFolder? {
        guard case .smart(let id) = selectedSmartItem else { return nil }
        return session.smartFolders.first { $0.id == id }
    }

    /// Saves a new or changed smart folder and shows it.
    func saveSmartFolder(_ folder: SmartFolder) {
        session.saveSmartFolder(folder)
        selectSidebar(.smart(folder.id))
        reload()
    }
}

/// One row of the Smart Folders section (the Tags row holds one row per tag).
enum SmartEntry: Identifiable {
    case recentlyAdded, recentlyModified, tags
    case folder(SmartFolder)

    /// How it's named in the saved order.
    var key: String {
        switch self {
        case .recentlyAdded: return "recentlyAdded"
        case .recentlyModified: return "recentlyModified"
        case .tags: return "tags"
        case .folder(let folder): return folder.id.uuidString
        }
    }
    var id: String { key }
}

/// The "Smart Folders" rows of the sidebar. Drag them into any order.
struct SmartFolderRows: View {
    @Environment(WindowState.self) private var state

    var body: some View {
        ForEach(state.session.smartEntries) { entry in
            switch entry {
            case .recentlyAdded:
                row(.recentlyAdded, "Recently Added", "tray.and.arrow.down")
            case .recentlyModified:
                row(.recentlyModified, "Recently Modified", "pencil.and.list.clipboard")
            case .tags:
                EmptyView()   // tags have their own section in the sidebar (SidebarView)
            case .folder(let folder):
                row(.smart(folder.id), folder.name, "gearshape")
                    .contextMenu {
                        Button("Edit Smart Folder…") { state.smartFolderEditing = folder }
                        Button("Delete Smart Folder") { state.session.deleteSmartFolder(folder) }
                    }
            }
        }
        .onMove { state.session.moveSmartEntries(from: $0, to: $1) }
    }

    private func row(_ item: SidebarItem, _ name: String, _ icon: String) -> some View {
        Label(name, systemImage: icon)
            .lineLimit(1)
            .badge(state.session.smartCounts[item] ?? 0)
            .tag(item)
    }
}

// MARK: - The editor sheet

/// Making a new smart folder, or changing one.
struct SmartFolderSheet: View {
    @Environment(WindowState.self) private var state
    @Environment(\.dismiss) private var dismiss
    @State var folder: SmartFolder
    @State private var matchCount: Int?
    @State private var kinds: [String] = []
    @State private var tags: [String] = []
    private let isNew: Bool

    init(folder: SmartFolder, isNew: Bool) {
        _folder = State(initialValue: folder)
        self.isNew = isNew
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(isNew ? "New Smart Folder" : "Edit Smart Folder").font(.headline)
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 10) {
                GridRow {
                    Text("Name").foregroundStyle(.secondary).gridColumnAlignment(.trailing)
                    TextField("Name", text: $folder.name, prompt: Text("Smart folder name"))
                        .labelsHidden()
                }
                GridRow {
                    Text("Containing").foregroundStyle(.secondary)
                    TextField("Containing", text: $folder.words, prompt: Text("Words to search for (optional)"))
                        .labelsHidden()
                }
            }
            Divider()
            HStack(spacing: 6) {
                Text("Show files that match")
                Picker("Match", selection: $folder.matchAll) {
                    Text("all").tag(true)
                    Text("any").tag(false)
                }
                .labelsHidden()
                .fixedSize()
                Text("of these rules:")
            }
            VStack(alignment: .leading, spacing: 8) {
                ForEach($folder.rules) { $rule in
                    RuleRow(rule: $rule, kinds: kinds, tags: tags,
                            onAdd: { addRule(after: rule.id) },
                            onRemove: { folder.rules.removeAll { $0.id == rule.id } })
                }
                if folder.rules.isEmpty {
                    Button("Add Rule") { addRule(after: nil) }
                }
            }
            Spacer(minLength: 0)
            HStack {
                if let matchCount {
                    Text(matchCount == 1 ? "1 file matches" : "\(matchCount.formatted()) files match")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(isNew ? "Create" : "Save") {
                    var saved = folder
                    saved.name = saved.name.trimmingCharacters(in: .whitespaces)
                    state.saveSmartFolder(saved)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(folder.name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 620)
        .frame(minHeight: 360)
        .onAppear {
            kinds = (try? state.session.db.allKinds()) ?? []
            tags = state.session.knownTags() + ShelfSettings.shared.usable.map(\.tag)   // a rule can use a shelf too
            if folder.rules.isEmpty { addRule(after: nil) }
        }
        .task(id: folder) { await countMatches() }
    }

    private func addRule(after id: UUID?) {
        var rule = SmartRule()
        rule.reset(field: .kind)
        rule.value = kinds.first(where: { $0.localizedCaseInsensitiveContains("PDF") }) ?? kinds.first ?? ""
        if let id, let index = folder.rules.firstIndex(where: { $0.id == id }) {
            folder.rules.insert(rule, at: index + 1)
        } else {
            folder.rules.append(rule)
        }
    }

    /// "21 files match", worked out a moment after each change.
    private func countMatches() async {
        try? await Task.sleep(for: .milliseconds(250))
        guard !Task.isCancelled else { return }
        let db = state.session.db
        let snapshot = folder
        let count: Int? = await Task.detached(priority: .userInitiated) {
            let words = snapshot.words.trimmingCharacters(in: .whitespaces)
            if words.isEmpty {
                return try? db.count(filter: snapshot.filter ?? SQLFilter(condition: "1", values: []))
            }
            return (try? db.search(typed: words, inside: nil, filter: snapshot.filter, limit: 100_000))?.count
        }.value
        if !Task.isCancelled { matchCount = count }
    }
}

/// One rule: field, comparison, value, and the − + buttons.
private struct RuleRow: View {
    @Environment(WindowState.self) private var state
    @Binding var rule: SmartRule
    let kinds: [String]
    let tags: [String]
    let onAdd: () -> Void
    let onRemove: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Picker("Field", selection: Binding(get: { rule.field }, set: { rule.reset(field: $0) })) {
                ForEach(SmartRule.Field.allCases) { Text($0.title).tag($0) }
            }
            .labelsHidden()
            .frame(width: 140)
            Picker("Comparison", selection: Binding(get: { rule.op }, set: { rule.reset(op: $0) })) {
                ForEach(rule.field.ops) { Text($0.title(for: rule.field)).tag($0) }
            }
            .labelsHidden()
            .frame(width: 150)
            valueEditor
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(action: onRemove) { Image(systemName: "minus") }
                .help("Remove this rule")
            Button(action: onAdd) { Image(systemName: "plus") }
                .help("Add a rule")
        }
    }

    @ViewBuilder private var valueEditor: some View {
        switch (rule.field, rule.op) {
        case (.kind, _):
            choicePicker(kinds)
        case (.tags, _):
            choicePicker(tags)
        case (.text, _):
            Text("on most pages").foregroundStyle(.secondary)
        case (_, .thisYear):
            EmptyView()
        case (_, .inLast):
            HStack(spacing: 6) {
                TextField("Days", text: $rule.value).frame(width: 60)
                Text("days")
            }
        case (_, .after), (_, .before):
            DatePicker("Date", selection: Binding(
                get: { SmartRule.dayFormat.date(from: rule.value) ?? Date() },
                set: { rule.value = SmartRule.dayFormat.string(from: $0) }
            ), displayedComponents: .date)
            .labelsHidden()
        case (.size, _):
            HStack(spacing: 6) {
                TextField("MB", text: $rule.value).frame(width: 70)
                Text("MB")
            }
        case (.pages, _):
            HStack(spacing: 6) {
                TextField("Pages", text: $rule.value).frame(width: 70)
                Text("pages")
            }
        case (.folder, _):
            HStack(spacing: 6) {
                Text(rule.value.isEmpty ? "No folder chosen" : (rule.value as NSString).lastPathComponent)
                    .lineLimit(1).truncationMode(.middle)
                    .help(rule.value)
                Button("Choose…") { chooseFolder() }
            }
        default:
            TextField("Text", text: $rule.value)
        }
    }

    private func choicePicker(_ choices: [String]) -> some View {
        Picker("Value", selection: $rule.value) {
            if !choices.contains(rule.value) { Text(rule.value.isEmpty ? "Choose…" : rule.value).tag(rule.value) }
            ForEach(choices, id: \.self) { Text($0).tag($0) }
        }
        .labelsHidden()
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.directoryURL = rule.value.isEmpty ? state.session.folders.first.map { URL(fileURLWithPath: $0.path) } : URL(fileURLWithPath: rule.value)
        if panel.runModal() == .OK, let url = panel.url { rule.value = url.path }
    }
}
