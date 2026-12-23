import SwiftUI
import TrouveCore

/// Settings ▸ Reading: the reading shelves, each with a name and an icon. The name is the
/// Finder tag that puts a file on the shelf, so renaming a shelf retags its files (the ones in
/// watched folders, after asking). Drag to reorder (⌃1 … ⌃9 follow the order). The same
/// shelves are used in every database.
struct ReadingSettings: View {
    @Environment(AppModel.self) private var model
    @State private var shelves = ShelfSettings.shared.shelves
    @State private var selection: Shelf.ID?
    /// A rename waiting for you to confirm it, with the files it retags.
    @State private var renaming: Rename?
    @State private var problem: String?
    /// Bumped to put the name fields back to the names saved (a rename cancelled).
    @State private var reset = 0
    @AppStorage(DefaultsKey.highlightCopyFormat) private var copyFormat = HighlightExport.Format.markdown

    private struct Rename {
        let id: Shelf.ID
        let old: String
        let new: String
        let files: [(location: DatabaseLocation, paths: [String])]
        var count: Int { files.reduce(0) { $0 + $1.paths.count } }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            List(selection: $selection) {
                ForEach(Array(shelves.indices), id: \.self) { index in
                    ShelfSettingsRow(symbol: $shelves[index].symbol, name: shelves[index].title, shelfID: shelves[index].id,
                                     number: ShelfSettings.usable(shelves).firstIndex { $0.id == shelves[index].id }.map { $0 + 1 },
                                     problem: { problem(naming: shelves[index].id, $0) },
                                     rename: { rename(shelves[index].id, to: $0) })
                        .id("\(shelves[index].id) \(reset)")
                        .tag(shelves[index].id)
                }
                .onMove { shelves.move(fromOffsets: $0, toOffset: $1) }
            }
            .listStyle(.bordered(alternatesRowBackgrounds: true))

