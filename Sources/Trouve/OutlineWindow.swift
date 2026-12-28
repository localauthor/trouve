import AppKit
import PDFKit
import SwiftUI
import TrouveCore

extension PDFToolPanel {
    /// The Edit Outline window (right-click a PDF).
    func editOutline(of url: URL) {
        let model = OutlineModel(url: url)
        show("Edit Outline") { close in OutlineEditor(model: model, close: close) }
        outline = model
    }

    /// Add to Outline… (the page badge's menu and the Edit menu): the Edit Outline window
    /// with an entry already added. A window already open on this PDF keeps what was typed.
    func addToOutline(of url: URL) {
        if let open = openOutline, open.url.resolvingSymlinksInPath() == url.resolvingSymlinksInPath() {
            open.add()
            bringForward()
            return
        }
        editOutline(of: url)
        outline?.addsOnLoad = true
    }

    /// The same, from the Edit menu while the window itself has the keyboard.
    func addToOpenOutline() {
        openOutline?.add()
    }

    /// The Edit Outline window's entries, while it's open.
    private var openOutline: OutlineModel? { isOpen ? outline : nil }
}

/// The entries as typed, and saving them into the PDF (see `PDFUpdate`).
@MainActor @Observable
final class OutlineModel {
    struct Row: Identifiable {
        let id = UUID()
        /// As in the file, or new.
        var entry: OutlineEntry
        /// The page as typed; nil for an entry that goes to no page here (a web link).
        var page: String?
        /// Some PDFs have entries without a title: those may stay so.
        let mayBeUntitled: Bool

        init(_ entry: OutlineEntry, isNew: Bool = false) {
            self.entry = entry
            page = entry.page.map { String($0 + 1) }
            mayBeUntitled = !isNew && entry.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    enum State: Equatable {
        case loading
        case ready
        case saving
        case refused(String)
    }

    let url: URL
    /// Opened by Add to Outline…: add an entry once the file's are read.
    var addsOnLoad = false
    var rows: [Row] = []
    private(set) var state = State.loading
    private(set) var pageCount = 0
    private(set) var problem: String?
    /// The words selected in the preview, as the next entry's title.
    private(set) var heading: String?
    /// The entry just added, to scroll to it.
    private(set) var added: UUID?
    /// The entries in the file, to leave Save off until something differs.
    private var saved: [OutlineEntry] = []

    init(url: URL) {
        self.url = url
    }

    func load() async {
        let url = url
        let result = await Task.detached(priority: .userInitiated) { () -> (refusal: String?, entries: [OutlineEntry], pages: Int) in
            if let why = PDFUpdate.refusal(for: url) { return (why, [], 0) }
            guard let data = try? Data(contentsOf: url.resolvingSymlinksInPath()),
                  let structure = try? PDFStructure(bytes: [UInt8](data)),
                  let entries = try? structure.outline() else { return ("its outline can’t be read", [], 0) }
            return (nil, entries, structure.pageCount)
        }.value
        if let why = result.refusal {
            state = .refused(why)
            return
        }
        saved = result.entries
        pageCount = result.pages
        rows = saved.map { Row($0) }
        state = .ready
        noteSelection()
        if addsOnLoad { add() }
    }

    // MARK: What was typed

    private func page(_ row: Row) -> Int? {
        guard let typed = row.page, let page = Int(typed.trimmingCharacters(in: .whitespaces)), (1...max(pageCount, 1)).contains(page) else { return nil }
        return page - 1
    }

    private var entries: [OutlineEntry] {
        rows.map { row in
            var entry = row.entry
            entry.page = page(row)
            return entry
        }
    }

    /// Why Save is off, if something typed is wrong.
    var mistake: String? {
        guard state == .ready else { return nil }
        if rows.contains(where: { $0.page != nil && page($0) == nil }) { return "Each entry needs a page from 1 to \(pageCount)." }
        if rows.contains(where: { !$0.mayBeUntitled && $0.entry.title.trimmingCharacters(in: .whitespaces).isEmpty }) {
            return "Each entry needs a title."
        }
        return nil
    }

    var canSave: Bool { state == .ready && mistake == nil && entries != saved }

    // MARK: Changing the entries

    /// Reads the preview's selection: a few words of it can be a title, a whole passage can't.
    func noteSelection() {
        let words = TrouvePDFView.showing(url)?.currentSelection?.string?
            .split(whereSeparator: \.isWhitespace).joined(separator: " ") ?? ""
        heading = words.isEmpty || words.count > 200 ? nil : words
    }

    /// Adds an entry for the selected heading, or for the page the preview shows, after those
    /// that come before it in the PDF.
    func add() {
        guard state == .ready else { return }
        problem = nil
        guard let view = TrouvePDFView.showing(url), let document = view.document, let current = view.currentPageNumber else {
            problem = "Show this PDF in the preview first."
            return
        }
        let selected = heading == nil ? nil : view.currentSelection?.pages.first.map { document.index(for: $0) }
        let page = selected ?? current - 1
        let index = rows.firstIndex { self.page($0) ?? -1 > page } ?? rows.endIndex
        let level = index > 0 ? rows[index - 1].entry.level : 0
        let row = Row(OutlineEntry(title: heading ?? "", page: page, level: level), isNew: true)
        rows.insert(row, at: index)
        added = row.id
        view.clearSelection()   // the next one starts afresh
        noteSelection()
    }

    private func newLevels(moving row: Row, by step: Int) -> [Int]? {
        rows.firstIndex { $0.id == row.id }.flatMap { OutlineEntry.levels(rows.map(\.entry.level), moving: $0, by: step) }
    }

    func canMove(_ row: Row, by step: Int) -> Bool { newLevels(moving: row, by: step) != nil }

    /// Moves an entry, with those under it, in (1) or out (-1).
    func move(_ row: Row, by step: Int) {
        guard let levels = newLevels(moving: row, by: step) else { return }
        for index in rows.indices { rows[index].entry.level = levels[index] }
    }

    func remove(_ row: Row) {
        guard let index = rows.firstIndex(where: { $0.id == row.id }) else { return }
        let levels = OutlineEntry.levels(rows.map(\.entry.level), removing: index)
        rows.remove(at: index)
        for index in rows.indices { rows[index].entry.level = levels[index] }
    }

    /// Saves into the file; true when done. Quitting waits for it.
    func save() async -> Bool {
        guard canSave else { return false }
        state = .saving
        let edit = PDFEdit.setOutline(entries), url = url
        problem = await PDFToolPanel.save { () throws(PDFUpdate.Problem) in try PDFUpdate.apply(edit, to: url, backups: PDFBackups()) }
        state = .ready
        return problem == nil
    }
}

private struct OutlineEditor: View {
    @Bindable var model: OutlineModel
    let close: () -> Void
    @FocusState private var focused: UUID?

