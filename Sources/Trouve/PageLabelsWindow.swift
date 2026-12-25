import AppKit
import PDFKit
import SwiftUI
import TrouveCore

/// The Edit Page Labels window (right-click a PDF). It floats over Trouvé without blocking it,
/// so you can scroll the preview while you fill it in. One at a time.
@MainActor
final class PageLabelsWindow {
    static let shared = PageLabelsWindow()
    private var panel: NSPanel?

    func open(_ url: URL) {
        panel?.close()
        let view = PageLabelsEditor(model: PageLabelsModel(url: url)) { [weak self] in self?.panel?.close() }
        let controller = NSHostingController(rootView: view)
        controller.sizingOptions = .preferredContentSize   // grows as ranges are added
        let panel = NSPanel(contentViewController: controller)
        panel.styleMask = [.titled, .closable, .utilityWindow]
        panel.title = "Edit Page Labels"
        panel.level = .floating
        panel.isReleasedWhenClosed = false
        self.panel = panel
        panel.center()
        panel.makeKeyAndOrderFront(nil)
    }
}

/// The ranges as typed, and saving them into the PDF (see `PDFUpdate`).
@MainActor @Observable
final class PageLabelsModel {
    /// One row of the table: the numbers as typed, so a half-typed one doesn't jump around.
    struct Row: Identifiable {
        let id = UUID()
        var page: String
        var style: PageLabelRange.Style
        var prefix: String
        var first: String
    }

    enum State: Equatable {
        case loading
        case ready
        case saving
        case refused(String)
    }

    let url: URL
    var rows: [Row] = []
    private(set) var state = State.loading
    private(set) var pageCount = 0
    /// What went wrong last (saving, or finding the preview's page).
    var problem: String?
    /// The ranges in the file, to leave Save off until something differs.
    private var saved: [PageLabelRange] = []

    init(url: URL) {
        self.url = url
    }

    func load() async {
        let url = url
        let result = await Task.detached(priority: .userInitiated) { () -> (refusal: String?, ranges: [PageLabelRange], pages: Int) in
            if let why = PDFUpdate.refusal(for: url) { return (why, [], 0) }
            guard let data = try? Data(contentsOf: url.resolvingSymlinksInPath()),
                  let structure = try? PDFStructure(bytes: [UInt8](data)),
                  let ranges = try? structure.pageLabelRanges() else { return ("its page labels can’t be read", [], 0) }
            return (nil, ranges, structure.pages.count)
        }.value
        if let why = result.refusal {
            state = .refused(why)
            return
        }
        saved = result.ranges
        pageCount = result.pages
        rows = result.ranges.filter { $0.start < result.pages }.map(Self.row)
        // A PDF without labels (or without one for its first page) is numbered 1, 2, 3 there.
        if rows.first?.page != "1" { rows.insert(Self.row(PageLabelRange(start: 0)), at: 0) }
        if result.ranges.isEmpty { saved = [PageLabelRange(start: 0)] }
        state = .ready
    }

    private static func row(_ range: PageLabelRange) -> Row {
        Row(page: String(range.start + 1), style: range.style, prefix: range.prefix, first: String(range.firstNumber))
    }

    private func range(_ row: Row) -> PageLabelRange? {
        guard let page = Int(row.page.trimmingCharacters(in: .whitespaces)), page >= 1, page <= pageCount else { return nil }
        // Without a number, "Start at" isn't used.
        if row.style == .none { return PageLabelRange(start: page - 1, style: .none, prefix: row.prefix) }
        guard let first = Int(row.first.trimmingCharacters(in: .whitespaces)), first >= 1, first < 1_000_000 else { return nil }
        return PageLabelRange(start: page - 1, style: row.style, prefix: row.prefix, firstNumber: first)
    }

    /// The rows as ranges in page order; nil while something typed can't be used.
    var ranges: [PageLabelRange]? {
        let ranges = rows.compactMap(range).sorted { $0.start < $1.start }
        guard ranges.count == rows.count, ranges.first?.start == 0, Set(ranges.map(\.start)).count == ranges.count else { return nil }
        return ranges
    }

    /// Why Save is off, if something typed is wrong.
    var mistake: String? {
        guard state == .ready, ranges == nil else { return nil }
        let pages = rows.compactMap { Int($0.page.trimmingCharacters(in: .whitespaces)) }
        if pages.count != rows.count || pages.contains(where: { $0 < 1 || $0 > pageCount }) {
            return "Each range needs a page from 1 to \(pageCount)."
        }
        if Set(pages).count != pages.count { return "Two ranges start on the same page." }
        return "“Start at” needs a number, 1 or more."
    }

    var canSave: Bool {
        guard state == .ready, let ranges else { return false }
        return ranges != saved
    }

    /// The labels each row gives: "i to xi", or one label for a single page.
    func results() -> [UUID: String] {
        let sorted = rows.compactMap { row in range(row).map { (id: row.id, range: $0) } }
            .sorted { $0.range.start < $1.range.start }
        var results: [UUID: String] = [:]
        for (index, entry) in sorted.enumerated() {
            let end = index + 1 < sorted.count ? sorted[index + 1].range.start : pageCount
            let length = end - entry.range.start
            guard length > 0 else { continue }
            let first = entry.range.label(at: 0), last = entry.range.label(at: length - 1)
            results[entry.id] = first == last ? (first.isEmpty ? "(blank)" : first) : "\(first) to \(last)"
        }
        return results
    }

