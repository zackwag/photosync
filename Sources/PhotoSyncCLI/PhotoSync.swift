import ArgumentParser
import Foundation

/// The entry point. Swift's async `main` exits the process as soon as the main run loop stops,
/// and AppKit stops it while PhotosUI's shared album window is open, so this restarts it instead.
@main
enum Entry {
    static func main() {
        Task {
            await PhotoSync.main()
            exit(0)
        }
        while true {
            CFRunLoopRun()
        }
    }
}

struct PhotoSync: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "photosync",
        abstract: "Sync an iCloud Photo Album to a Skylight frame.",
        version: appVersion(),
        subcommands: [
            LoginCommand.self,
            SyncCommand.self,
            StatusCommand.self,
            ConfigCommand.self,
            DaemonCommand.self,
            InstallCommand.self,
            UninstallCommand.self,
        ]
    )
}

/// The version stamped into PhotoSync.app's Info.plist, or "dev" outside the app (`swift run`).
/// Resolves symlinks first, since Homebrew runs the binary through one and `Bundle.main` doesn't follow it.
private func appVersion() -> String {
    guard let executable = Bundle.main.executableURL?.resolvingSymlinksInPath() else {
        return "dev"
    }
    // PhotoSync.app/Contents/MacOS/photosync
    let app = executable.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    return Bundle(url: app)?.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev"
}

/// "1 photo" or "N photos".
func photos(_ count: Int) -> String {
    count == 1 ? "1 photo" : "\(count) photos"
}
