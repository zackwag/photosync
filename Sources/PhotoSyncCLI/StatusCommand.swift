import ArgumentParser
import Foundation
import State
import Config

struct StatusCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "status",
        abstract: "Show sync status."
    )

    mutating func run() async throws {
        let config = try SyncConfig.load(from: Paths.configURL)
        let store = try StateStore(path: Paths.stateURL.path)
        defer { store.close() }

        if config.pairs.isEmpty {
            print("No pairs set up. Run `photosync config` to pair an album with a frame.")
        }
        for pair in config.pairs {
            let records = try store.listAll(pairID: pair.id)
            let pending = records.filter(\.pending).count
            print(pair.name)
            print("  Album:   \(pair.albumTitle)")
            print("  Frame:   \(pair.target.label)")
            print("  Linked:  \(records.count - pending)")
            if pending > 0 {
                print("  Pending: \(pending)")
            }
        }
        print("Poll:    every \(config.pollInterval)s")
    }
}