    /// Adds a range that starts on the page the preview shows.
    func addRangeAtCurrentPage() {
        problem = nil
        guard let page = previewPage() else {
            problem = "Show this PDF in the preview first."
            return
        }
        guard !rows.contains(where: { Int($0.page) == page }) else {
            problem = "A range already starts on page \(page)."
            return
        }
        let row = Row(page: String(page), style: .decimal, prefix: "", first: "1")
        let index = rows.firstIndex { (Int($0.page) ?? 0) > page } ?? rows.endIndex
        rows.insert(row, at: index)
    }

    /// The page (from 1) that a preview of this PDF is on.
    private func previewPage() -> Int? {
        let path = url.resolvingSymlinksInPath().path
        func find(_ view: NSView) -> Int? {
            if let pdf = view as? TrouvePDFView, let document = pdf.document,
               document.documentURL?.resolvingSymlinksInPath().path == path, let page = pdf.currentPage {
                return document.index(for: page) + 1
            }
            for sub in view.subviews { if let found = find(sub) { return found } }
            return nil
        }
        return NSApp.orderedWindows.lazy.compactMap { $0.contentView.flatMap(find) }.first
    }

    /// Saves into the file; true when done. Quitting waits for it.
    func save() async -> Bool {
        guard canSave, let ranges else { return false }
        state = .saving
        problem = nil
        // Plain 1, 2, 3 throughout is what a PDF without labels shows: none are written.
        let edit = PDFEdit.setPageLabels(ranges == [PageLabelRange(start: 0)] ? [] : ranges)
        let url = url
        var failure: PDFUpdate.Problem?
        await PendingSaves.shared.run {
            failure = await Task.detached(priority: .userInitiated) { () -> PDFUpdate.Problem? in
                do {
                    try PDFUpdate.apply(edit, to: url, backups: PDFBackups())
                    return nil
                } catch {
                    return error as? PDFUpdate.Problem ?? .io("\(error)")
                }
            }.value
        }.value
        state = .ready
        guard let failure else { return true }
        if case .cantEdit(let why) = failure {
            problem = "Trouvé can’t safely change this PDF (\(why))."
        } else {
            problem = failure.message
        }
        return false
    }
}

private struct PageLabelsEditor: View {
    @Bindable var model: PageLabelsModel
    let close: () -> Void
    @State private var helpShown = false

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
                table
            }
            if let message = model.problem ?? model.mistake {
                Text(message).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            buttons
        }
        .padding(16)
        .frame(width: 560)
        .task { await model.load() }
    }

    private var table: some View {
        let results = model.results()
        return Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 6) {
            GridRow {
                Text("From PDF page")
                Text("Style")
                Text("Prefix")
                Text("Start at")
                Text("Result")
                Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            ForEach($model.rows) { $row in
                let isFirst = row.id == model.rows.first?.id
                GridRow {
                    TextField("Page", text: $row.page)
                        .frame(width: 60)
                        .disabled(isFirst)   // the labels start at the first page
                        .accessibilityLabel("From PDF page")
                    Picker("Style", selection: $row.style) {
                        Text("No number").tag(PageLabelRange.Style.none)
                        Text("1, 2, 3").tag(PageLabelRange.Style.decimal)
                        Text("i, ii, iii").tag(PageLabelRange.Style.romanLower)
                        Text("I, II, III").tag(PageLabelRange.Style.romanUpper)
                        Text("a, b, c").tag(PageLabelRange.Style.lettersLower)
                        Text("A, B, C").tag(PageLabelRange.Style.lettersUpper)
                    }
                    .labelsHidden()
                    .fixedSize()
                    TextField("Prefix", text: $row.prefix)
                        .frame(width: 80)
                        .accessibilityLabel("Prefix")
                    TextField("Start at", text: $row.first)
                        .frame(width: 50)
                        .disabled(row.style == .none)
                        .accessibilityLabel("Start at")
                    Text(results[row.id] ?? "–")
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button {
                        model.rows.removeAll { $0.id == row.id }
                    } label: {
                        Image(systemName: "minus.circle")
                    }
                    .buttonStyle(.borderless)
                    .opacity(isFirst ? 0 : 1)
                    .disabled(isFirst)
                    .help("Remove this range")
                    .accessibilityLabel("Remove range")
                }
            }
        }
        .disabled(model.state == .saving)
    }

    private var buttons: some View {
        HStack {
            if model.state == .ready || model.state == .saving {
                Button("Add Range at Current Page", systemImage: "plus") { model.addRangeAtCurrentPage() }
                    .disabled(model.state == .saving)
            }
            Button {
                helpShown.toggle()
            } label: {
                Image(systemName: "questionmark.circle")
            }
            .buttonStyle(.borderless)
            .help("How page labels work")
            .accessibilityLabel("Help")
            .popover(isPresented: $helpShown, arrowEdge: .bottom) { help }
            Spacer()
            if model.state == .saving { ProgressView().controlSize(.small) }
            Button("Cancel", role: .cancel, action: close)
                .keyboardShortcut(.cancelAction)
            Button("Save") {
                Task { if await model.save() { close() } }
            }
            .keyboardShortcut(.defaultAction)
            .disabled(!model.canSave)
        }
    }

    private var help: some View {
        Text("""
            Page labels are the numbers a PDF shows for its pages. Each row starts a range that \
            lasts until the next one.

            Example, a book with a cover, a preface and then chapter 1 on PDF page 13:
            page 1: No number, prefix “Cover”
            page 2: i, ii, iii, start at 1
            page 13: 1, 2, 3, start at 1

            Save writes the labels into the PDF without rewriting what’s in it. Before Trouvé \
            first changes a PDF, it keeps a copy for 30 days (Settings ▸ Reading).
            """)
            .fixedSize(horizontal: false, vertical: true)
            .frame(width: 320)
            .padding(12)
    }
}
