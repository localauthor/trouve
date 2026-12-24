import AppKit
import SwiftUI
import TrouveCore

/// Files dropped on the file list from Finder (or anywhere else) go into a folder as they
/// would in Finder: moved from the same disk, copied from another one; ⌥ always copies and ⌘
/// always moves (see `DropAction`). Edit ▸ Undo (⌘Z) puts them back.
/// If exactly one folder is selected in the sidebar they go there; otherwise Trouvé asks
/// which folder. (Dropping on the sidebar is different: a dropped folder is watched, and
/// nothing is moved.)
struct FileDropRequest: Identifiable {
    let id = UUID()
    let urls: [URL]
    let action: DropAction

    /// "Copy", "Move", or both if the files are on different disks.
    func verb(to folder: String) -> String {
        let destination = URL(fileURLWithPath: folder, isDirectory: true)
        return FileTransfer.verb(copied: urls.map { action.copies($0, to: destination) }) ?? "Copy or Move"
    }
}

/// One file going into a folder.
struct FileTransfer: Sendable {
    var from: URL
    var to: URL
    var copied: Bool

    /// "Copy" or "Move" when it's the same for all, else nil.
    static func verb(copied: [Bool]) -> String? {
        if copied.allSatisfy({ $0 }) { return "Copy" }
        return copied.contains(true) ? nil : "Move"
    }
}

extension WindowState {
    /// Called when files are dropped on the file list.
    func dropFiles(_ urls: [URL], action: DropAction) {
        let urls = urls.filter { FileManager.default.fileExists(atPath: $0.path) }
        guard !urls.isEmpty else { return }
        if let paths = selectedFolderPaths, paths.count == 1 {
            transfer(urls, to: paths[0], action: action)
        } else {
            fileDropRequest = FileDropRequest(urls: urls, action: action)
        }
    }

    /// Moves or copies the files into `folder`, and lets ⌘Z undo it.
    func transfer(_ urls: [URL], to folder: String, action: DropAction) {
        let destination = URL(fileURLWithPath: folder, isDirectory: true)
        transfer(urls.map { ($0, action.copies($0, to: destination)) }, to: destination)
    }

    private func transfer(_ files: [(url: URL, copy: Bool)], to destination: URL) {
        let record = TransferRecord(session: session)
        let verb = files.allSatisfy(\.copy) ? "Copying" : "Moving"
        let noun = files.count == 1 ? "“\(files[0].url.lastPathComponent)”" : "\(files.count) items"
        FileTransfers.shared.run("\(verb) \(noun)…") {
            await self.carryOut(files, to: destination, record)
            guard !record.done.isEmpty else { return }
            let verb = FileTransfer.verb(copied: record.done.map(\.copied)) ?? "Copy and Move"
            let noun = record.done.count == 1 ? "“\(record.done[0].to.lastPathComponent)”" : "\(record.done.count) Items"
            self.registerUndo(of: record, to: destination, name: "\(verb) of \(noun)")
        }
    }

    /// Moves or copies the files, notes in `record` what was done, and says what couldn't be.
    private func carryOut(_ files: [(url: URL, copy: Bool)], to destination: URL, _ record: TransferRecord) async {
        let (done, failed) = await Self.carryOut(files, to: destination)
        for file in done where !file.copied { record.session.fileMoved(from: file.from.path, to: file.to.path) }
        record.done = done
        if !failed.isEmpty {
            errorMessage = "Couldn't \(FileTransfer.verb(copied: failed.map(\.copy))?.lowercased() ?? "copy or move") "
                + failed.map(\.name).joined(separator: ", ") + "."
        }
    }

    /// The moving and copying itself, off the main thread: a big copy takes minutes.
    nonisolated private static func carryOut(_ files: [(url: URL, copy: Bool)], to destination: URL) async
        -> (done: [FileTransfer], failed: [(name: String, copy: Bool)]) {
        let folder = destination.path
        var done: [FileTransfer] = []
        var failed: [(name: String, copy: Bool)] = []
        for (url, copy) in files {
            // Already there: moving it would do nothing.
            if !copy && url.deletingLastPathComponent().standardizedFileURL.path == destination.standardizedFileURL.path { continue }
            // Never into itself (a folder dropped into one of its own subfolders).
            if folder == url.path || folder.hasPrefix(url.path + "/") { failed.append((url.lastPathComponent, copy)); continue }
            let target = freeName(for: url.lastPathComponent, in: destination)
            do {
                if copy {
                    try FileManager.default.copyItem(at: url, to: target)
                } else {
                    try FileManager.default.moveItem(at: url, to: target)
                }
                done.append(FileTransfer(from: url, to: target, copied: copy))
            } catch {
                failed.append((url.lastPathComponent, copy))
            }
        }
        return (done, failed)
    }

