import AppKit
import PDFKit
import SwiftUI
import TrouveCore

extension PDFToolPanel {
    /// The Save Pages as New PDF window (right-click a PDF).
    func savePages(of url: URL) {
        show("Save Pages as New PDF") { close in SavePagesView(model: SavePagesModel(url: url), close: close) }
    }
}

/// Which pages, what to call the new PDF and where to put it.
@MainActor @Observable
final class SavePagesModel {
    struct Chapter: Identifiable {
        let id: Int
        let chapter: PDFChapter
        /// Its pages as printed: "99 to 110".
        let range: String
        var isOn = false
    }

    enum State: Equatable {
        case loading
        case ready
        case saving
        case refused(String)
    }

    private struct Contents: Sendable {
        var chapters: [PDFChapter] = []
        var labels: [String] = []
        var hasLabels = false
        var refusal: String?
    }

    let url: URL
    private(set) var state = State.loading
    var chapters: [Chapter] = []
    var byChapter = true
    var from = ""
    var to = ""
    var withoutMarks = true
    /// The name as typed; nil while it follows the pages chosen.
    private var typedName: String?
    var folder: URL
    private(set) var problem: String?
    private(set) var pageCount = 0
    /// What each page is called.
    private var labels: [String] = []
    private var hasLabels = false

    init(url: URL) {
        self.url = url
        folder = url.deletingLastPathComponent()
    }

    func load() async {
        let url = url
        let contents = await Task.detached(priority: .userInitiated) { () -> Contents in
            let keys: Set<URLResourceKey> = [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey]
            if let values = try? url.resourceValues(forKeys: keys), values.isUbiquitousItem == true,
               values.ubiquitousItemDownloadingStatus != .current {
                return Contents(refusal: "it’s in iCloud and not downloaded")
            }
            guard let data = try? Data(contentsOf: url.resolvingSymlinksInPath()) else { return Contents(refusal: "it can’t be read") }
            do throws(PDFStructure.Refusal) {
                let structure = try PDFStructure(bytes: [UInt8](data))
                // Without its outline or labels, there's still the range of pages.
                let ranges = (try? structure.pageLabelRanges()) ?? []
                let chapters = PDFDocument(data: data).flatMap { try? structure.chapters(in: $0) } ?? []
                return Contents(chapters: chapters,
                                labels: PageLabelRange.labels(ranges, pageCount: structure.pageCount), hasLabels: !ranges.isEmpty)
            } catch {
                return Contents(refusal: PDFUpdate.reason(error))
            }
        }.value
        if let why = contents.refusal {
            state = .refused(why)
            return
        }
        labels = contents.labels
        hasLabels = contents.hasLabels
        pageCount = labels.count
        chapters = contents.chapters.enumerated().map { index, chapter in
            let first = printed(chapter.pages.lowerBound), last = printed(chapter.pages.upperBound - 1)
            return Chapter(id: index, chapter: chapter, range: first == last ? first : "\(first) to \(last)")
        }
        byChapter = !chapters.isEmpty
        if let page = TrouvePDFView.showing(url)?.currentPageNumber, labels.indices.contains(page - 1) {
            from = printed(page - 1)
            to = from
        }
        state = .ready
    }

    /// A page's label, or its place in the PDF if the label is empty.
    private func printed(_ page: Int) -> String { labels[page].isEmpty ? String(page + 1) : labels[page] }

    /// The pages chosen, in order.
    var pages: [Int] {
        if byChapter { return Set(chapters.filter(\.isOn).flatMap(\.chapter.pages)).sorted() }
        return PDFExtract.range(from: from, to: to, labels: labels).map(Array.init) ?? []
    }

    /// The new file's name, without ".pdf".
    var name: String {
        get { typedName ?? suggestedName }
        set { if newValue != name { typedName = newValue } }
    }

    private var suggestedName: String {
        let original = url.deletingPathExtension().lastPathComponent
        guard byChapter else {
            guard !pages.isEmpty else { return original }
            let from = from.trimmingCharacters(in: .whitespaces), to = to.trimmingCharacters(in: .whitespaces)
            return PDFExtract.name(original, part: from == to ? "p. \(from)" : "pp. \(from)-\(to)")
        }
        let chosen = chapters.filter(\.isOn)
        return switch chosen.count {
        case 0: original
        case 1: PDFExtract.name(original, part: chosen[0].chapter.title)
        default: PDFExtract.name(original, part: "\(chosen.count) chapters")
        }
    }

