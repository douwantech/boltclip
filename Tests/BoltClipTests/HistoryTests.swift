import AppKit
import BoltClipCore
import Foundation
import SQLite3
import Testing

struct HistoryTests {
    private let t0 = Date(timeIntervalSince1970: 1_000_000)

    @Test func newestFirstAndRepeatCopyMovesToTopWithNewSource() throws {
        let store = try TestStore()
        defer { store.cleanup() }
        let first = try store.db.record(snapshot: TestSupport.snapshot(text: "one", app: "iTerm2", bundleID: "com.googlecode.iterm2", at: t0))
        _ = try store.db.record(snapshot: TestSupport.snapshot(text: "two", app: "iTerm2", bundleID: "com.googlecode.iterm2", at: t0 + 1))
        #expect(try store.titles() == ["two", "one"])

        let again = try store.db.record(snapshot: TestSupport.snapshot(text: "one", app: "Google Chrome", bundleID: "com.google.Chrome", at: t0 + 2))
        #expect(again.isNew == false)
        #expect(again.item.id == first.item.id)
        #expect(try store.titles() == ["one", "two"])
        let top = try #require(try store.db.search(query: "").first)
        #expect(top.lastUsedAt == t0 + 2)
        #expect(top.sourceAppBundleID == "com.google.Chrome")

        // A repeat copy with no source replaces the source with none.
        _ = try store.db.record(snapshot: TestSupport.snapshot(text: "one", at: t0 + 3))
        #expect(try store.db.search(query: "").first?.sourceAppName == nil)
    }

    @Test func textAndFileListWithSameContentAreDifferentClips() throws {
        let store = try TestStore()
        defer { store.cleanup() }
        _ = try store.db.record(snapshot: TestSupport.snapshot(text: "/tmp/a.txt"))
        _ = try store.db.record(snapshot: TestSupport.snapshot(files: ["/tmp/a.txt"]))
        #expect(try store.db.count() == 2)
    }

    @Test func imagesAreDeduplicatedAndTitledWithSize() throws {
        let store = try TestStore()
        defer { store.cleanup() }
        let png = TestSupport.png(width: 30, height: 20)
        try store.recordImage(png, at: t0)
        _ = try store.db.record(snapshot: TestSupport.snapshot(text: "between", at: t0 + 1))
        try store.recordImage(png, at: t0 + 2)
        #expect(try store.db.count() == 2)
        #expect(store.imageFiles.count == 1)
        let top = try #require(try store.db.search(query: "").first)
        #expect(top.kind == .image)
        #expect(top.listTitle == "Image: 30x20 (\(ListTitle.formattedSize(png.count)))")
    }

    @Test func nonImageBytesAreRejected() throws {
        let store = try TestStore()
        defer { store.cleanup() }
        #expect(throws: ImageVaultError.self) { try store.vault.store(rawImageData: Data("not an image".utf8)) }
        #expect(store.imageFiles.isEmpty)
    }

    @Test func searchIsCaseDiacriticAndWidthInsensitiveAndLiteral() throws {
        let store = try TestStore()
        defer { store.cleanup() }
        for (i, text) in [
            "Deploy the Staging server", "今天的会议纪要", "明天", "100% done", "100 done", "a_c",
            "Café au lait", "ａｂｃ１２３", "Straße", "İstanbul", "你好，世界",
        ].enumerated() {
            _ = try store.db.record(snapshot: TestSupport.snapshot(text: text, at: t0 + Double(i)))
        }
        #expect(try store.titles("the staging") == ["Deploy the Staging server"])
        // Words are matched independently, in any order.
        #expect(try store.titles("staging deploy") == ["Deploy the Staging server"])
        #expect(try store.titles("会议") == ["今天的会议纪要"])
        #expect(try store.titles("100%") == ["100% done"])
        #expect(try store.titles("a%c").isEmpty)
        #expect(try store.titles("cafe") == ["Café au lait"])
        #expect(try store.titles("ABC123") == ["ａｂｃ１２３"])
        #expect(try store.titles("strasse") == ["Straße"])
        #expect(try store.titles("istanbul") == ["İstanbul"])
        #expect(try store.titles("你好,世界") == ["你好，世界"])
    }

    @Test func searchCoversFullContentPathsTitlesAndOCR() throws {
        let store = try TestStore()
        defer { store.cleanup() }
        let long = String(repeating: "x ", count: 500) + "needle"
        _ = try store.db.record(snapshot: TestSupport.snapshot(text: long, at: t0))
        _ = try store.db.record(snapshot: TestSupport.snapshot(files: ["/tmp/reports/q3.pdf"], at: t0 + 1))
        let image = try store.recordImage(TestSupport.png(width: 12, height: 9), at: t0 + 2)
        try store.db.updateOCRText(itemID: image.id, text: "Quarterly REPORT 发票")

        #expect(try store.db.search(query: "needle").count == 1)
        #expect(try store.titles("reports") == ["File: q3.pdf"])
        #expect(try store.titles("File:") == ["File: q3.pdf"])
        #expect(try store.db.search(query: "image").map(\.id) == [image.id])
        #expect(try store.db.search(query: "12x9").map(\.id) == [image.id])
        #expect(try store.db.search(query: "quarterly report").map(\.id) == [image.id])
        #expect(try store.db.search(query: "发票").map(\.id) == [image.id])
        #expect(try store.db.search(query: "不存在").isEmpty)
    }

