import AppKit
import BoltClipCore
import Foundation
import Testing

struct BoltClipCoreTests {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("boltclip-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeSamplePNG(width: Int = 32, height: Int = 24) throws -> Data {
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: width,
            pixelsHigh: height,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        )!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor.systemBlue.setFill()
        NSRect(x: 0, y: 0, width: width, height: height).fill()
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])!
    }

    @Test func recordDeduplicatesAndMovesToTop() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let db = try HistoryDatabase(databaseURL: dir.appendingPathComponent("history.sqlite"))
        let t1 = Date(timeIntervalSince1970: 1_000)
        let t2 = Date(timeIntervalSince1970: 2_000)
        let t3 = Date(timeIntervalSince1970: 3_000)

        let first = try db.record(snapshot: ClipSnapshot(
            kind: .text, contentHash: "h1", textContent: "hello world", sourceAppName: "Notes", capturedAt: t1
        ))
        #expect(first.isNew == true)

        _ = try db.record(snapshot: ClipSnapshot(
            kind: .text, contentHash: "h2", textContent: "second item", sourceAppName: "Terminal", capturedAt: t2
        ))

        let dup = try db.record(snapshot: ClipSnapshot(
            kind: .text, contentHash: "h1", textContent: "hello world", sourceAppName: "Xcode", capturedAt: t3
        ))
        #expect(dup.isNew == false)
        #expect(dup.item.id == first.item.id)
        #expect(try db.count() == 2)

        let results = try db.search(query: "")
        #expect(results.map(\.contentHash) == ["h1", "h2"])
        #expect(results.first?.sourceAppName == "Xcode")
    }

    @Test func searchMatchesTextOCRFilesAndEscapesWildcards() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let db = try HistoryDatabase(databaseURL: dir.appendingPathComponent("history.sqlite"))
        _ = try db.record(snapshot: ClipSnapshot(
            kind: .text, contentHash: "t1", textContent: "100% pure swift_code", sourceAppName: "Xcode"
        ))
        let img = try db.record(snapshot: ClipSnapshot(
            kind: .image, contentHash: "i1", imageWidth: 800, imageHeight: 600, sourceAppName: "Preview"
        ), imageFilename: "abc.png")
        try db.updateOCRText(itemID: img.item.id, text: "发票金额 1280 元 BoltDisplay")

        _ = try db.record(snapshot: ClipSnapshot(
            kind: .files, contentHash: "f1", filePaths: ["/Users/demo/Desktop/QuarterlyReport.pdf"], sourceAppName: "Finder"
        ))

        #expect(try db.search(query: "发票 1280").map(\.id) == [img.item.id])
        #expect(try db.search(query: "QuarterlyReport").count == 1)
        #expect(try db.search(query: "100%").count == 1)
        #expect(try db.search(query: "swift_code").count == 1)
        #expect(try db.search(query: "swiftXcode").isEmpty)
    }

    @Test func purgeExpiredAndDeleteRecentRespectRetentionAndOrphans() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let db = try HistoryDatabase(databaseURL: dir.appendingPathComponent("history.sqlite"))
        let now = Date(timeIntervalSince1970: 10_000_000)

        _ = try db.record(snapshot: ClipSnapshot(
            kind: .text, contentHash: "old-text", textContent: "old",
            capturedAt: now.addingTimeInterval(-RetentionPeriod.week.duration - 60)
        ))
        _ = try db.record(snapshot: ClipSnapshot(
            kind: .image, contentHash: "old-img", imageWidth: 10, imageHeight: 10,
            capturedAt: now.addingTimeInterval(-RetentionPeriod.day.duration - 60)
        ), imageFilename: "old.png")
        _ = try db.record(snapshot: ClipSnapshot(
            kind: .image, contentHash: "fresh-img", imageWidth: 10, imageHeight: 10,
            capturedAt: now.addingTimeInterval(-120)
        ), imageFilename: "fresh.png")

        let expiredOrphans = try db.purgeExpired(now: now) { kind in
            kind == .image ? .day : .month
        }
        #expect(expiredOrphans == ["old.png"])
        #expect(try db.count() == 2)

        let recentOrphans = try db.deleteRecent(since: now.addingTimeInterval(-300))
        #expect(recentOrphans == ["fresh.png"])
        #expect(try db.count() == 1)
    }

    @Test func imageVaultStoresPreservesDimensionsAndPrunes() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let vault = try ImageVault(directory: dir.appendingPathComponent("Images"))
        let png = try makeSamplePNG(width: 40, height: 20)
        let stored = try vault.store(rawImageData: png)

        #expect(stored.width == 40)
        #expect(stored.height == 20)
        #expect(vault.loadData(filename: stored.filename) == png)

        // Convert TIFF input into lossless PNG.
        let nsImage = NSImage(data: png)!
        let tiff = nsImage.tiffRepresentation!
        let fromTiff = try vault.store(rawImageData: tiff)
        #expect(fromTiff.width == 40)
        #expect(fromTiff.height == 20)
        #expect(fromTiff.filename.hasSuffix(".png"))

        vault.pruneUnreferenced(keeping: [stored.filename])
        #expect(FileManager.default.fileExists(atPath: vault.fileURL(for: stored.filename).path))
        if fromTiff.filename != stored.filename {
            #expect(!FileManager.default.fileExists(atPath: vault.fileURL(for: fromTiff.filename).path))
        }
    }

    @Test func pasteboardFilterBlocksConcealedUniversalAndIgnoredApps() {
        var settings = ClipSettings.default
        settings.ignoreConcealedContent = true
        settings.ignoreUniversalClipboard = true
        settings.ignoredBundleIDs = ["com.1password.1password"]

        #expect(PasteboardFilter.shouldIgnore(
            pasteboardTypeNames: ["public.utf8-plain-text", "org.nspasteboard.ConcealedType"],
            sourceBundleID: "com.apple.Notes",
            settings: settings
        ) == true)

        #expect(PasteboardFilter.shouldIgnore(
            pasteboardTypeNames: ["public.utf8-plain-text", "com.apple.is-remote-clipboard"],
            sourceBundleID: "com.apple.Notes",
            settings: settings
        ) == true)

        #expect(PasteboardFilter.shouldIgnore(
            pasteboardTypeNames: ["public.utf8-plain-text"],
            sourceBundleID: "COM.1PASSWORD.1PASSWORD",
            settings: settings
        ) == true)

        #expect(PasteboardFilter.shouldIgnore(
            pasteboardTypeNames: ["public.utf8-plain-text"],
            sourceBundleID: "com.apple.Notes",
            settings: settings
        ) == false)
    }

    @Test func sanitizeForTypingStripsNewlinesAndControls() {
        #expect(PasteDispatcher.sanitizeForTyping("secret-pass\nsecond-line") == "secret-pass")
        #expect(PasteDispatcher.sanitizeForTyping("abc\u{0007}123") == "abc123")
    }

    @Test func settingsStorePersistsUpdates() {
        let suiteName = "com.boltclip.test.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store1 = SettingsStore(defaults: defaults)
        store1.update { s in
            s.textRetention = .threeMonths
            s.ignoreUniversalClipboard = true
            s.maxTextLength = 100_000
            s.viewerHotKey = HotKeyCombo(keyCode: 9, carbonModifiers: 256 | 512)
        }

        let store2 = SettingsStore(defaults: defaults)
        #expect(store2.current.textRetention == .threeMonths)
        #expect(store2.current.ignoreUniversalClipboard == true)
        #expect(store2.current.maxTextLength == 100_000)
        #expect(store2.current.viewerHotKey.displayString == "⇧⌘V")
    }
}
