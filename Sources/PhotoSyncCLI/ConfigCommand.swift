import ArgumentParser
import Foundation
import SkylightClient
import Config
import PhotoReader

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
        // Numbered in display order: 1 is "create", then my albums, then shared albums.
        let albumList = myAlbums + sharedAlbums
        print("Create New\n")
        print("  1. Create a new album")
        for (heading, section, offset) in [("My Albums", myAlbums, 2), ("Shared Albums", sharedAlbums, 2 + myAlbums.count)] {
            print("\n\(heading)\n")
            if section.isEmpty {
                print("  (none)")
            }
            for (i, album) in section.enumerated() {
                print("  \(offset + i). \(album.title) (\(photos(album.photoCount)))")
            }
        }
        print()
        let albumIndex = try readSelection(prompt: "Select album", min: 1, max: albumList.count + 1)
        let album: (id: String, title: String)
        if albumIndex == 1 {
            let title = try readAlbumName()
            album = (id: try reader.createAlbum(title: title), title: title)
            print("Created album \(title).")
        } else {
            album = (id: albumList[albumIndex - 2].id, title: albumList[albumIndex - 2].title)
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

        let config = SyncConfig(albumID: album.id, albumTitle: album.title, frameID: frame.id, frameName: frame.name)
        try SyncConfig.save(config, to: Paths.configURL)
        print("\nConfig saved: \(album.title) -> \(frame.name)")
        // The frames API doesn't say which devices are calendars, so this goes to everyone.
        print("If \(frame.name) is a Skylight Calendar, turn off its new-photo notifications on the device,")
        print("or every synced photo pops up a notification on the calendar.")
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
