#if canImport(Photos)
import Foundation
import Photos

/// Reads photos from iCloud Photo Albums via PhotoKit.
public final class PhotoKitReader: PhotoReading, @unchecked Sendable {
    public init() {}

    public func albums() throws -> [(id: String, title: String, shared: Bool, photoCount: Int)] {
        try checkAccess()
        var result: [(id: String, title: String, shared: Bool, photoCount: Int)] = []
        let collections = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .any, options: nil)
        collections.enumerateObjects { collection, _, _ in
            result.append((
                id: collection.localIdentifier,
                title: collection.localizedTitle ?? "(untitled)",
                shared: collection.assetCollectionSubtype == .albumCloudShared,
                photoCount: PHAsset.fetchAssets(in: collection, options: Self.imagesOnly()).count
            ))
        }
        return result
    }

    public func createAlbum(title: String) throws -> String {
        try checkAccess()
        // performChangesAndWait runs the block before returning, so the write can't race.
        nonisolated(unsafe) var albumID: String?
        do {
            try PHPhotoLibrary.shared().performChangesAndWait {
                albumID = PHAssetCollectionChangeRequest.creationRequestForAssetCollection(withTitle: title)
                    .placeholderForCreatedAssetCollection.localIdentifier
            }
        } catch {
            throw PhotoReaderError.createAlbumFailed(error.localizedDescription)
        }
        guard let albumID else {
            throw PhotoReaderError.createAlbumFailed("Photos returned no album ID")
        }
        return albumID
    }

    public func albumAssetIDs(albumID: String) throws -> Set<String> {
        try checkAccess()
        guard let collection = fetchAlbum(id: albumID) else {
            throw PhotoReaderError.albumNotFound(albumID)
        }
        let assets = PHAsset.fetchAssets(in: collection, options: Self.imagesOnly())
        var ids = Set<String>()
        assets.enumerateObjects { asset, _, _ in
            ids.insert(asset.localIdentifier)
        }
        return ids
    }

    public func imageData(assetID: String) throws -> (data: Data, ext: String, takenAt: Date?) {
        try checkAccess()
        let result = PHAsset.fetchAssets(withLocalIdentifiers: [assetID], options: nil)
        guard let asset = result.firstObject else {
            throw PhotoReaderError.assetNotFound(assetID)
        }

        let semaphore = DispatchSemaphore(value: 0)
        var imageData: Data?
        var uti: String?
        var exportError: Error?

        let options = PHImageRequestOptions()
        options.version = .current
        options.deliveryMode = .highQualityFormat
        options.isNetworkAccessAllowed = true
        options.isSynchronous = false

        PHImageManager.default().requestImageDataAndOrientation(for: asset, options: options) { data, dataUTI, _, info in
            imageData = data
            uti = dataUTI
            exportError = info?[PHImageErrorKey] as? Error
            semaphore.signal()
        }
        semaphore.wait()

        if let err = exportError {
            throw PhotoReaderError.exportFailed(err.localizedDescription)
        }
        guard let data = imageData else {
            throw PhotoReaderError.exportFailed("no data returned for asset \(assetID)")
        }

        let ext = extensionForUTType(uti ?? "")
        return (data: data, ext: ext, takenAt: asset.creationDate)
    }

    // MARK: - Private

    private func fetchAlbum(id: String) -> PHAssetCollection? {
        PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [id], options: nil).firstObject
    }

    /// Fetch options limited to images, since only photos are synced.
    private static func imagesOnly() -> PHFetchOptions {
        let opts = PHFetchOptions()
        opts.predicate = NSPredicate(format: "mediaType == %d", PHAssetMediaType.image.rawValue)
        return opts
    }

    public func requestAccess() async throws {
        var status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        if status == .notDetermined {
            status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        }
        try Self.validate(status)
    }

    /// Throws unless `status` is full access. Anything less must stop the
    /// sync: PhotoKit returns empty or partial results without access, and
    /// a short read of the album would turn into deletes on the frame.
    static func validate(_ status: PHAuthorizationStatus) throws {
        switch status {
        case .authorized:
            return
        case .limited:
            throw PhotoReaderError.accessLimited
        case .notDetermined:
            throw PhotoReaderError.accessNotDetermined
        case .denied, .restricted:
            throw PhotoReaderError.accessDenied
        @unknown default:
            throw PhotoReaderError.accessDenied
        }
    }

    private func checkAccess() throws {
        try Self.validate(PHPhotoLibrary.authorizationStatus(for: .readWrite))
    }
}
#endif
