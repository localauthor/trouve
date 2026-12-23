import SwiftUI

// The BookOrbit parts of the window: the sidebar section, the covers of a list, and the
// Settings tab. (The server and its data: BookOrbit.swift, BookOrbitClient.swift.)

// MARK: - Sidebar

/// The BookOrbit section's rows: your Libraries, Smart Scopes and Collections, as in BookOrbit.
struct BookOrbitSidebarRows: View {
    private var bookOrbit: BookOrbit { .shared }

    var body: some View {
        if bookOrbit.lists.isEmpty {
            Text(bookOrbit.refreshing ? "Loading…" : (bookOrbit.problem ?? "Nothing in BookOrbit"))
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(3)
        }
        ForEach(bookOrbit.kindOrder, id: \.self) { kind in
            let lists = bookOrbit.lists(of: kind)
            if !lists.isEmpty {
                let folded = bookOrbit.foldedKinds.contains(kind)
                HStack(spacing: 3) {
                    Image(systemName: folded ? "chevron.right" : "chevron.down").frame(width: 10)
                    Text(kind.title.uppercased())
                    Spacer()
                }
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
                .contentShape(Rectangle())
                .onTapGesture {
                    if folded { bookOrbit.foldedKinds.remove(kind) } else { bookOrbit.foldedKinds.insert(kind) }
                }
                .padding(.top, 4)
                .selectionDisabled()
                // Drag a group onto another to put it there; or right-click ▸ Move.
                .draggable(BookOrbit.groupDragPrefix + kind.rawValue) { Text(kind.title).padding(4) }
                .dropDestination(for: String.self) { items, _ in
                    guard let raw = items.first, raw.hasPrefix(BookOrbit.groupDragPrefix),
                          let dragged = BookOrbitList.Kind(rawValue: String(raw.dropFirst(BookOrbit.groupDragPrefix.count)))
                    else { return false }
                    bookOrbit.moveKind(dragged, before: kind)
                    return true
                }
                .contextMenu {
                    Button("Move Group Up") { bookOrbit.moveKind(kind, by: -1) }
                        .disabled(bookOrbit.kindOrder.first == kind)
                    Button("Move Group Down") { bookOrbit.moveKind(kind, by: 1) }
                        .disabled(bookOrbit.kindOrder.last == kind)
                }
                .accessibilityLabel("\(kind.title), \(folded ? "folded" : "unfolded")")
                if !folded {
                    ForEach(lists) { list in
                        Label {
                            HStack {
                                Text(list.name).lineLimit(1)
                                Spacer()
                                if let count = list.bookCount {
                                    Text("\(count)").font(.caption).foregroundStyle(.secondary).monospacedDigit()
                                }
                            }
                        } icon: {
                            Image(systemName: kind.systemImage)
                        }
                        .tag(SidebarItem.bookOrbit(list.id))
                    }
                }
            }
        }
    }
}

/// The refresh button in the section header.
struct BookOrbitRefreshButton: View {
    private var bookOrbit: BookOrbit { .shared }

    var body: some View {
        Button {
            Task { await bookOrbit.refresh() }
        } label: {
            Label("Refresh BookOrbit", systemImage: "arrow.clockwise").labelStyle(.iconOnly)
        }
        .buttonStyle(.borderless)
        .disabled(bookOrbit.refreshing)
        .help("Fetch the lists from BookOrbit again")
    }
}

// MARK: - Covers

/// The books of one BookOrbit list, as covers. Double-click (or ↩) opens one; right-click for
/// the other ways. The search box narrows them by title and author.
struct BookOrbitBrowser: View {
    @Environment(WindowState.self) private var state
    let listID: BookOrbitList.ID
    private var bookOrbit: BookOrbit { .shared }
    @State private var selected: Set<BookOrbitBook.ID> = []
    /// Where a range of covers starts (⇧-click).
    @State private var anchor: BookOrbitBook.ID?
    /// Covers or a list (the same for every BookOrbit list).
    @AppStorage(DefaultsKey.bookOrbitAsList) private var asList = false

    /// Click a column heading in the list to sort by it; covers follow the same order.
    @State private var sortOrder = [KeyPathComparator(\BookOrbitBook.title, comparator: .localizedStandard)]

