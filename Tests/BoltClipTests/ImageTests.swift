import AppKit
import BoltClipCore
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers

struct ImageTests {
    @Test func pngIsStoredByteForByteAndTiffBecomesLosslessPNG() throws {
        let store = try TestStore()
        defer { store.cleanup() }
        let png = TestSupport.png(width: 40, height: 20)
        let stored = try store.vault.store(rawImageData: png)
        #expect(stored.width == 40 && stored.height == 20)
        #expect(stored.filename.hasSuffix(".png"))
        #expect(store.vault.loadData(filename: stored.filename) == png)

        let tiff = TestSupport.tiff(width: 8, height: 6)
        let fromTiff = try store.vault.store(rawImageData: tiff)
        #expect(fromTiff.filename.hasSuffix(".png"))
        #expect(fromTiff.capturedByteSize == tiff.count)
        let storedPNG = try #require(store.vault.loadData(filename: fromTiff.filename))
        #expect(LosslessPNG.isPNG(storedPNG))
        #expect(LosslessPNG.pixelsIdentical(try #require(TestSupport.decode(tiff)), try #require(TestSupport.decode(storedPNG))))
    }

    @Test func jpegIsKeptAsJPEG() throws {
        let store = try TestStore()
        defer { store.cleanup() }
        let jpeg = TestSupport.encode([TestSupport.makeImage(width: 16, height: 16)], as: .jpeg)
        let stored = try store.vault.store(rawImageData: jpeg)
        #expect(stored.filename.hasSuffix(".jpeg"))
        #expect(store.vault.loadData(filename: stored.filename) == jpeg)
    }

    @Test func losslessConversionRules() throws {
        // 8-bit sRGB converts with identical pixels.
        let rgba = TestSupport.tiff(width: 32, height: 24)
        let converted = try #require(LosslessPNG.convertTIFF(rgba))
        #expect(LosslessPNG.isPNG(converted))

        // Translucent 8-bit either converts exactly or stays TIFF.
        let translucent = TestSupport.encode([TestSupport.makeImage(width: 16, height: 16, alpha: 0.37)], as: .tiff)
        if let png = LosslessPNG.convertTIFF(translucent) {
            #expect(LosslessPNG.pixelsIdentical(try #require(TestSupport.decode(translucent)), try #require(TestSupport.decode(png))))
        }

        // Display P3 keeps its profile.
        let p3 = CGColorSpace(name: CGColorSpace.displayP3)!
        let p3TIFF = TestSupport.encode([TestSupport.makeImage(width: 16, height: 16, space: p3)], as: .tiff)
        let p3PNG = try #require(LosslessPNG.convertTIFF(p3TIFF))
        let props = CGImageSourceCopyPropertiesAtIndex(CGImageSourceCreateWithData(p3PNG as CFData, nil)!, 0, nil) as? [CFString: Any]
        #expect((props?[kCGImagePropertyProfileName] as? String)?.contains("P3") == true)

        // 16-bit converts.
        let deep = TestSupport.encode([TestSupport.makeImage(width: 16, height: 16, bitsPerComponent: 16)], as: .tiff)
        #expect(LosslessPNG.convertTIFF(deep) != nil)

        // Two pages, CMYK, float and garbage do not.
        let twoPages = TestSupport.encode([TestSupport.makeImage(width: 8, height: 8), TestSupport.makeImage(width: 8, height: 8)], as: .tiff)
        #expect(LosslessPNG.convertTIFF(twoPages) == nil)

        let cmykContext = TestSupport.makeContext(
            width: 8, height: 8, space: CGColorSpace(name: CGColorSpace.genericCMYK)!,
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        )
        cmykContext.setFillColor(CGColor(genericCMYKCyan: 0.5, magenta: 0.1, yellow: 0.2, black: 0.1, alpha: 1))
        cmykContext.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        let cmyk = TestSupport.encode([cmykContext.makeImage()!], as: .tiff)
        #expect(LosslessPNG.convertTIFF(cmyk) == nil)

        let floatContext = TestSupport.makeContext(
            width: 8, height: 8, bitsPerComponent: 32, space: CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.floatComponents.rawValue
                | CGBitmapInfo.byteOrder32Little.rawValue
        )
        floatContext.setFillColor(CGColor(red: 1.4, green: 0.2, blue: 0.1, alpha: 1))
        floatContext.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        let float = TestSupport.encode([floatContext.makeImage()!], as: .tiff)
        #expect(LosslessPNG.convertTIFF(float) == nil)

        #expect(LosslessPNG.convertTIFF(Data("garbage".utf8)) == nil)
    }

    @Test func pixelComparisonCatchesOnePixelInTheRaggedLastBand() throws {
        let base = TestSupport.makeImage(width: 40, height: 300)
        let ctx = TestSupport.makeContext(width: 40, height: 300)
        ctx.draw(base, in: CGRect(x: 0, y: 0, width: 40, height: 300))
        // Image row 296 from the top is CG row 3 from the bottom.
        ctx.setFillColor(CGColor(red: 0, green: 1, blue: 0, alpha: 1))
        ctx.fill(CGRect(x: 17, y: 3, width: 1, height: 1))
        let marked = ctx.makeImage()!

        #expect(!LosslessPNG.pixelsIdentical(base, marked))
        #expect(LosslessPNG.pixelsIdentical(base, base))
        let markedPNG = try #require(LosslessPNG.convertTIFF(TestSupport.encode([marked], as: .tiff)))
        #expect(LosslessPNG.pixelsIdentical(marked, try #require(TestSupport.decode(markedPNG))))
    }

    @Test func thumbnailsAreBoundedToTheLongEdge() throws {
        let store = try TestStore()
        defer { store.cleanup() }
        let stored = try store.vault.store(rawImageData: TestSupport.png(width: 2000, height: 1500))
        let thumb = try #require(ImageVault.thumbnail(at: store.vault.fileURL(for: stored.filename)))
        #expect(max(thumb.width, thumb.height) <= 1024)
    }
}
