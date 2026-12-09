# PhotoSync design

How PhotoSync keeps iCloud Photo Albums and Skylight and Aura frames' photos in sync — one-way, album to frame.

## Goals

- Watch iCloud Photo Albums and push each one's photos to one or more frames, on Skylight or Aura. A photo added to an album appears on its frames. A photo removed from the album is deleted from them.
- The album is the single source of truth. The same album can also feed an Apple HomeView natively, so the user manages one collection for multiple displays.
- Run as a launchd daemon, like remindersync, with the same signing, notarization and Homebrew cask distribution.

## Non-goals

- Two-way sync. Photos added directly on a frame (via the Skylight or Aura app, or email) are not pulled back into the album.
- Video sync. The Skylight and Aura APIs accept video, but the upload and display behavior is unverified. Photos only for now.
- Captions, albums on the frame service's side, slideshow settings, or likes. Just the photos.

## Facts this is built on

From the Skylight Android APK (v2.32.0, decompiled with jadx), confirmed against a live account (spike, 2026-11-16):

| Fact | Consequence |
| --- | --- |
| Skylight calls photos "messages". `GET /api/frames/{id}/messages/all_ids` returns JSON:API `{"data": [{"id": "...", "type": "id"}, ...]}` — just IDs, no per-message metadata. | We can diff what's on the frame against what we've uploaded. State must store the mapping; `all_ids` alone can't correlate back to an asset. |
| `GET /api/frames/{id}/messages/{msgId}` returns `type: "message_detail"` with `asset_bucket`, `asset_key`, `asset_url` (CloudFront signed), `asset_type`, `caption`, `sender_name`, `from_email`, `created_at`, `download_token`. | Useful for debugging but not needed in the sync loop. |
| `POST /api/upload_urls?request_source=android_share` with `{"ext":"jpg","frame_ids":["id"]}` returns `{"data":[{"url":"<presigned S3 URL>","key":"<s3key>","get_url":"<presigned read URL>"}]}`. The presigned URL embeds the pre-allocated message ID in `x-amz-meta-recipient_message_ids=<id>`. | Upload is two HTTP calls. The message ID is known before the PUT, so state can be written optimistically. |
| `PUT <presigned URL>` with raw image bytes (Content-Type `image/jpeg`) uploads to `po-box-production` S3. The backend asynchronously moves it to `darkroom-production` with a CloudFront URL. The message appears in `all_ids` within ~5 seconds. | No registration call needed — the S3 PUT alone triggers backend processing. |
| Images must be large enough for backend processing. A 78-byte or 223-byte PNG never appears; a 15 KB 640x480 JPEG appears within 5 seconds. | Upload original photo bytes, not thumbnails. Minimum viable size is unclear but real photos (hundreds of KB to several MB) will be fine. |
| `DELETE /api/frames/{id}/messages/destroy_multiple` with JSON body `{"message_ids":["id1","id2"]}` returns the deleted IDs as a JSON array `["id1","id2"]`. | Deletion sync works. Batch deletes are supported. |
| The native Android upload path does no image resizing or compression. Files go up as-is. | We upload the original asset bytes. The frame or Skylight's backend handles display sizing. |
| Max per upload batch: 50 images. | Uploads are sequential (one presigned URL per call). The 50-image limit is on the Android share sheet, not the API. |
| Skylight OAuth is PKCE authorization code flow against `app.ourskylight.com/oauth/authorize` with `client_id=skylight-mobile`, `scope=everything`, redirect to `https://ourskylight.com/welcome`. The user copies the `?code=` from the browser. Refresh via `POST /oauth/token`. | Reimplemented in Swift with URLSession. Same flow as the Go client. |
| Skylight rejects requests without a browser-like User-Agent and requires `Skylight-Api-Version: 2026-05-01` and `Authorization: Bearer` headers. | The Swift client mirrors the Go client's headers. |
| PhotoKit's `PHPhotoLibrary.shared().register(_:)` delivers change notifications when the album's contents change (adds, removes, edits). | The daemon reacts to changes instead of polling. A poll interval is the fallback. |
| Photos access (TCC) is checked against the binary's code signature, same as Reminders access in remindersync. A Developer ID signature makes the grant stable across builds. | Same app bundle, signing, and install pattern as remindersync. |
| `PHAsset.localIdentifier` is stable across app launches and iCloud sync. | Used as the key in state to track which assets have been uploaded. |
| `PHImageManager.requestImageDataAndOrientation` returns the full-resolution image data and UTType. | Used to get the bytes for upload. HEIC assets are uploaded as-is (the Skylight app maps heif→heic, so the frame accepts it). |