    private var books: [BookOrbitBook] {
        let all = bookOrbit.shownBooks(listID) ?? []
        let words = state.searchText.split(separator: " ").map(String.init)
        let found = words.isEmpty ? all : all.filter { book in
            let text = book.title + " " + book.authorLine
            return words.allSatisfy { text.localizedStandardContains($0) }
        }
        return found.sorted(using: sortOrder)
    }

    private var selectedBooks: [BookOrbitBook] { books.filter { selected.contains($0.id) } }

    /// The one book selected (nil for none or several).
    private var selectedBook: BookOrbitBook? {
        selected.count == 1 ? selectedBooks.first : nil
    }

    /// What dragging this book carries: it and the other selected books if it's one of them.
    private func dragProvider(for book: BookOrbitBook) -> NSItemProvider {
        let ids = selected.contains(book.id) ? selectedBooks.map(\.id) : [book.id]
        return NSItemProvider(object: (BookOrbit.dragPrefix + ids.map(String.init).joined(separator: ",")) as NSString)
    }

    private func click(_ book: BookOrbitBook) {
        let flags = NSApp.currentEvent?.modifierFlags ?? []
        if flags.contains(.command) {
            if selected.contains(book.id) { selected.remove(book.id) } else { selected.insert(book.id) }
            anchor = book.id
        } else if flags.contains(.shift), let from = books.firstIndex(where: { $0.id == anchor }),
                  let to = books.firstIndex(of: book) {
            selected = Set(books[min(from, to)...max(from, to)].map(\.id))
        } else {
            selected = [book.id]
            anchor = book.id
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            content
            if let book = selectedBook {
                Divider()
                footer(book)
            } else if selected.count > 1 {
                Divider()
                HStack(spacing: 14) {
                    Text("\(selected.count) books selected").fontWeight(.semibold)
                    Spacer()
                    BookOrbitShelfMenu(state: state, books: selectedBooks)
                }
                .font(.callout)
                .padding(.horizontal, 16)
                .padding(.vertical, 9)
                .background(.bar)
            }
        }
        .background(Color(nsColor: .textBackgroundColor))
        .task(id: listID) { await bookOrbit.loadBooks(listID) }
        .onChange(of: listID) { selected = []; anchor = nil }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Text(bookOrbit.list(listID)?.name ?? "BookOrbit").font(.headline)
            Text(subtitle).font(.callout).foregroundStyle(.secondary)
            Spacer()
            if let problem = EbookShelves.shared.problem {
                Label("Collection not updated", systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .help(problem)
            }
            Picker("View", selection: $asList) {
                Label("Covers", systemImage: "square.grid.2x2").tag(false)
                Label("List", systemImage: "list.bullet").tag(true)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .help("Show the books as covers or as a list")
        }
        .padding(.horizontal, 16)
        .frame(height: 38)
    }

    private var subtitle: String {
        let kind = listID.kind == .smartScope ? "smart scope" : listID.kind == .library ? "library" : "collection"
        guard let all = bookOrbit.shownBooks(listID) else { return "BookOrbit \(kind)" }
        let shown = books.count
        let count = shown == all.count ? "\(all.count) books" : "\(shown) of \(all.count) books"
        return "BookOrbit \(kind) · \(count)"
    }

    @ViewBuilder private var content: some View {
        if bookOrbit.books[listID] == nil {
            VStack(spacing: 8) {
                if let problem = bookOrbit.problem, !bookOrbit.loading.contains(listID) {
                    Text(problem).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    Button("Try Again") { Task { await bookOrbit.loadBooks(listID) } }
                } else {
                    ProgressView().controlSize(.small)
                }
            }
            .padding()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if asList {
            Table(of: BookOrbitBook.self, selection: $selected, sortOrder: $sortOrder) {
                TableColumn("Title", value: \.title)
                TableColumn("Author", value: \.authorLine) { Text($0.authorLine) }
                TableColumn("Format", value: \.formatName) { Text($0.formatName.isEmpty ? "—" : $0.formatName) }
                    .width(min: 50, ideal: 60, max: 90)
                TableColumn("Added", value: \.added) { Text(Self.dateText($0.added)) }
                    .width(min: 80, ideal: 100, max: 130)
                TableColumn("Modified", value: \.modified) { Text(Self.dateText($0.modified)) }
                    .width(min: 80, ideal: 100, max: 130)
            } rows: {
                ForEach(books) { book in
                    TableRow(book).itemProvider { dragProvider(for: book) }   // onto a reading shelf
                }
            }
            // A new table for each list: diffing thousands of rows into another list is slow.
            .id(listID)
            .contextMenu(forSelectionType: BookOrbitBook.ID.self) { ids in
                let chosen = books.filter { ids.contains($0.id) }
                if let book = chosen.first { menu(for: book, shelving: chosen) }
            } primaryAction: { ids in
                if let id = ids.first, let book = books.first(where: { $0.id == id }) { bookOrbit.open(book) }
            }
        } else {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 120, maximum: 150), spacing: 18)],
                          alignment: .leading, spacing: 20) {
                    ForEach(books) { book in
                        BookOrbitCover(book: book, isSelected: selected.contains(book.id))
                            .onTapGesture(count: 2) { bookOrbit.open(book) }
                            .simultaneousGesture(TapGesture().onEnded { click(book) })
                            .onDrag { dragProvider(for: book) }   // onto a reading shelf
                            .contextMenu { menu(for: selected.contains(book.id) ? (selectedBooks.first ?? book) : book,
                                                shelving: selected.contains(book.id) ? selectedBooks : [book]) }
                    }
                }
                .padding(18)
            }
            .focusable()
            .focusEffectDisabled()
            .onKeyPress(.return) {
                guard !selectedBooks.isEmpty else { return .ignored }
                selectedBooks.forEach(bookOrbit.open)
                return .handled
            }
        }
    }

    private static func progressText(_ progress: (done: Int64, total: Int64)) -> String {
        let done = ByteCountFormatter.string(fromByteCount: progress.done, countStyle: .file)
        guard progress.total > 0 else { return "Downloading \(done)" }
        return "\(done) of \(ByteCountFormatter.string(fromByteCount: progress.total, countStyle: .file))"
    }

    private static func dateText(_ date: Date) -> String {
        date == .distantPast ? "—" : date.formatted(date: .abbreviated, time: .omitted)
    }

    @ViewBuilder private func menu(for book: BookOrbitBook, shelving: [BookOrbitBook]? = nil) -> some View {
        BookOrbitShelfMenu(state: state, books: shelving ?? [book])
        Divider()
        Button("Open in Readest") { bookOrbit.openInReadest(book) }
            .disabled(book.readingFile == nil)
        Button("Show in BookOrbit") { bookOrbit.showInBookOrbit(book) }
    }

    private func footer(_ book: BookOrbitBook) -> some View {
        HStack(spacing: 14) {
            Text(book.title).fontWeight(.semibold).lineLimit(1)
            Text([book.authorLine, book.readingFile?.format?.uppercased() ?? "no ebook file"]
                .filter { !$0.isEmpty }.joined(separator: " · "))
                .foregroundStyle(.secondary).lineLimit(1)
            Spacer()
            if let progress = bookOrbit.preparing[book.id] {
                ProgressView(value: Double(progress.done), total: Double(max(progress.total, 1)))
                    .frame(width: 120)
                Text(Self.progressText(progress)).foregroundStyle(.secondary).monospacedDigit()
            }
            Button("Open in Readest") { bookOrbit.openInReadest(book) }
                .disabled(book.readingFile == nil || bookOrbit.preparing[book.id] != nil)
            Button("Show in BookOrbit") { bookOrbit.showInBookOrbit(book) }
        }
        .font(.callout)
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .background(.bar)
    }
}

