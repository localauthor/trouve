import CoreServices
import Foundation
import os

/// Uses macOS "FSEvents" to hear about file changes in the watched folders,
/// so only changed files have to be indexed again.
///
/// macOS keeps a numbered history of file changes, so the watcher can also start from a past
/// point and be told everything that changed since then: that's how a launch catches up on the
/// changes made while Trouvé was closed, without walking every folder (see `EventCheckpoint`).
///
/// `watch` and `stop` are called on the main thread; FSEvents calls back on `queue`.
/// `onChange` is set once, before the first `watch`, and only read after that, hence
/// `@unchecked Sendable`.
final class FolderWatcher: @unchecked Sendable {
    /// What one batch of FSEvents says changed.
    struct Changes: Sendable {
        /// The changed paths. The Bool says whether a changed *folder* should be looked
        /// through completely.
        var paths: [String: Bool] = [:]
        /// macOS lost track (its history was cut short, or a watched folder itself was moved
        /// or replaced): only looking through every watched folder is sure to catch up.
        var lostTrack = false
        /// A watched folder itself (or one above it) was moved, renamed, deleted or replaced.
        var watchedFolderMoved = false
        /// The batch's place in macOS's history: its newest change.
        var newest: FSEventStreamEventId = 0
    }

    /// Called (on a background queue) with what changed. When it returns, the batch's place in
    /// macOS's history is what `lastEventID` gives.
    var onChange: (@Sendable (Changes) -> Void)?

    private var stream: FSEventStreamRef?
    private let queue = DispatchQueue(label: "Trouve.watcher")
    /// The newest change handed to `onChange` (or where watching started): watching again
    /// starts from here, so nothing is missed in between.
    private let lastDelivered = OSAllocatedUnfairLock<FSEventStreamEventId?>(initialState: nil)
    /// The folders being watched, for `queue` to read.
    private let watched = OSAllocatedUnfairLock<[String]>(initialState: [])

    /// Where in macOS's history the changes handed to `onChange` so far end. Every change up
    /// to here was handed over before this returns.
    var lastEventID: FSEventStreamEventId? { lastDelivered.withLock { $0 } }

    /// Makes the next `watch` start from this point in the history, so the changes since then
    /// are handed to `onChange` first (call before the first `watch`).
    func resume(from eventID: FSEventStreamEventId) {
        lastDelivered.withLock { $0 = eventID }
    }

