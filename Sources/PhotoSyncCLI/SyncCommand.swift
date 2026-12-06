import ArgumentParser
import Foundation
import SkylightClient
import SyncEngine
import State
import Config
import PhotoReader

struct SyncCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "sync",
        abstract: "Sync album photos to Skylight."
    )

    @Flag(name: .long, help: "Preview changes without applying them.")
    var dryRun = false

    @Flag(name: .long, help: "Skip the mass-delete safety limit.")
    var force = false

    @Flag(name: .long, help: "Delete every photo on the frame, including ones PhotoSync didn't upload, then upload the album.")
    var startFresh = false

    mutating func run() async throws {
        let config = try SyncConfig.load(from: Paths.configURL)
        let creds = try CredentialStore.load()
        let store = try StateStore(path: Paths.stateURL.path)
        defer { store.close() }

        let client = SkylightClient(
            token: creds.token,
            fingerprint: creds.fingerprint,
            onRefresh: { newToken in
                var updated = creds
                updated.token = newToken
                try? CredentialStore.save(updated)
            }
        )

        #if canImport(Photos)
        let reader: PhotoReading = PhotoKitReader()
        #else
        fatalError("PhotoSync requires macOS with Photos framework")
        #endif

        try await reader.requestAccess()
        let albumIDs = try reader.albumAssetIDs(albumID: config.albumID)
        var records = try store.listAll()
        if startFresh {
            let onFrame = try await client.messageIDs(frameID: config.frameID)
            if dryRun {
                print("Would delete all \(photos(onFrame.count)) on \(config.frameName), then:")
            } else {
                print("This deletes all \(photos(onFrame.count)) on \(config.frameName), including ones PhotoSync")
                print("didn't upload, then uploads \(config.albumTitle).")
                guard try confirm("Start fresh?") else {
                    print("Nothing changed.")
                    return
                }
                try await wipeFrame(client: client, frameID: config.frameID, messageIDs: onFrame, store: store)
                print("Deleted \(photos(onFrame.count)) from \(config.frameName).")
            }
            records = [] // plan as if nothing were synced
        }
        let plan = SyncEngine.plan(albumAssetIDs: albumIDs, stateRecords: records, force: force)

        let nonPendingCount = records.filter { !$0.pending }.count
        if !force && SyncEngine.massDeleteExceeded(deleteCount: plan.deletes.count, totalLinked: nonPendingCount) {
            print("Refusing to delete \(plan.deletes.count) of \(photos(nonPendingCount)) (safety limit).")
            print("Run with --force to override.")
            return
        }

        if dryRun {
            printPlan(plan)
            return
        }

        // Execute uploads
        let pendingMessageIDs = Dictionary(uniqueKeysWithValues: records.filter(\.pending).map { ($0.assetID, $0.messageID) })
        for assetID in plan.uploads {
            do {
                let (data, ext) = try reader.imageData(assetID: assetID)
                // A pending row means an earlier upload died after recording its message ID;
                // remove that message in case its PUT landed, so the re-upload can't duplicate it.
                if let stale = pendingMessageIDs[assetID] {
                    try await client.deleteMessages(frameID: config.frameID, ids: [stale])
                }
                let result = try await client.upload(frameID: config.frameID, ext: ext, imageData: data) { messageID in
                    try store.insert(assetID: assetID, messageID: messageID, pending: true)
                }
                try store.clearPending(assetID: assetID)
                print("  uploaded \(assetID) -> \(result.messageID)")
            } catch {
                print("  upload failed for \(assetID): \(error.localizedDescription)")
            }
        }

        // Execute deletes
        if !plan.deletes.isEmpty {
            let messageIDs = plan.deletes.map(\.messageID)
            do {
                try await client.deleteMessages(frameID: config.frameID, ids: messageIDs)
                let assetIDs = plan.deletes.map(\.assetID)
                try store.deleteAll(assetIDs: assetIDs)
                print("  deleted \(photos(messageIDs.count)) from Skylight")
            } catch {
                print("  delete failed: \(error.localizedDescription)")
            }
        }

        let total = try store.listAll().count
        print("Sync complete. \(plan.uploads.count) uploaded, \(plan.deletes.count) deleted. \(photos(total)) linked.")
    }

    private func printPlan(_ plan: SyncPlan) {
        if plan.uploads.isEmpty && plan.deletes.isEmpty {
            print("Nothing to sync.")
            return
        }
        if !plan.uploads.isEmpty {
            print("Would upload \(photos(plan.uploads.count)):")
            for id in plan.uploads.prefix(10) {
                print("  + \(id)")
            }
            if plan.uploads.count > 10 {
                print("  ... and \(plan.uploads.count - 10) more")
            }
        }
        if !plan.deletes.isEmpty {
            print("Would delete \(photos(plan.deletes.count)):")
            for d in plan.deletes.prefix(10) {
                print("  - \(d.assetID) (message \(d.messageID))")
            }
            if plan.deletes.count > 10 {
                print("  ... and \(plan.deletes.count - 10) more")
            }
        }
    }
}

/// Deletes the given photos from the frame (callers pass everything on it) and clears sync state,
/// so the next sync uploads the whole album.
func wipeFrame(client: SkylightClient, frameID: String, messageIDs: [String], store: StateStore) async throws {
    if !messageIDs.isEmpty {
        try await client.deleteMessages(frameID: frameID, ids: messageIDs)
    }
    try store.deleteAll(assetIDs: store.listAll().map(\.assetID))
}
