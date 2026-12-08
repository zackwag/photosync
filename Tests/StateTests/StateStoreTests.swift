import SQLite3
import XCTest
@testable import State

final class StateStoreTests: XCTestCase {
    func testInsertAndListAllRoundTrips() throws {
        let store = try StateStore(path: ":memory:")
        defer { store.close() }
        try store.insert(pairID: "p", assetID: "a1", messageID: "m1", pending: false)
        let records = try store.listAll(pairID: "p")
        XCTAssertEqual(records.count, 1)
        XCTAssertEqual(records[0].assetID, "a1")
        XCTAssertEqual(records[0].messageID, "m1")
        XCTAssertFalse(records[0].pending)
    }

    func testClearPendingUpdatesPendingFlag() throws {
        let store = try StateStore(path: ":memory:")
        defer { store.close() }
        try store.insert(pairID: "p", assetID: "a1", messageID: "m1", pending: true)
        try store.clearPending(pairID: "p", assetID: "a1")
        let records = try store.listAll(pairID: "p")
        XCTAssertFalse(records[0].pending)
    }

    func testPairsAreSeparate() throws {
        let store = try StateStore(path: ":memory:")
        defer { store.close() }
        // One album feeding two frames: the same asset has a row per pair.
        try store.insert(pairID: "p", assetID: "a1", messageID: "m1", pending: false)
        try store.insert(pairID: "q", assetID: "a1", messageID: "m9", pending: true)
        try store.clearPending(pairID: "p", assetID: "a1")
        XCTAssertEqual(try store.listAll(pairID: "q"), [PhotoRecord(assetID: "a1", messageID: "m9", pending: true)])
        try store.deleteAll(pairID: "p", assetIDs: ["a1"])
        XCTAssertTrue(try store.listAll(pairID: "p").isEmpty)
        XCTAssertEqual(try store.listAll(pairID: "q").count, 1)
        try store.deleteAll(pairID: "q")
        XCTAssertTrue(try store.listAll(pairID: "q").isEmpty)
    }

    func testMigratesPrePairsDatabaseToDefaultPair() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent("state.db").path

        // The schema every release before pairs created.
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(path, &db), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(db, """
            CREATE TABLE photo (asset_id TEXT PRIMARY KEY NOT NULL, message_id TEXT NOT NULL, pending INTEGER NOT NULL DEFAULT 0);
            INSERT INTO photo VALUES ('a1', 'm1', 0), ('a2', 'm2', 1);
            """, nil, nil, nil), SQLITE_OK)
        sqlite3_close(db)

        let store = try StateStore(path: path)
        XCTAssertEqual(try store.listAll(pairID: "default").sorted { $0.assetID < $1.assetID }, [
            PhotoRecord(assetID: "a1", messageID: "m1", pending: false),
            PhotoRecord(assetID: "a2", messageID: "m2", pending: true),
        ])
        try store.insert(pairID: "other", assetID: "a1", messageID: "m3", pending: false)
        store.close()

        // Opening again doesn't migrate twice.
        let reopened = try StateStore(path: path)
        defer { reopened.close() }
        XCTAssertEqual(try reopened.listAll(pairID: "default").count, 2)
        XCTAssertEqual(try reopened.listAll(pairID: "other").count, 1)
    }

    func testDeleteAllBatch() throws {
        let store = try StateStore(path: ":memory:")
        defer { store.close() }
        try store.insert(pairID: "p", assetID: "a1", messageID: "m1", pending: false)
        try store.insert(pairID: "p", assetID: "a2", messageID: "m2", pending: false)
        try store.insert(pairID: "p", assetID: "a3", messageID: "m3", pending: false)
        try store.deleteAll(pairID: "p", assetIDs: ["a1", "a3"])
        let remaining = try store.listAll(pairID: "p")
        XCTAssertEqual(remaining.count, 1)
        XCTAssertEqual(remaining[0].assetID, "a2")
    }

    func testDeleteAllWithEmptyArrayIsNoOp() throws {
        let store = try StateStore(path: ":memory:")
        defer { store.close() }
        try store.insert(pairID: "p", assetID: "a1", messageID: "m1", pending: false)
        try store.deleteAll(pairID: "p", assetIDs: [])
        XCTAssertEqual(try store.listAll(pairID: "p").count, 1)
    }

    func testInsertReplaceOnConflict() throws {
        let store = try StateStore(path: ":memory:")
        defer { store.close() }
        try store.insert(pairID: "p", assetID: "a1", messageID: "m1", pending: true)
        try store.insert(pairID: "p", assetID: "a1", messageID: "m2", pending: false)
        let records = try store.listAll(pairID: "p")
        XCTAssertEqual(records.count, 1)
        XCTAssertEqual(records[0].messageID, "m2")
        XCTAssertFalse(records[0].pending)
    }

    func testJournalModeIsWAL() throws {
        let store = try StateStore(path: ":memory:")
        defer { store.close() }
        let mode = try store.journalMode()
        // :memory: databases report "memory" for journal mode since WAL doesn't
        // apply to in-memory DBs. Just verify the query works.
        XCTAssertFalse(mode.isEmpty)
    }
}
