import AppKit
import BoltClipCore
import CoreText
import Foundation
import SQLite3
import Testing

/// A fake Alfred `clipboard.alfdb` plus its `.data` folder.
private struct AlfredFixture {
    let dir: URL
    let dbURL: URL
    let dataDir: URL

    init(in dir: URL) throws {
        self.dir = dir
        dbURL = dir.appendingPathComponent("clipboard.alfdb")
        dataDir = URL(fileURLWithPath: dbURL.path + ".data", isDirectory: true)
        try FileManager.default.createDirectory(at: dataDir, withIntermediateDirectories: true)
        try exec("CREATE TABLE clipboard(item, ts decimal, app, apppath, dataType integer, dataHash);")
    }

    func exec(_ sql: String) throws {
        var db: OpaquePointer?
        guard sqlite3_open(dbURL.path, &db) == SQLITE_OK else { throw AlfredImportError.openFailed("fixture") }
        defer { sqlite3_close(db) }
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else {
            throw AlfredImportError.queryFailed(String(cString: sqlite3_errmsg(db)))
        }
    }

    func insert(item: String?, ts: Double, app: String = "", path: String = "", type: Int, hash: String = "") throws {
        func quote(_ s: String?) -> String {
            guard let s else { return "NULL" }
            return "'" + s.replacingOccurrences(of: "'", with: "''") + "'"
        }
        try exec("INSERT INTO clipboard VALUES (\(quote(item)), \(ts), \(quote(app)), \(quote(path)), \(type), \(quote(hash)));")
    }

    func writePayload(_ name: String, _ data: Data) throws {
        try data.write(to: dataDir.appendingPathComponent(name))
    }

    func writeFileList(_ name: String, _ paths: [String]) throws {
        try writePayload(name, try PropertyListSerialization.data(fromPropertyList: paths, format: .binary, options: 0))
    }

    func byteSnapshot() throws -> [String: Data] {
        var out: [String: Data] = ["db": try Data(contentsOf: dbURL)]
        for name in try FileManager.default.contentsOfDirectory(atPath: dataDir.path) {
            out[name] = try Data(contentsOf: dataDir.appendingPathComponent(name))
        }
        return out
    }
}

struct AlfredImportTests {
    private func setup() throws -> (TestStore, AlfredFixture, AlfredImporter) {
        let store = try TestStore()
        let fixture = try AlfredFixture(in: store.dir.appendingPathComponent("Alfred", isDirectory: true))
        return (store, fixture, AlfredImporter(databaseURL: fixture.dbURL, history: store.db, imageVault: store.vault))
    }

    @Test func rowsAreReadNewestFirstWithAppleReferenceDates() throws {
        let (store, fixture, importer) = try setup()
        defer { store.cleanup() }
        try fixture.insert(item: "older", ts: 807_821_920, app: "iTerm", path: "/Applications/iTerm.app", type: 0)
        try fixture.insert(item: "newer", ts: 815_148_214, type: 0)
        let rows = try importer.readRows()
        #expect(rows.map(\.item) == ["newer", "older"])
        #expect(rows[1].timestamp == Date(timeIntervalSinceReferenceDate: 807_821_920))
        #expect(rows[1].app == "iTerm")
        #expect(rows[0].app == nil && rows[0].appPath == nil)
    }

    @Test func importsTextImagesAndFileLists() throws {
        let (store, fixture, importer) = try setup()
        defer { store.cleanup() }
        let tiff = TestSupport.tiff(width: 8, height: 6)
        try fixture.writePayload("abc.tiff", tiff)
        try fixture.writeFileList("files.plist", ["/tmp/a.pdf", "/tmp/b.png"])
        try fixture.insert(item: "git status\n--short", ts: 815_000_300, app: "iTerm", path: "/Applications/iTerm.app", type: 0)
        try fixture.insert(item: "Image: 8x6", ts: 815_000_200, type: 1, hash: "abc.tiff")
        try fixture.insert(item: "a.pdf", ts: 815_000_100, type: 2, hash: "files.plist")

        let result = try importer.run()
        #expect(result == AlfredImportResult(imported: 3, duplicates: 0, unreadable: 0))
        let items = try store.db.search(query: "")
        #expect(items.map(\.listTitle).first == "git status --short")
        #expect(items[0].lastUsedAt == Date(timeIntervalSinceReferenceDate: 815_000_300))
        #expect(items[0].sourceAppPath == "/Applications/iTerm.app")
        #expect(items[0].sourceAppName == "iTerm")

        let image = try #require(items.first { $0.kind == .image })
        #expect(image.imageWidth == 8 && image.imageHeight == 6)
        #expect(image.imageFilename?.hasSuffix(".png") == true)

        let files = try #require(items.first { $0.kind == .files })
        #expect(files.listTitle == "2 Files: a.pdf, b.png")
        #expect(files.filePaths == ["/tmp/a.pdf", "/tmp/b.png"])
    }