    private static let pageWidth: CGFloat = 60
    private static let rowHeight: CGFloat = 28

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(model.url.lastPathComponent).font(.headline).lineLimit(1).truncationMode(.middle)
                if model.pageCount > 0 {
                    Text("\(model.pageCount) pages").foregroundStyle(.secondary)
                }
            }
            switch model.state {
            case .loading:
                ProgressView().controlSize(.small).frame(maxWidth: .infinity)
            case .refused(let why):
                Text("Trouvé can’t safely change this PDF (\(why)).")
                    .fixedSize(horizontal: false, vertical: true)
            case .ready, .saving:
                if !model.rows.isEmpty { table }
                Text("Go to a chapter in the preview and add it. Select its heading first and its words become the title.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let message = model.problem ?? model.mistake {
                Text(message).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            buttons
        }
        .padding(16)
        .frame(width: 560)
        .task { await model.load() }
        .onReceive(NotificationCenter.default.publisher(for: .PDFViewSelectionChanged)) { _ in model.noteSelection() }
    }

    private var table: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text("PDF page").frame(width: Self.pageWidth, alignment: .leading)
                Text("Title")
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            ScrollViewReader { scroll in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach($model.rows) { $row in
                            OutlineRow(row: $row, model: model, pageWidth: Self.pageWidth, focused: $focused)
                                .frame(height: Self.rowHeight)
                        }
                    }
                }
                .frame(height: min(CGFloat(model.rows.count) * Self.rowHeight, 320))
                // A task, not onChange: Add to Outline… adds before the list is on screen.
                .task(id: model.added) {
                    guard let added = model.added else { return }
                    scroll.scrollTo(added)
                    // Without a heading, the title is what's missing.
                    guard model.rows.first(where: { $0.id == added })?.entry.title.isEmpty == true else { return }
                    // A row scrolled to isn't there to take the keyboard until it's laid out.
                    try? await Task.sleep(for: .milliseconds(50))
                    focused = added
                }
            }
        }
        .disabled(model.state == .saving)
    }

    private var buttons: some View {
        HStack {
            if model.state == .ready || model.state == .saving {
                Button {
                    model.add()
                } label: {
                    Label(model.heading.map { "Add “\($0)”" } ?? "Add at Current Page", systemImage: "plus")
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .disabled(model.state == .saving)
            }
            Spacer()
            if model.state == .saving { ProgressView().controlSize(.small) }
            Button("Cancel", role: .cancel, action: close)
                .keyboardShortcut(.cancelAction)
                .fixedSize()
            Button("Save") {
                Task { if await model.save() { close() } }
            }
            .keyboardShortcut(.defaultAction)
            .disabled(!model.canSave)
            .fixedSize()
        }
    }
}

private struct OutlineRow: View {
    @Binding var row: OutlineModel.Row
    let model: OutlineModel
    let pageWidth: CGFloat
    var focused: FocusState<UUID?>.Binding

    var body: some View {
        HStack(spacing: 8) {
            Group {
                if let page = Binding($row.page) {
                    TextField("Page", text: page).accessibilityLabel("PDF page")
                } else {
                    Text("–").foregroundStyle(.secondary).help("This entry doesn’t go to a page in this PDF")
                }
            }
            .frame(width: pageWidth, alignment: .leading)
            TextField("Title", text: $row.entry.title)
                .focused(focused, equals: row.id)
                .padding(.leading, CGFloat(row.entry.level) * 18)
            Button { model.move(row, by: -1) } label: { Image(systemName: "decrease.indent") }
                .disabled(!model.canMove(row, by: -1))
                .help("Move out")
                .accessibilityLabel("Move out")
            Button { model.move(row, by: 1) } label: { Image(systemName: "increase.indent") }
                .disabled(!model.canMove(row, by: 1))
                .help("Put under the entry above")
                .accessibilityLabel("Put under the entry above")
            Button { model.remove(row) } label: { Image(systemName: "minus.circle") }
                .help("Remove this entry")
                .accessibilityLabel("Remove entry")
        }
        .buttonStyle(.borderless)
    }
}
