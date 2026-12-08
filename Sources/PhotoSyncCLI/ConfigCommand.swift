import ArgumentParser
import AppKit
import Foundation
import Config
import PhotoReader
import State

struct ConfigCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "config",
        abstract: "Interactive setup: pair albums with frames."
    )

    mutating func run() async throws {
        #if canImport(Photos)
        let reader: PhotoReading = PhotoKitReader()
        #else
        fatalError("PhotoSync requires macOS with Photos framework")
        #endif
        try await reader.requestAccess()

        while true {
            let config = try loadConfig()
            print()
            if config.pairs.isEmpty {
                print("No sync pairs set up.")
            } else {
                print("Sync pairs:")
                for pair in config.pairs {
                    print("  \(pair.label)")
                }
            }
            print("\nn) New pair")
            if !config.pairs.isEmpty {
                print("d) Delete pair")
            }
            print("q) Quit")
            print("> ", terminator: "")
            // End of input quits, like q.
            guard let choice = readLine(strippingNewline: true) else {
                return
            }
            switch choice.trimmingCharacters(in: .whitespaces).lowercased() {
            case "n":
                try await newPair(config: config, reader: reader)
            case "d" where !config.pairs.isEmpty:
                try await deletePair(config: config)
            case "q":
                return
            default:
                continue
            }
        }
    }

    private func loadConfig() throws -> SyncConfig {
        do {
            return try SyncConfig.load(from: Paths.configURL)
        } catch ConfigError.notFound {
            return SyncConfig()
        }
    }

    private func newPair(config: SyncConfig, reader: PhotoReading) async throws {
        print()
        let album = try await pickAlbum(reader: reader)

        // Frames from every service that's logged in.
        var targets: [SyncTarget] = []
        for kind in [SyncTarget.Kind.skylight, .aura] {
            do {
                targets += try await frameService(kind).targets()
            } catch let error as CredentialError {
                if case .notFound = error {
                    continue
                }
                throw error
            }
        }
        guard !targets.isEmpty else {
            print("\nNo frames found. Log in with `photosync login` (Skylight) or `photosync login aura` first.")
            throw ExitCode.failure
        }
        print("\nFrames:\n")
        for (i, target) in targets.enumerated() {
            // Two pairs on one frame would delete each other's photos, so a frame belongs to one pair.
            let owner = config.owner(of: target).map { " (used by \($0.name))" } ?? ""
            print("  \(i + 1). \(target.label)\(owner)")
        }
        print()
        var target: SyncTarget
        while true {
            target = targets[try readSelection(prompt: "Select frame", min: 1, max: targets.count) - 1]
            guard let owner = config.owner(of: target) else {
                break
            }
            print("\(owner.name) already syncs to \(target.frameName). Delete that pair first, or pick another frame.")
        }

        let name = try readPairName(config: config, default: config.uniqueName(slug(album.title)))
        let pair = SyncPair(name: name, albumID: album.id, albumTitle: album.title, target: target)

        // Offered for every new pair, default no, for a frame that should show only the album.
        let service = try frameService(target.type)
        let onFrame = try await service.photoCount(frameID: target.frameID)
        let store = try StateStore(path: Paths.stateURL.path)
        defer { store.close() }
        if onFrame > 0 {
            print("\n\(target.frameName) has \(photos(onFrame)) on it. Start fresh by removing all of them,")
            print("including ones PhotoSync didn't upload, so the first sync uploads \(album.title) to an empty frame?")
            if try confirm("Start fresh?") {
                try await wipeFrame(pair, service: service, store: store)
                print("Removed \(photos(onFrame)) from \(target.frameName).")
            }
        }

        // Reloaded in case the file changed while this was waiting on input.
        var latest = try loadConfig()
        latest.pairs.append(pair)
        try SyncConfig.save(latest, to: Paths.configURL)
        print("\nSaved \(pair.label)")
        print("The daemon picks it up on its next sync, or run `photosync sync` now.")
        switch target.type {
        case .skylight:
            // The frames API doesn't say which devices are calendars, so this goes to every Skylight frame.
            print("If \(target.frameName) is a Skylight Calendar, turn off its new-photo notifications on the device,")
            print("or every synced photo pops up a notification on the calendar.")
        case .aura:
            print("Aura may notify \(target.frameName)'s other members about each synced photo, like photos added in the app.")
        }
    }

    private func deletePair(config: SyncConfig) async throws {
        print()
        for (i, pair) in config.pairs.enumerated() {
            print("  \(i + 1). \(pair.label)")
        }
        print()
        let pair = config.pairs[try readSelection(prompt: "Delete pair", min: 1, max: config.pairs.count) - 1]
        guard try confirm("Delete \(pair.name)?") else {
            return
        }
        let store = try StateStore(path: Paths.stateURL.path)
        defer { store.close() }
        let synced = try store.listAll(pairID: pair.id)
        if !synced.isEmpty, try confirm("Also remove the \(photos(synced.count)) it synced from \(pair.target.frameName)?") {
            try await frameService(pair.target.type).delete(frameID: pair.target.frameID, ids: synced.map(\.messageID))
            print("Removed \(photos(synced.count)) from \(pair.target.frameName).")
        }
        // Without its pair, the state can't be used again: a new pair gets a new ID.
        try store.deleteAll(pairID: pair.id)
        var latest = try loadConfig()
        latest.pairs.removeAll { $0.id == pair.id }
        try SyncConfig.save(latest, to: Paths.configURL)
        print("Deleted \(pair.name).")
    }

    /// Lists albums in three sections (Create New, My Albums, Shared Albums) and returns the one picked or created.
    private func pickAlbum(reader: PhotoReading) async throws -> (id: String, title: String) {
        let allAlbums = try reader.albums()
        let myAlbums = allAlbums.filter { !$0.shared }
        let sharedAlbums = allAlbums.filter { $0.shared }
        // Numbered in display order: 1 and 2 create, then my albums, then shared albums.
        let albumList = myAlbums + sharedAlbums
        print("Create New\n")
        print("  1. Create a new album")
        print("  2. Create a new shared album")
        for (heading, section, offset) in [("My Albums", myAlbums, 3), ("Shared Albums", sharedAlbums, 3 + myAlbums.count)] {
            print("\n\(heading)\n")
            if section.isEmpty {
                print("  (none)")
            }
            for (i, album) in section.enumerated() {
                print("  \(offset + i). \(album.title) (\(photos(album.photoCount)))")
            }
        }
        print()
        let albumIndex = try readSelection(prompt: "Select album", min: 1, max: albumList.count + 2)
        if albumIndex == 1 {
            let title = try readAlbumName()
            let id = try reader.createAlbum(title: title)
            print("Created album \(title).")
            return (id: id, title: title)
        }
        if albumIndex == 2 {
            let album = try await createSharedAlbum(reader: reader, existing: Set(sharedAlbums.map(\.id)))
            print("Created shared album \(album.title).")
            return album
        }
        return (id: albumList[albumIndex - 3].id, title: albumList[albumIndex - 3].title)
    }

    private func readPairName(config: SyncConfig, default name: String) throws -> String {
        while true {
            print("Pair name [\(name)]: ", terminator: "")
            guard let line = readLine(strippingNewline: true) else {
                throw ValidationError("no input provided")
            }
            let entered = line.trimmingCharacters(in: .whitespaces)
            if entered.isEmpty {
                return name
            }
            if config.pairs.contains(where: { $0.name == entered }) {
                print("There's already a pair named \(entered).")
                continue
            }
            return entered
        }
    }

    /// Creates a shared album through Photos' own creation sheet, which needs macOS 27.
    /// On older systems, sends the user to Photos and exits.
    private func createSharedAlbum(reader: PhotoReading, existing: Set<String>) async throws -> (id: String, title: String) {
        guard #available(macOS 27, *) else {
            print("\nCreating shared albums here needs macOS 27. Create it in Photos with File > New Shared Album,")
            print("then run `photosync config` again and pick it under Shared Albums.")
            NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Photos.app"))
            throw ExitCode.failure
        }
        print("\nFinish creating the album in the window that opened.")
        guard let identifier = try await PhotoSyncCLI.createSharedAlbum() else {
            print("No shared album created.")
            throw ExitCode.failure
        }
        // Photos lists the new album asynchronously, so give it a few seconds. The identifier Photos
        // reports may not be a PhotoKit local identifier, so also accept whichever shared album is new.
        for _ in 0..<10 {
            let shared = try reader.albums().filter(\.shared)
            if let created = shared.first(where: { $0.id == identifier }) ?? shared.first(where: { !existing.contains($0.id) }) {
                return (id: created.id, title: created.title)
            }
            try await Task.sleep(for: .seconds(1))
        }
        print("Created the shared album, but Photos hasn't listed it yet.")
        print("Run `photosync config` again and pick it under Shared Albums.")
        throw ExitCode.failure
    }

    private func readSelection(prompt: String, min: Int, max: Int) throws -> Int {
        while true {
            print("\(prompt) [\(min)-\(max)]: ", terminator: "")
            guard let line = readLine(strippingNewline: true) else {
                throw ValidationError("no input provided")
            }
            guard let n = Int(line), n >= min, n <= max else {
                print("Invalid selection. Try again.")
                continue
            }
            return n
        }
    }

    private func readAlbumName() throws -> String {
        while true {
            print("Album name: ", terminator: "")
            guard let line = readLine(strippingNewline: true) else {
                throw ValidationError("no input provided")
            }
            let name = line.trimmingCharacters(in: .whitespaces)
            if !name.isEmpty {
                return name
            }
            print("Album name can't be empty.")
        }
    }
}