/// One cover with its title and author underneath.
private struct BookOrbitCover: View {
    let book: BookOrbitBook
    let isSelected: Bool
    @State private var image: NSImage?

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            // A fixed 2:3 frame whose size comes from the grid column alone. The cover is drawn
            // inside it (cropped), so a cover's own shape can never resize the cell: letting it
            // do so made the grid's layout loop until AppKit stopped the app.
            Color.secondary.opacity(0.18)
                .aspectRatio(2.0 / 3.0, contentMode: .fit)
                .overlay {
                    if let image {
                        Image(nsImage: image).resizable().scaledToFill()
                    } else {
                        // Until the cover arrives (or if there is none): the title on a plain card.
                        Text(book.title)
                            .font(.system(size: 13, design: .serif))
                            .multilineTextAlignment(.center)
                            .foregroundStyle(.secondary)
                            .padding(8)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 3))
                .shadow(color: .black.opacity(0.18), radius: 3, y: 1)
                .overlay {
                    if isSelected {
                        RoundedRectangle(cornerRadius: 4).stroke(Color.accentColor, lineWidth: 3).padding(-3)
                    }
                }
            Text(book.title).font(.callout.weight(.medium)).lineLimit(1)
            Text(book.authorLine).font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .task(id: book.id) { image = await BookOrbit.shared.cover(for: book) }
    }
}