    var summary: String {
        let pages = pages
        guard let first = pages.first, let last = pages.last else {
            if byChapter { return "Choose at least one chapter." }
            return from.isEmpty || to.isEmpty ? "Type the first and last page." : "Those pages aren’t in this PDF."
        }
        let count = pages.count == 1 ? "1 page" : "\(pages.count) pages"
        // Printed numbers and places in the PDF differ: say which pages these are.
        guard !byChapter, hasLabels else { return "\(count). The original stays as it is." }
        return "\(count) (PDF page\(first == last ? " \(first + 1)" : "s \(first + 1) to \(last + 1)")). The original stays as it is."
    }

    private var cleanName: String { name.trimmingCharacters(in: .whitespaces) }

    var canSave: Bool { state == .ready && !pages.isEmpty && !cleanName.isEmpty }

    /// Folders to offer besides "Other…": the original's, and the one chosen last time.
    var folders: [URL] {
        let own = url.deletingLastPathComponent()
        var result = [own]
        if let path = UserDefaults.standard.string(forKey: DefaultsKey.savedPagesFolder), path != own.path,
           FileManager.default.fileExists(atPath: path) { result.append(URL(fileURLWithPath: path, isDirectory: true)) }
        return result
    }

    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = folder
        panel.prompt = "Choose"
        guard panel.runModal() == .OK, let chosen = panel.url else { return }
        folder = chosen
        UserDefaults.standard.set(chosen.path, forKey: DefaultsKey.savedPagesFolder)
    }

    /// Makes the new PDF; true when done. Quitting waits for it.
    func save() async -> Bool {
        guard canSave else { return false }
        guard !cleanName.contains("/"), !cleanName.contains(":"), !cleanName.hasPrefix(".") else {
            problem = "A name can’t have / or : in it, or start with a period."
            return false
        }
        state = .saving
        problem = nil
        let url = url, pages = pages, withoutMarks = withoutMarks
        let destination = folder.appendingPathComponent(cleanName + ".pdf")
        let failure = await PDFToolPanel.save { () throws(PDFUpdate.Problem) in
            try PDFExtract.save(pages, of: url, to: destination, withoutMarks: withoutMarks)
        }
        problem = failure
        state = .ready
        return failure == nil
    }
}

private struct SavePagesView: View {
    @Bindable var model: SavePagesModel
    let close: () -> Void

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
                Text("Trouvé can’t copy pages from this PDF (\(why)).")
                    .fixedSize(horizontal: false, vertical: true)
            case .ready, .saving:
                Group {
                    choice
                    Toggle("Leave out highlights and notes", isOn: $model.withoutMarks)
                    destination
                }
                .disabled(model.state == .saving)
            }
            if let problem = model.problem {
                Text(problem).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            buttons
        }
        .padding(16)
        .frame(width: 560)
        .task { await model.load() }
    }

    @ViewBuilder private var choice: some View {
        if !model.chapters.isEmpty {
            Picker("Pages", selection: $model.byChapter) {
                Text("Chapters").tag(true)
                Text("Page Range").tag(false)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
        }
        if model.byChapter {
            List($model.chapters) { $row in
                Toggle(isOn: $row.isOn) {
                    HStack {
                        Text(row.chapter.title.isEmpty ? "Untitled" : row.chapter.title).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Text(row.range).foregroundStyle(.secondary).monospacedDigit()
                    }
                }
                .toggleStyle(.checkbox)
                .padding(.leading, CGFloat(row.chapter.level) * 16)
            }
            .listStyle(.bordered(alternatesRowBackgrounds: true))
            .frame(height: min(CGFloat(model.chapters.count) * 26 + 12, 280))
        } else {
            HStack {
                Text("From page")
                TextField("First page", text: $model.from).frame(width: 80)
                Text("to")
                TextField("Last page", text: $model.to).frame(width: 80)
                Text("as printed, or PDF pages").foregroundStyle(.secondary)
            }
        }
    }

    private var destination: some View {
        Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 8) {
            GridRow {
                Text("Name").gridColumnAlignment(.trailing)
                HStack(spacing: 4) {
                    TextField("Name", text: $model.name)
                    Text(".pdf").foregroundStyle(.secondary)
                }
            }
            GridRow {
                Text("Folder")
                Menu(model.folder.lastPathComponent) {
                    ForEach(model.folders, id: \.self) { folder in
                        Button(folder.lastPathComponent) { model.folder = folder }
                    }
                    Divider()
                    Button("Other…") { model.chooseFolder() }
                }
                .fixedSize()
                .help(model.folder.path)
                .accessibilityLabel("Folder")
                .accessibilityValue(model.folder.lastPathComponent)
            }
        }
    }

    private var buttons: some View {
        HStack {
            if model.state == .ready { Text(model.summary).foregroundStyle(.secondary) }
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
}