    @Test func paging() throws {
        let store = try TestStore()
        defer { store.cleanup() }
        for i in 0..<5 {
            _ = try store.db.record(snapshot: TestSupport.snapshot(text: "clip \(i)", at: t0 + Double(i)))
        }
        #expect(try store.db.search(query: "", limit: 2, offset: 0).map(\.listTitle) == ["clip 4", "clip 3"])
        #expect(try store.db.search(query: "", limit: 2, offset: 2).map(\.listTitle) == ["clip 2", "clip 1"])
        #expect(try store.db.search(query: "clip", limit: 2, offset: 4).map(\.listTitle) == ["clip 0"])
    }

    @Test func markUsedDeleteAndClear() throws {
        let store = try TestStore()
        defer { store.cleanup() }
        let old = try store.db.record(snapshot: TestSupport.snapshot(text: "old", at: t0)).item
        _ = try store.db.record(snapshot: TestSupport.snapshot(text: "new", at: t0 + 1))
        try store.db.markUsed(itemID: old.id, at: t0 + 2, moveToTop: true)
        #expect(try store.titles() == ["old", "new"])
        try store.db.markUsed(itemID: old.id, at: t0 + 3, moveToTop: false)
        #expect(try store.db.item(id: old.id)?.lastUsedAt == t0 + 2)

        let image = try store.recordImage(TestSupport.png(width: 5, height: 5), at: t0 + 600)
        store.vault.remove(filenames: try store.db.delete(itemID: image.id))
        #expect(try store.db.count() == 2)
        #expect(store.imageFiles.isEmpty)

        _ = try store.db.record(snapshot: TestSupport.snapshot(text: "recent", at: t0 + 600))
        _ = try store.db.deleteRecent(since: t0 + 300)
        #expect(try store.titles() == ["old", "new"])

        try store.recordImage(TestSupport.png(width: 5, height: 5))
        store.vault.remove(filenames: try store.db.clearAll())
        #expect(try store.db.count() == 0)
        #expect(store.imageFiles.isEmpty)
    }

    @Test func retentionPerKindUsesLastUsedTime() throws {
        let store = try TestStore()
        defer { store.cleanup() }
        let calendar = TestSupport.gregorianUTC()
        let now = TestSupport.date(2026, 10, 31, 12, calendar: calendar)
        let tenDaysAgo = now.addingTimeInterval(-10 * 86_400)
        let ninetyDaysAgo = now.addingTimeInterval(-90 * 86_400)

        _ = try store.db.record(snapshot: TestSupport.snapshot(text: "old text", at: tenDaysAgo))
        _ = try store.db.record(snapshot: TestSupport.snapshot(files: ["/tmp/old.txt"], at: tenDaysAgo))
        try store.recordImage(TestSupport.png(width: 3, height: 3), at: tenDaysAgo)
        let used = try store.db.record(snapshot: TestSupport.snapshot(text: "old but used", at: ninetyDaysAgo)).item
        try store.db.markUsed(itemID: used.id, at: now, moveToTop: true)
        _ = try store.db.record(snapshot: TestSupport.snapshot(text: "fresh text", at: now))

        let orphans = try store.db.purgeExpired(now: now, calendar: calendar) { kind in
            switch kind {
            case .text: return .week
            case .image: return .day
            case .files: return .month
            }
        }
        store.vault.remove(filenames: orphans)
        #expect(try store.titles() == ["fresh text", "old but used", "File: old.txt"])
        #expect(store.imageFiles.isEmpty)
    }

    @Test func retentionCutoffsUseCalendarArithmetic() {
        let calendar = TestSupport.gregorianUTC()
        let now = TestSupport.date(2026, 10, 31, 12, calendar: calendar)
        #expect(RetentionPeriod.day.cutoff(before: now, calendar: calendar) == TestSupport.date(2026, 10, 30, 12, calendar: calendar))
        #expect(RetentionPeriod.week.cutoff(before: now, calendar: calendar) == TestSupport.date(2026, 10, 24, 12, calendar: calendar))
        #expect(RetentionPeriod.month.cutoff(before: now, calendar: calendar) == TestSupport.date(2026, 9, 30, 12, calendar: calendar))
        #expect(RetentionPeriod.threeMonths.cutoff(before: now, calendar: calendar) == TestSupport.date(2026, 7, 31, 12, calendar: calendar))
    }

    @Test func orphanSweepComparesNamesAndNeverDeletesOnFailedQuery() throws {
        let store = try TestStore()
        defer { store.cleanup() }
        let kept = try store.recordImage(TestSupport.png(width: 4, height: 4))
        try Data("x".utf8).write(to: store.vault.directory.appendingPathComponent("orphan.png"))

        store.vault.sweepOrphans(referenced: nil)
        #expect(Set(store.imageFiles) == [kept.imageFilename!, "orphan.png"])

        store.vault.sweepOrphans(referenced: try store.db.referencedImageFilenames())
        #expect(store.imageFiles == [kept.imageFilename!])
    }

