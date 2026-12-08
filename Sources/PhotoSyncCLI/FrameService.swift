import AuraFrames
import Config
import Foundation
import OpenAPIRuntime
import PhotoReader
import SkylightClient

/// A photo exported from Photos, ready to upload.
struct ExportedPhoto {
    var data: Data
    /// File extension from the photo's type: `jpg`, `heic`, `png`, ...
    var ext: String
    var takenAt: Date?
}

/// A frame service a pair can sync to. IDs passed in and out are the ones stored in `state.db`.
protocol FrameService: Sendable {
    /// The account's frames.
    func targets() async throws -> [SyncTarget]
    /// How many photos are on the frame, from anyone.
    func photoCount(frameID: String) async throws -> Int
    /// Takes every photo off the frame, including ones PhotoSync didn't upload, for start fresh.
    func clear(frameID: String) async throws
    /// Uploads a photo to the frame and returns its ID. `willUpload` gets the same ID before anything can
    /// reach the frame, so a crash mid-upload leaves a pending row that `delete` can clean up.
    func upload(_ photo: ExportedPhoto, frameID: String, willUpload: (String) throws -> Void) async throws -> String
    /// Removes photos PhotoSync uploaded. IDs that are already gone are fine.
    func delete(frameID: String, ids: [String]) async throws
}

/// The service for a target type, logged in from the Keychain. Made per use, so a new login applies to the
/// running daemon without a restart.
func frameService(_ kind: SyncTarget.Kind) throws -> any FrameService {
    switch kind {
    case .skylight: try SkylightService()
    case .aura: try AuraService()
    }
}

// MARK: - Skylight

struct SkylightService: FrameService {
    let client: SkylightClient

    init() throws {
        let creds = try CredentialStore.load()
        client = SkylightClient(
            token: creds.token,
            fingerprint: creds.fingerprint,
            onRefresh: { newToken in
                var updated = creds
                updated.token = newToken
                try? CredentialStore.save(updated)
            }
        )
    }

    func targets() async throws -> [SyncTarget] {
        try await client.frames().map { SyncTarget(type: .skylight, frameID: $0.id, frameName: $0.name) }
    }

    func photoCount(frameID: String) async throws -> Int {
        try await client.messageIDs(frameID: frameID).count
    }

    func clear(frameID: String) async throws {
        try await delete(frameID: frameID, ids: client.messageIDs(frameID: frameID))
    }

    func upload(_ photo: ExportedPhoto, frameID: String, willUpload: (String) throws -> Void) async throws -> String {
        try await client.upload(frameID: frameID, ext: photo.ext, imageData: photo.data, willUpload: willUpload).messageID
    }

    func delete(frameID: String, ids: [String]) async throws {
        if !ids.isEmpty {
            try await client.deleteMessages(frameID: frameID, ids: ids)
        }
    }
}

// MARK: - Aura

/// Aura, through auraframes-swift. Photos are stored by a local identifier PhotoSync makes up, not Aura's
/// asset ID: it's known before the upload, so it can be recorded first, and `destroyAssetByLocalIdentifier`
/// deletes by it whether or not the upload got as far as creating the asset.
struct AuraService: FrameService {
    let client: AuraClient
    let userID: String

    init() throws {
        let creds = try CredentialStore.loadAura()
        self.init(client: AuraClient(identity: creds.identity, session: creds.session), userID: creds.session.userId)
    }

    init(client: AuraClient, userID: String) {
        self.client = client
        self.userID = userID
    }

    func targets() async throws -> [SyncTarget] {
        let output = try await request("listFrames") { try await client.api.listFrames() }
        guard case .ok(let ok) = output else {
            throw status(of: output, "listFrames")
        }
        return try ok.body.json.frames.compactMap { frame in
            frame.value1.id.map { SyncTarget(type: .aura, frameID: $0, frameName: frame.value2.name ?? $0) }
        }
    }

    func photoCount(frameID: String) async throws -> Int {
        try await onFrame(frameID).count
    }

