import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Re-encodes an image (HEIC, PNG, JPEG, ...) as an upright JPEG at full size, for services that only
/// take JPEG. The EXIF orientation is applied to the pixels and reset to 1, and the rest of the metadata
/// (date, location) is kept. Returns the JPEG and its pixel size.
public func uprightJPEG(_ data: Data, quality: Double = 0.9) throws -> (data: Data, width: Int, height: Int) {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
          let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
          let width = properties[kCGImagePropertyPixelWidth] as? Int,
          let height = properties[kCGImagePropertyPixelHeight] as? Int else {
        throw PhotoReaderError.exportFailed("couldn't read the image to convert it to JPEG")
    }
    // A "thumbnail" as big as the image is the ImageIO way to get the pixels with orientation applied.
    let options: [CFString: Any] = [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceThumbnailMaxPixelSize: max(width, height),
    ]
    guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
        throw PhotoReaderError.exportFailed("couldn't decode the image to convert it to JPEG")
    }
    var metadata = properties
    metadata[kCGImagePropertyOrientation] = 1
    metadata[kCGImageDestinationLossyCompressionQuality] = quality
    let output = NSMutableData()
    guard let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil) else {
        throw PhotoReaderError.exportFailed("couldn't create a JPEG encoder")
    }
    CGImageDestinationAddImage(destination, image, metadata as CFDictionary)
    guard CGImageDestinationFinalize(destination) else {
        throw PhotoReaderError.exportFailed("couldn't encode the JPEG")
    }
    return (data: output as Data, width: image.width, height: image.height)
}
