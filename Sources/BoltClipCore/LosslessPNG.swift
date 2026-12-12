import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Converts TIFF to PNG only when the result is provably pixel-identical; otherwise the TIFF is kept.
public enum LosslessPNG {
    public static let maxPixels = 40_000_000
    static let bandRows = 256

    public static func isTIFF(_ data: Data) -> Bool {
        let head = [UInt8](data.prefix(4))
        return head.starts(with: [0x49, 0x49, 0x2A]) || head == [0x4D, 0x4D, 0x00, 0x2A]
    }

    public static func isPNG(_ data: Data) -> Bool {
        [UInt8](data.prefix(4)) == [0x89, 0x50, 0x4E, 0x47]
    }

    public static func convertTIFF(_ data: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(source) == 1,
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        else {
            return nil
        }
        if (props[kCGImagePropertyIsFloat] as? Bool) == true { return nil }
        let depth = (props[kCGImagePropertyDepth] as? Int) ?? 8
        guard depth <= 16 else { return nil }
        guard let model = props[kCGImagePropertyColorModel] as? String,
              model == (kCGImagePropertyColorModelRGB as String) || model == (kCGImagePropertyColorModelGray as String)
        else {
            return nil
        }
        guard let width = props[kCGImagePropertyPixelWidth] as? Int,
              let height = props[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0, width * height <= maxPixels
        else {
            return nil
        }
        guard let original = CGImageSourceCreateImageAtIndex(source, 0, nil),
              !original.bitmapInfo.contains(.floatComponents)
        else {
            return nil
        }

        // Encode from the source (not the decoded bitmap) so the colour profile and DPI carry over.
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImageFromSource(destination, source, 0, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        let png = output as Data

        guard let pngSource = CGImageSourceCreateWithData(png as CFData, nil),
              let decoded = CGImageSourceCreateImageAtIndex(pngSource, 0, nil),
              pixelsIdentical(original, decoded)
        else {
            return nil
        }
        return png
    }

    /// Draws both images into identical 16-bit premultiplied RGBA bitmaps in the original's colour space and
    /// compares them band by band, so memory stays at a few MB even for very large images.
    public static func pixelsIdentical(_ a: CGImage, _ b: CGImage) -> Bool {
        guard a.width == b.width, a.height == b.height else { return false }
        let width = a.width
        let height = a.height
        let space: CGColorSpace
        if let own = a.colorSpace, own.model == .rgb, own.supportsOutput {
            space = own
        } else {
            space = CGColorSpace(name: CGColorSpace.sRGB)!
        }
        let bytesPerRow = width * 8
        var y0 = 0
        while y0 < height {
            let rows = min(bandRows, height - y0)
            guard let bandA = render(a, rowsFrom: y0, count: rows, width: width, height: height, space: space, bytesPerRow: bytesPerRow),
                  let bandB = render(b, rowsFrom: y0, count: rows, width: width, height: height, space: space, bytesPerRow: bytesPerRow)
            else {
                return false
            }
            if bandA != bandB { return false }
            y0 += rows
        }
        return true
    }

    private static func render(
        _ image: CGImage, rowsFrom y0: Int, count rows: Int, width: Int, height: Int,
        space: CGColorSpace, bytesPerRow: Int
    ) -> Data? {
        guard let context = CGContext(
            data: nil,
            width: width,
            height: rows,
            bitsPerComponent: 16,
            bytesPerRow: bytesPerRow,
            space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }
        context.interpolationQuality = .none
        context.setBlendMode(.copy)
        // Image row y0 (counted from the top) lands on the band's top row.
        let originY = -(height - y0 - rows)
        context.draw(image, in: CGRect(x: 0, y: originY, width: width, height: height))
        guard let base = context.data else { return nil }
        return Data(bytes: base, count: bytesPerRow * rows)
    }
}