            if let problem = EbookShelves.shared.problem {
                Label(problem, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
            }

            HStack(spacing: 4) {
                Button {
                    var name = "New Shelf"
                    var number = 2
                    while shelves.contains(where: { $0.has(tag: name) }) { name = "New Shelf \(number)"; number += 1 }
                    let shelf = Shelf(title: name, symbol: "bookmark")
                    shelves.append(shelf)
                    selection = shelf.id
                } label: {
                    Label("Add Shelf", systemImage: "plus").labelStyle(.iconOnly)
                }
                .help("Add a shelf")
                Button {
                    shelves.removeAll { $0.id == selection }
                    selection = nil
                } label: {
                    Label("Remove Shelf", systemImage: "minus").labelStyle(.iconOnly)
                }
                .disabled(selection == nil)
                .help("Remove the selected shelf (its files keep their tag)")
                Spacer()
                Button("Restore Default Shelves") { shelves = Shelf.defaults }
                    .disabled(shelves == Shelf.defaults)
            }
            .buttonStyle(.borderless)

            Text("""
                A shelf’s name is its Finder tag: a file with that tag is on the shelf, so tagging \
                it in Finder puts it there too. Renaming a shelf retags its files in your watched \
                folders. Removing one leaves files alone: they keep the tag. Drag shelves to \
                reorder them; ⌃1 to ⌃9 follow this order. Every database uses these shelves.
                """)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Divider().padding(.vertical, 4)
            HStack(alignment: .firstTextBaseline) {
                Text("""
                    Highlights and notes are saved into the PDF, added at the end of the file as \
                    PDF Expert adds them. Before Trouvé first changes a PDF, it keeps a copy of it \
                    for 30 days.
                    """)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("Show Backups") {
                    let folder = PDFBackups().folder
                    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    NSWorkspace.shared.open(folder)
                }
            }
            Picker("Copy highlights and notes as", selection: $copyFormat) {
                ForEach(HighlightExport.Format.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .fixedSize()
        }
        .padding(20)
        // Icons, order, new and removed shelves are saved as they change. (A rename is saved
        // once its files are retagged.)
        .onChange(of: shelves) { ShelfSettings.shared.shelves = shelves }
        .alert(renaming.map { "Rename “\($0.old)” to “\($0.new)”?" } ?? "", isPresented: Binding(
            get: { renaming != nil }, set: { if !$0 { renaming = nil; reset += 1 } })) {
            Button("Rename and Retag") { if let renaming { apply(renaming) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            let count = renaming?.count ?? 0
            Text("\(count == 1 ? "1 file in your watched folders has" : "\(count) files in your watched folders have") "
                 + "the tag “\(renaming?.old ?? "")”. \(count == 1 ? "It gets" : "They get") “\(renaming?.new ?? "")” instead, in Finder too.")
        }
        .alert("Some files weren’t retagged", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
            Button("OK") {}
        } message: {
            Text(problem ?? "")
        }
    }

    /// Why a shelf can't have this name, if it can't.
    private func problem(naming id: Shelf.ID, _ typed: String) -> String? {
        let name = typed.trimmingCharacters(in: .whitespaces)
        if name.isEmpty { return "A shelf needs a name." }
        if shelves.contains(where: { $0.id != id && $0.has(tag: name) }) { return "Another shelf has this name." }
        return nil
    }

    /// A name typed and confirmed (Return, or clicking away). Asks first if files are retagged.
    private func rename(_ id: Shelf.ID, to typed: String) {
        let name = typed.trimmingCharacters(in: .whitespaces)
        guard renaming == nil,   // Return, then clicking away: asked once
              let index = shelves.firstIndex(where: { $0.id == id }), name != shelves[index].title else { return }
        guard problem(naming: id, name) == nil else { reset += 1; return }
        let old = shelves[index].title
        // Only the capitals changed: Finder tags ignore them, so the files are on it already.
        let files = old.caseInsensitiveCompare(name) == .orderedSame ? [] : model.filesOnShelf(named: old)
        if files.isEmpty {
            shelves[index].title = name
        } else {
            renaming = Rename(id: id, old: old, new: name, files: files)
        }
    }

    private func apply(_ rename: Rename) {
        Task {
            let failed = await model.retagShelf(rename.files, from: rename.old, to: rename.new)
            if let index = shelves.firstIndex(where: { $0.id == rename.id }) { shelves[index].title = rename.new }
            if !failed.isEmpty {
                let names = failed.prefix(5).map { "“\($0)”" }.joined(separator: ", ")
                problem = names + (failed.count > 5 ? " and \(failed.count - 5) more" : "")
                    + " still \(failed.count == 1 ? "has" : "have") the tag “\(rename.old)” (locked, or read-only)."
            }
        }
    }
}

/// Icon and name of one shelf. The name is saved when you press Return or click away.
private struct ShelfSettingsRow: View {
    @Binding var symbol: String
    let name: String
    let shelfID: String
    /// Its place among the shelves in use (⌃1 … ⌃9), nil if it can't hold files.
    let number: Int?
    let problem: (String) -> String?
    let rename: (String) -> Void
    @State private var typed = ""
    @FocusState private var editing: Bool

    /// Icons to pick from.
    private static let symbols = [
        "book", "book.closed", "books.vertical", "text.book.closed", "list.number", "square.stack.3d.up",
        "bookmark", "star", "flag", "heart", "lightbulb", "graduationcap", "pencil", "doc.text",
        "newspaper", "magazine", "tray", "archivebox", "clock", "calendar",
    ]

    var body: some View {
        HStack(spacing: 8) {
            Picker("Icon", selection: $symbol) {
                ForEach(Self.symbols.contains(symbol) ? Self.symbols : [symbol] + Self.symbols, id: \.self) {
                    Image(systemName: $0).tag($0)
                }
            }
            .labelsHidden()
            .fixedSize()
            .help("The shelf’s icon in the sidebar")
            TextField("Name", text: $typed, prompt: Text("Name"))
                .focused($editing)
                .onSubmit { rename(typed) }
                .onChange(of: editing) { if !editing { rename(typed) } }
                .help("The shelf’s name, which is also the Finder tag of the files on it")
            if let problem = problem(typed) {
                Image(systemName: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
                    .help(problem)
            }
            // The BookOrbit collection this shelf is kept in step with (see EbookShelves).
            if BookOrbit.shared.isSetUp {
                Picker("Collection", selection: Binding(
                    get: { EbookShelves.shared.file.links[shelfID] },
                    set: { EbookShelves.shared.link(shelfID, to: $0) })) {
                    Text("No collection").tag(Int?.none)
                    // Without those another shelf has: two shelves can't share one.
                    ForEach(BookOrbit.shared.lists(of: .collection).filter {
                        EbookShelves.shared.otherShelf(than: shelfID, linkedTo: $0.id.number) == nil
                    }) { Text($0.name).tag(Optional($0.id.number)) }
                }
                .labelsHidden()
                .fixedSize()
                .help("A BookOrbit collection kept in step with this shelf, both ways. Needs a Read and write API key. Collections another shelf has aren’t listed.")
            }
            Text(number.map { $0 <= 9 ? "⌃\($0)" : "" } ?? "")
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .frame(width: 24, alignment: .trailing)
        }
        .textFieldStyle(.roundedBorder)
        .onAppear { typed = name }
        .onChange(of: name) { typed = name }
    }
}
