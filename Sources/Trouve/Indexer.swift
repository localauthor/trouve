import AppKit
import CoreGraphics
import Foundation
import IOKit.ps
import os
import PDFKit
import TrouveCore

/// Keeps the search index in step with the files on disk.
///
/// All work runs on one background queue, one job after another, so the window
/// never freezes. A file is only re-read when its date, size or tags changed.
///
/// Safe to call from any thread (hence `@unchecked Sendable`): its mutable state is only
/// touched on `queue`, or under `problemLock` / `readingLock`, as noted at each property;
/// the `on…` callbacks are set and called on the main thread only.
final class Indexer: @unchecked Sendable {
    struct Progress: Equatable, Sendable {
        var done: Int
        var total: Int   // 0 while we're still looking for files
        /// Large PDFs set aside to be read in full after everything else (see `index`).
        var largeLeft = 0
    }

    /// Called on the main thread while work is running; nil when finished.
    @MainActor var onProgress: (@MainActor (Progress?) -> Void)?
    /// Called on the main thread whenever the index changed.
    @MainActor var onChange: (@MainActor () -> Void)?
    /// Called on the main thread when tags were changed in the app.
    @MainActor var onTagsChange: (@MainActor () -> Void)?
    /// Called on the main thread when something couldn't be written to the index, with the
    /// reason. At most once every `problemInterval` seconds, however many writes fail.
    @MainActor var onError: (@MainActor (String) -> Void)?
    /// Called on the main thread when files were saved again after `onError` was called.
    @MainActor var onWritesRecovered: (@MainActor () -> Void)?
    private let tagQueue = DispatchQueue(label: "Trouve.tags", qos: .userInitiated)

    /// Files bigger than this are listed by name, but their contents are not read.
    /// PDFs and EPUBs are always read, however big: their size is mostly pictures.
    static let maxContentBytes = 100 * 1024 * 1024
    /// The shortest time between two progress reports while files are being read.
    static let progressInterval: TimeInterval = 0.1
    /// How long a PDF gets on the first pass before it's set aside for later.
    static let firstPassSeconds: TimeInterval = 10
    /// Folders with these names are never indexed (in addition to hidden ones).
    static let skippedFolderNames: Set<String> = ["node_modules", "__pycache__"]

    /// The least time between two `onError` calls.
    static let problemInterval: TimeInterval = 5
    private static let log = Logger(subsystem: "local.trouve.app", category: "index")

    private let db: IndexDatabase
    /// The database's settings.json (for the files that are never read, and one-time catch-ups).
    private let settings: DatabaseSettingsStore
    // Writes happen on `queue` and `tagQueue`, so the error state has its own lock.
    private let problemLock = NSLock()
    private var lastProblemReport = Date.distantPast   // guarded by `problemLock`
    private var problemReported = false                // guarded by `problemLock`
    private let queue = DispatchQueue(label: "Trouve.indexer", qos: .utility)
    private var roots: [String] = []      // watched folders (only touched on `queue`)
    private var excluded: [String] = []   // excluded folders (only touched on `queue`)
    /// Rebuilding calls off whatever was asked for before it (see `enqueue`).
    private let cancels = CancelGeneration()
    /// Set by `close()`: no more work is started.
    private let closed = OSAllocatedUnfairLock(initialState: false)
    /// The `cancels` value noted when the running job was asked for (only touched on `queue`).
    private var ticket = 0
    /// The newest checkpoint not saved yet, and when one was last saved: settings.json is
    /// written at most every `checkpointInterval` while files keep changing, and on quitting.
    private let checkpointLock = OSAllocatedUnfairLock(initialState: (pending: EventCheckpoint?.none, saved: Date.distantPast))
    private static let checkpointInterval: TimeInterval = 30

    private static let resourceKeys: [URLResourceKey] = [
        .isRegularFileKey, .isDirectoryKey, .isPackageKey, .isSymbolicLinkKey, .isHiddenKey,
        .contentModificationDateKey, .fileSizeKey, .tagNamesKey, .localizedTypeDescriptionKey,
        .addedToDirectoryDateKey, .creationDateKey
    ]
    private static let resourceKeySet = Set(resourceKeys)

    // Files that crashed or froze Trouvé (see `guarded`).
    private let readingNowURL: URL

    /// Files whose text is never read, as "path\nmodified" (so a file is tried again once it changes).
    private var notRead: Set<String>       // changed only on `queue`, while no file is being read
    /// Files that were being read, together with others, when Trouvé crashed or froze. One of
    /// them is to blame, so each is read on its own next time: the one that crashes alone is
    /// the culprit, and goes into `notRead`.
    private var suspects: Set<String>      // same rules as `notRead`
    private let readingLock = NSLock()
    private var reading: [String: Date] = [:]   // file → when its reading started; guarded by `readingLock`
    /// Separates the files listed in "reading-now.txt" (a key itself contains a line break).
    private static let entrySeparator = "\u{1E}"

