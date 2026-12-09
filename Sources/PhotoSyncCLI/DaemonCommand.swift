import ArgumentParser
import Foundation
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
        // Pairs are re-read before each sync, so ones added or deleted with `photosync config` apply
        // without a restart. The poll interval is read once, here.
        let config = try SyncConfig.load(from: Paths.configURL)
        let store = try StateStore(path: Paths.stateURL.path)
        defer { store.close() }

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
                try await syncAll(reader: reader, store: store)
                let action = tracker.recordSuccess()
                if action == .recoveryAlert {
                    #if canImport(UserNotifications)
                    try? await Notifier.send(title: "PhotoSync", body: "Sync recovered")
                    #endif
                }
            } catch {
                let action = tracker.recordFailure(at: Date(), isAuthError: isAuthError(error))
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

    /// Syncs every pair. A pair that fails doesn't stop the others; afterwards the first login or Photos
    /// access error is thrown if there was one, since those alert right away, and otherwise the first error.
    private func syncAll(reader: PhotoReading, store: StateStore) async throws {
        let pairs = try SyncConfig.load(from: Paths.configURL).pairs
        var errors: [Error] = []
        for pair in pairs {
            do {
                // Made per sync, so a new login applies without a restart.
                let service = try frameService(pair.target.type)
                _ = try await syncPair(pair, service: service, reader: reader, store: store, force: false) {
                    print("[\(Self.timestamp())] \(pair.name): \($0)")
                }
            } catch {
                print("[\(Self.timestamp())] \(pair.name): sync error: \(error.localizedDescription)")
                errors.append(error)
            }
        }
        if let error = errors.first(where: isAuthError) ?? errors.first {
            throw error
        }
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
