import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import PhotoReader

final class JPEGTests: XCTestCase {
    /// A 40x20 image tagged with EXIF orientation 6 (rotate 90° clockwise to view).
    private func rotatedImage(type: UTType) throws -> Data {
        let context = try XCTUnwrap(CGContext(
            data: nil, width: 40, height: 20, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(red: 1, green: 0.5, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 40, height: 20))
        let image = try XCTUnwrap(context.makeImage())
        let data = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, [kCGImagePropertyOrientation: 6] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return data as Data
    }

    func testAppliesOrientationAndWritesJPEG() throws {
        for type in [UTType.heic, .png, .jpeg] {
            let jpeg = try uprightJPEG(try rotatedImage(type: type))
            XCTAssertEqual(jpeg.width, 20, "\(type)")
            XCTAssertEqual(jpeg.height, 40, "\(type)")
            let source = try XCTUnwrap(CGImageSourceCreateWithData(jpeg.data as CFData, nil))
            XCTAssertEqual(CGImageSourceGetType(source) as String?, UTType.jpeg.identifier)
            let properties = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
            XCTAssertEqual(properties[kCGImagePropertyOrientation] as? Int, 1)
            XCTAssertEqual(properties[kCGImagePropertyPixelWidth] as? Int, 20)
        }
    }

    func testRejectsNonImageData() {
        XCTAssertThrowsError(try uprightJPEG(Data("not an image".utf8)))
    }
}
