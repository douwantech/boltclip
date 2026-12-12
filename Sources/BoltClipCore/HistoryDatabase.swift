import Foundation
import SQLite3

public enum HistoryDatabaseError: Error, CustomStringConvertible {
    case openFailed(String)
    case statementFailed(String)

    public var description: String {
        switch self {
        case .openFailed(let message): return "SQLite open failed: \(message)"
        case .statementFailed(let message): return "SQLite statement failed: \(message)"
        }
    }
}

private let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// Every whitespace-separated query token must occur in the entry's content, file paths, OCR text, source app
/// name or list title. Matching ignores case, diacritics and full/half width, and treats `%` / `_` literally.
public enum ClipSearch {
    public static let compareOptions: NSString.CompareOptions = [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]

    public static func tokens(_ query: String) -> [String] {
        query.split(whereSeparator: { $0.isWhitespace }).map(String.init)
    }

    public static func haystack(
        kind: ClipKind, text: String?, ocrText: String?, filePaths: [String], appName: String?,
        imageWidth: Int, imageHeight: Int, byteSize: Int
    ) -> String {
        var parts: [String] = []
        if let text { parts.append(text) }
        if !filePaths.isEmpty { parts.append(filePaths.joined(separator: "\n")) }
        if let ocrText, !ocrText.isEmpty { parts.append(ocrText) }
        if let appName { parts.append(appName) }
        parts.append(ClipItem.listTitle(
            kind: kind, text: text, filePaths: filePaths,
            imageWidth: imageWidth, imageHeight: imageHeight, byteSize: byteSize
        ))
        return parts.joined(separator: "\n")
    }

    /// Case, diacritic and width folding plus canonical composition. Stored per entry so a search is a plain
    /// substring scan; the query tokens are folded the same way.
    public static func fold(_ string: String) -> String {
        string.precomposedStringWithCanonicalMapping
            .folding(options: compareOptions, locale: nil)
            .precomposedStringWithCanonicalMapping
    }

    public static func searchText(for item: ClipItem) -> String {
        fold(haystack(
            kind: item.kind, text: item.textContent, ocrText: item.ocrText, filePaths: item.filePaths,
            appName: item.sourceAppName, imageWidth: item.imageWidth, imageHeight: item.imageHeight, byteSize: item.byteSize
        ))
    }

    public static func matches(haystack: String, tokens: [String]) -> Bool {
        let hay = fold(haystack) as NSString
        for token in tokens where hay.range(of: fold(token), options: .literal).location == NSNotFound {
            return false
        }
        return true
    }
}

/// SQLite scalar `boltclip_match(query, kind, text, ocr, file_paths_json, app_name, width, height, byte_size)`.
private let boltclipMatchFunction: @convention(c) (OpaquePointer?, Int32, UnsafeMutablePointer<OpaquePointer?>?) -> Void = { context, argc, argv in
    guard argc == 9, let argv else {
        sqlite3_result_int(context, 0)
        return
    }
    func text(_ i: Int) -> String? {
        guard let raw = sqlite3_value_text(argv[i]) else { return nil }
        return String(cString: raw)
    }
    let tokens = ClipSearch.tokens(text(0) ?? "")
    if tokens.isEmpty {
        sqlite3_result_int(context, 1)
        return
    }
    let kind = ClipKind(rawValue: sqlite3_value_int(argv[1])) ?? .text
    let paths = HistoryDatabase.decodeFilePaths(text(4))
    let hay = ClipSearch.haystack(
        kind: kind, text: text(2), ocrText: text(3), filePaths: paths, appName: text(5),
        imageWidth: Int(sqlite3_value_int64(argv[6])), imageHeight: Int(sqlite3_value_int64(argv[7])),
        byteSize: Int(sqlite3_value_int64(argv[8]))
    )
    sqlite3_result_int(context, ClipSearch.matches(haystack: hay, tokens: tokens) ? 1 : 0)
}

