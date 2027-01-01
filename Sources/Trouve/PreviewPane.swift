import PDFKit
import Quartz
import SwiftUI
import TrouveCore

/// Right pane: a Quick Look preview of the selected file, with its details underneath.
struct PreviewPane: View {
    @Environment(WindowState.self) private var state

    var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)   // always fill the pane
    }

    @ViewBuilder private var content: some View {
        if state.selection.count > 1 {
            ContentUnavailableView("\(state.selection.count) items selected", systemImage: "doc.on.doc")
        } else if let item = state.selectedItem, item.isFolder {
            ContentUnavailableView(item.name, systemImage: "folder", description: Text(item.path))
        } else if let item = state.selectedItem, EbookShelves.isEbook(item) {
            EbookPreview(item: item)
        } else if let item = state.selectedItem {
            if state.preferences.previewBelow {
                // Below the list: preview on the left, details on the right.
                // In a narrow window the details take less room, so the preview keeps some.
                GeometryReader { space in
                    HStack(spacing: 0) {
                        preview(of: item)
                        if state.infoShown {
                            Divider()
                            ScrollView { FileInfo(item: item) }
                                .frame(width: min(240, max(160, space.size.width * 0.4)))
                        }
                    }
                }
            } else {
                // Right of the list: preview on top, details underneath.
                VStack(spacing: 0) {
                    preview(of: item)
                    if state.infoShown {
                        Divider()
                        FileInfo(item: item)
                    }
                }
            }
        } else {
            ContentUnavailableView("No Selection", systemImage: "doc",
                                   description: Text("Select a file to preview it."))
        }
    }

    private func preview(of item: FileItem) -> some View {
        OnlineOnlyGate(item: item, indexer: state.session.indexer) { filePreview(of: item) }
    }

    /// PDFs get a real PDF viewer (so you can select and copy text); everything else uses Quick Look.
    @ViewBuilder private func filePreview(of item: FileItem) -> some View {
        if item.url.pathExtension.lowercased() == "pdf" {
            VStack(spacing: 0) {
                FindBar(find: state.pdfFind, noun: "PDF", focusRequest: state.findBoxRequest,
                        focusChanged: { state.findBoxFocused = $0 })
                Divider()
                PDFPreview(url: item.url, find: state.pdfFind, session: state.session)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        } else if state.preferences.previewAsText {
            VStack(spacing: 0) {
                FindBar(find: state.textFind, noun: "Text", focusRequest: state.findBoxRequest,
                        focusChanged: { state.findBoxFocused = $0 }) { modeSwitch }
                Divider()
                TextPreview(item: item, db: state.session.db, find: state.textFind)
            }
        } else {
            VStack(spacing: 0) {
                HStack { modeSwitch; Spacer() }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(.bar)
                Divider()
                QuickLookView(url: item.url, modified: item.modified)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    /// Preview | Text: Quick Look, or the file's indexed text, which you can search.
    private var modeSwitch: some View {
        Picker("Show", selection: Binding(get: { state.preferences.previewAsText },
                                          set: { state.preferences.previewAsText = $0 })) {
            Text("Preview").tag(false)
            Text("Text").tag(true)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .controlSize(.small)
        .fixedSize()
        .help("Show the file with Quick Look, or as plain text you can search")
    }
}

extension FileItem {
    /// Changes when it's another file, or when the file changed and the index has read it again
    /// (or read it at last, once it was downloaded).
    var version: [String] { [path, String(modified.timeIntervalSince1970)] }
}

/// Name, kind, size, pages, date, tags and location of a file.
private struct FileInfo: View {
    @Environment(WindowState.self) private var state
    let item: FileItem
    /// The page count read from the file, and which file it's for.
    @State private var counted: (path: String, pages: Int?)?
    /// Where you were when Trouvé last showed this PDF (see PageTracker).
    @State private var lastPage: LastPage?
    /// Why its text can't be searched, if it can't.
    @State private var textNote: TextNote?

    var body: some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 4) {
            row("Name", item.name)
            row("Kind", item.kind)
            row("Size", ByteCountFormatter.string(fromByteCount: item.size, countStyle: .file))
            if let pageCount { row("Pages", pageCount.formatted()) }
            // These two are looked up after the rest shows. Under the preview the details grow
            // upward, so they go above Tags; beside it they grow downward, so they go below.
            if !state.preferences.previewBelow { lateRows }
            row("Modified", item.modified.formatted(date: .abbreviated, time: .shortened))
            GridRow {
                Text("Tags").foregroundStyle(.secondary).gridColumnAlignment(.trailing)
                TagChips(item: item)
            }
            if state.preferences.previewBelow { lateRows }
            GridRow {
                Text("Comments").foregroundStyle(.secondary).gridColumnAlignment(.trailing)
                CommentField(item: item)
            }
            GridRow {
                Text("Where").foregroundStyle(.secondary).gridColumnAlignment(.trailing)
                Text(Self.folderPath(of: item.path)).lineLimit(3).truncationMode(.head)
                    .help((item.path as NSString).deletingLastPathComponent)
            }
            GridRow {
                Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
                Button("Reveal in Finder") { state.revealInFinder([item.id]) }
                    .buttonStyle(.link)
                    .help("Show this file in a Finder window (⇧⌘R)")
            }
        }
        .task(id: item.version) {
            // Only PDFs have a page count; reading it opens the file, so do it off the main thread.
            // An online-only one isn't opened (that would download it): the index may know.
            counted = nil
            guard item.url.pathExtension.lowercased() == "pdf" else { return }
            let path = item.path, url = item.url, indexed = item.pages
            let count = await Task.detached(priority: .utility) { () -> Int? in
                if FileContents.isOnlineOnly(url) { return indexed > 0 ? indexed : nil }
                return CGPDFDocument(url as CFURL)?.numberOfPages
            }.value
            if !Task.isCancelled { counted = (path, count) }
        }
        // The item changes when the index has read the file, so the note is then made again.
        .task(id: item) { await updateTextNote() }
        .task(id: [item.path, String(state.session.readingRevision)]) {
            let found = await state.session.lastPage(of: item.path)
            if !Task.isCancelled { lastPage = found }
        }
        .font(.caption)
        .textSelection(.enabled)
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// What the file says once it's read; until then the index's count, so the row is there
    /// from the start and nothing under it moves.
    private var pageCount: Int? {
        guard item.url.pathExtension.lowercased() == "pdf" else { return nil }
        if let counted, counted.path == item.path { return counted.pages }
        return item.pages > 0 ? item.pages : nil
    }

    @ViewBuilder private var lateRows: some View {
        if let textNote { row("Text", textNote.text).help(textNote.help) }
        if let lastPage { row("Last page", lastPage.text(total: true)) }
    }

    private func updateTextNote() async {
        let url = item.url, db = state.session.db
        let note = await Task.detached(priority: .utility) { TextNote.note(for: url, in: db) }.value
        if !Task.isCancelled { textNote = note }
    }

    /// The file's folder as "Documents › Work › Reports": counted from the home
    /// folder when it is inside it, otherwise from the top of the disk.
    static func folderPath(of path: String) -> String {
        let folder = (path as NSString).deletingLastPathComponent
        let home = NSHomeDirectory()
        var rest = folder
        if folder == home { return "Home" }
        if folder.hasPrefix(home + "/") { rest = String(folder.dropFirst(home.count + 1)) }
        let parts = rest.split(separator: "/").map(String.init)
        return parts.isEmpty ? folder : parts.joined(separator: " › ")
    }

    private func row(_ label: String, _ value: String) -> some View {
        GridRow {
            Text(label).foregroundStyle(.secondary).gridColumnAlignment(.trailing)
            Text(value).lineLimit(3).truncationMode(.middle)
        }
    }
}

/// The file's Finder comment: click to type, Return or clicking away saves it through Finder.
private struct CommentField: View {
    @Environment(WindowState.self) private var state
    let item: FileItem
    @State private var saved = ""
    @State private var text = ""
    /// The file `saved` and `text` belong to (the selection can move on while you type).
    @State private var shown: FileItem?
    @FocusState private var focused: Bool

    var body: some View {
        TextField("Comments", text: $text, prompt: Text("Add a comment"), axis: .vertical)
            .textFieldStyle(.plain)
            .lineLimit(1...6)
            .focused($focused)
            .onSubmit { save() }
            .onExitCommand { text = saved; focused = false }
            .onChange(of: focused) { if !focused { save() } }
            // The keyboard doesn't leave the field first in these cases: the details go away, or
            // Trouvé quits.
            .onDisappear { save() }
            .onAppear { state.saveComment = { save() } }
            .help("Finder's comment for this file (Get Info ▸ Comments). Search finds it too.")
            .task(id: item.path) {
                save()   // what was typed for the file selected before
                shown = nil
                let url = item.url
                let comment = await Task.detached(priority: .userInitiated) { FinderComment.read(url) }.value
                guard !Task.isCancelled else { return }
                saved = comment
                text = comment
                shown = item
            }
    }

    private func save() {
        let comment = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let file = shown, comment != saved else { return }
        // Shown as saved at once; Finder is asked in the background, and if it can't save,
        // the old comment comes back (if the file is still the one shown).
        let previous = saved
        saved = comment
        text = comment
        let indexer = state.session.indexer
        PendingSaves.shared.run {
            if let problem = await FinderComment.write(comment, to: file.url) {
                let message = "Couldn't save the comment: \(problem)"
                if AppModel.shared.isTerminating { PDFMarks.show(message) } else { state.errorMessage = message }
                if shown?.path == file.path, saved == comment {
                    saved = previous
                    text = previous
                }
                return
            }
            indexer.updateComment(path: file.path, comment: comment)
        }
    }
}

/// Wraps macOS's Quick Look preview view so SwiftUI can show it.
struct QuickLookView: NSViewRepresentable {
    let url: URL
    /// When this changes, the file is shown again: Quick Look doesn't notice by itself.
    let modified: Date

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator {
        var modified: Date?
    }

    func makeNSView(context: Context) -> QLPreviewView {
        // The initializer is failable; fall back to the default style rather than crash.
        let view = QLPreviewView(frame: .zero, style: .normal) ?? QLPreviewView()
        view.autostarts = true
        view.shouldCloseWithWindow = false
        return view
    }

    func updateNSView(_ view: QLPreviewView, context: Context) {
        if view.previewItem?.previewItemURL != url {
            view.previewItem = url as NSURL
        } else if context.coordinator.modified != modified {
            let place = view.displayState   // how far it's scrolled, say
            view.refreshPreviewItem()
            view.displayState = place
        }
        context.coordinator.modified = modified
    }

    static func dismantleNSView(_ view: QLPreviewView, coordinator: Coordinator) {
        view.close()
    }
}

/// Apple's PDF viewer: scroll through pages, select text with the mouse, copy with ⌘C.
/// Matches of the search are highlighted (see PDFFind.swift).
///
/// Opening a big PDF can take a while, so it's opened off the main thread; a small spinner
/// shows if it takes longer than `spinnerDelay`. When the selection moves on before a PDF
/// has opened, that PDF is dropped and never shown.
struct PDFPreview: View {
    let url: URL
    let find: PDFFindModel
    /// Where the last page you were on is kept (see PageTracker in Reading.swift).
    let session: DatabaseSession
    @State private var document: PDFDocument?
    /// The page to open at, and the document it goes with.
    @State private var start: (document: PDFDocument, page: LastPage?)?
    @State private var loading = false

    private static let spinnerDelay: Duration = .milliseconds(150)

    var body: some View {
        PDFKitView(document: document, start: start, find: find, session: session) { document = $0 }
            .overlay {
                if loading { ProgressView().controlSize(.small) }
            }
            .task(id: url) {
                document = nil
                start = nil
                loading = false
                let url = url
                let spinner = Task { @MainActor in
                    try? await Task.sleep(for: Self.spinnerDelay)
                    if !Task.isCancelled { loading = true }
                }
                defer { spinner.cancel() }
                let opened = await Task.detached(priority: .userInitiated) {
                    OpenedPDF(document: PDFDocument(url: url))
                }.value
                // Looked up before the PDF is shown, so its first page doesn't flash by.
                let last = await session.lastPage(of: url.path)
                guard !Task.isCancelled else { return }   // another file was selected meanwhile
                loading = false
                start = opened.document.map { ($0, last) }
                document = opened.document
            }
    }
}

/// Carries a PDF opened on a background thread back to the main thread, where it's
/// only used from then on.
private struct OpenedPDF: @unchecked Sendable {
    let document: PDFDocument?
}

/// The PDFView itself. It only shows the document it's given; `PDFPreview` opens it.
private struct PDFKitView: NSViewRepresentable {
    let document: PDFDocument?
    let start: (document: PDFDocument, page: LastPage?)?
    let find: PDFFindModel
    let session: DatabaseSession
    /// The view opened the file again, after another app changed it (see PDFMarks.swift).
    let replaced: (PDFDocument) -> Void

    func makeCoordinator() -> PageTracker { PageTracker() }

    func makeNSView(context: Context) -> TrouvePDFView {
        let view = TrouvePDFView()   // with Go to Page (see PDFReading.swift)
        view.autoScales = true                       // fit the page width to the pane
        view.displayMode = .singlePageContinuous
        view.displaysPageBreaks = true
        view.backgroundColor = .underPageBackgroundColor
        find.pdfView = view
        context.coordinator.watch(view)
        view.documentReplaced = { [find] new in
            replaced(new)
            find.documentReopened(new)
        }
        return view
    }

    func updateNSView(_ view: TrouvePDFView, context: Context) {
        if view.document !== document {
            view.document = document
            find.scheduleFind(immediately: true)   // highlight the search words in the new PDF
            // At its last page. A document the view opened again has none looked up yet.
            let known = start.flatMap { $0.document === document ? $0 : nil }
            context.coordinator.show(document, known: known, session: session, find: find)
        }
        if find.pdfView !== view { find.pdfView = view }
    }

    static func dismantleNSView(_ view: TrouvePDFView, coordinator: PageTracker) {
        view.marks.saveOpenNote()
    }
}
