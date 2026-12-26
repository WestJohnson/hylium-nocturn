import Foundation
import SQLite3

enum StoreError: Error { case missing, busy, invalid }

/// Column lookup is valid only during Database.query's callback.
struct Row {
    fileprivate let statement: OpaquePointer
    fileprivate let indices: [String: Int32]
    func text(_ key: String) -> String? {
        guard let i = indices[key], sqlite3_column_type(statement, i) == SQLITE_TEXT,
              sqlite3_column_bytes(statement, i) <= 4096, let c = sqlite3_column_text(statement, i) else { return nil }
        return String(bytes: UnsafeBufferPointer(start: c, count: Int(sqlite3_column_bytes(statement, i))), encoding: .utf8)
    }
    func int(_ key: String) -> Int64? {
        guard let i = indices[key], sqlite3_column_type(statement, i) == SQLITE_INTEGER else { return nil }
        return sqlite3_column_int64(statement, i)
    }
    func double(_ key: String) -> Double? {
        guard let i = indices[key], [SQLITE_INTEGER, SQLITE_FLOAT].contains(sqlite3_column_type(statement, i)) else { return nil }
        return sqlite3_column_double(statement, i)
    }
}

final class Database {
    private let handle: OpaquePointer
    init(_ file: URL) throws {
        let fm = FileManager.default
        guard file.isFileURL, file.standardizedFileURL.path == file.resolvingSymlinksInPath().path,
              (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { throw StoreError.missing }
        // Read active WALs with SQLite locking. Never create missing sidecars. Reopen on each refresh.
        let wal = fm.fileExists(atPath: file.path + "-wal")
        if wal && !fm.fileExists(atPath: file.path + "-shm") { throw StoreError.busy }
        if fm.fileExists(atPath: file.path + "-journal") { throw StoreError.busy }
        var db: OpaquePointer?
        let uri = file.absoluteString + (wal ? "?mode=ro" : "?mode=ro&immutable=1")
        guard sqlite3_open_v2(uri, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI | SQLITE_OPEN_NOFOLLOW, nil) == SQLITE_OK,
              let db, sqlite3_db_readonly(db, "main") == 1 else {
            sqlite3_close(db); throw StoreError.invalid
        }
        handle = db
        sqlite3_busy_timeout(db, 150)
        guard sqlite3_exec(db, "PRAGMA query_only=ON; PRAGMA trusted_schema=OFF; PRAGMA temp_store=MEMORY", nil, nil, nil) == SQLITE_OK else { throw StoreError.invalid }
    }
    deinit { sqlite3_close(handle) }

    func query(_ sql: String, _ consume: (Row) throws -> Void) throws {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { throw StoreError.invalid }
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_stmt_readonly(stmt) == 1 else { throw StoreError.invalid }
        var indices = [String: Int32]()
        for i in 0..<sqlite3_column_count(stmt) { indices[String(cString: sqlite3_column_name(stmt, i))] = i }
        let row = Row(statement: stmt, indices: indices)
        while true {
            switch sqlite3_step(stmt) {
            case SQLITE_DONE: return
            case SQLITE_ROW: try consume(row)
            case SQLITE_BUSY, SQLITE_LOCKED: throw StoreError.busy
            default: throw StoreError.invalid
            }
        }
    }
    func columns(_ table: String) throws -> Set<String> {
        guard table.range(of: "^[a-zA-Z_][a-zA-Z_0-9]*$", options: .regularExpression) != nil else { throw StoreError.invalid }
        var result = Set<String>()
        try query("PRAGMA table_info(\(table))") { if let key = $0.text("name") { result.insert(key) } }
        return result
    }
}
