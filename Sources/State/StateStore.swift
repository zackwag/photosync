import SQLite3
import Foundation

/// A synced photo's state: links an album asset to the photo uploaded for it (a Skylight message).
public struct PhotoRecord: Sendable, Equatable {
    public var assetID: String
    public var messageID: String
    public var pending: Bool

    public init(assetID: String, messageID: String, pending: Bool) {
        self.assetID = assetID
        self.messageID = messageID
        self.pending = pending
    }
}

/// SQLite state store mapping photo asset IDs to Skylight message IDs.
public final class StateStore: Sendable {
    private let db: DatabaseHandle

    /// Opens (or creates) the database at `path`. Use `:memory:` for tests.
    public init(path: String) throws {
        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        let rc = sqlite3_open_v2(path, &handle, flags, nil)
        guard rc == SQLITE_OK, let handle else {
            let msg = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "unknown"
            if let handle { sqlite3_close(handle) }
            throw StateError.open(msg)
        }
        self.db = DatabaseHandle(handle)

        try exec("PRAGMA journal_mode=WAL")
        try exec("PRAGMA busy_timeout=5000")
        try migrate()
    }

    /// Insert a new record.
    public func insert(pairID: String, assetID: String, messageID: String, pending: Bool) throws {
        try exec(
            "INSERT OR REPLACE INTO photo (pair_id, asset_id, message_id, pending) VALUES (?, ?, ?, ?)",
            bind: { stmt in
                bindText(stmt, 1, pairID)
                bindText(stmt, 2, assetID)
                bindText(stmt, 3, messageID)
                sqlite3_bind_int(stmt, 4, pending ? 1 : 0)
            }
        )
    }

    /// Mark a record as no longer pending (upload confirmed).
    public func clearPending(pairID: String, assetID: String) throws {
        try exec(
            "UPDATE photo SET pending = 0 WHERE pair_id = ? AND asset_id = ?",
            bind: { stmt in
                bindText(stmt, 1, pairID)
                bindText(stmt, 2, assetID)
            }
        )
    }

    /// Delete a pair's records by asset ID.
    public func deleteAll(pairID: String, assetIDs: [String]) throws {
        guard !assetIDs.isEmpty else { return }
        let placeholders = assetIDs.map { _ in "?" }.joined(separator: ",")
        try exec(
            "DELETE FROM photo WHERE pair_id = ? AND asset_id IN (\(placeholders))",
            bind: { stmt in
                bindText(stmt, 1, pairID)
                for (i, id) in assetIDs.enumerated() {
                    bindText(stmt, Int32(i + 2), id)
                }
            }
        )
    }

    /// Delete all of a pair's records, for a wiped frame or a deleted pair.
    public func deleteAll(pairID: String) throws {
        try exec("DELETE FROM photo WHERE pair_id = ?", bind: { stmt in bindText(stmt, 1, pairID) })
    }

    /// Returns a pair's records.
    public func listAll(pairID: String) throws -> [PhotoRecord] {
        var stmt: OpaquePointer?
        let rc = sqlite3_prepare_v2(db.ptr, "SELECT asset_id, message_id, pending FROM photo WHERE pair_id = ?", -1, &stmt, nil)
        guard rc == SQLITE_OK else {
            throw StateError.query(String(cString: sqlite3_errmsg(db.ptr)))
        }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt!, 1, pairID)

        var records: [PhotoRecord] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let assetID = String(cString: sqlite3_column_text(stmt, 0))
            let messageID = String(cString: sqlite3_column_text(stmt, 1))
            let pending = sqlite3_column_int(stmt, 2) != 0
            records.append(PhotoRecord(assetID: assetID, messageID: messageID, pending: pending))
        }
        return records
    }

    /// Returns the current journal mode (e.g. "wal").
    public func journalMode() throws -> String {
        var stmt: OpaquePointer?
        let rc = sqlite3_prepare_v2(db.ptr, "PRAGMA journal_mode", -1, &stmt, nil)
        guard rc == SQLITE_OK else {
            throw StateError.query(String(cString: sqlite3_errmsg(db.ptr)))
        }
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_ROW else { return "" }
        return String(cString: sqlite3_column_text(stmt, 0))
    }

    /// Closes the database.
    public func close() {
        sqlite3_close(db.ptr)
    }

    // MARK: - Private

    /// Brings the schema to version 1, which added `pair_id`. A version-0 database with a `photo` table
    /// is from before pairs: its rows move to `SyncPair.migratedID` ("default"), the ID the config gives
    /// the pair it converts from the same era, so neither conversion depends on the other running first.
    private func migrate() throws {
        try exec("BEGIN IMMEDIATE")
        do {
            if try scalarInt("PRAGMA user_version") < 1 {
                let hasTable = try scalarInt("SELECT COUNT(*) FROM sqlite_master WHERE type = 'table' AND name = 'photo'") > 0
                try exec("""
                    CREATE TABLE photo_v1 (
                        pair_id    TEXT NOT NULL,
                        asset_id   TEXT NOT NULL,
                        message_id TEXT NOT NULL,
                        pending    INTEGER NOT NULL DEFAULT 0,
                        PRIMARY KEY (pair_id, asset_id)
                    )
                    """)
                if hasTable {
                    try exec("INSERT INTO photo_v1 SELECT 'default', asset_id, message_id, pending FROM photo")
                    try exec("DROP TABLE photo")
                }
                try exec("ALTER TABLE photo_v1 RENAME TO photo")
                try exec("PRAGMA user_version = 1")
            }
            try exec("COMMIT")
        } catch {
            try? exec("ROLLBACK")
            throw error
        }
    }

    private func scalarInt(_ sql: String) throws -> Int {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db.ptr, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw StateError.query(String(cString: sqlite3_errmsg(db.ptr)))
        }
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_ROW else {
            throw StateError.query(String(cString: sqlite3_errmsg(db.ptr)))
        }
        return Int(sqlite3_column_int64(stmt, 0))
    }

    private func exec(_ sql: String, bind: ((OpaquePointer) -> Void)? = nil) throws {
        if bind == nil {
            // Simple exec for DDL/pragma
            let rc = sqlite3_exec(db.ptr, sql, nil, nil, nil)
            guard rc == SQLITE_OK else {
                throw StateError.query(String(cString: sqlite3_errmsg(db.ptr)))
            }
            return
        }

        var stmt: OpaquePointer?
        let rc = sqlite3_prepare_v2(db.ptr, sql, -1, &stmt, nil)
        guard rc == SQLITE_OK else {
            throw StateError.query(String(cString: sqlite3_errmsg(db.ptr)))
        }
        defer { sqlite3_finalize(stmt) }
        bind?(stmt!)
        let stepRC = sqlite3_step(stmt)
        guard stepRC == SQLITE_DONE || stepRC == SQLITE_ROW else {
            throw StateError.query(String(cString: sqlite3_errmsg(db.ptr)))
        }
    }
}

private func bindText(_ stmt: OpaquePointer, _ index: Int32, _ value: String) {
    sqlite3_bind_text(stmt, index, value, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
}

/// Wraps an OpaquePointer for Sendable conformance.
/// The database is opened with SQLITE_OPEN_FULLMUTEX so concurrent access is safe.
private final class DatabaseHandle: @unchecked Sendable {
    let ptr: OpaquePointer
    init(_ ptr: OpaquePointer) { self.ptr = ptr }
}

public enum StateError: Error, LocalizedError {
    case open(String)
    case query(String)

    public var errorDescription: String? {
        switch self {
        case .open(let msg): "failed to open state database: \(msg)"
        case .query(let msg): "state database error: \(msg)"
        }
    }
}
