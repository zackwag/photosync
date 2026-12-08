# PhotoSync

Syncs an iCloud Photo Album to a Skylight frame. One album as the single source of truth for multiple displays: add a photo to the album, it shows up on Skylight (and HomeView, and anything else that reads from the album). Remove it from the album, it's removed from Skylight.

One-way push with deletion sync. No Skylight-to-album sync.

## Install

```sh
brew install zackwag/tap/photosync
```

Or download `PhotoSync.zip` from [Releases](https://github.com/zackwag/photosync/releases), unzip, and move `PhotoSync.app` to `~/Applications`.

## Setup

```sh
photosync login    # authenticate with Skylight
photosync config   # pair an album (pick or create one, regular or shared) with a frame
photosync sync --dry-run   # preview
photosync sync     # run it
photosync install  # start the background daemon
```

Syncing to a Skylight Calendar? Turn off its new-photo notifications on the device, or every synced photo pops up a notification on the calendar.

## Commands

| Command | Description |
|---------|-------------|
| `login` | Authenticate with Skylight via OAuth |
| `config` | Interactive setup: add or delete album-to-frame pairs |
| `sync` | One-shot sync of every pair (supports `--dry-run`, `--force`, `--start-fresh`) |
| `status` | Show each pair's sync status |
| `install` | Install the launchd daemon |
| `uninstall` | Remove the launchd daemon |
| `daemon` | Run the sync loop (managed by launchd) |

## How it works

Each pair syncs one album to one frame. An album can feed several frames, one pair each. The daemon watches the albums and compares each against a local SQLite state database that maps album asset IDs to Skylight message IDs, per pair.

- New photos in the album are uploaded to Skylight via presigned S3 URLs.
- Photos removed from the album are deleted from Skylight.
- A safety limit blocks mass deletes (>25% of a pair's linked photos) unless `--force` is passed.
- Crash recovery: uploads are tracked as "pending" in the database. If a crash happens mid-upload, the pending record is retried on the next sync.

## Data locations

| File | Path |
|------|------|
| Config | `~/Library/Application Support/PhotoSync/config.json` |
| State DB | `~/Library/Application Support/PhotoSync/state.db` |
| Daemon log | `~/Library/Logs/PhotoSync/daemon.log` |
| Credentials | macOS Keychain (service: `photosync`) |
| LaunchAgent | `~/Library/LaunchAgents/dev.zackwag.photosync.plist` |

## Building from source

Requires macOS 26+ on Apple silicon, and Xcode 27 to build. Creating a shared album from `config` needs macOS 27; on macOS 26, create it in Photos and pick it in `config`.

```sh
swift build
swift test
scripts/build-app.sh   # ad-hoc signed PhotoSync.app in dist/
```
