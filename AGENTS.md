# AGENTS.md

## Project overview

PhotoSync syncs iCloud Photo Albums to Skylight and Aura frames as named pairs: one-way push with deletion sync. Apple Photos is the source of truth, read through PhotoKit. Skylight is reached through a Swift REST client in this repo, Aura through the [auraframes-swift](https://github.com/zackwag/auraframes-swift) package.

It's a Swift CLI (`photosync`) that also runs as a launchd daemon. Releases ship it as `PhotoSync.app`, signed with a Developer ID and notarized, through the `zackwag/tap` Homebrew cask.

`docs/design.md` is the source of truth for behavior: the confirmed API facts, the sync algorithm, and the dismissed alternatives. Read the relevant section before changing behavior, and update it in the same PR.

## Setup

- macOS 26+ on Apple silicon to run; building needs Xcode 27 (the macOS 27 SDK), for PhotosUI's shared album creation. PhotoKit requires macOS. CI uses the `xcode-27` runner.
- A Mac with Photos access and a Skylight or Aura login. Logins live in the Keychain (service `photosync`, accounts `skylight` and `aura`); `photosync login` and `photosync login aura` create them.
- `Package.resolved` pins `swift-collections` to 1.6.0: 1.7 doesn't compile on the Swift 6.4 toolchain (it needs an experimental `BorrowingSequence` feature). Keep the pin when updating packages.
- User data lives in `~/Library/Application Support/PhotoSync/` (`config.json` and `state.db`), and the daemon logs to `~/Library/Logs/PhotoSync/daemon.log`.

## Build / Run

```sh
swift build
swift run PhotoSyncCLI <command>
scripts/build-app.sh                    # ad-hoc signed PhotoSync.app in dist/
scripts/build-app.sh -s "Developer ID Application"  # Developer ID signed
scripts/build-app.sh -v 1.2.3 -s "Developer ID Application"  # release build, version stamped into Info.plist
```

A dev build uses the real `~/Library/Application Support/PhotoSync/` (`Paths` doesn't follow `HOME`), alongside an installed daemon. Even `status` opens `state.db` and runs its schema migrations, so don't run a build with a new migration against your live data; test migrations on copies in unit tests.

The Photos permission (TCC) is checked against the binary's code signature. A plain `swift build` is signed ad hoc, so every new build triggers the Photos prompt again. To avoid this, build with the Developer ID and run from `~/Applications`.

## Test

```sh
swift build
swift test
```

## Repository structure

- `Sources/SkylightClient/`: OAuth + REST client for the Skylight API.
- `Sources/SyncEngine/`: Pure diff logic comparing album assets against state.
- `Sources/State/`: SQLite state store mapping photo asset IDs to Skylight message IDs.
- `Sources/Config/`: JSON config, Keychain credentials, file paths.
- `Sources/PhotoReader/`: PhotoKit reader, UTType mapping, change observer.
- `Sources/Notify/`: macOS UserNotifications.
- `Sources/PhotoSyncCLI/`: CLI entry point, all commands, `PairSync.swift` (one pair's sync, shared by `sync` and `daemon`) and `FrameService.swift` (the Skylight and Aura targets).
- `Tests/`: Unit tests for each module. `PhotoSyncCLITests` covers `AuraService` with a stub transport.
- `packaging/`: Info.plist, entitlements, and the app icon. `make-icon.swift` draws the icon, and `scripts/make-icon.sh` regenerates `AppIcon.icns` and `AppIcon.png` from it.
- `scripts/`: build-app.sh, make-icon.sh.
- `docs/`: design.md, plan.md.

## Conventions

- Match the surrounding code's style: doc comments on exported identifiers.
- Errors use typed enums conforming to `LocalizedError`.
- Tests use XCTest with table-driven patterns where appropriate.
- Skylight's API is undocumented; check behavior against a live account before relying on it, and record findings in `docs/design.md`.
- Markdown follows markdownlint with MD013 off.

## Commit and PR conventions

- Conventional Commits: `feat:`, `fix:`, `docs:`, `ci:`, `chore:`, `refactor:`, `test:`.
- PRs are squash-merged; the PR title becomes the commit on `main`.
- Releases use release-please. Don't hand-edit `CHANGELOG.md` or `.release-please-manifest.json`.
