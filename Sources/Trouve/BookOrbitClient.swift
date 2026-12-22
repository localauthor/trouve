import CryptoKit
import Foundation
import TrouveCore
import Security

// BookOrbit (a self-hosted ebook server) seen through its REST API, with an API key.
// Trouvé reads the lists in your BookOrbit sidebar and their books (title, authors, cover).
// It downloads a book only to hand it to Readest, and changes only the collections you link
// to shelves.
//
// API facts this relies on (BookOrbit's own source and docs/API_KEYS.md):
// - A key goes in `X-Api-Key` on any /api/v1 route. A read-only key may use GET routes and
//   the few POST "query" routes marked read-safe (the book queries used here).
// - GET /libraries, /smart-scopes, /collections list them; books come from
//   POST /libraries/:id/books, /smart-scopes/:id/books/query and /collections/:id/books/query,
//   each taking {"pagination":{"page","size"}} and answering {items,total,page,size}.
//   (GET /smart-scopes/:id/books needs the phone apps' attestation, so keys can't use it.)
// - Book lists leave out each file's fingerprint; GET /books/:id has it (`fileHash`).

/// One list in BookOrbit's sidebar.
struct BookOrbitList: Identifiable, Hashable, Sendable {
    enum Kind: String, CaseIterable, Sendable {
        case library, smartScope, collection

        var title: String {
            switch self {
            case .library: return "Libraries"
            case .smartScope: return "Smart Scopes"
            case .collection: return "Collections"
            }
        }

        var systemImage: String {
            switch self {
            case .library: return "books.vertical"
            case .smartScope: return "sparkles.rectangle.stack"
            case .collection: return "rectangle.stack"
            }
        }
    }

    struct ID: Hashable, Sendable {
        let kind: Kind
        let number: Int
    }

    let id: ID
    let name: String
    let bookCount: Int?
    let displayOrder: Int
}

/// A book in a list: enough for a cover, its name, and opening it.
struct BookOrbitBook: Identifiable, Hashable, Sendable {
    struct File: Hashable, Sendable {
        let id: Int
        let format: String?
        let role: String
    }

    let id: Int
    let title: String
    let authors: [String]
    let hasCover: Bool
    let files: [File]
    /// The library it's in (so books from libraries you left out can be hidden everywhere).
    let libraryID: Int?
    /// When it was added to BookOrbit, and last changed there (distantPast if unknown, so sorting works).
    let added: Date
    let modified: Date

    var formatName: String { readingFile?.format?.uppercased() ?? "" }

    /// Formats Readest opens as ebooks (as BookOrbit names them).
    static let ebookFormats: Set<String> = ["epub", "pdf", "mobi", "azw3", "azw", "cbz", "fb2", "txt"]

    /// The file to read: the primary file if it's an ebook, else the first ebook file.
    var readingFile: File? {
        let ebooks = files.filter { Self.ebookFormats.contains(($0.format ?? "").lowercased()) }
        return ebooks.first { $0.role == "primary" } ?? ebooks.first
    }

    var authorLine: String { authors.joined(separator: ", ") }
}

enum BookOrbitError: LocalizedError {
    case notSetUp
    case badServer
    case refused(Int)
    case unexpected(String)

    var errorDescription: String? {
        switch self {
        case .notSetUp: return "Add your BookOrbit server and API key in Settings ▸ BookOrbit."
        case .badServer: return "The server address isn't a web address (it should look like http://books.local:6060)."
        case .refused(401): return "BookOrbit didn't accept the API key (it may be revoked or expired)."
        case .refused(403): return "The API key isn't allowed to do this."
        case .refused(let status): return "BookOrbit answered with error \(status)."
        case .unexpected(let what): return "BookOrbit sent something unexpected (\(what))."
        }
    }
}

/// Talks to one BookOrbit server. Safe to use from any thread.
struct BookOrbitClient: Sendable {
    let server: URL
    let apiKey: String