    init(db: IndexDatabase, location: DatabaseLocation, settings: DatabaseSettingsStore) {
        self.db = db
        self.settings = settings
        readingNowURL = location.readingNowURL
        // A file left in "reading-now.txt" crashed Trouvé, or froze it until it was force-quit.
        var notRead = Set(settings.current.filesNotRead)
        var suspects = Set(settings.current.filesSuspected)
        if let note = try? String(contentsOf: readingNowURL, encoding: .utf8) {
            let culprits = note.components(separatedBy: Self.entrySeparator).filter { !$0.isEmpty }
            if culprits.count == 1 {
                notRead.insert(culprits[0])       // it was read alone: it's the one
                suspects.remove(culprits[0])
            } else {
                suspects.formUnion(culprits)      // one of these: read each alone next time
            }
            let notReadList = notRead.sorted(), suspectList = suspects.sorted()
            settings.update {
                $0.filesNotRead = notReadList
                $0.filesSuspected = suspectList
            }
        }
        try? FileManager.default.removeItem(at: readingNowURL)
        self.notRead = notRead
        self.suspects = suspects
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification,
                                               object: nil, queue: nil) { [weak self] _ in
            self?.quitting()
        }
    }

    // MARK: - Requests (call these from anywhere; the work happens in the background)

    func configure(roots: [String], excluded: [String]) {
        queue.async {
            self.roots = roots
            self.excluded = excluded
        }
    }

    /// Checks every watched folder: adds new files, updates changed ones, forgets deleted ones.
    func scanAll() {
        enqueue {
            self.catchUpOnIndexChanges()
            self.scan(self.roots, everything: true)
        }
    }

    /// At launch, when macOS will replay the changes made while Trouvé was closed (see
    /// FolderWatcher.swift): only the one-time catch-ups, and no walk through every folder,
    /// unless a catch-up needs one.
    func catchUpWithoutScanning() {
        enqueue {
            if self.catchUpOnIndexChanges() {
                self.scan(self.roots, everything: true)
            } else {
                self.retryUnread()
            }
        }
    }

    /// Looks again at the files that were online-only or couldn't be opened. (A walk through
    /// every folder does this too: they never look up to date.)
    private func retryUnread() {
        let paths = ((try? db.unreadPaths()) ?? []).filter {
            FileManager.default.fileExists(atPath: $0) && !FileContents.isOnlineOnly(URL(fileURLWithPath: $0))
        }
        if !paths.isEmpty { handle(Dictionary(paths.map { ($0, false) }, uniquingKeysWith: { first, _ in first })) }
    }

    /// One-time changes to an index made by an older Trouvé. Returns whether files were marked
    /// to be read again (only a walk through every folder finds them).
    @discardableResult
    private func catchUpOnIndexChanges() -> Bool {
        addCommentColumn()
        fillInNewColumns()
        fillInPageLabels()
        let cutOff = fillInTextless()
        return markPDFsForPageBreaks() || cutOff
    }

    /// Once everything asked for before this is done, notes that the index has caught up with
    /// every file change up to `eventID` (see `EventCheckpoint`). Skipped if that work was
    /// called off (by a rebuild, or closing the database).
    func checkpoint(through eventID: UInt64) {
        enqueue {
            guard !self.stopping else { return }
            let checkpoint = EventCheckpoint.current(eventID: eventID, watched: self.roots, excluded: self.excluded)
            self.checkpointLock.withLock { state in
                state.pending = checkpoint
                guard checkpoint == nil || Date().timeIntervalSince(state.saved) > Self.checkpointInterval else { return }
                state.saved = Date()
                state.pending = nil
                self.settings.update { $0.eventCheckpoint = checkpoint }
            }
        }
    }

    /// The index is about to stop matching what's on disk (a rebuild, or files read again):
    /// until it has caught up, the next launch must look through every folder.
    private func forgetCheckpoint() {
        checkpointLock.withLock { $0.pending = nil }
        settings.update { $0.eventCheckpoint = nil }
    }

    /// Checks just these folders (e.g. a folder that was just added).
    func scan(folders: [String]) {
        enqueue { self.scan(folders, everything: false) }
    }

    /// Throws the index away and reads every file again.
    ///
    /// Whatever the indexer is doing is called off first (a big PDF can take minutes), and so
    /// is all the work asked for before: the rebuild looks at every file anyway.
    func rebuild() {
        cancels.bump()
        // Shown at once, before the running job has stopped and the index is emptied.
        DispatchQueue.main.async { self.onProgress?(Progress(done: 0, total: 0)) }
        enqueue {
            self.forgetCheckpoint()
            self.report(Progress(done: 0, total: 0))
            self.write("empty the index") { try self.db.deleteAll() }
            self.changed()
            self.scan(self.roots, everything: true)
        }
    }

    /// A watched folder was removed: forget its files (unless another watched folder contains them).
    func forget(folder: String) {
        enqueue {
            let stillWatched = self.roots.contains { folder == $0 || folder.hasPrefix($0 + "/") }
            if !stillWatched {
                self.write("forget a removed folder") { try self.db.deleteFiles(inside: folder) }
                self.changed()
                // Watched folders *inside* the removed one still need their files.
                let inner = self.roots.filter { $0.hasPrefix(folder + "/") }
                if !inner.isEmpty { self.scan(inner, everything: false) }
            }
        }
    }

    /// Something happened at these paths (from FSEvents, or after a rename/trash in the app).
    /// `rescanFolders`: if a path is a folder, look through everything inside it.
    func update(paths: [String: Bool]) {
        enqueue { self.handle(paths) }
    }

    /// A file was renamed in the app: its entry is moved at once, so it stays in the list (and
    /// selected). Like tags, this doesn't wait for indexing. The paths are then checked as for
    /// any change on disk.
    func renamed(from old: String, to new: String) {
        guard !closed.withLock({ $0 }) else { return }
        tagQueue.async {
            self.write("rename a file") { try self.db.move(from: old, to: new) }
            DispatchQueue.main.async {
                self.onTagsChange?()
                self.update(paths: [old: false, new: false])
            }
        }
    }

    /// The tags of a file were changed in the app: store them without reading the file again.
    /// This doesn't wait for indexing: the indexer queue can be busy with big PDFs for minutes.
    func updateTags(path: String, tags: [String]) {
        updateTags([(path: path, tags: tags)])
    }

    /// The same for many files at once. `done` runs on the main thread once the index has them.
    func updateTags(_ changes: [(path: String, tags: [String])], then done: (@MainActor @Sendable () -> Void)? = nil) {
        guard !closed.withLock({ $0 }) else { return }
        tagQueue.async {
            for change in changes {
                self.write("save tags") { try self.db.updateTags(path: change.path, tags: change.tags) }
            }
            DispatchQueue.main.async {
                self.onTagsChange?()
                done?()
            }
        }
    }

    /// A Finder comment was changed in the app: store it without reading the file again.
    func updateComment(path: String, comment: String) {
        guard !closed.withLock({ $0 }) else { return }
        tagQueue.async {
            self.write("save a comment") { try self.db.updateComments([(path: path, comment: comment)]) }
            DispatchQueue.main.async { self.onTagsChange?() }
        }
    }

    /// PDFs indexed before their pages were separated by form feeds are read once more.
    /// They stay searchable meanwhile: they're only marked as changed, not removed.
    private func markPDFsForPageBreaks() -> Bool {
        guard !settings.current.pdfPageBreaks else { return false }
        guard write("mark PDFs to be read again", { try db.markChanged(withExtension: "pdf") }) else { return false }
        settings.update { $0.pdfPageBreaks = true }
        return true
    }

    /// Reads every file with this extension again (after the app learns to read that kind of file).
    func reread(extension ext: String) {
        enqueue {
            self.forgetCheckpoint()
            self.write("forget .\(ext) files") { try self.db.deleteFiles(withExtension: ext) }
            self.scan(self.roots, everything: true)
        }
    }

    // MARK: - The actual work (runs on `queue`)

    /// Runs `job` on `queue`, unless a rebuild was asked for after it (then it's skipped).
    /// A rebuild asked for while it runs makes `stopping` true; the job then stops at the next
    /// safe point, saving nothing it hasn't finished.
    /// The database is being closed (closed databases don't index): the running job stops at
    /// its next safe point, as for a rebuild, and nothing more is started or reported.
    func close() {
        closed.withLock { $0 = true }
        cancels.bump()
    }

    private func enqueue(_ job: @escaping @Sendable () -> Void) {
        guard !closed.withLock({ $0 }) else { return }
        let ticket = cancels.current
        queue.async {
            guard !self.cancels.isCancelled(ticket) else { return }
            self.ticket = ticket
            job()
        }
    }

    /// Whether the running job has been called off by a rebuild (call on `queue`).
    private var stopping: Bool { cancels.isCancelled(ticket) }

    /// An index made before Finder comments were searched gets a place for them, once
    /// (about a minute for a big index; searching goes on meanwhile).
    private func addCommentColumn() {
        report(Progress(done: 0, total: 0))
        defer { report(nil) }
        write("add Finder comments to the index") { try db.addCommentColumn() }
    }

    /// Files indexed before Trouvé stored "date added" and page counts get them now.
    /// This only reads file details and PDF page counts, not text, so it's quick.
    private func fillInNewColumns() {
        guard let missing = try? db.filesMissingNewColumns(), !missing.isEmpty else { return }
        var updates: [(id: Int64, added: Double, pages: Int)] = []
        for (id, path) in missing {
            if stopping { return }
            autoreleasepool {
                let url = URL(fileURLWithPath: path)
                if FileContents.isOnlineOnly(url) { return }   // another time: this would download it
                let values = try? url.resourceValues(forKeys: Self.resourceKeySet)
                updates.append((id, Self.addedDate(values), Self.pageInfo(url).pages))
            }
            if updates.count == 200 { setAddedAndPages(updates); updates.removeAll() }
        }
        setAddedAndPages(updates)
        changed()
    }

    /// PDFs indexed before Trouvé stored page labels get them now (everything else gets "").
    /// Only the labels are read, not the text, so PDFs don't have to be read again for them.
    private func fillInPageLabels() {
        guard let missing = try? db.filesMissingLabels(), !missing.isEmpty else { return }
        var updates: [(id: Int64, labels: String)] = []
        for (id, path) in missing {
            if stopping { return }
            let url = URL(fileURLWithPath: path)
            if FileContents.isOnlineOnly(url) { continue }   // another time: this would download it
            let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?
                .contentModificationDate?.timeIntervalSince1970 ?? 0
            var labels = ""
            autoreleasepool {
                guarded(url, modified: modified) { labels = Self.pageInfo(url).labels }
            }
            updates.append((id, labels))
            if updates.count == 200 { setLabels(updates); updates.removeAll() }
        }
        setLabels(updates)
    }

    /// Finds the scans among PDFs indexed before Trouvé looked for them (some seconds, once).
    /// Returns whether it also found PDFs whose text was cut off, to be read again.
    private func fillInTextless() -> Bool {
        var found = (done: 0, cutOff: 0)
        write("look for PDFs without text") {
            // The checkpoint goes first: should Trouvé quit partway, the next launch still finds those marked.
            found = try db.fillInTextless(willMark: { forgetCheckpoint() }, shouldStop: { stopping })
        }
        if found.done > 0 { changed() }
        return found.cutOff > 0
    }

    /// Finder's "Date Added". Some files carry a bogus one from the program that copied
    /// them (1970, say), earlier than the file itself was created; for those, and for files
    /// with none, the date the file was created is used.
    private static func addedDate(_ values: URLResourceValues?) -> Double {
        let dates = [values?.addedToDirectoryDate, values?.creationDate].compactMap { $0 }
        return (dates.max() ?? values?.contentModificationDate)?.timeIntervalSince1970 ?? 0
    }

    /// A PDF's number of pages and its printed page labels (0 and "" for anything else).
    /// Doesn't read the text, so it's fast.
    ///
    /// The labels are what the book prints on its pages ("ii", "xviii", "36"), which can differ
    /// from the page's place in the PDF: page 99 may be printed "54". They're stored one per line,
    /// or as "" when every label is just its page number (or the PDF has none), as in most PDFs.
    /// A page without a label gets its number.
    static func pageInfo(_ url: URL) -> (pages: Int, labels: String) {
        guard url.pathExtension.lowercased() == "pdf", let document = PDFDocument(url: url) else { return (0, "") }
        var labels: [String] = []
        var plain = true
        for index in 0..<document.pageCount {
            var label = document.page(at: index)?.label?
                .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespaces) ?? ""
            if label.isEmpty { label = String(index + 1) }
            if label != String(index + 1) { plain = false }
            labels.append(label)
        }
        return (document.pageCount, plain ? "" : labels.joined(separator: "\n"))
    }

    private func scan(_ folders: [String], everything: Bool) {
        report(Progress(done: 0, total: 0))
        defer { report(nil) }
        // Which folders are watched isn't known: that doesn't make every file gone.
        if everything && settings.current.foldersLost { return }

        // 1. What does the index know right now?
        var known: [String: FileStamp] = [:]
        if everything {
            known = (try? db.stamps(inside: nil)) ?? [:]
        } else {
            for folder in folders {
                known.merge((try? db.stamps(inside: folder)) ?? [:]) { first, _ in first }
            }
        }

        // 2. Walk through the folders and collect new or changed files.
        var seen = Set<String>()
        var work: [(URL, URLResourceValues)] = []
        var comments: [(path: String, comment: String)] = []
        for folder in folders {
            // What's in these folders keeps its index entries, seen or not.
            var unreadable: [String] = []
            defer {
                for path in unreadable {
                    seen.formUnion(known.keys.filter { $0.hasPrefix(path + "/") })
                }
            }
            guard Self.canRead(folder) else {
                unreadable.append(folder)
                continue
            }
            let root = URL(fileURLWithPath: folder, isDirectory: true)
            guard let walker = FileManager.default.enumerator(
                at: root,
                includingPropertiesForKeys: Self.resourceKeys,
                options: [.skipsHiddenFiles, .skipsPackageDescendants],
                errorHandler: { url, _ in unreadable.append(url.path); return true }
            ) else {
                unreadable.append(folder)
                continue
            }

            for case let url as URL in walker {
                if stopping { return }   // before anything is forgotten (step 3)
                guard let values = try? url.resourceValues(forKeys: Self.resourceKeySet) else {
                    // It's there, but its details can't be read right now: it isn't gone.
                    seen.insert(url.path)
                    if url.hasDirectoryPath { unreadable.append(url.path) }
                    continue
                }
                switch classify(url, values) {
                case .skipFolder:
                    walker.skipDescendants()
                case .folder, .skip:
                    break
                case .file:
                    let path = url.path
                    seen.insert(path)
                    if needsReading(url, values, stored: known[path], comments: &comments) {
                        work.append((url, values))
                    }
                }
            }
            // The drive was disconnected during the walk: the files it didn't get to aren't gone.
            if !Self.canRead(folder) { unreadable.append(folder) }
        }

        saveComments(comments)

        // 3. Forget files that are gone (deleted, moved away, now excluded).
        let gone = known.keys.filter { !seen.contains($0) }
        // A file moved from one watched folder to another is "gone" here and "new" below:
        // it keeps its date added, so a move doesn't make it recently added.
        let movedAdded = gone.isEmpty ? [:] : db.addedDates(ofPaths: gone)
        if !gone.isEmpty {
            write("forget deleted files") { try db.delete(paths: gone) }
            changed()
        }

        // 4. New files are listed right away, by name, folder and tags, so they can be found
        //    in seconds. Their text follows in step 5. Until then they're saved with a date
        //    that never matches (as an unfinished PDF is), so a quit before step 5 is caught up later.
        let new = work.filter { known[$0.0.path] == nil }
        if !new.isEmpty {
            report(Progress(done: 0, total: 0))
            for start in stride(from: 0, to: new.count, by: 500) {
                save(new[start..<min(start + 500, new.count)].map { url, values in
                    FileRecord(path: url.path,
                               name: url.lastPathComponent,
                               kind: values.localizedTypeDescription ?? "Document",
                               size: Int64(values.fileSize ?? 0),
                               modified: (values.contentModificationDate?.timeIntervalSince1970 ?? 0) - 0.001,
                               added: movedAdded[IndexDatabase.moveKey(name: url.lastPathComponent, size: Int64(values.fileSize ?? 0),
                                                                       modified: values.contentModificationDate?.timeIntervalSince1970 ?? 0)]
                                   ?? Self.addedDate(values),
                               pages: 0,
                               labels: nil,
                               tags: values.tagNames ?? [],
                               content: "",
                               comment: FinderComment.read(url))
                })
            }
            changed()
        }

        if stopping { return }
        // 5. Read the new and changed files.
        index(work)
    }

    private func handle(_ events: [String: Bool]) {
        var files: [(URL, URLResourceValues)] = []
        var removed: [String] = []
        var folders: [String] = []
        var comments: [(path: String, comment: String)] = []

        for (eventPath, rescan) in events {
            guard let root = roots.first(where: { eventPath.hasPrefix($0 + "/") }) else { continue }
            // Changes *inside* a package (like an .rtfd) count as a change to the package.
            let path = packageContaining(eventPath, root: root) ?? eventPath

            // Ignore hidden, skipped and excluded locations.
            let insideParts = path.dropFirst(root.count + 1).split(separator: "/")
            if insideParts.contains(where: { $0.hasPrefix(".") || Self.skippedFolderNames.contains(String($0)) })
                || isExcluded(path) {
                continue
            }

            let url = URL(fileURLWithPath: path)
            // (A file renamed only in its capitals is still found by its old name, but that's gone too.)
            guard FileManager.default.fileExists(atPath: path), !FileName.isRecapitalized(path) else {
                removed.append(path)   // it's gone
                continue
            }
            // There but unreadable right now: leave the index as it is.
            guard let values = try? url.resourceValues(forKeys: Self.resourceKeySet) else { continue }
            switch classify(url, values) {
            case .file:
                if needsReading(url, values, stored: try? db.stamp(for: path), comments: &comments) {
                    files.append((url, values))
                }
            case .folder:
                if rescan { folders.append(path) }
            case .skip, .skipFolder:
                removed.append(path)
            }
        }

        saveComments(comments)
        if !removed.isEmpty {
            // Files look gone, too, when their drive was just disconnected. (Asked only now: a
            // drive that's still there was there when they were looked for.)
            let unreadable = roots.filter { !Self.canRead($0) }
            removed.removeAll { path in unreadable.contains { path.hasPrefix($0 + "/") } }
        }
        if !removed.isEmpty {
            write("forget deleted files") { try db.delete(paths: removed) }
            for path in removed {   // in case it was a folder
                write("forget a deleted folder") { try db.deleteFiles(inside: path) }
            }
            changed()
        }
        if !files.isEmpty {
            index(files)
            report(nil)
        }
        if !folders.isEmpty {
            scan(folders, everything: false)
        }
    }

    /// Reads the files in small batches and saves them, reporting progress as it goes.
    ///
    /// A huge PDF (an encyclopedia, say) can take macOS minutes to read, and would hold up
    /// every file behind it. So on the first pass a PDF gets `firstPassSeconds`; if it isn't
    /// finished by then, the pages read so far are saved (so they're searchable right away)
    /// and the PDF is set aside. Once every other file is done, the set-aside PDFs are read
    /// again in full, every page, with no time limit.
    ///
    /// An unfinished PDF is saved with a date that's off by a millisecond, so it never
    /// looks up to date: if Trouvé quits before the full read, it's read again next time.
    private func index(_ work: [(URL, URLResourceValues)]) {
        guard !work.isEmpty else { return }
        let total = work.count
        report(Progress(done: 0, total: total))
        var batch: [FileRecord] = []
        var setAside: [(URL, URLResourceValues)] = []
        var done = 0
        var lastReport = Date.distantPast
        let take: (FileRecord, Bool, (URL, URLResourceValues)) -> Void = { record, complete, item in
            // Called off: what's read is dropped (a PDF may have been stopped part way).
            guard !self.stopping else { return }
            batch.append(record)
            if !complete { setAside.append(item) }
            done += 1
            // The count is shown at most `progressInterval` times a second (and always at the
            // end), so a fast run doesn't redraw the status bar for every file.
            // The index is saved every 20 files.
            let now = Date()
            if done == total || now.timeIntervalSince(lastReport) >= Self.progressInterval {
                lastReport = now
                self.report(Progress(done: done, total: total, largeLeft: setAside.count))
            }
            if batch.count == 20 || done == total {
                self.save(batch)
                batch.removeAll()
                self.changed()
            }
        }
        // Files under suspicion of crashing Trouvé are read one at a time; the rest in parallel.
        let suspected = work.filter { suspects.contains(guardKey($0.0, $0.1)) }
        let rest = work.filter { !suspects.contains(guardKey($0.0, $0.1)) }
        read(suspected, workers: 1, firstPass: true, take)
        read(rest, workers: Self.workerCount, firstPass: true, take)
        guard !stopping else { return }

        // Second pass: the large PDFs, every page.
        var left = setAside.count
        read(setAside, workers: Self.workerCount, firstPass: false) { record, complete, _ in
            // Only a whole PDF is saved: one stopped part way by a rebuild is dropped.
            guard complete, !self.stopping else { return }
            report(Progress(done: total, total: total, largeLeft: left))
            self.save([record])
            left -= 1
            self.changed()
        }
        if !suspected.isEmpty, !stopping {   // read without crashing: no longer suspects
            suspects.subtract(suspected.map { guardKey($0.0, $0.1) })
            let suspectList = suspects.sorted()
            settings.update { $0.filesSuspected = suspectList }
        }
    }

    /// How many files are read at once: one per performance core, at most 4.
    private static let workerCount: Int = {
        var cores: Int32 = 0
        var size = MemoryLayout<Int32>.size
        if sysctlbyname("hw.perflevel0.physicalcpu", &cores, &size, nil, 0) != 0 || cores <= 0 {
            cores = Int32(max(1, ProcessInfo.processInfo.activeProcessorCount / 2))
        }
        return max(1, min(4, Int(cores)))
    }()

    /// Plugged in: indexing runs at normal priority, on the fast cores. On battery it runs
    /// as background work, which macOS keeps on the power-saving cores.
    private static func readingPriority() -> DispatchQoS.QoSClass {
        let source = IOPSGetProvidingPowerSourceType(nil)?.takeRetainedValue() as String?
        return source == kIOPMACPowerKey ? .userInitiated : .utility
    }

    /// Reads `items` with up to `workers` files at a time. `take` is called on the indexer
    /// queue for each file as it's done (in no particular order), so saving stays one at a time.
    /// A rebuild stops it: no new file is started, a PDF being read stops at its next page
    /// (and comes back unfinished), and this returns once every file being read is let go.
    private func read(_ items: [(URL, URLResourceValues)], workers: Int, firstPass: Bool,
                      _ take: (FileRecord, Bool, (URL, URLResourceValues)) -> Void) {
        let cancels = cancels, ticket = ticket
        let shouldStop: @Sendable () -> Bool = { cancels.isCancelled(ticket) }
        ParallelWork.run(count: items.count, workers: workers, qos: Self.readingPriority(),
                         shouldStop: shouldStop,
                         work: { index in
                             let (url, values) = items[index]
                             return autoreleasepool {
                                 self.record(for: url, values,
                                             deadline: firstPass ? Date().addingTimeInterval(Self.firstPassSeconds) : nil,
                                             shouldStop: shouldStop)
                             }
                         },
                         take: { result, index in take(result.0, result.complete, items[index]) })
    }

    private func record(for url: URL, _ values: URLResourceValues, deadline: Date?,
                        shouldStop: () -> Bool) -> (FileRecord, complete: Bool) {
        let size = Int64(values.fileSize ?? 0)
        let ext = url.pathExtension.lowercased()
        let readable = values.isRegularFile == true || ext == "rtfd" || ext == "epub"   // these two can be folders
        let alwaysRead = ext == "pdf" || ext == "epub"
        var modified = values.contentModificationDate?.timeIntervalSince1970 ?? 0
        var content = ""
        var complete = true
        var pages = 0
        var labels = ""
        // Only a file with text to read can be "unread": a picture is listed by name anyway.
        let hasContent = readable && (alwaysRead || size <= Self.maxContentBytes) && TextExtractor.reads(ext)
        var unread = hasContent && FileContents.isOnlineOnly(url) ? UnreadReason.onlineOnly : nil
        if hasContent && unread == nil {
            guarded(url, modified: modified) {
                unread = FileContents.unreadReason(for: url)
                guard unread == nil else { return }
                (content, complete) = TextExtractor.text(for: url, deadline: deadline, shouldStop: shouldStop)
                if !shouldStop() { (pages, labels) = Self.pageInfo(url) }   // called off: dropped anyway
            }
        }
        if !complete { modified -= 0.001 }   // never matches the file's stamp: see `index`
        var record = FileRecord(path: url.path,
                                name: url.lastPathComponent,
                                kind: values.localizedTypeDescription ?? "Document",
                                size: size,
                                modified: modified,
                                added: Self.addedDate(values),
                                pages: pages,
                                labels: labels,
                                tags: values.tagNames ?? [],
                                content: content,
                                comment: FinderComment.read(url))
        record.unread = unread   // it keeps the text it had: see IndexDatabase.save
        return (record, complete)
    }

    // MARK: - Files that crash or freeze Trouvé

    /// Runs `read` (which opens the file) unless this version of the file crashed or froze
    /// Trouvé before. While `read` runs, the file is noted in "reading-now.txt"; if Trouvé
    /// never gets to remove that note, the file is listed by name only from the next launch on,
    /// instead of crashing Trouvé at every launch. It's tried again once the file changes.
    ///
    /// Several files can be read at once; the note then lists all of them (see `suspects`).
    private func guarded(_ url: URL, modified: Double, _ read: () -> Void) {
        let key = url.path + "\n" + String(modified)
        guard !notRead.contains(key) else { return }
        readingLock.lock()
        reading[key] = Date()
        writeReadingNote()
        readingLock.unlock()
        defer {
            readingLock.lock()
            reading[key] = nil
            writeReadingNote()
            readingLock.unlock()
        }
        read()
    }

    /// The key `guarded` uses for a file (its path and date).
    private func guardKey(_ url: URL, _ values: URLResourceValues) -> String {
        url.path + "\n" + String(values.contentModificationDate?.timeIntervalSince1970 ?? 0)
    }

    /// Writes "reading-now.txt" with every file being read (call with `readingLock` held).
    private func writeReadingNote() {
        if reading.isEmpty {
            try? FileManager.default.removeItem(at: readingNowURL)
        } else {
            try? reading.keys.joined(separator: Self.entrySeparator)
                .write(to: readingNowURL, atomically: true, encoding: .utf8)
        }
    }

    /// Quitting normally in the middle of reading a file isn't the file's fault, so the note
    /// is removed. Unless the file has been read for over half an hour: then it's probably stuck.
    private func quitting() {
        // The last checkpoint that waited to be saved.
        checkpointLock.withLock { state in
            if let pending = state.pending { settings.update { $0.eventCheckpoint = pending } }
            state.pending = nil
        }
        readingLock.lock()
        defer { readingLock.unlock() }
        // Keep only the files that look stuck; the others were simply interrupted.
        reading = reading.filter { Date().timeIntervalSince($0.value) > 30 * 60 }
        writeReadingNote()
    }

    // MARK: - Helpers

    private enum Classification { case file, folder, skipFolder, skip }

    /// Decides what to do with one item found on disk.
    private func classify(_ url: URL, _ values: URLResourceValues) -> Classification {
        let isFolder = values.isDirectory == true && values.isPackage != true
        let name = url.lastPathComponent
        if values.isSymbolicLink == true || values.isHidden == true || name.hasPrefix(".") {
            return isFolder ? .skipFolder : .skip
        }
        if isFolder {
            if Self.skippedFolderNames.contains(name) || isExcluded(url.path) { return .skipFolder }
            return .folder
        }
        if values.isPackage == true && url.pathExtension.lowercased() == "app" { return .skip }   // applications
        if name == "Icon\r" { return .skip }   // custom folder icon file
        return .file
    }

    /// Whether a folder is there and may be read. If not (its drive is unplugged or locked, or
    /// macOS hasn't given permission yet), that says nothing about the files in it.
    private static func canRead(_ folder: String) -> Bool {
        (try? FileManager.default.contentsOfDirectory(atPath: folder)) != nil
    }

    private func isExcluded(_ path: String) -> Bool {
        excluded.contains { path == $0 || path.hasPrefix($0 + "/") }
    }

    private func stamp(_ url: URL, _ values: URLResourceValues) -> FileStamp {
        FileStamp(modified: values.contentModificationDate?.timeIntervalSince1970 ?? 0,
                  size: Int64(values.fileSize ?? 0),
                  tags: (values.tagNames ?? []).joined(separator: "\n"),
                  comment: FinderComment.read(url))
    }

    /// Whether a file is new or changed and must be read. A file whose Finder comment is
    /// all that changed isn't read again: its new comment is added to `comments` instead.
    private func needsReading(_ url: URL, _ values: URLResourceValues, stored: FileStamp?,
                              comments: inout [(path: String, comment: String)]) -> Bool {
        let current = stamp(url, values)
        guard let stored, stored != current else { return stored == nil }
        if current.differsOnlyInComment(from: stored) {
            comments.append((path: url.path, comment: current.comment))
            return false
        }
        return true
    }

    private func saveComments(_ comments: [(path: String, comment: String)]) {
        guard !comments.isEmpty else { return }
        write("save comments") { try db.updateComments(comments) }
        changed()
    }

    /// If `path` is inside a package (a folder that looks like one file), returns the package's path.
    private func packageContaining(_ path: String, root: String) -> String? {
        var url = URL(fileURLWithPath: path).deletingLastPathComponent()
        var package: String?
        while url.path.count > root.count {
            if (try? url.resourceValues(forKeys: [.isPackageKey]))?.isPackage == true {
                package = url.path   // keep going: we want the outermost package
            }
            url = url.deletingLastPathComponent()
        }
        return package
    }

    // MARK: - Writing to the index

    /// Runs one write to the index. If it fails, the reason is logged and passed on to `onError`
    /// (not more often than every `problemInterval` seconds). Returns whether it worked.
    @discardableResult
    private func write(_ what: String, _ body: () throws -> Void) -> Bool {
        do {
            try body()
            return true
        } catch {
            let reason = error.localizedDescription
            Self.log.error("Couldn't \(what, privacy: .public): \(reason, privacy: .public)")
            problemLock.lock()
            let now = Date()
            let due = now.timeIntervalSince(lastProblemReport) >= Self.problemInterval
            if due { lastProblemReport = now }
            problemReported = true
            problemLock.unlock()
            if due { DispatchQueue.main.async { self.onError?(reason) } }
            return false
        }
    }

    /// Saves a batch of files; once one saves after a failure, `onWritesRecovered` is called.
    private func save(_ records: [FileRecord]) {
        guard !records.isEmpty, write("save \(records.count) files", { try db.save(records) }) else { return }
        problemLock.lock()
        let recovered = problemReported
        problemReported = false
        problemLock.unlock()
        if recovered { DispatchQueue.main.async { self.onWritesRecovered?() } }
    }

    private func setAddedAndPages(_ updates: [(id: Int64, added: Double, pages: Int)]) {
        guard !updates.isEmpty else { return }
        write("save dates added and page counts") { try db.setAddedAndPages(updates) }
    }

    private func setLabels(_ updates: [(id: Int64, labels: String)]) {
        guard !updates.isEmpty else { return }
        write("save page labels") { try db.setLabels(updates) }
    }

    /// Passes progress on to the window. A job called off by a rebuild reports nothing more,
    /// so the rebuild's "Looking for changes…" isn't overwritten or cleared.
    private func report(_ progress: Progress?) {
        guard !stopping else { return }
        DispatchQueue.main.async { self.onProgress?(progress) }
    }

    private func changed() {
        DispatchQueue.main.async { self.onChange?() }
    }
}