    @Test func duplicatesUnreadableRowsAndExistingDataWins() throws {
        let (store, fixture, importer) = try setup()
        defer { store.cleanup() }
        _ = try store.db.record(snapshot: TestSupport.snapshot(text: "local", at: Date(timeIntervalSinceReferenceDate: 816_000_000)))
        try fixture.insert(item: "same", ts: 815_000_000, type: 0)
        try fixture.insert(item: "same", ts: 815_000_100, type: 0)
        try fixture.insert(item: "local", ts: 815_000_000, type: 0)
        try fixture.insert(item: "/tmp/a.pdf", ts: 814_000_000, type: 0)
        try fixture.writeFileList("one.plist", ["/tmp/a.pdf"])
        try fixture.insert(item: "a.pdf", ts: 814_000_001, type: 2, hash: "one.plist")
        try fixture.insert(item: "Image", ts: 813_000_000, type: 1, hash: "missing.tiff")
        try fixture.insert(item: "files", ts: 813_000_001, type: 2, hash: "missing.plist")
        try fixture.insert(item: "   ", ts: 813_000_002, type: 0)

        let result = try importer.run()
        #expect(result == AlfredImportResult(imported: 3, duplicates: 2, unreadable: 3))
        let same = try #require(try store.db.search(query: "same").first)
        #expect(same.lastUsedAt == Date(timeIntervalSinceReferenceDate: 815_000_100))
        let local = try #require(try store.db.search(query: "local").first)
        #expect(local.lastUsedAt == Date(timeIntervalSinceReferenceDate: 816_000_000))
        #expect(Set(try store.db.search(query: "a.pdf").map(\.kind)) == [.text, .files])
    }

    @Test func captureSettingsApplyToImportedRows() throws {
        let (store, fixture, importer) = try setup()
        defer { store.cleanup() }
        try fixture.writePayload("abc.tiff", TestSupport.tiff(width: 8, height: 6))
        try fixture.writeFileList("files.plist", ["/tmp/a.pdf"])
        try fixture.insert(item: "kept", ts: 815_000_500, type: 0)
        try fixture.insert(item: "from an ignored app", ts: 815_000_400, app: "Calculator",
                           path: "/System/Applications/Calculator.app", type: 0)
        try fixture.insert(item: String(repeating: "x", count: 70_000), ts: 815_000_300, type: 0)
        try fixture.insert(item: "Image", ts: 815_000_200, type: 1, hash: "abc.tiff")
        try fixture.insert(item: "a.pdf", ts: 815_000_100, type: 2, hash: "files.plist")
        var settings = ClipSettings.default
        settings.recordImages = false
        settings.maxTextLength = 64_000
        settings.ignoredApps["com.apple.calculator"] = "Calculator"

        let result = try importer.run(settings: settings)
        #expect(result == AlfredImportResult(imported: 2, duplicates: 0, unreadable: 0, excluded: 3))
        #expect(Set(try store.db.search(query: "").map(\.kind)) == [.text, .files])
        #expect(store.imageFiles.isEmpty)
    }

    @Test func cancelledImportStopsBeforeWriting() throws {
        let (store, fixture, importer) = try setup()
        defer { store.cleanup() }
        try fixture.insert(item: "text", ts: 815_000_300, type: 0)
        #expect(throws: AlfredImportError.cancelled) { try importer.run(isCancelled: { true }) }
        #expect(try store.db.count() == 0)
    }

