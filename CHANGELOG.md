# Changelog

## [0.2.6](https://github.com/zackwag/photosync/compare/v0.2.5...v0.2.6) (2026-12-21)


### Bug Fixes

* **deps:** bump github.com/apple/swift-http-types from 1.8.0 to 1.9.0 in the minor-and-patch group ([#28](https://github.com/zackwag/photosync/issues/28)) ([e6d14fc](https://github.com/zackwag/photosync/commit/e6d14fc384e110e169098f71996b5bcd19445894))

## [0.2.5](https://github.com/zackwag/photosync/compare/v0.2.4...v0.2.5) (2026-12-14)


### Bug Fixes

* **deps:** bump github.com/zackwag/auraframes-swift from 0.2.0 to 0.2.1 in the minor-and-patch group ([#26](https://github.com/zackwag/photosync/issues/26)) ([ea3bf78](https://github.com/zackwag/photosync/commit/ea3bf7868c8b08d6c78dc9fe5e82f4709a777d1d))

## [0.2.4](https://github.com/zackwag/photosync/compare/v0.2.3...v0.2.4) (2026-12-09)


### Features

* sync several albums to several frames as named pairs ([#19](https://github.com/zackwag/photosync/issues/19)) ([509289d](https://github.com/zackwag/photosync/commit/509289def2ccdd444ae391e75e14ff566661fc76))
* sync to Aura frames ([#21](https://github.com/zackwag/photosync/issues/21)) ([caa58ca](https://github.com/zackwag/photosync/commit/caa58cafcedb70b50dc5d95e13940f274542a744))

## [0.2.3](https://github.com/zackwag/photosync/compare/v0.2.2...v0.2.3) (2026-12-06)


### Bug Fixes

* **daemon:** skip a photo that fails to upload instead of stopping the sync ([#17](https://github.com/zackwag/photosync/issues/17)) ([cdc4d98](https://github.com/zackwag/photosync/commit/cdc4d98f33450120ab0866aa3faef6e0b659fc16))

## [0.2.2](https://github.com/zackwag/photosync/compare/v0.2.1...v0.2.2) (2026-12-06)


### Features

* add an app icon ([#16](https://github.com/zackwag/photosync/issues/16)) ([f0dba78](https://github.com/zackwag/photosync/commit/f0dba785cc5d507e8531bc6d742dc5354e3e5b51))
* **config:** confirm album switches and restart the daemon ([#11](https://github.com/zackwag/photosync/issues/11)) ([8f7090b](https://github.com/zackwag/photosync/commit/8f7090bd663bbaba27a8da53f812a16cbe667279))
* offer to start fresh by wiping the frame before syncing ([#14](https://github.com/zackwag/photosync/issues/14)) ([bb73a1a](https://github.com/zackwag/photosync/commit/bb73a1a4cec8ba72cbade0eaf08e8fe9d2b5a51b))


### Bug Fixes

* **config:** move synced photos when switching frames ([#12](https://github.com/zackwag/photosync/issues/12)) ([64257ef](https://github.com/zackwag/photosync/commit/64257efa1379161fc65a52f0a0a07708d1747db0))

## [0.2.1](https://github.com/zackwag/photosync/compare/v0.2.0...v0.2.1) (2026-12-06)


### Features

* **config:** create shared albums on macOS 27 ([#10](https://github.com/zackwag/photosync/issues/10)) ([63b8135](https://github.com/zackwag/photosync/commit/63b8135ee0419d0ab0117359acaaedefe0ef544a))


### Bug Fixes

* record uploads before the PUT and add --version ([#8](https://github.com/zackwag/photosync/issues/8)) ([5d8e93c](https://github.com/zackwag/photosync/commit/5d8e93cb1f2cc0e22c80a87d5eb5fb590ce5acbe))

## [0.2.0](https://github.com/zackwag/photosync/compare/v0.1.0...v0.2.0) (2026-12-06)


### ⚠ BREAKING CHANGES

* require macOS 26 and drop Intel builds ([#1](https://github.com/zackwag/photosync/issues/1))

### Features

* **config:** create albums and show album details in config ([#5](https://github.com/zackwag/photosync/issues/5)) ([b34f14f](https://github.com/zackwag/photosync/commit/b34f14f786debbdc96ea26e71918fad630e0f08a))
* initial implementation of PhotoSync ([4d9102d](https://github.com/zackwag/photosync/commit/4d9102db2e7027625bb3342f35203a1e6afaa88c))


### Bug Fixes

* **daemon:** sync on Photos changes and write daemon.log as it runs ([#6](https://github.com/zackwag/photosync/issues/6)) ([92550d6](https://github.com/zackwag/photosync/commit/92550d62774e6f5130d7ecdc14b6051ec4d4a245))
* request Photos access and refuse to sync without full access ([#2](https://github.com/zackwag/photosync/issues/2)) ([b948d5b](https://github.com/zackwag/photosync/commit/b948d5b222237df7c059e7bde87dc22e39e0b125))


### Miscellaneous Chores

* require macOS 26 and drop Intel builds ([#1](https://github.com/zackwag/photosync/issues/1)) ([a7bb352](https://github.com/zackwag/photosync/commit/a7bb3520ce40b221f3fd5851d9158995161be306))

## Changelog
