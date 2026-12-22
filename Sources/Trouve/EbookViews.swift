import AppKit
import SwiftUI
import TrouveCore

/// What the preview pane shows for a BookOrbit ebook on a shelf: its cover and details, and
/// buttons to read it (there is no file to preview).
struct EbookPreview: View {
    @Environment(WindowState.self) private var state
    let item: FileItem
    @State private var cover: NSImage?

    var body: some View {
        let book = EbookShelves.shared.bookOrbitBook(item)
        let shelf = ShelfSettings.shared.usable.shelf(of: item.tags)
        HStack(alignment: .top, spacing: 20) {
            Group {
                if let cover {
                    Image(nsImage: cover).resizable().aspectRatio(contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: 4))
                        .shadow(color: .black.opacity(0.25), radius: 4, y: 1)
                } else {
                    RoundedRectangle(cornerRadius: 4).fill(.quaternary).aspectRatio(0.67, contentMode: .fit)
                        .overlay { Image(systemName: "book.closed").font(.largeTitle).foregroundStyle(.secondary) }
                }
            }
            .frame(width: 140)
            VStack(alignment: .leading, spacing: 8) {
                Text(item.name).font(.title3.bold()).textSelection(.enabled)
                if let book, !book.authorLine.isEmpty { Text(book.authorLine).foregroundStyle(.secondary) }
                Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 4) {
                    GridRow { label("Kind"); Text("BookOrbit ebook" + (book?.formatName.isEmpty == false ? " · \(book!.formatName)" : "")) }
                    if let shelf { GridRow { label("Shelf"); Label(shelf.title, systemImage: shelf.symbol) } }
                    if shelf != nil {
                        GridRow { label("On shelf since"); Text(item.added.formatted(date: .abbreviated, time: .omitted)) }
                    }
                }
                .font(.callout)
                HStack {
                    Button(BookOrbit.shared.openTitle) { state.open([item.id]) }.keyboardShortcut(.defaultAction)
                    Button("Show in BookOrbit") { if let book { BookOrbit.shared.showInBookOrbit(book) } }
                    if shelf != nil { Button("Take Off Shelf") { state.place([item.id], on: nil) } }
                }
                .padding(.top, 6)
                Spacer(minLength: 0)
            }
            Spacer(minLength: 0)
        }
        .padding(20)
        .task(id: item.path) {
            cover = nil
            if let book { cover = await BookOrbit.shared.cover(for: book) }
        }
    }

    private func label(_ text: String) -> some View {
        Text(text).foregroundStyle(.secondary).gridColumnAlignment(.trailing)
    }
}

/// "Shelf" menu for ebooks in BookOrbit's lists: put on a reading shelf, or take off.
struct BookOrbitShelfMenu: View {
    let state: WindowState
    let books: [BookOrbitBook]

    var body: some View {
        let ebooks = EbookShelves.shared
        Menu("Reading Shelf") {
            ForEach(ShelfSettings.shared.usable) { shelf in
                Toggle(shelf.title, isOn: Binding(
                    get: { !books.isEmpty && books.allSatisfy { ebooks.shelved($0.id)?.shelf == shelf.id } },
                    set: { _ in state.place(books, on: shelf) }))
            }
            Divider()
            Button("Take Off Reading Shelf") { state.place(books, on: nil) }
                .disabled(!books.contains { ebooks.shelved($0.id) != nil })
        }
        .disabled(books.isEmpty)
    }
}
