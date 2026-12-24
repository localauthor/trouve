import Foundation
import SQLite3

/// A small, plain wrapper around one SQLite connection.
/// A lock makes sure only one thread talks to the connection at a time.
public final class SQLiteConnection {
    public struct Failure: LocalizedError {
        public let message: String
        /// SQLite's primary result code (SQLITE_CORRUPT, SQLITE_BUSY…), or SQLITE_ERROR.
        public var code: Int32 = SQLITE_ERROR
        public var errorDescription: String? { message }

        /// Whether the file is damaged or isn't a database at all (as opposed to busy, locked,
        /// out of room or not allowed, which may pass).
        public var isDamagedFile: Bool { code == SQLITE_CORRUPT || code == SQLITE_NOTADB }
    }

    /// One row of a query result; read columns by their position (0, 1, 2…).
    public struct Row {
        fileprivate let statement: OpaquePointer?
        public func int(_ column: Int32) -> Int64 { sqlite3_column_int64(statement, column) }
        public func double(_ column: Int32) -> Double { sqlite3_column_double(statement, column) }
        public func isNull(_ column: Int32) -> Bool { sqlite3_column_type(statement, column) == SQLITE_NULL }
        public func string(_ column: Int32) -> String {
            guard let text = sqlite3_column_text(statement, column) else { return "" }
            return String(cString: text)
        }
    }

    private var handle: OpaquePointer?
    private let lock = NSRecursiveLock()

    /// Opens (or creates) the database at `path`. `readOnly` opens an existing one without
    /// ever writing to it, so it's safe while another process is writing.
    public init(path: String, readOnly: Bool = false) throws {
        let flags = (readOnly ? SQLITE_OPEN_READONLY : SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE) | SQLITE_OPEN_FULLMUTEX
        let result = sqlite3_open_v2(path, &handle, flags, nil)
        guard result == SQLITE_OK else {
            let code = handle.map { sqlite3_errcode($0) & 0xFF } ?? (result & 0xFF)
            sqlite3_close_v2(handle)
            handle = nil
            throw Failure(message: "Could not open the index database at \(path)", code: code)
        }
        sqlite3_busy_timeout(handle, 5000)   // wait up to 5 s if the other connection is writing
    }

    deinit { sqlite3_close_v2(handle) }

    /// Closes the database file now, once the statement running (if any) is done. Anything run
    /// afterwards fails with "The index is closed."
    public func close() {
        lock.lock(); defer { lock.unlock() }
        sqlite3_close_v2(handle)
        handle = nil
    }

    /// Runs a statement that doesn't return rows (INSERT, UPDATE, CREATE…).
    public func execute(_ sql: String, _ arguments: [Any?] = []) throws {
        lock.lock(); defer { lock.unlock() }
        let statement = try prepare(sql, arguments)
        defer { sqlite3_finalize(statement) }
        let result = sqlite3_step(statement)
        guard result == SQLITE_DONE || result == SQLITE_ROW else { throw lastError() }
    }

    /// Runs a SELECT and turns every row into a value with `makeValue`.
    public func query<T>(_ sql: String, _ arguments: [Any?] = [], makeValue: (Row) -> T) throws -> [T] {
        var rows: [T] = []
        try forEach(sql, arguments) { row in
            rows.append(makeValue(row))
            return true
        }
        return rows
    }

    /// Runs a SELECT and hands `body` one row at a time, until there are no more or it returns false.
    public func forEach(_ sql: String, _ arguments: [Any?] = [], _ body: (Row) throws -> Bool) throws {
        lock.lock(); defer { lock.unlock() }
        let statement = try prepare(sql, arguments)
        defer { sqlite3_finalize(statement) }
        while true {
            let result = sqlite3_step(statement)
            if result == SQLITE_ROW {
                guard try body(Row(statement: statement)) else { return }
            } else if result == SQLITE_DONE {
                return
            } else {
                throw lastError()
            }
        }
    }

    /// Runs `body` as one transaction: either all of its changes are saved, or none.
    public func transaction(_ body: () throws -> Void) throws {
        lock.lock(); defer { lock.unlock() }
        try execute("BEGIN IMMEDIATE")
        do {
            try body()
            try execute("COMMIT")
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    /// The id SQLite gave the row inserted last (only meaningful inside `transaction`).
    public var lastInsertedID: Int64 { handle.map { sqlite3_last_insert_rowid($0) } ?? 0 }

    // MARK: - Helpers

    private func prepare(_ sql: String, _ arguments: [Any?]) throws -> OpaquePointer? {
        guard handle != nil else { throw Failure(message: "The index is closed.") }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK else {
            let error = lastError()
            sqlite3_finalize(statement)
            throw error
        }
        // Fill in the "?" placeholders, in order.
        let copy = unsafeBitCast(-1, to: sqlite3_destructor_type.self)   // "SQLite, please copy the text"
        for (index, argument) in arguments.enumerated() {
            let position = Int32(index + 1)
            switch argument {
            case .none:
                sqlite3_bind_null(statement, position)
            case .some(let value):
                switch value {
                case let number as Int64: sqlite3_bind_int64(statement, position, number)
                case let number as Int: sqlite3_bind_int64(statement, position, Int64(number))
                case let number as Double: sqlite3_bind_double(statement, position, number)
                case let text as String: sqlite3_bind_text(statement, position, text, -1, copy)
                default: sqlite3_bind_null(statement, position)
                }
            }
        }
        return statement
    }

    private func lastError() -> Failure {
        Failure(message: String(cString: sqlite3_errmsg(handle)), code: handle.map { sqlite3_errcode($0) & 0xFF } ?? SQLITE_ERROR)
    }
}
