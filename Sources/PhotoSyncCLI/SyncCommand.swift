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
        abstract: "Sync every pair's album to its frame."
    )

    @Flag(name: .long, help: "Preview changes without applying them.")
    var dryRun = false

    @Flag(name: .long, help: "Skip the mass-delete safety limit.")
    var force = false

    @Flag(name: .long, help: "Delete every photo on each pair's frame, including ones PhotoSync didn't upload, then upload the album.")
    var startFresh = false

    mutating func run() async throws {
        let config = try SyncConfig.load(from: Paths.configURL)
        guard !config.pairs.isEmpty else {
            print("No pairs set up. Run `photosync config` to pair an album with a frame.")
            return
        }
        let client = try skylightClient()
        let store = try StateStore(path: Paths.stateURL.path)
        defer { store.close() }

        #if canImport(Photos)
        let reader: PhotoReading = PhotoKitReader()
        #else
        fatalError("PhotoSync requires macOS with Photos framework")
        #endif
        try await reader.requestAccess()

        var failed = false
        for pair in config.pairs {
            print("\(pair.label)")
            do {
                try await sync(pair, client: client, reader: reader, store: store)
            } catch {
                if isAuthError(error) {
                    throw error
                }
                print("  sync failed: \(error.localizedDescription)")
                failed = true
            }
        }
        if failed {
            throw ExitCode.failure
        }
    }

    private func sync(_ pair: SyncPair, client: SkylightClient, reader: PhotoReading, store: StateStore) async throws {
        let frameName = pair.target.frameName
        var records = try store.listAll(pairID: pair.id)
        if startFresh {
            let onFrame = try await client.messageIDs(frameID: pair.target.frameID)
            if dryRun {
                print("  Would delete all \(photos(onFrame.count)) on \(frameName), then:")
            } else {
                print("  This deletes all \(photos(onFrame.count)) on \(frameName), including ones PhotoSync")
                print("  didn't upload, then uploads \(pair.albumTitle).")
                guard try confirm("  Start fresh?") else {
                    print("  Nothing changed.")
                    return
                }
                try await wipeFrame(pair, client: client, messageIDs: onFrame, store: store)
                print("  Deleted \(photos(onFrame.count)) from \(frameName).")
            }
            records = [] // plan as if nothing were synced
        }

        if dryRun {
            let albumIDs = try reader.albumAssetIDs(albumID: pair.albumID)
            let plan = SyncEngine.plan(albumAssetIDs: albumIDs, stateRecords: records, force: force)
            let nonPendingCount = records.filter { !$0.pending }.count
            if !force && SyncEngine.massDeleteExceeded(deleteCount: plan.deletes.count, totalLinked: nonPendingCount) {
                print("  Would refuse to delete \(plan.deletes.count) of \(photos(nonPendingCount)) (safety limit).")
                return
            }
            printPlan(plan)
            return
        }

        let result = try await syncPair(pair, client: client, reader: reader, store: store, force: force) { print("  \($0)") }
        guard let plan = result.plan else {
            print("  Run with --force to override.")
            return
        }
        print("  Sync complete. \(plan.uploads.count) uploaded, \(plan.deletes.count) deleted. \(photos(result.linked)) linked.")
    }

    private func printPlan(_ plan: SyncPlan) {
        if plan.uploads.isEmpty && plan.deletes.isEmpty {
            print("  Nothing to sync.")
            return
        }
        if !plan.uploads.isEmpty {
            print("  Would upload \(photos(plan.uploads.count)):")
            for id in plan.uploads.prefix(10) {
                print("    + \(id)")
            }
            if plan.uploads.count > 10 {
                print("    ... and \(plan.uploads.count - 10) more")
            }
        }
        if !plan.deletes.isEmpty {
            print("  Would delete \(photos(plan.deletes.count)):")
            for d in plan.deletes.prefix(10) {
                print("    - \(d.assetID) (message \(d.messageID))")
            }
            if plan.deletes.count > 10 {
                print("    ... and \(plan.deletes.count - 10) more")
            }
        }
    }
}
