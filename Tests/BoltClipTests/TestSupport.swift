import AppKit
import BoltClipCore
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum TestSupport {
    static func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("boltclip-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// A uniquely named pasteboard; tests never touch the general pasteboard.
    static func privatePasteboard() -> NSPasteboard {
        NSPasteboard(name: NSPasteboard.Name("com.boltclip.test.\(UUID().uuidString)"))
    }

    static func makeContext(
        width: Int, height: Int, bitsPerComponent: Int = 8,
        space: CGColorSpace = CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: UInt32 = CGImageAlphaInfo.premultipliedLast.rawValue
    ) -> CGContext {
        CGContext(
            data: nil, width: width, height: height, bitsPerComponent: bitsPerComponent, bytesPerRow: 0,
            space: space, bitmapInfo: bitmapInfo
        )!
    }

    static func makeImage(
        width: Int, height: Int, red: CGFloat = 0.2, green: CGFloat = 0.4, blue: CGFloat = 0.9, alpha: CGFloat = 1,
        bitsPerComponent: Int = 8, space: CGColorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    ) -> CGImage {
        let ctx = makeContext(width: width, height: height, bitsPerComponent: bitsPerComponent, space: space)
        ctx.setFillColor(CGColor(colorSpace: space, components: [red, green, blue, alpha])!)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        // A second colour so the images are not uniform.
        ctx.setFillColor(CGColor(colorSpace: space, components: [0.9, 0.1, 0.3, alpha])!)
        ctx.fill(CGRect(x: 0, y: 0, width: max(1, width / 3), height: max(1, height / 2)))
        return ctx.makeImage()!
    }

    static func encode(_ images: [CGImage], as type: UTType) -> Data {
        let out = NSMutableData()
        let dest = CGImageDestinationCreateWithData(out, type.identifier as CFString, images.count, nil)!
        for image in images {
            CGImageDestinationAddImage(dest, image, nil)
        }
        precondition(CGImageDestinationFinalize(dest))
        return out as Data
    }

    static func png(width: Int, height: Int) -> Data {
        encode([makeImage(width: width, height: height)], as: .png)
    }

    static func tiff(width: Int, height: Int) -> Data {
        encode([makeImage(width: width, height: height)], as: .tiff)
    }

    static func decode(_ data: Data) -> CGImage? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(src, 0, nil)
    }

    static func snapshot(
        text: String, app: String? = nil, bundleID: String? = nil, at date: Date = Date()
    ) -> ClipSnapshot {
        ClipSnapshot(
            kind: .text, contentHash: ContentIdentity.text(text), textContent: text,
            sourceAppBundleID: bundleID, sourceAppName: app, capturedAt: date
        )
    }

    static func snapshot(files: [String], at date: Date = Date()) -> ClipSnapshot {
        ClipSnapshot(kind: .files, contentHash: ContentIdentity.files(files), filePaths: files, capturedAt: date)
    }

    static func gregorianUTC() -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    static func date(_ y: Int, _ mo: Int, _ d: Int, _ h: Int = 0, _ mi: Int = 0, calendar: Calendar) -> Date {
        calendar.date(from: DateComponents(year: y, month: mo, day: d, hour: h, minute: mi))!
    }
}

/// A Store + vault in a temp folder.
struct TestStore {
    let dir: URL
    let db: HistoryDatabase
    let vault: ImageVault

    init() throws {
        dir = try TestSupport.makeTempDir()
        db = try HistoryDatabase(databaseURL: dir.appendingPathComponent("history.sqlite"))
        vault = try ImageVault(directory: dir.appendingPathComponent("Images"))
    }

    func cleanup() {
        try? FileManager.default.removeItem(at: dir)
    }

    var imageFiles: [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: vault.directory.path)) ?? []
    }

    @discardableResult
    func recordImage(_ data: Data, at date: Date = Date()) throws -> ClipItem {
        let stored = try vault.store(rawImageData: data)
        return try db.record(snapshot: ClipSnapshot(
            kind: .image, contentHash: ContentIdentity.image(storedSHA256: stored.sha256),
            imageWidth: stored.width, imageHeight: stored.height, byteSize: stored.capturedByteSize, capturedAt: date
        ), imageFilename: stored.filename).item
    }

    func titles(_ query: String = "") throws -> [String] {
        try db.search(query: query).map(\.listTitle)
    }
}