### Aura

Aura's API (`api.pushd.com`) is reached through [auraframes-swift](https://github.com/zackwag/auraframes-swift), generated from an OpenAPI spec recovered from the Aura Android app (4.7.4570) and checked against a live account. The facts PhotoSync relies on:

| Fact | Consequence |
| --- | --- |
| Login is email and password (`POST /v5/login.json`). The `auth_token` is an opaque 32-character hex string, not a JWT, and the response has no expiry. The app has no refresh flow and never stores the password; any `401` whose body has `"logout": true` signs the user out. (Checked 2026-12-06.) | `login aura` keeps the token and device IDs in the Keychain, never the password. A `401` is a sign-out: the pair fails with an auth error, which alerts right away, until `photosync login aura` is run again. |
| Uploading is three calls: an S3 `PUT` to `images.senseapp.co` with credentials from Aura's unauthenticated Cognito identity pool, `batchUpdateAssets` with the S3 key and a `local_identifier` the client chooses, then `selectFrameAssets` to put the asset on a frame. Verified live. | `AuraClient.uploadPhoto` does the first two; PhotoSync then selects the asset on the pair's frame. |
| `selectFrameAssets` with just an `asset_id` returns `200` and does nothing; it needs the owner's `user_id` too. | Every select and remove sends both. |
| Uploads are JPEG: the key is `<uuid>.jpg` and the app sends `image/jpeg`. | PhotoSync re-encodes every photo as an upright JPEG (ImageIO, quality 0.9, full size, orientation applied and metadata kept) and sends the asset's creation date as `taken_at`. |
| Uploaded photos are publicly readable by their random S3 key, as the app's are. | Same exposure as uploading through the app. |
| `DELETE /v5/assets/{id}.json` and `POST /v5/assets/destroy_by_local_identifier.json` delete an asset: it `404`s and its S3 object stops being publicly readable within a second. Neither is in the Android app; they come from third-party clients of the iOS app, and both were verified live (2026-12-06). `removeFrameAssets` only takes an asset off a frame. | Deletion sync deletes PhotoSync's uploads outright. |
| Adding a photo to a frame may post an "added a photo" activity and notify the frame's members, as adding through the app does. | `config` warns about it for Aura pairs. |

## Architecture

```text
                                                ┌──Skylight API──▶ Skylight frame
iCloud Photo Album ──PhotoKit──▶ PhotoSync daemon ┤
                                       │          └──Aura API──────▶ Aura frame
                                   state.db
                         (pair, asset ID → photo ID)
```

One-way push. The daemon reads the album, diffs against its state, uploads new photos, deletes removed ones, and updates state. PhotoKit change notifications trigger a sync; a configurable poll interval is the fallback.

### Packages (Swift)

- **PhotoSyncCLI**: the executable target (Swift Package Manager, `Package.swift`). One file per command group (`sync`, `login`, `config`, `install`, `status`), plus the entry point. Uses `swift-argument-parser` for the CLI.
- **SkylightClient**: the Skylight API client. OAuth PKCE login, token refresh, upload (presigned URL flow), list messages, delete messages, list frames. Mirrors the Go `skylight/` package's auth and request patterns. Pure `URLSession`, no dependencies.
- **PhotoReader**: reads a Photo Album's assets via PhotoKit. Lists assets, fetches image data, observes changes.
- **SyncEngine**: the diff logic. Given the album's asset IDs and the state's mappings, produces a plan: uploads and deletes. No PhotoKit or Skylight dependency — takes arrays and returns actions, testable in isolation.
- **State**: SQLite state store via the raw SQLite3 C API (ships with macOS, no dependency). Maps `(asset_local_identifier)` → `(skylight_message_id, uploaded_at)`. One table, simple keyed lookups — GRDB would be overkill.
- **Config**: reads and writes `config.json` via `Codable`/`JSONDecoder` (built-in, no TOML dependency), and the Keychain logins.
- **FrameService** (in PhotoSyncCLI): the one interface the sync uses for a target: list frames, count and clear a frame's photos, upload, delete. `SkylightService` wraps SkylightClient; `AuraService` wraps auraframes-swift and rewrites its errors before they're logged, since the OpenAPI runtime's errors describe the whole request, auth token included.