    /// Takes everyone's photos off the frame. They stay in their owners' accounts; only PhotoSync's own
    /// uploads are ever deleted outright.
    func clear(frameID: String) async throws {
        let assets = try await onFrame(frameID)
        // Batches keep each request small on a frame with thousands of photos.
        for start in stride(from: 0, to: assets.count, by: 100) {
            let batch = assets[start..<min(start + 100, assets.count)]
            let output = try await request("removeFrameAssets") {
                try await client.api.removeFrameAssets(
                    path: .init(frameId: frameID),
                    body: .json(.init(assets: batch.map { .case1(.init(assetId: $0.id, userId: $0.owner)) })))
            }
            guard case .ok = output else {
                throw status(of: output, "removeFrameAssets")
            }
        }
    }

    func upload(_ photo: ExportedPhoto, frameID: String, willUpload: (String) throws -> Void) async throws -> String {
        let jpeg = try uprightJPEG(photo.data)
        let localID = "photosync-\(UUID().uuidString.lowercased())"
        try willUpload(localID)
        let assetID = try await request("uploadPhoto") {
            try await client.uploadPhoto(
                jpeg.data, localIdentifier: localID, width: jpeg.width, height: jpeg.height, takenAt: photo.takenAt)
        }
        // The owner's ID has to go with the asset ID, or the call returns 200 and does nothing.
        let output = try await request("selectFrameAssets") {
            try await client.api.selectFrameAssets(
                path: .init(frameId: frameID),
                body: .json(.init(assets: [.case1(.init(assetId: assetID, userId: userID))])))
        }
        guard case .ok = output else {
            throw status(of: output, "selectFrameAssets")
        }
        return localID
    }

    func delete(frameID: String, ids: [String]) async throws {
        for id in ids {
            let output = try await request("destroyAssetByLocalIdentifier") {
                try await client.api.destroyAssetByLocalIdentifier(body: .json(.init(localIdentifier: id)))
            }
            switch output {
            case .ok:
                continue
            // Already gone, or the upload died before the asset was created.
            case .default(statusCode: 404, _):
                continue
            case .default:
                throw status(of: output, "destroyAssetByLocalIdentifier")
            }
        }
    }

    /// Every asset on the frame with its owner, following pages.
    private func onFrame(_ frameID: String) async throws -> [(id: String, owner: String)] {
        var assets: [(id: String, owner: String)] = []
        try await request("getFrameAssets") {
            for try await page in client.frameAssets(frameId: frameID, pageSize: 100) {
                for asset in page.assets ?? [] {
                    if let id = asset.value1.id {
                        assets.append((id: id, owner: asset.value1.userId ?? userID))
                    }
                }
            }
        }
        return assets
    }

    /// The error for a generated operation's non-200 `.default(statusCode:_)` output. A `401` means Aura
    /// signed the session out (the app logs out on a `401` with `"logout": true`), which needs a new login.
    private func status(of output: Any, _ operation: String) -> Error {
        let code = Mirror(reflecting: output).children.first.flatMap { Mirror(reflecting: $0.value).children.first?.value as? Int }
        return statusError(code ?? 0, operation)
    }

    /// Runs a call, turning errors into ones that are safe to log. The runtime's `ClientError` describes the
    /// whole request, auth token included, so it never gets through as-is.
    private func request<T>(_ operation: String, _ call: () async throws -> T) async throws -> T {
        do {
            return try await call()
        } catch let error as ClientError {
            throw AuraServiceError.request(operation, error.underlyingError.localizedDescription)
        } catch let error as AuraError {
            switch error {
            case .unexpectedStatus(let code):
                throw statusError(code, operation)
            case .storageFailed(let detail):
                throw AuraServiceError.request(operation, detail)
            case .uploadNotRegistered:
                throw AuraServiceError.request(operation, "Aura didn't register the upload")
            case .wrongCredentials, .missingSession:
                throw CredentialError.signedOut(service: "Aura", login: "photosync login aura")
            }
        }
    }

    private func statusError(_ code: Int, _ operation: String) -> Error {
        code == 401
            ? CredentialError.signedOut(service: "Aura", login: "photosync login aura")
            : AuraServiceError.request(operation, "HTTP \(code)")
    }
}

/// An Aura call that failed, described without request details.
enum AuraServiceError: Error, LocalizedError {
    case request(String, String)

    var errorDescription: String? {
        switch self {
        case .request(let operation, let detail): "Aura \(operation) failed: \(detail)"
        }
    }
}