    /// The server's address with nothing after the host and port (http://host:port).
    init(server: String, apiKey: String) throws {
        let trimmed = server.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !apiKey.isEmpty else { throw BookOrbitError.notSetUp }
        guard var parts = URLComponents(string: trimmed.contains("://") ? trimmed : "http://" + trimmed),
              let scheme = parts.scheme?.lowercased(), scheme == "http" || scheme == "https",
              parts.host?.isEmpty == false else { throw BookOrbitError.badServer }
        // Pasted from the browser? Keep the address up to the port; BookOrbit's API is at /api/v1.
        parts.path = ""
        parts.query = nil
        parts.fragment = nil
        guard let url = parts.url else { throw BookOrbitError.badServer }
        self.server = url
        self.apiKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: Lists

    func lists() async throws -> [BookOrbitList] {
        async let libraries = lists(.library, path: "libraries")
        async let scopes = lists(.smartScope, path: "smart-scopes")
        async let collections = lists(.collection, path: "collections")
        return try await libraries + scopes + collections
    }

    private func lists(_ kind: BookOrbitList.Kind, path: String) async throws -> [BookOrbitList] {
        let json = try await request(path)
        // A bare array; some servers wrap it (as Readest also allows).
        let rows = (json as? [Any]) ?? ((json as? [String: Any])?["items"] as? [Any]) ?? []
        return rows.compactMap { row -> BookOrbitList? in
            guard let row = row as? [String: Any], let id = row["id"] as? Int,
                  let name = row["name"] as? String else { return nil }
            return BookOrbitList(id: .init(kind: kind, number: id), name: name,
                                 bookCount: row["bookCount"] as? Int,
                                 displayOrder: row["displayOrder"] as? Int ?? 0)
        }
        .sorted { ($0.displayOrder, $0.name.localizedLowercase) < ($1.displayOrder, $1.name.localizedLowercase) }
    }

    // MARK: Books

    /// Every book in a list (fetched 200 at a time).
    func books(in list: BookOrbitList.ID) async throws -> [BookOrbitBook] {
        let path: String
        switch list.kind {
        case .library: path = "libraries/\(list.number)/books"
        case .smartScope: path = "smart-scopes/\(list.number)/books/query"
        case .collection: path = "collections/\(list.number)/books/query"
        }
        var books: [BookOrbitBook] = []
        var seen = Set<Int>()
        let size = 200
        for page in 0..<200 {   // 40,000 books at most
            let body = try JSONSerialization.data(withJSONObject: ["pagination": ["page": page, "size": size]])
            guard let json = try await request(path, body: body) as? [String: Any],
                  let items = json["items"] as? [[String: Any]] else {
                throw BookOrbitError.unexpected("no book list")
            }
            let before = seen.count
            for item in items {
                guard let book = Self.book(from: item), seen.insert(book.id).inserted else { continue }
                books.append(book)
            }
            let total = json["total"] as? Int
            if items.count < size || seen.count == before || (total.map { seen.count >= $0 } ?? false) { break }
        }
        return books
    }

    private static func date(_ value: Any?) -> Date {
        guard let text = value as? String else { return .distantPast }
        let withFraction = ISO8601DateFormatter()
        withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return withFraction.date(from: text) ?? ISO8601DateFormatter().date(from: text) ?? .distantPast
    }

    private static func book(from row: [String: Any]) -> BookOrbitBook? {
        guard let id = row["id"] as? Int else { return nil }
        let files = (row["files"] as? [[String: Any]] ?? []).compactMap { file -> BookOrbitBook.File? in
            guard let fileID = file["id"] as? Int else { return nil }
            return .init(id: fileID, format: file["format"] as? String, role: file["role"] as? String ?? "")
        }
        let title = (row["title"] as? String)?.trimmingCharacters(in: .whitespaces)
        return BookOrbitBook(id: id, title: title?.isEmpty == false ? title! : "Untitled",
                             authors: row["authors"] as? [String] ?? [],
                             hasCover: row["hasCover"] as? Bool ?? true, files: files,
                             libraryID: row["libraryId"] as? Int,
                             added: date(row["addedAt"]), modified: date(row["updatedAt"]))
    }

    /// The cover's small version (JPEG or similar), or nil if the book has none.
    func thumbnail(of bookID: Int) async throws -> Data? {
        let (data, response) = try await send(url("books/\(bookID)/thumbnail"), body: nil, accept: "image/*")
        if response.statusCode == 404 { return nil }
        try check(response)
        return data
    }

    /// The book's file to read as BookOrbit has it now, and its fingerprint. That's `file`, unless
    /// BookOrbit has replaced it since Trouvé last fetched the book.
    ///
    /// The fingerprint is what Readest knows a book file by: KOReader's "partial MD5" of the file,
    /// which BookOrbit stores as `fileHash`. Without one, Readest's own name for a book it synced
    /// from BookOrbit (md5 of "bookorbit:ebook:<book>:<file>").
    func currentFile(bookID: Int, file: BookOrbitBook.File) async throws -> (file: BookOrbitBook.File, hash: String) {
        let detail = try await request("books/\(bookID)") as? [String: Any] ?? [:]
        let current = Self.book(from: detail)
        let known = current?.files.contains { $0.id == file.id } ?? false
        let file = known ? file : current?.readingFile ?? file
        let files = detail["files"] as? [[String: Any]] ?? []
        if let hash = files.first(where: { $0["id"] as? Int == file.id })?["fileHash"] as? String,
           !hash.isEmpty {
            return (file, hash.lowercased())
        }
        let source = "bookorbit:ebook:\(bookID):\(file.id)"
        return (file, Insecure.MD5.hash(data: Data(source.utf8)).map { String(format: "%02x", $0) }.joined())
    }

    /// Downloads the file into `folder` (named as BookOrbit names it) and returns where it is.
    /// Streamed to disk, not held in memory; `progress` gets (bytes so far, total bytes or 0).
    /// Needs a key that may download.
    func download(fileID: Int, into folder: URL, progress: @escaping @Sendable (Int64, Int64) -> Void) async throws -> URL {
        var request = URLRequest(url: url("books/files/\(fileID)/download"), timeoutInterval: 120)
        request.setValue(apiKey, forHTTPHeaderField: "X-Api-Key")
        let watcher = Watcher()
        return try await withCheckedThrowingContinuation { continuation in
            let task = Self.session.downloadTask(with: request) { temporary, response, error in
                watcher.observation = nil
                do {
                    if let error { throw error }
                    guard let temporary, let http = response as? HTTPURLResponse else {
                        throw BookOrbitError.unexpected("no HTTP answer")
                    }
                    guard (200..<300).contains(http.statusCode) else { throw BookOrbitError.refused(http.statusCode) }
                    // The server's filename is untrusted: keep only its last component.
                    var name = http.suggestedFilename.map { ($0 as NSString).lastPathComponent } ?? ""
                    if name.isEmpty || name.hasPrefix(".") { name = "book-\(fileID)" }
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    let target = folder.appending(path: name)
                    try? FileManager.default.removeItem(at: target)
                    try FileManager.default.moveItem(at: temporary, to: target)
                    continuation.resume(returning: target)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
            // Bytes, from the task itself (its `progress` object counts in steps, not bytes).
            // Reported only when the whole percent changes (or per MB if the size is unknown), not per chunk.
            watcher.observation = task.observe(\.countOfBytesReceived) { task, _ in
                let done = task.countOfBytesReceived, total = max(task.countOfBytesExpectedToReceive, 0)
                let step = Int(total > 0 ? done * 100 / total : done / 1_000_000)
                if watcher.advance(to: step) { progress(done, total) }
            }
            task.resume()
        }
    }

    /// Keeps a download's progress observation alive until the download ends, and the last
    /// step reported. Locked: KVO and the completion handler run on URLSession's queue.
    private final class Watcher: @unchecked Sendable {
        private let lock = NSLock()
        private var _observation: NSKeyValueObservation?
        private var lastStep = -1

        var observation: NSKeyValueObservation? {
            get { lock.withLock { _observation } }
            set { lock.withLock { _observation = newValue } }
        }

        /// True if `step` differs from the last one (and remembers it).
        func advance(to step: Int) -> Bool {
            lock.withLock {
                defer { lastStep = step }
                return lastStep != step
            }
        }
    }

    // MARK: Web pages (opened in the browser, where you're signed in to BookOrbit)

    func bookPage(bookID: Int) -> URL {
        server.appending(path: "book/\(bookID)")
    }

    // MARK: Requests

    private func url(_ path: String) -> URL {
        server.appending(path: "api/v1/" + path)
    }

    /// GET (or POST with a JSON body) and parse the JSON answer.
    private func request(_ path: String, body: Data? = nil) async throws -> Any {
        let (data, response) = try await send(url(path), body: body, accept: "application/json")
        try check(response)
        do {
            return try JSONSerialization.jsonObject(with: data)
        } catch {
            throw BookOrbitError.unexpected("not JSON from \(path)")
        }
    }

    /// Adds books to a collection, or takes them out (needs a "Read and write" key).
    func collection(_ id: Int, books ids: [Int], add: Bool) async throws {
        guard !ids.isEmpty else { return }
        let body = try JSONSerialization.data(withJSONObject: ["bookIds": ids])
        let (_, response) = try await send(url("collections/\(id)/books"), body: body, accept: "application/json",
                                           method: add ? "POST" : "DELETE")
        try check(response)
    }

    private func send(_ url: URL, body: Data?, accept: String, method: String = "POST") async throws -> (Data, HTTPURLResponse) {
        var request = URLRequest(url: url, timeoutInterval: 30)
        request.setValue(apiKey, forHTTPHeaderField: "X-Api-Key")
        request.setValue(accept, forHTTPHeaderField: "Accept")
        if let body {
            request.httpMethod = method
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, response) = try await Self.session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw BookOrbitError.unexpected("no HTTP answer") }
        return (data, http)
    }

    /// Not the shared session: nothing from BookOrbit (the API key goes with every request) is
    /// cached on disk, and a redirect to another host doesn't carry the key along.
    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCache = nil
        return URLSession(configuration: configuration, delegate: KeyKeeper(), delegateQueue: nil)
    }()

    private final class KeyKeeper: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            var next = request
            let from = task.originalRequest?.url
            if next.url?.host != from?.host || next.url?.port != from?.port || next.url?.scheme != from?.scheme {
                next.setValue(nil, forHTTPHeaderField: "X-Api-Key")
            }
            completionHandler(next)
        }
    }

    private func check(_ response: HTTPURLResponse) throws {
        guard (200..<300).contains(response.statusCode) else { throw BookOrbitError.refused(response.statusCode) }
    }
}