    @Test func secondRunAddsNothingAndAlfredFilesAreUntouched() throws {
        let (store, fixture, importer) = try setup()
        defer { store.cleanup() }
        try fixture.writePayload("abc.tiff", TestSupport.tiff(width: 8, height: 6))
        try fixture.writeFileList("files.plist", ["/tmp/a.pdf"])
        try fixture.insert(item: "text", ts: 815_000_300, type: 0)
        try fixture.insert(item: "Image", ts: 815_000_200, type: 1, hash: "abc.tiff")
        try fixture.insert(item: "a.pdf", ts: 815_000_100, type: 2, hash: "files.plist")
        let before = try fixture.byteSnapshot()

        let progress = ProgressLog()
        _ = try importer.run(progress: { done, total in progress.append(done, total) })
        #expect(progress.last == [3, 3])
        let again = try importer.run()
        #expect(again == AlfredImportResult(imported: 0, duplicates: 3, unreadable: 0))
        #expect(try store.db.count() == 3)
        #expect(store.imageFiles.count == 1)
        #expect(try fixture.byteSnapshot() == before)
    }
}

private final class ProgressLog: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [[Int]] = []
    func append(_ done: Int, _ total: Int) {
        lock.lock()
        entries.append([done, total])
        lock.unlock()
    }

    var last: [Int]? {
        all.last
    }

    var all: [[Int]] {
        lock.lock()
        defer { lock.unlock() }
        return entries
    }
}

struct OCRTests {
    private func renderText(_ lines: [String]) -> Data {
        let width = 900, height = 260
        let ctx = TestSupport.makeContext(width: width, height: height)
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let font = CTFontCreateWithName("PingFang SC" as CFString, 44, nil)
        for (i, line) in lines.enumerated() {
            let attributed = NSAttributedString(string: line, attributes: [
                .font: font, .foregroundColor: CGColor(red: 0, green: 0, blue: 0, alpha: 1),
            ])
            let ctLine = CTLineCreateWithAttributedString(attributed)
            ctx.textPosition = CGPoint(x: 30, y: CGFloat(height - 90 - i * 90))
            CTLineDraw(ctLine, ctx)
        }
        return TestSupport.encode([ctx.makeImage()!], as: .png)
    }

    @Test func visionReadsChineseAndEnglishAndIndexingMakesItSearchable() throws {
        let store = try TestStore()
        defer { store.cleanup() }
        let image = try store.recordImage(renderText(["剪贴板历史记录", "Invoice 2026"]))
        _ = try store.db.record(snapshot: TestSupport.snapshot(text: "别的内容"))
        #expect(try store.db.search(query: "剪贴板").isEmpty)

        OCRIndexer(database: store.db, imageVault: store.vault).runUntilIdle()
        #expect(try store.db.nextItemNeedingOCR() == nil)
        let ocr = try #require(try store.db.item(id: image.id)?.ocrText)
        #expect(ocr.contains("剪贴板历史记录"))
        #expect(ocr.contains("Invoice 2026"))
        #expect(try store.db.search(query: "剪贴板").map(\.id) == [image.id])
        #expect(try store.db.search(query: "不存在的词").isEmpty)
    }

    @Test func indexerReadsNewestFirstAndStoresEmptyResults() throws {
        let store = try TestStore()
        defer { store.cleanup() }
        let older = try store.recordImage(TestSupport.png(width: 4, height: 4), at: Date(timeIntervalSince1970: 1))
        let newer = try store.recordImage(TestSupport.png(width: 5, height: 5), at: Date(timeIntervalSince1970: 2))
        let order = ProgressLog()
        let names = [older.imageFilename!: 1, newer.imageFilename!: 2]
        OCRIndexer(database: store.db, imageVault: store.vault) { url in
            order.append(names[url.lastPathComponent] ?? 0, 0)
            return ""
        }.runUntilIdle()
        #expect(order.all.map(\.[0]) == [2, 1], "newest image first")
        #expect(try store.db.nextItemNeedingOCR() == nil)
        #expect(try store.db.item(id: older.id)?.ocrText == "")
    }

    @Test func resultForADeletedImageIsDiscarded() throws {
        let store = try TestStore()
        defer { store.cleanup() }
        let image = try store.recordImage(TestSupport.png(width: 4, height: 4))
        _ = try store.db.delete(itemID: image.id)
        try store.db.updateOCRText(itemID: image.id, text: "late")
        #expect(try store.db.count() == 0)
        #expect(try store.db.nextItemNeedingOCR() == nil)
    }
}

