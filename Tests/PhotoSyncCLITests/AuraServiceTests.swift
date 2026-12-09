import AuraFrames
import Config
import CoreGraphics
import Foundation
import HTTPTypes
import ImageIO
import OpenAPIRuntime
import UniformTypeIdentifiers
import XCTest
@testable import PhotoSyncCLI

/// Records requests and answers from a queue of canned responses. `LOCAL` in a response is replaced with
/// the request's `local_identifier`, so batch_update can answer for an ID the code under test made up.
/// A lock rather than an actor, so a synchronous callback can read `paths`.
private final class StubTransport: ClientTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var responses: [(status: Int, body: String)]
    private var sent: [String] = []

    init(_ responses: [(status: Int, body: String)]) {
        self.responses = responses
    }

    var paths: [String] {
        lock.withLock { sent }
    }

    func send(_ request: HTTPRequest, body: HTTPBody?, baseURL: URL, operationID: String) async throws -> (HTTPResponse, HTTPBody?) {
        var data = Data()
        if let body {
            data = try await Data(collecting: body, upTo: 1 << 24)
        }
        let next: (status: Int, body: String)? = lock.withLock {
            sent.append("\(request.method) \(request.path ?? "")")
            return responses.isEmpty ? nil : responses.removeFirst()
        }
        guard let next else {
            throw URLError(.badServerResponse)
        }
        var text = next.body
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let local = (json["assets"] as? [[String: Any]])?.first?["local_identifier"] as? String {
            text = text.replacingOccurrences(of: "LOCAL", with: local)
        }
        var response = HTTPResponse(status: .init(code: next.status))
        response.headerFields[.contentType] = "application/json"
        return (response, HTTPBody(text))
    }
}

final class AuraServiceTests: XCTestCase {
    private func service(_ responses: [(status: Int, body: String)]) -> (AuraService, StubTransport) {
        let transport = StubTransport(responses)
        let client = AuraClient(
            identity: .random(), session: AuraSession(token: "secret-token", userId: "user-1"), transport: transport)
        return (AuraService(client: client, userID: "user-1"), transport)
    }

    private func jpeg() throws -> Data {
        let context = try XCTUnwrap(CGContext(
            data: nil, width: 4, height: 3, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let data = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return data as Data
    }

    func testUploadRecordsTheLocalIdentifierFirstAndSelectsTheAsset() async throws {
        let expiry = Date().addingTimeInterval(3600).timeIntervalSince1970
        let (service, transport) = service([
            (200, #"{"IdentityId": "id"}"#),
            (200, #"{"Credentials": {"AccessKeyId": "AK", "SecretKey": "SK", "SessionToken": "ST", "Expiration": \#(expiry)}}"#),
            (200, ""),
            (200, #"{"successes": [{"id": "asset-1", "local_identifier": "LOCAL"}]}"#),
            (200, "{}"),
        ])
        var recorded: String?
        var sentBeforeRecording: [String]?
        let photo = ExportedPhoto(data: try jpeg(), ext: "png", takenAt: nil)
        let id = try await service.upload(photo, frameID: "frame-1") { id in
            recorded = id
            sentBeforeRecording = transport.paths
        }

        XCTAssertTrue(id.hasPrefix("photosync-"))
        XCTAssertEqual(recorded, id)
        XCTAssertEqual(sentBeforeRecording, [], "the ID must be recorded before anything is sent")
        let paths = transport.paths
        XCTAssertEqual(paths.count, 5, "\(paths)")
        XCTAssertTrue(paths[2].hasPrefix("PUT /images.senseapp.co/"))
        XCTAssertEqual(paths[3], "PUT /v5/assets/batch_update.json")
        XCTAssertEqual(paths[4], "POST /v5/frames/frame-1/select_asset")
    }

    func testDeleteToleratesAlreadyGone() async throws {
        let (service, transport) = service([(200, "{}"), (404, #"{"error": true}"#)])
        try await service.delete(frameID: "frame-1", ids: ["a", "b"])
        let paths = transport.paths
        XCTAssertEqual(paths, [
            "POST /v5/assets/destroy_by_local_identifier.json",
            "POST /v5/assets/destroy_by_local_identifier.json",
        ])
    }

    func testUnauthorizedMeansSignedOut() async throws {
        let (service, _) = service([(401, #"{"error": true, "logout": true}"#)])
        do {
            try await service.delete(frameID: "frame-1", ids: ["a"])
            XCTFail("expected an error")
        } catch {
            XCTAssertTrue(isAuthError(error))
            XCTAssertEqual(error.localizedDescription, "Aura signed PhotoSync out — run `photosync login aura` to log in again")
        }
    }

    func testTransportErrorsDontLeakTheToken() async throws {
        let (service, _) = service([]) // every request fails in the transport
        do {
            _ = try await service.targets()
            XCTFail("expected an error")
        } catch {
            XCTAssertFalse(error.localizedDescription.contains("secret-token"), error.localizedDescription)
            XCTAssertTrue(error.localizedDescription.hasPrefix("Aura listFrames failed:"), error.localizedDescription)
        }
    }

    func testClearRemovesEveryAssetWithItsOwner() async throws {
        let (service, transport) = service([
            (200, #"{"assets": [{"id": "a1", "user_id": "user-1"}, {"id": "a2", "user_id": "someone-else"}]}"#),
            (200, "{}"),
        ])
        try await service.clear(frameID: "frame-1")
        let paths = transport.paths
        XCTAssertEqual(paths.count, 2)
        XCTAssertEqual(paths[1], "POST /v5/frames/frame-1/remove_asset")
    }
}