### State

SQLite in `~/Library/Application Support/PhotoSync/state.db`:

```sql
CREATE TABLE photo (
    pair_id     TEXT NOT NULL,  -- SyncPair.id from config.json
    asset_id    TEXT NOT NULL,  -- PHAsset.localIdentifier
    message_id  TEXT NOT NULL,  -- the target's photo ID: Skylight message ID, or the Aura local identifier PhotoSync chose
    pending     INTEGER NOT NULL DEFAULT 0,  -- 1 = upload_urls called, PUT not confirmed
    PRIMARY KEY (pair_id, asset_id)
);
```

One row per photo per pair, so an album feeding two frames has a row for each. `pending` is set to 1 between getting the presigned URL and confirming the PUT, so a crash mid-upload can be detected and retried without duplicates.

The schema version is in `PRAGMA user_version`. Version 0 had no `pair_id` and keyed rows on `asset_id` alone. Opening a version-0 database rebuilds the table in one transaction and gives its rows the pair ID `default`, which is the ID the config gives the pair it converts from a pre-pairs config (below). Since both sides use the same fixed ID, the two conversions don't depend on each other's order, and a crash between them loses nothing. The conversion is one-way: a release from before pairs can't insert into the new table, since `pair_id` has no default.

### Configuration

`~/Library/Application Support/PhotoSync/config.json` holds named pairs, each one album synced to one target:

```json
{
  "pairs": [
    {
      "id": "6F1D2C1E-6C2C-4F7E-9B1A-0F0D7D0B9A11",
      "name": "kitchen",
      "album_id": "AF2E8C3B-1234-5678-9ABC-DEF012345678/L0/040",
      "album_title": "Kitchen",
      "target": {
        "type": "skylight",
        "frame_id": "5760005",
        "frame_name": "Living Room"
      }
    }
  ],
  "poll_interval": 300
}
```

The model is remindersync's: an album can feed several pairs, but a target belongs to one pair, since two pairs on one frame would each delete the other's photos as "not in my album". State is keyed on the pair's `id`, a random UUID, so renaming a pair keeps its state. `album_title` and `frame_name` are display-only. `target.type` is `skylight` for now; it's the extension point for other frame services.

A config written before pairs had `album_id`, `album_title`, `frame_id` and `frame_name` at the top level. Loading one converts it in memory to a single Skylight pair with ID `default` and a name slugged from the album title (`Skylight Calendar Photos` becomes `skylight-calendar-photos`), and the next save writes the new shape.

JSON rather than TOML: Swift has built-in `Codable`/`JSONDecoder`, so no third-party parser dependency.

`photosync config` lists the pairs and offers `n) New pair`, `d) Delete pair`, `q) Quit`, like remindersync. There's no edit: changing a pair's album or frame is a delete and a new pair. A new pair walks through:

1. List Photo Albums via PhotoKit, let the user pick one or create a new one. The menu has three sections (Create New, My Albums, Shared Albums) and each album shows its photo count, since album titles aren't unique. Regular albums are created with `PHAssetCollectionChangeRequest.creationRequestForAssetCollection(withTitle:)` after prompting for a name. Shared albums use PhotosUI's `PHSharedAlbumCreationViewController` (macOS 27+), the only public way to create one: Photos' AppleScript `make` command can't, and core PhotoKit has no shared-album creation request. It's a view controller, not a headless API, so `config` briefly turns into an AppKit app to show it in a window, and the user sets the title and invitees there. Two run loop details make that work from a CLI: the window's events are pumped one at a time with `Task.yield()` in between, because a nested `NSApp.run()` inside a main-actor job blocks the main dispatch queue and PhotosUI's view never draws; and the entry point restarts the main run loop itself instead of using Swift's async `main`, which calls `exit(0)` as soon as AppKit stops that run loop. The result's `albumIdentifier` isn't documented as a PhotoKit local identifier, so `config` matches it against the album list and otherwise takes the shared album that wasn't there before, retrying for a few seconds while Photos lists it. On macOS 26, `config` opens Photos and asks the user to create the album there (File > New Shared Album) and re-run `config`.
1. List the frames of every service that's logged in (Skylight's `GET /api/frames`, Aura's `listFrames`) as `Name (Skylight)` or `Name (Aura)`, marking any that another pair already uses, and refuse those. If no service is logged in, stop and point at `photosync login` and `photosync login aura`.
1. Name the pair, defaulting to the album title slugged and made unique (`kitchen`, then `kitchen-2`).
1. If the frame already has photos, offer to start fresh (default no): remove every photo on it, including ones PhotoSync didn't upload, so the first sync uploads the album to an empty frame. On Skylight that deletes them. On Aura it takes them off the frame with `removeFrameAssets` (owner ID included, 100 per request), and they stay in their owners' accounts, since other members' photos aren't PhotoSync's to delete. `photosync sync --start-fresh` does the same for existing pairs, after its own confirmation for each. It's a one-time wipe, not a mode: photos people send to the frame later are left alone.
1. Save, re-reading the file first so nothing written meanwhile is lost. The daemon picks the pair up on its next sync.
1. For a Skylight frame, recommend turning off new-photo notifications if it's a Skylight Calendar. The frames API doesn't distinguish calendars from frames, so the tip prints for every Skylight frame. For an Aura frame, warn that Aura may notify the frame's other members about each synced photo.

Deleting a pair asks first (default no), then offers to remove the photos it synced from its frame (default no), and drops its state either way: the state can't be reused, since a new pair gets a new ID.

