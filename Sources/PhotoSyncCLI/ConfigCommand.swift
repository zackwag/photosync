import ArgumentParser
import AppKit
import Foundation
import SkylightClient
import Config
import PhotoReader
import State

struct ConfigCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "config",
        abstract: "Interactive setup: choose an album and a Skylight frame."
    )

    mutating func run() async throws {
        #if canImport(Photos)
        let reader: PhotoReading = PhotoKitReader()
        #else
        fatalError("PhotoSync requires macOS with Photos framework")
        #endif

        // Select album
        try await reader.requestAccess()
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
        let album: (id: String, title: String)
        if albumIndex == 1 {
            let title = try readAlbumName()
            album = (id: try reader.createAlbum(title: title), title: title)
            print("Created album \(title).")
        } else if albumIndex == 2 {
            album = try await createSharedAlbum(reader: reader, existing: Set(sharedAlbums.map(\.id)))
            print("Created shared album \(album.title).")
        } else {
            album = (id: albumList[albumIndex - 3].id, title: albumList[albumIndex - 3].title)
        }

        // Ensure credentials
        let creds: SkylightCredentials
        do {
            creds = try CredentialStore.load()
        } catch {
            print("\nNo Skylight credentials found. Run `photosync login` first.")
            throw ExitCode.failure
        }

        // Select frame
        let client = SkylightClient(token: creds.token, fingerprint: creds.fingerprint)
        let frames = try await client.frames()
        guard !frames.isEmpty else {
            print("No Skylight frames found on this account.")
            return
        }
        print("\nSkylight frames:\n")
        for (i, frame) in frames.enumerated() {
            print("  \(i + 1). \(frame.name)")
        }
        print()
        let frameIndex = try readSelection(prompt: "Select frame", min: 1, max: frames.count)
        let frame = frames[frameIndex - 1]

        // Synced photos belong to the album and frame they were synced for, so switching either
        // needs a confirmation. A new album makes the next sync delete everything synced from the
        // old one, and the mass-delete limit lets a small album through. A new frame would leave the
        // old frame's photos untracked and send their deletes to the wrong frame, so they're removed
        // from the old frame here and sync state starts over.
        let current = try? SyncConfig.load(from: Paths.configURL)
        let store = try StateStore(path: Paths.stateURL.path)
        let synced = try store.listAll()
        if let current, !synced.isEmpty, current.frameID != frame.id {
            print("\nSwitching from \(current.frameName) to \(frame.name) removes the \(photos(synced.count)) PhotoSync")
            print("uploaded to \(current.frameName) now, then the next sync uploads \(album.title) to \(frame.name).")
            guard try confirm("Switch frames?") else {
                print("Config not changed.")
                return
            }
            try await client.deleteMessages(frameID: current.frameID, ids: synced.map(\.messageID))
            try store.deleteAll(assetIDs: synced.map(\.assetID))
            print("Removed \(photos(synced.count)) from \(current.frameName).")
        } else if let current, !synced.isEmpty, current.albumID != album.id {
            print("\nSwitching from \(current.albumTitle) to \(album.title) removes the \(photos(synced.count)) PhotoSync")
            print("uploaded from \(current.albumTitle) from \(current.frameName) on the next sync.")
            guard try confirm("Switch albums?") else {
                print("Config not changed.")
                return
            }
        }

        // Offered at every setup, default no, for a frame that should show only the album.
        let onFrame = try await client.messageIDs(frameID: frame.id)
        var wiped = false
        if !onFrame.isEmpty {
            print("\n\(frame.name) has \(photos(onFrame.count)) on it. Start fresh by deleting all of them,")
            print("including ones PhotoSync didn't upload, so the next sync uploads \(album.title) to an empty frame?")
            if try confirm("Start fresh?") {
                try await wipeFrame(client: client, frameID: frame.id, messageIDs: onFrame, store: store)
                wiped = true
                print("Deleted \(photos(onFrame.count)) from \(frame.name).")
            }
        }

        let config = SyncConfig(albumID: album.id, albumTitle: album.title, frameID: frame.id, frameName: frame.name)
        try SyncConfig.save(config, to: Paths.configURL)
        print("\nConfig saved: \(album.title) -> \(frame.name)")
        if wiped || current?.albumID != album.id || current?.frameID != frame.id {
            try restartDaemon()
        }
        // The frames API doesn't say which devices are calendars, so this goes to everyone.
        print("If \(frame.name) is a Skylight Calendar, turn off its new-photo notifications on the device,")
        print("or every synced photo pops up a notification on the calendar.")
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

    /// Restarts the daemon, if installed, since it reads the config only at startup and would
    /// otherwise keep syncing the old album until the next reboot or upgrade.
    private func restartDaemon() throws {
        guard FileManager.default.fileExists(atPath: Launchd.plistURL.path) else {
            return
        }
        let result = try shell("launchctl", "kickstart", "-k", "gui/\(getuid())/\(Launchd.label)")
        if result.status == 0 {
            print("Restarted the daemon so it syncs the new config.")
        } else {
            print("Couldn't restart the daemon: \(result.output.trimmingCharacters(in: .whitespacesAndNewlines))")
            print("Restart it with `launchctl kickstart -k gui/$(id -u)/\(Launchd.label)` so it picks up the new config.")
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