// MARK: - Settings ▸ BookOrbit

struct BookOrbitSettings: View {
    private var bookOrbit: BookOrbit { .shared }
    @Environment(AppModel.self) private var app
    @State private var keyDraft = ""

    var body: some View {
        @Bindable var model = BookOrbit.shared
        Form {
            Section {
                TextField("Server", text: $model.server, prompt: Text("http://books.local:6060"))
                SecureField("API key", text: $keyDraft, prompt: Text("bok_…"))
                    .onSubmit { saveKey() }
                HStack {
                    Button("Connect") {
                        saveKey()
                        Task { await bookOrbit.refresh() }
                    }
                    .disabled(bookOrbit.server.trimmingCharacters(in: .whitespaces).isEmpty || keyDraft.isEmpty)
                    if bookOrbit.refreshing { ProgressView().controlSize(.small) }
                    Spacer()
                    status
                }
            } footer: {
                Text("Make a key in BookOrbit under Settings ▸ You ▸ API keys. A read-only key is enough to browse. Opening books in Readest also needs its “Download books” permission, and linking shelves to collections needs a “Read and write” key. The key is kept in your keychain.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            // Like Excluded Folders, for the database of the window used last.
            if model.isSetUp, let session = app.lastActiveWindow?.session {
                Section {
                    Toggle("Show BookOrbit in “\(session.displayName)”", isOn: Binding(
                        get: { session.showsBookOrbit },
                        set: { session.showsBookOrbit = $0 }))
                } footer: {
                    Text("Turned off, this database leaves BookOrbit out of its sidebar, shelves and searches. Nothing is taken off a shelf. The other settings here are for every database.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if !model.allLibraries.isEmpty {
                Section {
                    ForEach(model.allLibraries) { library in
                        Toggle(library.name, isOn: Binding(
                            get: { !model.excludedLibraries.contains(library.id.number) },
                            set: { show in
                                if show { model.excludedLibraries.remove(library.id.number) }
                                else { model.excludedLibraries.insert(library.id.number) }
                            }))
                    }
                } header: {
                    Text("Libraries to show")
                } footer: {
                    Text("A library you turn off is hidden from the sidebar, and its books from every list (smart scope and collection counts still include them).")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Section {
                ForEach(model.kindOrder, id: \.self) { kind in
                    HStack {
                        Label(kind.title, systemImage: kind.systemImage)
                        Spacer()
                        Button { model.moveKind(kind, by: -1) } label: { Image(systemName: "arrow.up") }
                            .disabled(model.kindOrder.first == kind)
                            .help("Move up")
                        Button { model.moveKind(kind, by: 1) } label: { Image(systemName: "arrow.down") }
                            .disabled(model.kindOrder.last == kind)
                            .help("Move down")
                    }
                    .buttonStyle(.borderless)
                }
            } header: {
                Text("Order in the sidebar")
            } footer: {
                Text("Click a group's name in the sidebar to fold it.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section {
                Picker("Double-click opens in", selection: $model.openIn) {
                    ForEach(BookOrbit.OpenIn.allCases) { Text($0.title).tag($0) }
                }
            } footer: {
                Text("If Readest already has the book, Trouvé opens it by link. If not, Trouvé downloads it and gives it to Readest. Turn on Readest’s “Auto Import on File Open” so the book stays in its library; otherwise it’s downloaded again each time.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onAppear { keyDraft = bookOrbit.apiKey }
    }

    @ViewBuilder private var status: some View {
        if let problem = bookOrbit.problem {
            Text(problem).font(.caption).foregroundStyle(.red).lineLimit(3)
        } else if bookOrbit.lastRefresh != nil {
            let total = bookOrbit.lists(of: .library).compactMap(\.bookCount).reduce(0, +)
            Label(total > 0 ? "Connected · \(total) books" : "Connected", systemImage: "checkmark.circle.fill")
                .font(.caption).foregroundStyle(.green)
        }
    }

    private func saveKey() {
        bookOrbit.apiKey = keyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
