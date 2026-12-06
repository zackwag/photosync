import ArgumentParser
import Foundation
import SkylightClient
import SyncEngine
import State
import Config
import PhotoReader
import Notify

struct DaemonCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "daemon",
        abstract: "Run the sync daemon (managed by launchd)."
    )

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

        var tracker = AlertTracker()
        let interval = TimeInterval(config.pollInterval)
        let binaryPath = ProcessInfo.processInfo.arguments[0]

        // launchd points stdout at daemon.log, and a file gets block buffering,
        // so without this nothing reaches the log until about 4 KB pile up.
        setvbuf(stdout, nil, _IOLBF, 0)

        print("[\(Self.timestamp())] daemon started, polling every \(config.pollInterval)s")

        // A launchd agent gets its own Photos grant, separate from the
        // terminal's, so it has to ask under PhotoSync's name. If this
        // fails, each sync fails with the same error and alerts.
        print("[\(Self.timestamp())] checking Photos access (answer the prompt from PhotoSync if one appears)")
        do {
            try await reader.requestAccess()
            print("[\(Self.timestamp())] Photos access granted")
        } catch {
            print("[\(Self.timestamp())] \(error.localizedDescription)")
        }

        // Each element wakes the loop for one sync. Buffering only the newest
        // collapses changes that arrive mid-sync into a single follow-up sync.
        let (wakeups, wake) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        wake.yield() // sync once at startup

        #if canImport(Photos)
        let observer = ChangeObserver(debounceInterval: 2.0) {
            print("[\(DaemonCommand.timestamp())] photo library changed, triggering sync")
            wake.yield()
        }
        _ = observer // keep alive
        #endif

        // Poll as a fallback in case a change notification is missed.
        let ticker = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(interval))
                wake.yield()
            }
        }
        defer { ticker.cancel() }

        // Run the main sync loop.
        for await _ in wakeups {
            LogRotation.rotateIfNeeded(logPath: Paths.logURL.path)

            do {
                try await syncOnce(config: config, client: client, reader: reader, store: store)
                let action = tracker.recordSuccess()
                if action == .recoveryAlert {
                    #if canImport(UserNotifications)
                    try? await Notifier.send(title: "PhotoSync", body: "Sync recovered")
                    #endif
                }
            } catch {
                print("[\(Self.timestamp())] sync error: \(error.localizedDescription)")
                let action = tracker.recordFailure(at: Date(), isAuthError: Self.isAuthError(error))
                if action == .alert {
                    #if canImport(UserNotifications)
                    try? await Notifier.send(title: "PhotoSync", body: "Sync failing: \(error.localizedDescription)")
                    #endif
                }
            }

            // Check if our binary has been replaced (brew upgrade).
            if binaryChanged(binaryPath) {
                print("[\(Self.timestamp())] binary changed, exiting for relaunch")
                throw ExitCode(1)
            }
        }
    }

    private func syncOnce(
        config: SyncConfig, client: SkylightClient, reader: PhotoReading, store: StateStore
    ) async throws {
        let albumIDs = try reader.albumAssetIDs(albumID: config.albumID)
        let records = try store.listAll()
        let plan = SyncEngine.plan(albumAssetIDs: albumIDs, stateRecords: records, force: false)

        let nonPendingCount = records.filter { !$0.pending }.count
        if SyncEngine.massDeleteExceeded(deleteCount: plan.deletes.count, totalLinked: nonPendingCount) {
            print("[\(Self.timestamp())] mass delete blocked: \(plan.deletes.count) of \(nonPendingCount)")
            return
        }

        if plan.uploads.isEmpty && plan.deletes.isEmpty {
            return
        }

        let pendingMessageIDs = Dictionary(uniqueKeysWithValues: records.filter(\.pending).map { ($0.assetID, $0.messageID) })

        // One photo that won't export or upload (say, an original Photos can't download yet) mustn't
        // hold up the rest, so it's skipped and retried next sync. The sync still fails afterwards,
        // so a photo that keeps failing alerts like any other failure.
        var uploadError: Error?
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
                print("[\(Self.timestamp())] uploaded \(assetID) -> \(result.messageID)")
            } catch {
                // Login and Photos access problems fail every photo the same way, so stop there.
                if Self.isAuthError(error) {
                    throw error
                }
                print("[\(Self.timestamp())] upload failed for \(assetID), will retry: \(error.localizedDescription)")
                uploadError = error
            }
        }

        if !plan.deletes.isEmpty {
            try await client.deleteMessages(frameID: config.frameID, ids: plan.deletes.map(\.messageID))
            try store.deleteAll(assetIDs: plan.deletes.map(\.assetID))
            print("[\(Self.timestamp())] deleted \(photos(plan.deletes.count))")
        }

        if let uploadError {
            throw uploadError
        }
    }

    /// Errors that need the user to log in again or grant Photos access, which alert right away.
    private static func isAuthError(_ error: Error) -> Bool {
        error is CredentialError || (error as? PhotoReaderError)?.isAccessError == true
    }

    private func binaryChanged(_ path: String) -> Bool {
        struct StartInfo {
            static let mtime: Date? = {
                guard let attrs = try? FileManager.default.attributesOfItem(atPath: ProcessInfo.processInfo.arguments[0]),
                      let date = attrs[.modificationDate] as? Date else { return nil }
                return date
            }()
        }
        guard let startMtime = StartInfo.mtime,
              let attrs = try? FileManager.default.attributesOfItem(atPath: path),
              let current = attrs[.modificationDate] as? Date else {
            return false
        }
        return current != startMtime
    }

    fileprivate static func timestamp() -> String {
        ISO8601DateFormatter().string(from: Date())
    }
}
