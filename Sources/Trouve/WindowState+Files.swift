import AppKit
import Quartz
import TrouveCore

/// Adding watched folders, and what you can do with the files in the list.
extension WindowState {
    // MARK: - Watched folders

    func addFolders() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.prompt = "Watch"
        panel.message = "Choose folders for Trouvé to list and search. Your files stay where they are."
        guard panel.runModal() == .OK else { return }
        addFolders(urls: panel.urls)
    }

    /// Starts watching these folders (from the Add Folder panel, or dropped on the sidebar)
    /// and selects the first one. Returns true if any were added.
    @discardableResult
    func addFolders(urls: [URL]) -> Bool {
        let added = session.addFolders(urls: urls)
        guard let first = added.first else { return false }
        selectSidebar(.folder(first.path))
        return true
    }

    // MARK: - File actions

    private func items(_ ids: Set<Int64>) -> [FileItem] {
        displayed.filter { ids.contains($0.id) }
    }

    /// Whether these are all BookOrbit ebooks (which have no file to reveal, tag, rename or trash).
    func onlyEbooks(_ ids: Set<Int64>) -> Bool {
        let chosen = items(ids)
        return !chosen.isEmpty && chosen.allSatisfy(EbookShelves.isEbook)
    }

    func onlyFolders(_ ids: Set<Int64>) -> Bool {
        let chosen = items(ids)
        return !chosen.isEmpty && chosen.allSatisfy(\.isFolder)
    }

    func open(_ ids: Set<Int64>) {
        if isSearching { rememberCurrentSearch() }   // opening a result keeps the search
        for item in items(ids) {
            if item.isFolder {
                openFolder(item.path)
                return
            }
            if EbookShelves.isEbook(item) {
                if let book = EbookShelves.shared.bookOrbitBook(item) { BookOrbit.shared.open(book) }
            } else {
                NSWorkspace.shared.open(item.url)
            }
        }
    }

    /// A folder from a folder: search: selected in the sidebar if it's in a watched folder
    /// (the search ends), else shown in Finder.
    private func openFolder(_ path: String) {
        guard session.isInsideWatchedFolder(path) else {
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
            return
        }
        searchText = ""
        session.revealInTree(path)
        selectSidebar(.folder(path))
    }

    /// Selects the folder holding the file (or the folder itself, for a folder result) in the
    /// sidebar, ends the search, and keeps the file selected.
    func revealInSidebar(_ ids: Set<Int64>) {
        guard let item = items(ids).first, !EbookShelves.isEbook(item) else { return }
        if item.isFolder { openFolder(item.path); return }
        let parent = (item.path as NSString).deletingLastPathComponent
        guard session.isInsideWatchedFolder(parent) else { return }
        historyTarget = item.path
        historyTargetIsVisit = true
        searchText = ""
        session.revealInTree(parent)
        selectSidebar(.folder(parent))
    }

    /// Where these files are (BookOrbit ebooks have none).
    func fileURLs(_ ids: Set<Int64>) -> [URL] {
        items(ids).filter { !EbookShelves.isEbook($0) }.map(\.url)
    }

    func revealInFinder(_ ids: Set<Int64>) {
        let urls = fileURLs(ids)
        if !urls.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(urls) }
    }

    /// The PDF files among these (which may have highlights to copy). Told by the extension:
    /// an item's `kind` is Finder's description ("PDF document").
    private func pdfs(_ ids: Set<Int64>) -> [URL] {
        items(ids).filter { !EbookShelves.isEbook($0) && $0.url.pathExtension.lowercased() == "pdf" }.map(\.url)
    }

    /// The PDF the preview shows: the one file selected, if it's a PDF.
    var previewedPDF: URL? {
        guard selection.count == 1, let item = selectedItem, !item.isFolder, !EbookShelves.isEbook(item),
              item.url.pathExtension.lowercased() == "pdf" else { return nil }
        return item.url
    }

    func hasPDF(_ ids: Set<Int64>) -> Bool {
        !pdfs(ids).isEmpty
    }

    func copyHighlights(_ ids: Set<Int64>) {
        let urls = pdfs(ids)
        if !urls.isEmpty { PDFMarks.copyMarks(of: urls) }
    }

    func beginRename(_ ids: Set<Int64>) {
        guard ids.count == 1, let item = items(ids).first, !EbookShelves.isEbook(item) else { return }
        guard renaming?.item.id != item.id else { return }
        endRename(commit: true)
        if readingView { readingView = false }   // the list is hidden there
        selection = [item.id]
        renaming = Renaming(item: item)
        // A row out of sight has no field to type in.
        let rows = shownShelf != nil ? shownFiles : displayed
        if let row = rows.firstIndex(where: { $0.id == item.id }), let table = listTable, table.window != nil,
           row < table.numberOfRows {
            table.scrollRowToVisible(row)
        }
    }

    func rename(_ item: FileItem, to newName: String) {
        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name != item.name else { return }
        guard !name.contains("/"), !name.hasPrefix(".") else {
            errorMessage = "A name can't contain “/” or start with a dot."
            return
        }
        move(item.url, to: item.url.deletingLastPathComponent().appendingPathComponent(name), in: session)
    }

    /// Gives a file its new name. Edit ▸ Undo (⌘Z) gives the old one back, and redo the new.
    private func move(_ url: URL, to destination: URL, in session: DatabaseSession) {
        guard !FileManager.default.fileExists(atPath: destination.path)
                || FileName.isRecapitalizing(url, as: destination) else {
            errorMessage = "There is already an item named “\(destination.lastPathComponent)” in that folder."
            return
        }
        do {
            try FileName.move(url, to: destination)
        } catch {
            errorMessage = "Couldn't rename “\(url.lastPathComponent)”: \(error.localizedDescription)"
            return
        }
        session.fileMoved(from: url.path, to: destination.path)
        session.indexer.renamed(from: url.path, to: destination.path)
        fileHistory.rename(url.path, to: destination.path)
        guard let undoManager = nsWindow?.undoManager else { return }
        // Registered while undoing, this becomes the redo.
        undoManager.registerUndo(withTarget: self) { state in
            MainActor.assumeIsolated { state.move(destination, to: url, in: session) }
        }
        undoManager.setActionName("Rename")
    }

    /// Moves files to the Trash (never deletes them outright).
    /// Edit ▸ Undo (⌘Z) puts them back.
    func moveToTrash(_ ids: Set<Int64>) {
        trash(items(ids).filter { !EbookShelves.isEbook($0) }.map(\.url), in: session)
    }

    private func trash(_ urls: [URL], in session: DatabaseSession) {
        var done: [(original: URL, inTrash: URL)] = []
        var trashed: [String: Bool] = [:]
        for url in urls {
            do {
                var inTrash: NSURL?
                try FileManager.default.trashItem(at: url, resultingItemURL: &inTrash)
                trashed[url.path] = false
                if let inTrash { done.append((url, inTrash as URL)) }
            } catch {
                errorMessage = "Couldn't move “\(url.lastPathComponent)” to the Trash: \(error.localizedDescription)"
            }
        }
        guard !trashed.isEmpty else { return }
        if session === self.session {
            // Take them off the list right away; the indexer catches up in the background.
            replaceDisplayed(with: displayed.filter { trashed[$0.path] == nil })
            selection = []
        }
        session.indexer.update(paths: trashed)
        registerTrashUndo(of: done, in: session)
    }

    /// Undo moves the files from the Trash back to where they were; redo trashes them again.
    private func registerTrashUndo(of done: [(original: URL, inTrash: URL)], in session: DatabaseSession) {
        guard !done.isEmpty, let undoManager = nsWindow?.undoManager else { return }
        let name = done.count == 1 ? "Move to Trash of “\(done[0].original.lastPathComponent)”" : "Move to Trash of \(done.count) Items"
        // The window's undo manager runs undo and redo on the main thread.
        undoManager.registerUndo(withTarget: self) { state in
            MainActor.assumeIsolated { state.putBack(done, in: session, actionName: name) }
        }
        undoManager.setActionName(name)
    }

    private func putBack(_ files: [(original: URL, inTrash: URL)], in session: DatabaseSession, actionName: String) {
        var restored: [URL] = []
        for (original, inTrash) in files {
            do {
                // Something else may have taken the name since.
                let target = FileManager.default.fileExists(atPath: original.path)
                    ? Self.freeName(for: original.lastPathComponent, in: original.deletingLastPathComponent())
                    : original
                try FileManager.default.moveItem(at: inTrash, to: target)
                if target != original { session.fileMoved(from: original.path, to: target.path) }
                restored.append(target)
            } catch {
                errorMessage = "Couldn't put back “\(original.lastPathComponent)”: \(error.localizedDescription)"
            }
        }
        guard !restored.isEmpty else { return }
        session.indexer.update(paths: Dictionary(uniqueKeysWithValues: restored.map { ($0.path, false) }))
        guard let undoManager = nsWindow?.undoManager else { return }
        let again = restored
        undoManager.registerUndo(withTarget: self) { state in
            MainActor.assumeIsolated { state.trash(again, in: session) }
        }
        undoManager.setActionName(actionName)
    }

    // MARK: - Quick Look panel (Space)

    var quickLookURLs: [URL] { selectedItems.filter { !EbookShelves.isEbook($0) }.map(\.url) }

    func toggleQuickLook() {
        guard let panel = QLPreviewPanel.shared() else { return }
        if panel.isVisible {
            panel.orderOut(nil)
        } else if !selection.isEmpty, !onlyEbooks(selection) {
            panel.makeKeyAndOrderFront(nil)
        }
    }
}
