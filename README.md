# PhotoSync

Keeps your Skylight and Aura photo frames in sync with iCloud Photo Albums. Add a photo to an album in Photos and it shows up on the frame. Remove it and it comes off the frame.

The album is the source of truth, so anything else that reads it (an Apple TV, HomeView, the people you shared it with) shows the same photos. Sync is one-way: nothing on the frames comes back to the album.

## Features

- **Skylight and Aura.** Pair any album with any frame you can see in either service. One album can feed several frames.
- **Deletes sync too.** Only photos PhotoSync uploaded are ever removed, and a pair stops if a sync would delete more than `max(5, 25%)` of its photos, unless you pass `--force`.
- **Runs in the background.** A launchd agent picks up album changes within seconds, and polls every 5 minutes as a backup.
- **Tells you when something's wrong.** A macOS notification after 10 minutes of failed syncs, or right away if a login expires or Photos access is turned off, and another when it recovers.
- **Crash-safe.** An upload interrupted halfway is cleaned up on the next sync, so a photo is never duplicated on a frame.

## Install

```sh
brew install --cask zackwag/tap/photosync
```

Or download `PhotoSync.zip` from [Releases](https://github.com/zackwag/photosync/releases), unzip it, and move `PhotoSync.app` to `~/Applications`.

Needs macOS 26 or later on Apple silicon. Creating a shared album from `photosync config` needs macOS 27; on macOS 26, create it in Photos first.

## Setup

```sh
photosync login            # Skylight
photosync login aura       # Aura: email and password
photosync config           # pair an album with a frame
photosync sync --dry-run   # see what would change
photosync sync             # sync once
photosync install          # sync in the background from now on
```

`config` lists the frames from every service you're logged in to. Pick an album (or create one, regular or shared) and a frame, and choose whether to remove the photos already on the frame first ("start fresh"). Run it again to add or delete pairs.

After `install`, macOS asks for Photos access once more, this time for PhotoSync itself. Allow full access: PhotoSync won't sync with limited access, since photos it can't see would look like photos removed from the album.

### Skylight notes

Skylight Calendars pop up a notification for every new photo. Turn that off on the device if you're syncing a big album.

### Aura notes

- Only the Aura session is saved, in the Keychain. Your password isn't. If Aura signs PhotoSync out, you get a notification; run `photosync login aura` again.
- Aura may notify the frame's other members about each synced photo, as it does for photos added in the app.
- Photos are uploaded as full-size JPEGs, rotated upright, with their date taken.
- Start fresh takes everyone's photos off an Aura frame, but doesn't delete them from their owners' accounts.

## Commands

| Command | Description |
| --- | --- |
| `login [skylight\|aura]` | Log in to Skylight (default, in the browser) or Aura |
| `config` | Add or delete album-to-frame pairs |
| `sync` | Sync every pair once. `--dry-run` previews, `--force` skips the delete limit, `--start-fresh` clears the frames first |
| `status` | Show each pair and how many photos it has synced |
| `install` | Install and start the background agent |
| `uninstall` | Stop and remove the background agent |
| `daemon` | The sync loop the agent runs; you don't need to run it yourself |

## How it works

PhotoSync reads albums through PhotoKit and keeps a SQLite database of which album photo became which frame photo, per pair. Each sync compares the album to that database: new photos are exported and uploaded, and photos gone from the album are deleted from the frame. Photos on the frame that PhotoSync didn't upload are left alone (except by start fresh, which asks first).

Each upload is recorded as pending before it starts and confirmed after, so an interrupted upload is removed and redone on the next sync rather than duplicated. A photo that fails to export (say, Photos is still downloading the original from iCloud) is skipped and retried; the rest of the sync carries on.

Skylight is reached through a client in this repo. Aura uses [auraframes-swift](https://github.com/zackwag/auraframes-swift). Neither service has a public API, so either could break PhotoSync with a change on their end. [`docs/design.md`](docs/design.md) has the API details, checked against live accounts, and the reasoning behind the design.

## Files

| What | Where |
| --- | --- |
| Config | `~/Library/Application Support/PhotoSync/config.json` |
| Sync state | `~/Library/Application Support/PhotoSync/state.db` |
| Daemon log | `~/Library/Logs/PhotoSync/daemon.log` |
| Logins | macOS Keychain, service `photosync` |
| Background agent | `~/Library/LaunchAgents/dev.zackwag.photosync.plist` |

`brew uninstall --zap zackwag/tap/photosync` removes the agent, config, state and logs. The Keychain logins stay; delete them in Keychain Access.

## Building from source

Needs Xcode 27.

```sh
swift build
swift test
scripts/build-app.sh   # ad-hoc signed PhotoSync.app in dist/
```

Photos access is tied to the app's code signature, so an ad-hoc build asks for it again after every rebuild. A dev build also uses your real config and state, not a copy.
