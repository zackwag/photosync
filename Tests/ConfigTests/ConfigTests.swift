import XCTest
@testable import Config

final class ConfigTests: XCTestCase {
    private let pair = SyncPair(
        id: "id-1", name: "kitchen", albumID: "A", albumTitle: "Kitchen",
        target: SyncTarget(type: .skylight, frameID: "1", frameName: "F"))

    func testRoundTrip() throws {
        let config = SyncConfig(pairs: [pair], pollInterval: 120)
        let data = try JSONEncoder().encode(config)
        XCTAssertEqual(try JSONDecoder().decode(SyncConfig.self, from: data), config)
    }

    func testJSONShape() throws {
        let data = try JSONEncoder().encode(SyncConfig(pairs: [pair]))
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(json["poll_interval"] as? Int, 300)
        let first = try XCTUnwrap((json["pairs"] as? [[String: Any]])?.first)
        XCTAssertEqual(first["album_id"] as? String, "A")
        let target = try XCTUnwrap(first["target"] as? [String: String])
        XCTAssertEqual(target, ["type": "skylight", "frame_id": "1", "frame_name": "F"])
    }

    func testConvertsPrePairsConfig() throws {
        let json = #"{"album_id":"A","album_title":"Skylight Calendar Photos","frame_id":"1","frame_name":"F","poll_interval":60}"#
        let config = try JSONDecoder().decode(SyncConfig.self, from: Data(json.utf8))
        XCTAssertEqual(config.pollInterval, 60)
        XCTAssertEqual(config.pairs, [SyncPair(
            id: SyncPair.migratedID, name: "skylight-calendar-photos", albumID: "A", albumTitle: "Skylight Calendar Photos",
            target: SyncTarget(type: .skylight, frameID: "1", frameName: "F"))])
    }

    func testDefaultPollInterval() throws {
        let config = try JSONDecoder().decode(SyncConfig.self, from: Data(#"{"pairs":[]}"#.utf8))
        XCTAssertEqual(config.pollInterval, 300)
    }

    func testOwnerAndUniqueName() {
        let config = SyncConfig(pairs: [pair])
        XCTAssertEqual(config.owner(of: SyncTarget(type: .skylight, frameID: "1", frameName: "renamed"))?.id, "id-1")
        XCTAssertNil(config.owner(of: SyncTarget(type: .skylight, frameID: "2", frameName: "F")))
        XCTAssertEqual(config.uniqueName("kitchen"), "kitchen-2")
        XCTAssertEqual(config.uniqueName("porch"), "porch")
    }

    func testSlug() {
        XCTAssertEqual(slug("Skylight Calendar Photos"), "skylight-calendar-photos")
        XCTAssertEqual(slug("  Ellen’s Frame!! "), "ellen-s-frame")
        XCTAssertEqual(slug("🌅"), "pair")
    }

    func testPathsUnderApplicationSupport() {
        XCTAssertTrue(Paths.configURL.path.contains("PhotoSync/config.json"))
        XCTAssertTrue(Paths.stateURL.path.contains("PhotoSync/state.db"))
    }

    func testLogPathUnderLogs() {
        XCTAssertTrue(Paths.logURL.path.contains("Logs/PhotoSync/daemon.log"))
    }

    func testSaveAndLoad() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathComponent("config.json")
        defer { try? FileManager.default.removeItem(at: tmp.deletingLastPathComponent()) }

        let config = SyncConfig(pairs: [pair], pollInterval: 60)
        try SyncConfig.save(config, to: tmp)
        let loaded = try SyncConfig.load(from: tmp)
        XCTAssertEqual(loaded, config)
    }

    func testLoadMissingFile() {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathComponent("config.json")
        XCTAssertThrowsError(try SyncConfig.load(from: url)) { error in
            XCTAssertEqual(error as? ConfigError, .notFound(url.path))
        }
    }

    func testLoadInvalidFile() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("config.json")
        try Data("{not json".utf8).write(to: url)

        XCTAssertThrowsError(try SyncConfig.load(from: url)) { error in
            guard case .invalid(let path, _) = error as? ConfigError else {
                XCTFail("expected ConfigError.invalid, got \(error)")
                return
            }
            XCTAssertEqual(path, url.path)
        }
    }
}