The pre-pairs `config` instead edited the one album and frame in place, which needed confirmations for switching albums (the next sync deletes everything from the old album) and frames (the old frame's photos would be left untracked), and a daemon restart. With pairs, both switches are a delete and a new pair, where the delete offers to remove the old photos and the new pair offers to start fresh.

Credentials (Skylight access + refresh token, device fingerprint) go in the Keychain under service `photosync`.

## Sync algorithm

For each run:

Each run re-reads `config.json` and syncs the pairs in order. A pair that fails doesn't stop the others. For each pair:

1. **Read the album.** Fetch all `PHAsset` objects in the pair's album. If the album doesn't exist (deleted or ID changed), stop with an error.
2. **Read state.** Load the pair's `(asset_id, message_id)` rows from SQLite.
3. **Diff.**
   - **New**: asset in album, not in state → upload.
   - **Removed**: asset in state, not in album → delete from Skylight.
   - **Present in both**: no action.
4. **Upload new photos.** For each new asset:
   - Fetch image data via `PHImageManager.requestImageDataAndOrientation`.
   - Determine extension from the UTType (jpg, heic, png).
   - `POST /api/upload_urls` with `{"ext":"<ext>","frame_ids":["<frameId>"]}`.
   - Parse the message ID from the presigned URL's `x-amz-meta-recipient_message_ids` query parameter.
   - `PUT` the raw bytes to the presigned URL with `Content-Type: image/<ext>`.
   - Insert `(asset_id, message_id)` into state. The message ID is known before the PUT, so state can be written between the two calls for crash safety (see below).
5. **Delete removed photos.** Collect all `message_id` values for removed assets. `DELETE /api/frames/{id}/messages/destroy_multiple` with `{"message_ids":["id1","id2",...]}`. Delete the state rows.
6. **Wait** for the next PhotoKit change notification or poll interval.

### Crash recovery

The message ID is embedded in the presigned URL (from `upload_urls`), so it's known before the PUT. The upload sequence for each photo:

1. `POST upload_urls` → parse message ID from presigned URL.
2. Insert `(asset_id, message_id)` into state with a `pending` flag.
3. `PUT` bytes to presigned URL.
4. Clear the `pending` flag.

If the process dies:

- After step 2, before step 3: the state row exists with `pending`, and the message doesn't exist on Skylight (the PUT never happened).
- After step 3, before step 4: the photo is on Skylight, and the state row has the right message ID but is still `pending`.

The next sync can't cheaply tell these apart: a new message takes ~5 seconds to show up in `all_ids`, so checking right after a crash could miss it. Instead it handles both the same way: delete the recorded message ID (a no-op returning `[]` in the first case), then re-upload with a new presigned URL, which rewrites the row with the new message ID. Worst case the photo is replaced on Skylight, never duplicated.

Deletes that didn't commit are retried. Deleting an already-deleted message returns the empty array `[]`, which is fine.

Aura works the same way with a different ID. Its asset ID only exists after `batchUpdateAssets`, but the `local_identifier` is PhotoSync's own (`photosync-<uuid>`), so that's what's recorded as pending before the S3 `PUT` and stored as the photo's ID. A pending row's photo is removed with `destroyAssetByLocalIdentifier`, which also covers an upload that died before the asset existed: a `404` there counts as already gone.

### Safety limits

- **Dry run.** `photosync sync --dry-run` prints the plan and writes nothing.
- **Start fresh asks first.** It's the only operation that removes photos PhotoSync didn't upload, so `config` and `sync --start-fresh` both show the count on the frame and ask `[y/N]` before deleting. `sync --start-fresh --dry-run` prints the count and the upload plan without asking. The mass-delete limit doesn't apply, since the user has just confirmed the count.
- **Mass delete limit.** If a pair's sync would delete more than `max(5, 25%)` of its synced photos, skip that pair and report. `sync --force` overrides. Protects against an album that got wiped or an iCloud sync hiccup that temporarily empties it.
- **All-or-nothing reads.** A PhotoKit error aborts the sync. An empty album that previously had photos is suspicious and logged as a warning (but allowed, since someone might intentionally clear it).
- **One bad photo doesn't block the rest.** Reading the album is all-or-nothing, but a single photo that fails to export or upload (for example, an original Photos is still downloading from iCloud) is skipped, both in `sync` and the daemon, and retried on the next sync. Deletes still run. The daemon then counts the sync as failed, so a photo that keeps failing alerts after 10 minutes like any other failure. Login and Photos access errors stop the sync instead, since they'd fail every photo.
- **Full Photos access only.** Without access, PhotoKit returns empty fetch results instead of an error, and with limited access it returns only the photos the user picked. Either would read as photos removed from the album and turn into deletes. So every read checks the authorization status first, and anything other than full access (`.authorized`) stops the sync with an error. `config` and `sync` ask for access if it hasn't been decided yet.

## Running it

`photosync daemon` syncs every pair at start, then on:

- **PhotoKit change notifications**, debounced by 2 seconds (same as remindersync's EventKit debounce).
- **Poll fallback**, every 5 minutes by default. PhotoKit notifications should catch everything, but iCloud sync delays or edge cases might miss a change.

The daemon is a launchd user agent, same pattern as remindersync:

- `~/Library/LaunchAgents/dev.zackwag.photosync.plist`
- `KeepAlive` for restart on crash, no restart on clean exit
- Aqua session only (TCC prompt needs a GUI session)
- Logs to `~/Library/Logs/PhotoSync/daemon.log`, same rotation (5 MB, one backup)
- `photosync install` loads the agent. A run from a terminal is granted Photos access through the terminal app, which doesn't cover the daemon, so the daemon asks for access itself when it starts, and the prompt names PhotoSync. Until it's granted, each sync fails with an access error and alerts straight away. `install` doesn't wait for the answer yet.
- `photosync uninstall` removes it

The main thread runs a `CFRunLoop` (needed for PhotoKit change notifications, same reason remindersync needs it for EventKit).

### Alerts

Same strategy as remindersync: native macOS notifications via UserNotifications framework from the app bundle.

- After 10 minutes of consecutive failures.
- Immediately on auth failure (expired Skylight login, Aura sign-out, or a pair whose service isn't logged in) or Photos access denied.
- Once per failure streak.
- When it recovers after alerting.

### Distribution

Same pipeline as remindersync:

- `PhotoSync.app` bundle, Developer ID signed, notarized.
- Homebrew cask in `zackwag/homebrew-tap`.
- release-please for versioning and changelog.
- GitHub Actions: build arm64 binary, sign, notarize, upload to release, update cask.
- The app's version comes from the release tag: `packaging/Info.plist` holds a `__VERSION__` placeholder that `scripts/build-app.sh -v` fills in. Local builds without `-v` report `0.0.0`.
- The cask update goes through a PR on the tap, because the tap's `main` requires the `Conventional Commits` check. The workflow waits for the tap's checks and squash-merges it, or leaves it open if a check fails.
- The icon is drawn in code by `packaging/make-icon.swift`, and `scripts/make-icon.sh` regenerates `packaging/AppIcon.icns` (bundled by `build-app.sh`) and `AppIcon.png` from it, so changing the icon is a code change rather than an image edit. It matches remindersync's layout (sync arrows around a centre symbol) in warm colors. Even as an `LSUIElement` app, the icon shows in Login Items, the Photos permission prompt, notifications, and the Dock while the shared album window is open.
- Secrets, named the same as remindersync's: `CERTIFICATE_P12`, `CERTIFICATE_PASSWORD`, `KEYCHAIN_PASSWORD`, `APPLE_ID`, `APPLE_APP_PASSWORD`, `TEAM_ID`, `HOMEBREW_TAP_TOKEN`, and `RELEASE_PLEASE_TOKEN` for release-please.

## Build order

The API spike is done (2026-11-16). All three endpoints are confirmed working.

1. **SkylightClient.** OAuth PKCE login, token refresh, upload (presigned URL flow), list message IDs, delete messages, list frames. Unit-testable with a mock HTTP server.
2. **SyncEngine.** Pure diff logic, tested against in-memory data. No framework dependencies.
3. **PhotoReader.** PhotoKit wrapper: list albums, list assets in an album, fetch image data, observe changes.
4. **State.** SQLite store.
5. **Config + CLI.** Interactive config wizard, `sync`, `status`, `login` commands.
6. **Daemon + install.** launchd agent, log rotation, alerts.
7. **Distribution.** Build script, signing, notarization, cask, CI.
8. **Pairs.** Several album-to-frame pairs, keyed in state by pair, converting the single-album config and state in place.

## Dismissed alternatives

| Alternative | Why not |
| --- | --- |
| Go with cgo PhotoKit bindings | No existing Go library for PhotoKit. Writing cgo wrappers for PHAsset, PHFetchResult, PHImageManager, PHPhotoLibraryChangeObserver is hundreds of lines of boilerplate for something Swift gives natively. |
| Python with pyicloud | Uses iCloud web APIs, which risk the `-20209` account lock (same reason remindersync dismissed it). PhotoKit is the supported path. |
| Shared Go skylight/ package | Different language (Swift), different repo. The Skylight API surface for photos is small (3 endpoints). Reimplementing in Swift is less work than maintaining a cross-language bridge. |
| Two-way sync | The album is the single source of truth, also feeding an Apple HomeView. Pulling Skylight photos into the album would pollute it with photos from other family members using the Skylight app directly. |
| Storing the Aura password to log back in unattended | Aura has no refresh flow, so a stored password is the only way the daemon could recover from a sign-out by itself. But it's a reusable credential on disk to cover a case the Aura app itself doesn't handle (it sends the user back to the login screen), and the token showed no sign of expiring. A sign-out alerts instead. |
| Storing Aura's asset ID instead of a local identifier | The asset ID only exists after `batchUpdateAssets`, so a crash between the S3 `PUT` and that call would leave nothing to clean up with. The local identifier is chosen first, and `destroyAssetByLocalIdentifier` deletes by it. |
| Image resizing before upload | The native Skylight Android app uploads originals. The frame or backend handles display sizing. Adding resizing is complexity for no clear benefit, and risks quality loss. |
| Core Data for state | SQLite is simpler for this shape (one table, keyed lookups, per-row transactions). Core Data's object graph and migration tooling are overkill. |
| JSON file for state | Same reasoning as remindersync: SQLite gives per-item transactions and safe concurrent reads for `status`. |
| Polling only (no PhotoKit change observation) | Wastes battery/CPU checking every N seconds when nothing changed. PhotoKit notifications are push-based and free. Poll is the fallback, not the primary. |
| Putting this in the remindersync repo | Different language, different Apple framework dependency (Photos vs EventKit), different distribution concern. A monorepo would complicate CI (Swift + Go builds) and blur the scope. |
| GRDB or SQLite.swift for the state store | One table with two interesting columns. The raw SQLite3 C API ships with macOS and needs no dependency. GRDB is nice but adds a dependency for something this simple. |
| TOML for config | Swift has no built-in TOML parser. JSON with `Codable` is zero-dependency and built into Foundation. |
| Xcode project instead of SPM | SPM with `Package.swift` is lighter for a CLI. The build script handles the app bundle, signing and notarization outside of Xcode, same as remindersync. |