    /// "Report.pdf", or "Report 2.pdf" if that name is taken, and so on.
    nonisolated static func freeName(for name: String, in folder: URL) -> URL {
        let base = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        var candidate = folder.appendingPathComponent(name)
        var number = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            let numbered = "\(base) \(number)" + (ext.isEmpty ? "" : ".\(ext)")
            candidate = folder.appendingPathComponent(numbered)
            number += 1
        }
        return candidate
    }

    /// Undo puts moved files back where they were, and moves copies to the Trash.
    /// Redo does the move or copy again.
    ///
    /// The undo manager wants an undo's redo at once, before the files are back, so what was done
    /// is handed on in a record that's filled in by the time it's read (see `FileTransfers`).
    private func registerUndo(of record: TransferRecord, to destination: URL, name: String) {
        guard let undoManager = nsWindow?.undoManager else { return }
        // The window's undo manager runs undo and redo on the main thread.
        undoManager.registerUndo(withTarget: self) { state in
            MainActor.assumeIsolated {
                let putBack = TransferRecord(session: record.session)
                FileTransfers.shared.run("Undoing \(name)…") { await state.putBack(record.done, putBack) }
                state.registerRedo(of: putBack, to: destination, name: name)
            }
        }
        undoManager.setActionName(name)
    }

    private func registerRedo(of putBack: TransferRecord, to destination: URL, name: String) {
        guard let undoManager = nsWindow?.undoManager else { return }
        undoManager.registerUndo(withTarget: self) { state in
            MainActor.assumeIsolated {
                let again = TransferRecord(session: putBack.session)
                FileTransfers.shared.run("Redoing \(name)…") {
                    // The same files, from where they are now.
                    await state.carryOut(putBack.done.map { (url: $0.from, copy: $0.copied) }, to: destination, again)
                }
                state.registerUndo(of: again, to: destination, name: name)
            }
        }
        undoManager.setActionName(name)
    }

    /// Undoes these moves and copies, and notes in `record` those that worked, from where they are now.
    private func putBack(_ files: [FileTransfer], _ record: TransferRecord) async {
        let (back, problem) = await Self.putBack(files)
        for file in back where !file.copied { record.session.fileMoved(from: file.to.path, to: file.from.path) }
        record.done = back
        if let problem { errorMessage = problem }
    }

    nonisolated private static func putBack(_ files: [FileTransfer]) async -> (back: [FileTransfer], problem: String?) {
        var back: [FileTransfer] = []
        var problem: String?
        for file in files {
            do {
                if file.copied {
                    try FileManager.default.trashItem(at: file.to, resultingItemURL: nil)
                    back.append(file)
                } else {
                    let original = FileManager.default.fileExists(atPath: file.from.path)
                        ? freeName(for: file.from.lastPathComponent, in: file.from.deletingLastPathComponent())
                        : file.from
                    try FileManager.default.moveItem(at: file.to, to: original)
                    back.append(FileTransfer(from: original, to: file.to, copied: false))
                }
            } catch {
                problem = "Couldn't undo for “\(file.to.lastPathComponent)”: \(error.localizedDescription)"
            }
        }
        return (back, problem)
    }
}

/// What a move, a copy or undoing one did: empty until it's finished.
@MainActor
private final class TransferRecord {
    /// The database the files were dropped in (the window can show another one later).
    let session: DatabaseSession
    var done: [FileTransfer] = []

    init(session: DatabaseSession) { self.session = session }
}

/// Moves and copies files in the background, one drop (or undo, or redo) after another, for
/// every window: a big copy takes minutes. The status bar says what's going on.
@MainActor @Observable
final class FileTransfers {
    static let shared = FileTransfers()

    /// What's being done now ("Copying 3 items…"), nil when there's nothing.
    private(set) var status: String?
    @ObservationIgnored private var last: Task<Void, Never>?
    @ObservationIgnored private var waiting = 0

    func run(_ status: String, _ work: @escaping @MainActor () async -> Void) {
        let previous = last
        waiting += 1
        last = Task {
            await previous?.value
            self.status = status
            await work()
            waiting -= 1
            if waiting == 0 { self.status = nil }
        }
    }

    /// Whether to quit now, asking first if files are still being moved or copied.
    func mayQuit() -> Bool {
        guard waiting > 0 else { return true }
        let alert = NSAlert()
        alert.messageText = "Trouvé is still moving or copying files"
        alert.informativeText = "If you quit now, some won’t be done, and a file being copied may be left incomplete."
        alert.addButton(withTitle: "Keep Going")
        alert.addButton(withTitle: "Quit Anyway")
        return alert.runModal() == .alertSecondButtonReturn
    }
}

/// "Move to which folder?" when no single folder is selected in the sidebar.
struct FileDropSheet: View {
    @Environment(WindowState.self) private var state
    @Environment(\.dismiss) private var dismiss
    let request: FileDropRequest
    @State private var chosen: String?

    /// What will happen, for the folder chosen (until then, for the first one listed).
    private var verb: String {
        (chosen ?? state.session.folderRows.first?.path).map(request.verb(to:)) ?? "Move"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("\(verb) to Which Folder?").font(.headline)
            Text(request.urls.count == 1 ? "“\(request.urls[0].lastPathComponent)”"
                                         : "\(request.urls.count) items")
                .foregroundStyle(.secondary)
            List(selection: $chosen) {
                ForEach(state.session.folderRows) { row in
                    HStack(spacing: 4) {
                        Color.clear.frame(width: CGFloat(row.depth) * 14, height: 1)
                        Label(row.name, systemImage: "folder").lineLimit(1)
                    }
                    .tag(row.path)
                    .help(row.path)
                }
            }
            .frame(minHeight: 260)
            Text("Folders unfolded in the sidebar are listed here. ⌘Z undoes it afterwards.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(verb) {
                    if let chosen { state.transfer(request.urls, to: chosen, action: request.action) }
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(chosen == nil)
            }
        }
        .padding(20)
        .frame(width: 420)
    }
}