    @Test func removeUnreferencedKeepsFilesStillInUse() throws {
        let store = try TestStore()
        defer { store.cleanup() }
        let kept = try store.vault.store(rawImageData: TestSupport.png(width: 4, height: 4))
        let gone = try store.vault.store(rawImageData: TestSupport.png(width: 5, height: 4))

        store.vault.removeUnreferenced([kept.filename, gone.filename]) { nil }
        #expect(store.imageFiles.count == 2)
        store.vault.removeUnreferenced([kept.filename, gone.filename]) { [kept.filename] }
        #expect(store.imageFiles == [kept.filename])
    }

    @Test func existingDatabasesGainNewColumns() throws {
        let store = try TestStore()
        defer { store.cleanup() }
        _ = try store.db.record(snapshot: TestSupport.snapshot(text: "persisted"))
        // Reopening runs the migration again without harm.
        let reopened = try HistoryDatabase(databaseURL: store.dir.appendingPathComponent("history.sqlite"))
        #expect(try reopened.search(query: "persisted").count == 1)
    }

    @Test func version1DatabasesAreSearchableBeforeAndAfterBackfill() throws {
        let dir = try TestSupport.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("history.sqlite")
        var raw: OpaquePointer?
        #expect(sqlite3_open(url.path, &raw) == SQLITE_OK)
        let hash = ContentIdentity.text("Café Report")
        let sql = """
            CREATE TABLE items (
                id INTEGER PRIMARY KEY AUTOINCREMENT, kind INTEGER NOT NULL, content_hash TEXT NOT NULL,
                text_content TEXT, ocr_text TEXT, image_filename TEXT, image_width INTEGER NOT NULL DEFAULT 0,
                image_height INTEGER NOT NULL DEFAULT 0, file_paths TEXT, source_bundle_id TEXT, source_app_name TEXT,
                created_at REAL NOT NULL, last_used_at REAL NOT NULL
            );
            INSERT INTO items (kind, content_hash, text_content, source_app_name, created_at, last_used_at)
            VALUES (1, '\(hash)', 'Café Report', 'Notes', 1000, 1000);
            """
        #expect(sqlite3_exec(raw, sql, nil, nil, nil) == SQLITE_OK)
        sqlite3_close(raw)

        let db = try HistoryDatabase(databaseURL: url)
        #expect(try db.search(query: "cafe report").count == 1)
        #expect(try db.backfillSearchText() == 1)
        #expect(try db.backfillSearchText() == 0)
        #expect(try db.search(query: "cafe report").count == 1)
        #expect(try db.search(query: "notes").count == 1)
        // A repeat copy de-duplicates against the old row.
        _ = try db.record(snapshot: TestSupport.snapshot(text: "Café Report"))
        #expect(try db.count() == 1)
    }

    @Test func batchInsertSkipsEntriesThatAppearedMeanwhile() throws {
        let store = try TestStore()
        defer { store.cleanup() }
        _ = try store.db.record(snapshot: TestSupport.snapshot(text: "copied during import", at: t0 + 50))
        let inserted = try store.db.insertBatch([
            (TestSupport.snapshot(text: "copied during import", at: t0), nil),
            (TestSupport.snapshot(text: "only in alfred", at: t0), nil),
        ])
        #expect(inserted == 1)
        #expect(try store.db.count() == 2)
        #expect(try store.db.search(query: "copied during").first?.lastUsedAt == t0 + 50)
    }

    @Test func listTitles() {
        #expect(ListTitle.text("  git status\n\n  --short\t-b ") == "git status --short -b")
        #expect(ListTitle.text(String(repeating: "a", count: 1_000_000)).count == 200)
        #expect(ListTitle.files(["/tmp/a.pdf"]) == "File: a.pdf")
        #expect(ListTitle.files(["/tmp/a.pdf", "/tmp/b.png"]) == "2 Files: a.pdf, b.png")
        #expect(ListTitle.image(width: 1592, height: 650, byteSize: 3_000_000) == "Image: 1592x650 (3.0 MB)")
        #expect(ListTitle.image(width: 10, height: 10, byteSize: 2_500) == "Image: 10x10 (2 KB)")
    }

    @Test func copiedTime() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        let now = TestSupport.date(2026, 10, 31, 20, calendar: calendar)
        func copied(_ y: Int, _ m: Int, _ d: Int, _ h: Int, _ mi: Int) -> String {
            CopiedTimeFormatter.string(for: TestSupport.date(y, m, d, h, mi, calendar: calendar), now: now, calendar: calendar)
        }
        #expect(copied(2026, 10, 31, 13, 31) == "Copied today 13:31")
        #expect(copied(2026, 10, 30, 9, 5) == "Copied yesterday 09:05")
        #expect(copied(2026, 8, 7, 9, 5) == "Copied Aug 7 09:05")
        #expect(copied(2025, 8, 7, 9, 5) == "Copied Aug 7, 2025 09:05")
    }
}