struct SettingsTests {
    private func withDefaults(_ body: (UserDefaults) throws -> Void) rethrows {
        let suite = "com.boltclip.test.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        try body(defaults)
    }

    @Test func freshDefaults() {
        withDefaults { defaults in
            let s = SettingsStore(defaults: defaults).current
            #expect(s.recordText && s.recordImages && s.recordFiles)
            #expect(s.ignoreConcealedContent)
            #expect(!s.ignoreRemoteTextAndImages)
            #expect(s.ignoreRemoteFiles)
            #expect(s.maxTextLength == 256_000)
            #expect(s.textRetention == .threeMonths && s.imageRetention == .threeMonths && s.filesRetention == .threeMonths)
            #expect(s.viewerHotKey.displayString == "⌥⌘C")
            #expect(!s.isPaused)
            #expect(s.isIgnored(bundleID: "COM.1PASSWORD.1PASSWORD"))
            #expect(s.isIgnored(bundleID: "com.apple.Passwords"))
            #expect(!s.isIgnored(bundleID: "com.apple.Notes"))
            #expect(!s.isIgnored(bundleID: nil))
        }
    }

    @Test func updatesPersist() {
        withDefaults { defaults in
            SettingsStore(defaults: defaults).update { s in
                s.textRetention = .week
                s.ignoreRemoteTextAndImages = true
                s.maxTextLength = 64_000
                s.isPaused = true
                s.ignoredApps = ["com.example.secret": "Secret"]
                s.viewerHotKey = HotKeyCombo(keyCode: 9, carbonModifiers: HotKeyCombo.commandMask | HotKeyCombo.shiftMask)
            }
            let s = SettingsStore(defaults: defaults).current
            #expect(s.textRetention == .week)
            #expect(s.ignoreRemoteTextAndImages)
            #expect(s.maxTextLength == 64_000)
            #expect(s.isPaused)
            #expect(s.ignoredApps == ["com.example.secret": "Secret"])
            #expect(s.viewerHotKey.displayString == "⇧⌘V")
        }
    }

    @Test func legacySettingsAreMigrated() {
        withDefaults { defaults in
            defaults.set(true, forKey: "boltclip.ignoreUniversalClipboard")
            defaults.set(["com.1password.1password", "com.example.unknown"], forKey: "boltclip.ignoredBundleIDs")
            defaults.set(500_000, forKey: "boltclip.maxTextLength")
            defaults.set(90, forKey: "boltclip.textRetention")
            let s = SettingsStore(defaults: defaults).current
            #expect(s.ignoreRemoteTextAndImages && s.ignoreRemoteFiles)
            #expect(s.ignoredApps["com.1password.1password"] == "1Password")
            #expect(s.ignoredApps["com.example.unknown"] == "com.example.unknown")
            // Defaults added after 1.0 are added to a migrated list.
            #expect(s.ignoredApps["com.apple.Passwords"] == "Passwords")
            #expect(s.ignoredApps["com.apple.SecurityAgent"] == "SecurityAgent")
            #expect(s.maxTextLength == 256_000)
            #expect(s.textRetention == .threeMonths)
        }
    }

    @Test func hotKeyRules() {
        #expect(HotKeyCombo.isAcceptable(keyCode: 8, carbonModifiers: HotKeyCombo.commandMask | HotKeyCombo.optionMask))
        #expect(!HotKeyCombo.isAcceptable(keyCode: 8, carbonModifiers: HotKeyCombo.shiftMask))
        #expect(HotKeyCombo.isAcceptable(keyCode: 122, carbonModifiers: 0)) // F1
        #expect(HotKeyCombo.isAcceptable(keyCode: 90, carbonModifiers: 0)) // F20
        #expect(!HotKeyCombo.isAcceptable(keyCode: 123, carbonModifiers: 0)) // ←
        #expect(!HotKeyCombo.isAcceptable(keyCode: 115, carbonModifiers: 0)) // Home
        #expect(HotKeyCombo.keyLabel(for: 10) == "§")
        #expect(HotKeyCombo(keyCode: 49, carbonModifiers: HotKeyCombo.controlMask).displayString == "⌃Space")
    }
}