    /// Starts watching these folders (replacing whatever was watched before), from where the
    /// last watch left off, or from now.
    func watch(_ folders: [String]) {
        // Already watching: hand over what's waiting, then go on from here. (Going on from
        // the last change handed over could replay a long stretch of a newly added folder's
        // history.)
        if let stream {
            let now = FSEventsGetCurrentEventId()
            FSEventStreamFlushSync(stream)
            lastDelivered.withLock { $0 = max($0 ?? 0, now) }
        }
        stop()
        watched.withLock { $0 = folders }
        guard !folders.isEmpty else { return }

        // Start from an event number rather than "since now", so nothing that happens between
        // reading it and starting the stream slips through.
        let since = lastDelivered.withLock { last in
            let since = last ?? FSEventsGetCurrentEventId()
            last = since
            return since
        }
        var context = FSEventStreamContext(version: 0,
                                           info: Unmanaged.passUnretained(self).toOpaque(),
                                           retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, count, paths, flags, ids in
            guard let info else { return }
            let watcher = Unmanaged<FolderWatcher>.fromOpaque(info).takeUnretainedValue()
            watcher.deliver(count: count, paths: paths, flags: flags, ids: ids)
        }

        // WatchRoot: also say when a watched folder itself is moved or renamed.
        let createFlags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagFileEvents
                                                   | kFSEventStreamCreateFlagWatchRoot)
        guard let newStream = FSEventStreamCreate(kCFAllocatorDefault, callback, &context,
                                                  folders as CFArray,
                                                  since,
                                                  1.0,   // collect changes for one second before reporting
                                                  createFlags) else { return }
        FSEventStreamSetDispatchQueue(newStream, queue)
        FSEventStreamStart(newStream)
        stream = newStream
    }

    func stop() {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        self.stream = nil
    }

    deinit { stop() }

    /// Runs on `queue`, for each batch FSEvents reports.
    private func deliver(count: Int, paths: UnsafeMutableRawPointer,
                         flags: UnsafePointer<FSEventStreamEventFlags>, ids: UnsafePointer<FSEventStreamEventId>) {
        let changedPaths = unsafeBitCast(paths, to: NSArray.self) as? [String] ?? []
        var changes = Changes()
        for index in 0..<min(count, changedPaths.count) {
            let flag = Int(flags[index])
            changes.newest = max(changes.newest, ids[index])
            // "That's all the history": a marker, not a change.
            if flag & kFSEventStreamEventFlagHistoryDone != 0 { continue }
            if flag & kFSEventStreamEventFlagEventIdsWrapped != 0 { changes.lostTrack = true }
            if flag & kFSEventStreamEventFlagRootChanged != 0 {
                changes.lostTrack = true
                changes.watchedFolderMoved = true
            }
            // A folder was created/renamed, or macOS says "too much happened, look again".
            let mustScan = flag & kFSEventStreamEventFlagMustScanSubDirs != 0
            let rescan = mustScan
                || flag & kFSEventStreamEventFlagItemCreated != 0
                || flag & kFSEventStreamEventFlagItemRenamed != 0
            let path = changedPaths[index]
            // "Look through everything" about a watched folder itself, or above it.
            if mustScan, isAtOrAboveWatchedFolder(path) { changes.lostTrack = true }
            changes.paths[path, default: false] = changes.paths[path, default: false] || rescan
        }
        onChange?(changes)
        // Only now: everything up to `newest` has been handed over.
        let newest = changes.newest
        if newest > 0 { lastDelivered.withLock { $0 = max($0 ?? 0, newest) } }
    }

    private func isAtOrAboveWatchedFolder(_ path: String) -> Bool {
        let trimmed = path.hasSuffix("/") && path.count > 1 ? String(path.dropLast()) : path
        return watched.withLock { folders in
            folders.contains { $0 == trimmed || trimmed == "/" || $0.hasPrefix(trimmed + "/") }
        }
    }
}

/// Where the index stood in macOS's history of file changes the last time it had caught up
/// with everything: on the next launch, only the changes since then are looked at.
///
/// It's only trusted while the watched and excluded folders are the same, and each watched
/// folder's disk still has the same history (macOS starts a new one when it's erased, or when
/// the history was lost). Otherwise the launch looks through every folder, as before.
struct EventCheckpoint: Codable, Equatable, Sendable {
    var eventID: UInt64
    var watchedFolders: [String]
    var excludedFolders: [String]
    /// The FSEvents history of each watched folder's disk, in `watchedFolders` order.
    var histories: [String]

    /// Where things stand now, or nil if some watched folder's disk keeps no history macOS can
    /// replay (a network drive, say, or one that isn't plugged in).
    static func current(eventID: UInt64, watched: [String], excluded: [String]) -> EventCheckpoint? {
        var histories: [String] = []
        for folder in watched {
            guard let history = history(of: folder) else { return nil }
            histories.append(history)
        }
        return EventCheckpoint(eventID: eventID, watchedFolders: watched, excludedFolders: excluded, histories: histories)
    }

    /// Whether replaying the history from here catches up on everything for these folders.
    func isUsable(watched: [String], excluded: [String]) -> Bool {
        guard Set(watched) == Set(watchedFolders), Set(excluded) == Set(excludedFolders) else { return false }
        for (folder, history) in zip(watchedFolders, histories) where Self.history(of: folder) != history {
            return false
        }
        return true
    }

    /// The identity of the FSEvents history of the disk `folder` is on.
    private static func history(of folder: String) -> String? {
        var info = stat()
        guard stat(folder, &info) == 0,
              let uuid = FSEventsCopyUUIDForDevice(info.st_dev) else { return nil }
        return CFUUIDCreateString(nil, uuid) as String?
    }
}
