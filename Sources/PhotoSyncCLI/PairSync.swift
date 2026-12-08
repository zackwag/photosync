import Config
import Foundation
import PhotoReader
import State
import SyncEngine

/// What one pair's sync did. `nil` plan means the mass-delete limit stopped it.
struct PairSyncResult {
    var plan: SyncPlan?
    var linked: Int
}

/// Syncs one pair: uploads album photos that aren't on the frame yet and deletes ones that left the album.
///
/// One photo that won't export or upload (say, an original Photos can't download yet) mustn't hold up the
/// rest, so it's skipped and retried next sync, and its error is thrown once the others are done. Login and
/// Photos access problems fail every photo the same way, so those are thrown right away.
func syncPair(
    _ pair: SyncPair,
    service: any FrameService,
    reader: PhotoReading,
    store: StateStore,
    force: Bool,
    log: (String) -> Void
) async throws -> PairSyncResult {
    let frameID = pair.target.frameID
    let albumIDs = try reader.albumAssetIDs(albumID: pair.albumID)
    let records = try store.listAll(pairID: pair.id)
    let plan = SyncEngine.plan(albumAssetIDs: albumIDs, stateRecords: records, force: force)

    let nonPendingCount = records.filter { !$0.pending }.count
    if !force && SyncEngine.massDeleteExceeded(deleteCount: plan.deletes.count, totalLinked: nonPendingCount) {
        log("refusing to delete \(plan.deletes.count) of \(photos(nonPendingCount)) (safety limit)")
        return PairSyncResult(plan: nil, linked: records.count)
    }

    let pendingMessageIDs = Dictionary(uniqueKeysWithValues: records.filter(\.pending).map { ($0.assetID, $0.messageID) })
    var uploadError: Error?
    for assetID in plan.uploads {
        do {
            let (data, ext, takenAt) = try reader.imageData(assetID: assetID)
            // A pending row means an earlier upload died after recording its ID;
            // remove that photo in case the upload landed, so the re-upload can't duplicate it.
            if let stale = pendingMessageIDs[assetID] {
                try await service.delete(frameID: frameID, ids: [stale])
            }
            let photo = ExportedPhoto(data: data, ext: ext, takenAt: takenAt)
            let id = try await service.upload(photo, frameID: frameID) { id in
                try store.insert(pairID: pair.id, assetID: assetID, messageID: id, pending: true)
            }
            try store.clearPending(pairID: pair.id, assetID: assetID)
            log("uploaded \(assetID) -> \(id)")
        } catch {
            if isAuthError(error) {
                throw error
            }
            log("upload failed for \(assetID), will retry: \(error.localizedDescription)")
            uploadError = error
        }
    }

    if !plan.deletes.isEmpty {
        try await service.delete(frameID: frameID, ids: plan.deletes.map(\.messageID))
        try store.deleteAll(pairID: pair.id, assetIDs: plan.deletes.map(\.assetID))
        log("deleted \(photos(plan.deletes.count))")
    }

    if let uploadError {
        throw uploadError
    }
    return PairSyncResult(plan: plan, linked: try store.listAll(pairID: pair.id).count)
}

/// Takes every photo off the pair's frame, including ones PhotoSync didn't upload, and clears the pair's
/// sync state, so the next sync uploads the whole album.
func wipeFrame(_ pair: SyncPair, service: any FrameService, store: StateStore) async throws {
    try await service.clear(frameID: pair.target.frameID)
    try store.deleteAll(pairID: pair.id)
}

/// Errors that need the user to log in again or grant Photos access, which alert right away.
func isAuthError(_ error: Error) -> Bool {
    error is CredentialError || (error as? PhotoReaderError)?.isAccessError == true
}