public final class HistoryDatabase: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.boltclip.app.database", qos: .userInitiated)
    private var db: OpaquePointer?

    private static let columns = """
        id, kind, content_hash, text_content, ocr_text, image_filename, image_width, image_height, file_paths,
        source_bundle_id, source_app_name, created_at, last_used_at, source_app_path, byte_size
        """

    private static let searchColumns =
        "kind, text_content, ocr_text, file_paths, source_app_name, image_width, image_height, byte_size"

    public init(databaseURL: URL = BoltClipPaths.databaseURL) throws {
        try FileManager.default.createDirectory(
            at: databaseURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX
        if sqlite3_open_v2(databaseURL.path, &handle, flags, nil) != SQLITE_OK {
            let msg = handle.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "unknown error"
            sqlite3_close(handle)
            throw HistoryDatabaseError.openFailed(msg)
        }
        self.db = handle
        try queue.sync {
            try executeLocked("PRAGMA journal_mode = WAL;")
            try executeLocked("PRAGMA synchronous = NORMAL;")
            try executeLocked("PRAGMA busy_timeout = 3000;")
            try executeLocked(
                """
                CREATE TABLE IF NOT EXISTS items (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    kind INTEGER NOT NULL,
                    content_hash TEXT NOT NULL,
                    text_content TEXT,
                    ocr_text TEXT,
                    image_filename TEXT,
                    image_width INTEGER NOT NULL DEFAULT 0,
                    image_height INTEGER NOT NULL DEFAULT 0,
                    file_paths TEXT,
                    source_bundle_id TEXT,
                    source_app_name TEXT,
                    created_at REAL NOT NULL,
                    last_used_at REAL NOT NULL
                );
                CREATE INDEX IF NOT EXISTS idx_items_last_used ON items(last_used_at DESC);
                CREATE INDEX IF NOT EXISTS idx_items_kind_hash ON items(kind, content_hash);
                """
            )
            let existing = try columnNamesLocked()
            if !existing.contains("source_app_path") {
                try executeLocked("ALTER TABLE items ADD COLUMN source_app_path TEXT;")
            }
            if !existing.contains("byte_size") {
                try executeLocked("ALTER TABLE items ADD COLUMN byte_size INTEGER NOT NULL DEFAULT 0;")
            }
            if !existing.contains("search_text") {
                // Filled for older rows by backfillSearchText(); until then they are matched by boltclip_match.
                try executeLocked("ALTER TABLE items ADD COLUMN search_text TEXT;")
            }
            let status = sqlite3_create_function_v2(
                db, "boltclip_match", 9, SQLITE_UTF8 | SQLITE_DETERMINISTIC, nil,
                boltclipMatchFunction, nil, nil, nil
            )
            guard status == SQLITE_OK else {
                throw HistoryDatabaseError.statementFailed(lastErrorMessageLocked())
            }
        }
    }

    deinit {
        if let handle = db {
            sqlite3_close(handle)
        }
    }

    // MARK: - Recording

    /// Adds a new entry, or for a repeat copy moves the existing one to the top and replaces its source app.
    /// Re-copying always moves to the top; the "move to top when used" setting only covers use from the viewer.
    public func record(snapshot: ClipSnapshot, imageFilename: String? = nil) throws -> (item: ClipItem, isNew: Bool) {
        try queue.sync {
            if let existing = try findByHashLocked(kind: snapshot.kind, hash: snapshot.contentHash) {
                try run(
                    "UPDATE items SET last_used_at = ?, source_bundle_id = ?, source_app_name = ?, source_app_path = ? WHERE id = ?;"
                ) { stmt in
                    sqlite3_bind_double(stmt, 1, snapshot.capturedAt.timeIntervalSince1970)
                    bindOptionalText(stmt, 2, snapshot.sourceAppBundleID)
                    bindOptionalText(stmt, 3, snapshot.sourceAppName)
                    bindOptionalText(stmt, 4, snapshot.sourceAppPath)
                    sqlite3_bind_int64(stmt, 5, existing.id)
                }
                try refreshSearchTextLocked(id: existing.id)
                return (try fetchByIDLocked(id: existing.id) ?? existing, false)
            }
            let rowID = try insertLocked(snapshot, imageFilename: imageFilename, searchText: Self.searchText(for: snapshot))
            guard let inserted = try fetchByIDLocked(id: rowID) else {
                throw HistoryDatabaseError.statementFailed("inserted row missing")
            }
            return (inserted, true)
        }
    }

    /// Inserts entries with their own timestamps (first-seen = last-used = capturedAt) in one transaction.
    /// Entries whose identity already exists (for example copied meanwhile) are skipped. Returns how many were added.
    @discardableResult
    public func insertBatch(_ entries: [(snapshot: ClipSnapshot, imageFilename: String?)]) throws -> Int {
        guard !entries.isEmpty else { return 0 }
        // Fold outside the queue so capture and search are not held up.
        let searchTexts = entries.map { Self.searchText(for: $0.snapshot) }
        return try queue.sync {
            var inserted = 0
            try executeLocked("BEGIN IMMEDIATE;")
            do {
                for (entry, searchText) in zip(entries, searchTexts) {
                    if try findByHashLocked(kind: entry.snapshot.kind, hash: entry.snapshot.contentHash) != nil { continue }
                    _ = try insertLocked(entry.snapshot, imageFilename: entry.imageFilename, searchText: searchText)
                    inserted += 1
                }
                try executeLocked("COMMIT;")
            } catch {
                try? executeLocked("ROLLBACK;")
                throw error
            }
            return inserted
        }
    }

    static func searchText(for snapshot: ClipSnapshot) -> String {
        ClipSearch.fold(ClipSearch.haystack(
            kind: snapshot.kind, text: snapshot.textContent, ocrText: nil, filePaths: snapshot.filePaths,
            appName: snapshot.sourceAppName, imageWidth: snapshot.imageWidth, imageHeight: snapshot.imageHeight,
            byteSize: snapshot.byteSize
        ))
    }

    public func allContentHashes() throws -> Set<String> {
        try queue.sync {
            var result = Set<String>()
            try forEachRowLocked("SELECT content_hash FROM items;", bind: { _ in }) { stmt in
                if let hash = columnText(stmt, 0) { result.insert(hash) }
            }
            return result
        }
    }

    // MARK: - Reading

    /// Newest first by last-used time. An empty query lists everything.
    public func search(query: String, limit: Int = 200, offset: Int = 0) throws -> [ClipItem] {
        try queue.sync {
            let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                return try queryItemsLocked(
                    sql: "SELECT \(Self.columns) FROM items ORDER BY last_used_at DESC, id DESC LIMIT ? OFFSET ?;"
                ) { stmt in
                    sqlite3_bind_int(stmt, 1, Int32(limit))
                    sqlite3_bind_int(stmt, 2, Int32(offset))
                }
            }
            // A pasted essay as a query would exceed SQLite's parameter limit; 64 words is plenty.
            let tokens = ClipSearch.tokens(trimmed).prefix(64).map(ClipSearch.fold)
            let folded = tokens.map { _ in "instr(search_text, ?) > 0" }.joined(separator: " AND ")
            let sql = """
                SELECT \(Self.columns) FROM items
                WHERE (search_text IS NOT NULL AND \(folded))
                   OR (search_text IS NULL AND boltclip_match(?, \(Self.searchColumns)))
                ORDER BY last_used_at DESC, id DESC LIMIT ? OFFSET ?;
                """
            return try queryItemsLocked(sql: sql) { stmt in
                var index: Int32 = 1
                for token in tokens {
                    bindText(stmt, index, token)
                    index += 1
                }
                bindText(stmt, index, trimmed)
                sqlite3_bind_int(stmt, index + 1, Int32(limit))
                sqlite3_bind_int(stmt, index + 2, Int32(offset))
            }
        }
    }

    public func item(id: Int64) throws -> ClipItem? {
        try queue.sync { try fetchByIDLocked(id: id) }
    }

    public func count() throws -> Int {
        try queue.sync {
            var total = 0
            try forEachRowLocked("SELECT COUNT(*) FROM items;", bind: { _ in }) { stmt in
                total = Int(sqlite3_column_int64(stmt, 0))
            }
            return total
        }
    }

    // MARK: - OCR

    /// The unread image (no OCR text yet) with the most recent last-used time.
    public func nextItemNeedingOCR() throws -> ClipItem? {
        try itemsNeedingOCR(limit: 1).first
    }

    public func itemsNeedingOCR(limit: Int = 50) throws -> [ClipItem] {
        try queue.sync {
            try queryItemsLocked(
                sql: "SELECT \(Self.columns) FROM items WHERE kind = ? AND ocr_text IS NULL ORDER BY last_used_at DESC LIMIT ?;"
            ) { stmt in
                sqlite3_bind_int(stmt, 1, ClipKind.image.rawValue)
                sqlite3_bind_int(stmt, 2, Int32(limit))
            }
        }
    }

    /// Stores recognised text; an empty string means "read, nothing found". A deleted entry is simply not updated.
    public func updateOCRText(itemID: Int64, text: String) throws {
        try queue.sync {
            try run("UPDATE items SET ocr_text = ? WHERE id = ?;") { stmt in
                bindText(stmt, 1, text)
                sqlite3_bind_int64(stmt, 2, itemID)
            }
            try refreshSearchTextLocked(id: itemID)
        }
    }

    // MARK: - Image sizes (for list titles)

    public func imagesMissingByteSize() throws -> [(id: Int64, filename: String)] {
        try queue.sync {
            var rows: [(Int64, String)] = []
            try forEachRowLocked(
                "SELECT id, image_filename FROM items WHERE kind = ? AND byte_size = 0 AND image_filename IS NOT NULL;",
                bind: { sqlite3_bind_int($0, 1, ClipKind.image.rawValue) }
            ) { stmt in
                if let name = columnText(stmt, 1) { rows.append((sqlite3_column_int64(stmt, 0), name)) }
            }
            return rows
        }
    }

    public func setByteSize(itemID: Int64, byteSize: Int) throws {
        try queue.sync {
            try run("UPDATE items SET byte_size = ? WHERE id = ?;") { stmt in
                sqlite3_bind_int64(stmt, 1, Int64(byteSize))
                sqlite3_bind_int64(stmt, 2, itemID)
            }
            try refreshSearchTextLocked(id: itemID)
        }
    }

    /// Computes the folded search text for rows written before it existed. Returns how many rows were filled.
    /// Folding happens outside the database queue, so capture and search keep running meanwhile.
    @discardableResult
    public func backfillSearchText(batchSize: Int = 100) throws -> Int {
        var total = 0
        var lastID: Int64 = 0
        while true {
            let rows: [ClipItem] = try queue.sync {
                try queryItemsLocked(
                    sql: "SELECT \(Self.columns) FROM items WHERE search_text IS NULL AND id > ? ORDER BY id LIMIT ?;"
                ) { stmt in
                    sqlite3_bind_int64(stmt, 1, lastID)
                    sqlite3_bind_int(stmt, 2, Int32(batchSize))
                }
            }
            guard let last = rows.last else { return total }
            lastID = last.id
            let folded = rows.map { ($0.id, ClipSearch.searchText(for: $0)) }
            try queue.sync {
                try executeLocked("BEGIN IMMEDIATE;")
                do {
                    // Only rows still unfilled: a concurrent update may already have written a fresher value.
                    for (id, text) in folded {
                        try run("UPDATE items SET search_text = ? WHERE id = ? AND search_text IS NULL;") { stmt in
                            bindText(stmt, 1, text)
                            sqlite3_bind_int64(stmt, 2, id)
                        }
                    }
                    try executeLocked("COMMIT;")
                } catch {
                    try? executeLocked("ROLLBACK;")
                    throw error
                }
            }
            total += rows.count
            if rows.count < batchSize { return total }
        }
    }

    // MARK: - Use, deletion and retention

    public func markUsed(itemID: Int64, at date: Date = Date(), moveToTop: Bool) throws {
        guard moveToTop else { return }
        try queue.sync {
            try run("UPDATE items SET last_used_at = ? WHERE id = ?;") { stmt in
                sqlite3_bind_double(stmt, 1, date.timeIntervalSince1970)
                sqlite3_bind_int64(stmt, 2, itemID)
            }
        }
    }

    /// Returns image files no longer referenced by any entry.
    @discardableResult
    public func delete(itemID: Int64) throws -> [String] {
        try deleting { try run("DELETE FROM items WHERE id = ?;") { sqlite3_bind_int64($0, 1, itemID) } }
    }

    /// Deletes entries last used at or after the cutoff (including old entries that were re-copied recently).
    @discardableResult
    public func deleteRecent(since cutoff: Date) throws -> [String] {
        try deleting {
            try run("DELETE FROM items WHERE last_used_at >= ?;") { sqlite3_bind_double($0, 1, cutoff.timeIntervalSince1970) }
        }
    }

    @discardableResult
    public func clearAll() throws -> [String] {
        try deleting { try executeLocked("DELETE FROM items;") }
    }

    /// Deletes entries whose last-used time is before their kind's retention cutoff.
    @discardableResult
    public func purgeExpired(
        now: Date = Date(),
        calendar: Calendar = .current,
        retentionFor: (ClipKind) -> RetentionPeriod
    ) throws -> [String] {
        try deleting {
            for kind in ClipKind.allCases {
                let cutoff = retentionFor(kind).cutoff(before: now, calendar: calendar)
                try run("DELETE FROM items WHERE kind = ? AND last_used_at < ?;") { stmt in
                    sqlite3_bind_int(stmt, 1, kind.rawValue)
                    sqlite3_bind_double(stmt, 2, cutoff.timeIntervalSince1970)
                }
            }
        }
    }

    public func referencedImageFilenames() throws -> Set<String> {
        try queue.sync { try referencedImageFilenamesLocked() }
    }

    // MARK: - Private SQLite helpers

    private func deleting(_ body: () throws -> Void) throws -> [String] {
        try queue.sync {
            let before = try referencedImageFilenamesLocked()
            try body()
            let after = try referencedImageFilenamesLocked()
            return Array(before.subtracting(after)).sorted()
        }
    }

    private func insertLocked(_ snapshot: ClipSnapshot, imageFilename: String?, searchText: String) throws -> Int64 {
        let ts = snapshot.capturedAt.timeIntervalSince1970
        try run(
            """
            INSERT INTO items (
                kind, content_hash, text_content, ocr_text, image_filename, image_width, image_height, file_paths,
                source_bundle_id, source_app_name, created_at, last_used_at, source_app_path, byte_size, search_text
            ) VALUES (?, ?, ?, NULL, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
            """
        ) { stmt in
            sqlite3_bind_int(stmt, 1, snapshot.kind.rawValue)
            bindText(stmt, 2, snapshot.contentHash)
            bindOptionalText(stmt, 3, snapshot.textContent)
            bindOptionalText(stmt, 4, imageFilename)
            sqlite3_bind_int(stmt, 5, Int32(snapshot.imageWidth))
            sqlite3_bind_int(stmt, 6, Int32(snapshot.imageHeight))
            bindOptionalText(stmt, 7, Self.encodeFilePaths(snapshot.filePaths))
            bindOptionalText(stmt, 8, snapshot.sourceAppBundleID)
            bindOptionalText(stmt, 9, snapshot.sourceAppName)
            sqlite3_bind_double(stmt, 10, ts)
            sqlite3_bind_double(stmt, 11, ts)
            bindOptionalText(stmt, 12, snapshot.sourceAppPath)
            sqlite3_bind_int64(stmt, 13, Int64(snapshot.byteSize))
            bindText(stmt, 14, searchText)
        }
        return sqlite3_last_insert_rowid(db)
    }

    private func refreshSearchTextLocked(id: Int64) throws {
        guard let item = try fetchByIDLocked(id: id) else { return }
        try setSearchTextLocked(id: id, ClipSearch.searchText(for: item))
    }

    private func setSearchTextLocked(id: Int64, _ text: String) throws {
        try run("UPDATE items SET search_text = ? WHERE id = ?;") { stmt in
            bindText(stmt, 1, text)
            sqlite3_bind_int64(stmt, 2, id)
        }
    }

    private func run(_ sql: String, bind: (OpaquePointer?) -> Void) throws {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw HistoryDatabaseError.statementFailed(lastErrorMessageLocked())
        }
        defer { sqlite3_finalize(stmt) }
        bind(stmt)
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw HistoryDatabaseError.statementFailed(lastErrorMessageLocked())
        }
    }

    private func forEachRowLocked(_ sql: String, bind: (OpaquePointer?) -> Void, row: (OpaquePointer?) -> Void) throws {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw HistoryDatabaseError.statementFailed(lastErrorMessageLocked())
        }
        defer { sqlite3_finalize(stmt) }
        bind(stmt)
        while true {
            let status = sqlite3_step(stmt)
            if status == SQLITE_ROW {
                row(stmt)
            } else if status == SQLITE_DONE {
                return
            } else {
                throw HistoryDatabaseError.statementFailed(lastErrorMessageLocked())
            }
        }
    }

    private func executeLocked(_ sql: String) throws {
        var errMsg: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(db, sql, nil, nil, &errMsg) != SQLITE_OK {
            let message = errMsg.map { String(cString: $0) } ?? lastErrorMessageLocked()
            sqlite3_free(errMsg)
            throw HistoryDatabaseError.statementFailed(message)
        }
    }

    private func columnNamesLocked() throws -> Set<String> {
        var names = Set<String>()
        try forEachRowLocked("PRAGMA table_info(items);", bind: { _ in }) { stmt in
            if let name = columnText(stmt, 1) { names.insert(name) }
        }
        return names
    }

    private func lastErrorMessageLocked() -> String {
        db.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "unknown sqlite error"
    }

    private func findByHashLocked(kind: ClipKind, hash: String) throws -> ClipItem? {
        try queryItemsLocked(sql: "SELECT \(Self.columns) FROM items WHERE kind = ? AND content_hash = ? LIMIT 1;") { stmt in
            sqlite3_bind_int(stmt, 1, kind.rawValue)
            bindText(stmt, 2, hash)
        }.first
    }

    private func fetchByIDLocked(id: Int64) throws -> ClipItem? {
        try queryItemsLocked(sql: "SELECT \(Self.columns) FROM items WHERE id = ? LIMIT 1;") { stmt in
            sqlite3_bind_int64(stmt, 1, id)
        }.first
    }

    private func referencedImageFilenamesLocked() throws -> Set<String> {
        var result = Set<String>()
        try forEachRowLocked(
            "SELECT DISTINCT image_filename FROM items WHERE image_filename IS NOT NULL AND image_filename != '';",
            bind: { _ in }
        ) { stmt in
            if let name = columnText(stmt, 0) { result.insert(name) }
        }
        return result
    }

    private func queryItemsLocked(sql: String, bind: (OpaquePointer?) -> Void) throws -> [ClipItem] {
        var items: [ClipItem] = []
        try forEachRowLocked(sql, bind: bind) { stmt in
            items.append(
                ClipItem(
                    id: sqlite3_column_int64(stmt, 0),
                    kind: ClipKind(rawValue: sqlite3_column_int(stmt, 1)) ?? .text,
                    contentHash: columnText(stmt, 2) ?? "",
                    textContent: columnText(stmt, 3),
                    ocrText: columnText(stmt, 4),
                    imageFilename: columnText(stmt, 5),
                    imageWidth: Int(sqlite3_column_int(stmt, 6)),
                    imageHeight: Int(sqlite3_column_int(stmt, 7)),
                    byteSize: Int(sqlite3_column_int64(stmt, 14)),
                    filePaths: Self.decodeFilePaths(columnText(stmt, 8)),
                    sourceAppBundleID: columnText(stmt, 9),
                    sourceAppName: columnText(stmt, 10),
                    sourceAppPath: columnText(stmt, 13),
                    createdAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 11)),
                    lastUsedAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 12))
                )
            )
        }
        return items
    }

    static func encodeFilePaths(_ paths: [String]) -> String? {
        guard !paths.isEmpty, let data = try? JSONEncoder().encode(paths) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func decodeFilePaths(_ raw: String?) -> [String] {
        guard let raw, let data = raw.data(using: .utf8),
              let paths = try? JSONDecoder().decode([String].self, from: data)
        else {
            return []
        }
        return paths
    }
}

private func bindText(_ stmt: OpaquePointer?, _ index: Int32, _ value: String) {
    sqlite3_bind_text(stmt, index, value, -1, sqliteTransient)
}

private func bindOptionalText(_ stmt: OpaquePointer?, _ index: Int32, _ value: String?) {
    if let value {
        sqlite3_bind_text(stmt, index, value, -1, sqliteTransient)
    } else {
        sqlite3_bind_null(stmt, index)
    }
}

private func columnText(_ stmt: OpaquePointer?, _ index: Int32) -> String? {
    guard let cStr = sqlite3_column_text(stmt, index) else { return nil }
    return String(cString: cStr)
}