// MARK: - The API key, kept in the login keychain

enum BookOrbitKeychain {
    private static let service = "local.trouve.app.bookorbit"
    /// Where the key was kept when the app was called Trouver. Read once, never changed.
    private static let oldService = "\(RenameMigration.oldBundleID).bookorbit"
    private static let account = "api-key"

    private static func query(_ service: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    private static func secret(_ service: String) -> RenameMigration.Secret {
        var item: CFTypeRef?
        var search = query(service)
        search[kSecReturnData as String] = true
        search[kSecMatchLimit as String] = kSecMatchLimitOne
        let status = SecItemCopyMatching(search as CFDictionary, &item)
        if status == errSecItemNotFound { return .missing }
        guard status == errSecSuccess, let data = item as? Data else { return .unreadable }
        return .found(String(decoding: data, as: UTF8.self))
    }

    static func read() -> String {
        RenameMigration.secret(current: { secret(service) }, old: { secret(oldService) }, save: save)
    }

    /// Saves the key (an empty one removes it). An existing item is updated in place, so a
    /// failed save leaves the old key where it was instead of having deleted it first.
    @discardableResult
    static func save(_ key: String) -> Bool {
        let saved: Bool
        if key.isEmpty {
            let status = SecItemDelete(query(service) as CFDictionary)
            saved = status == errSecSuccess || status == errSecItemNotFound
        } else {
            let data = [kSecValueData as String: Data(key.utf8)]
            let status = SecItemUpdate(query(service) as CFDictionary, data as CFDictionary)
            if status == errSecItemNotFound {
                saved = SecItemAdd(query(service).merging(data) { $1 } as CFDictionary, nil) == errSecSuccess
            } else {
                saved = status == errSecSuccess
            }
        }
        // A key saved or removed here is the one that counts from now on, not Trouver's.
        if saved { UserDefaults.standard.set(true, forKey: RenameMigration.secretSettledKey) }
        return saved
    }
}
