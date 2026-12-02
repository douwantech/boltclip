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

public final class HistoryDatabase: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.boltclip.app.database", qos: .userInitiated)
    private var db: OpaquePointer?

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
        }
    }

    deinit {
        if let handle = db {
            sqlite3_close(handle)
        }
    }

    public func record(
        snapshot: ClipSnapshot,
        imageFilename: String? = nil,
        moveToTopIfDuplicate: Bool = true
    ) throws -> (item: ClipItem, isNew: Bool) {
        try queue.sync {
            if let existing = try findByHashLocked(kind: snapshot.kind, hash: snapshot.contentHash) {
                if moveToTopIfDuplicate {
                    try updateLastUsedLocked(
                        id: existing.id,
                        timestamp: snapshot.capturedAt.timeIntervalSince1970,
                        sourceBundleID: snapshot.sourceAppBundleID ?? existing.sourceAppBundleID,
                        sourceAppName: snapshot.sourceAppName ?? existing.sourceAppName
                    )
                    if let refreshed = try fetchByIDLocked(id: existing.id) {
                        return (refreshed, false)
                    }
                }
                return (existing, false)
            }

            let sql = """
                INSERT INTO items (
                    kind, content_hash, text_content, ocr_text, image_filename,
                    image_width, image_height, file_paths, source_bundle_id,
                    source_app_name, created_at, last_used_at
                ) VALUES (?, ?, ?, NULL, ?, ?, ?, ?, ?, ?, ?, ?);
                """
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
                throw HistoryDatabaseError.statementFailed(lastErrorMessageLocked())
            }
            defer { sqlite3_finalize(stmt) }

            let filesJSON = encodeFilePaths(snapshot.filePaths)
            let ts = snapshot.capturedAt.timeIntervalSince1970

            sqlite3_bind_int(stmt, 1, snapshot.kind.rawValue)
            bindText(stmt, 2, snapshot.contentHash)
            bindOptionalText(stmt, 3, snapshot.textContent)
            bindOptionalText(stmt, 4, imageFilename)
            sqlite3_bind_int(stmt, 5, Int32(snapshot.imageWidth))
            sqlite3_bind_int(stmt, 6, Int32(snapshot.imageHeight))
            bindOptionalText(stmt, 7, filesJSON)
            bindOptionalText(stmt, 8, snapshot.sourceAppBundleID)
            bindOptionalText(stmt, 9, snapshot.sourceAppName)
            sqlite3_bind_double(stmt, 10, ts)
            sqlite3_bind_double(stmt, 11, ts)

            guard sqlite3_step(stmt) == SQLITE_DONE else {
                throw HistoryDatabaseError.statementFailed(lastErrorMessageLocked())
            }

            let rowID = sqlite3_last_insert_rowid(db)
            guard let inserted = try fetchByIDLocked(id: rowID) else {
                throw HistoryDatabaseError.statementFailed("inserted row missing")
            }
            return (inserted, true)
        }
    }

    public func search(query: String, limit: Int = 200) throws -> [ClipItem] {
        try queue.sync {
            let tokens = query
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .split(whereSeparator: { $0.isWhitespace })
                .map { String($0).lowercased() }

            if tokens.isEmpty {
                let sql = "SELECT * FROM items ORDER BY last_used_at DESC LIMIT ?;"
                return try queryItemsLocked(sql: sql) { stmt in
                    sqlite3_bind_int(stmt, 1, Int32(limit))
                }
            }

            // Multi-term case-insensitive match across text, OCR text, filenames, and source app.
            let clauses = tokens.map { _ in
                "(LOWER(COALESCE(text_content, '') || ' ' || COALESCE(ocr_text, '') || ' ' || COALESCE(file_paths, '') || ' ' || COALESCE(source_app_name, '')) LIKE ? ESCAPE '\\')"
            }.joined(separator: " AND ")

            let sql = "SELECT * FROM items WHERE \(clauses) ORDER BY last_used_at DESC LIMIT ?;"
            return try queryItemsLocked(sql: sql) { stmt in
                for (index, token) in tokens.enumerated() {
                    let escaped = token
                        .replacingOccurrences(of: "\\", with: "\\\\")
                        .replacingOccurrences(of: "%", with: "\\%")
                        .replacingOccurrences(of: "_", with: "\\_")
                    bindText(stmt, Int32(index + 1), "%\(escaped)%")
                }
                sqlite3_bind_int(stmt, Int32(tokens.count + 1), Int32(limit))
            }
        }
    }

    public func updateOCRText(itemID: Int64, text: String) throws {
        try queue.sync {
            let sql = "UPDATE items SET ocr_text = ? WHERE id = ?;"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
                throw HistoryDatabaseError.statementFailed(lastErrorMessageLocked())
            }
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, 1, text)
            sqlite3_bind_int64(stmt, 2, itemID)
            guard sqlite3_step(stmt) == SQLITE_DONE else {
                throw HistoryDatabaseError.statementFailed(lastErrorMessageLocked())
            }
        }
    }

    public func itemsNeedingOCR(limit: Int = 50) throws -> [ClipItem] {
        try queue.sync {
            let sql = "SELECT * FROM items WHERE kind = ? AND ocr_text IS NULL ORDER BY last_used_at DESC LIMIT ?;"
            return try queryItemsLocked(sql: sql) { stmt in
                sqlite3_bind_int(stmt, 1, ClipKind.image.rawValue)
                sqlite3_bind_int(stmt, 2, Int32(limit))
            }
        }
    }

    public func markUsed(itemID: Int64, at date: Date = Date(), moveToTop: Bool) throws {
        guard moveToTop else { return }
        try queue.sync {
            let sql = "UPDATE items SET last_used_at = ? WHERE id = ?;"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
                throw HistoryDatabaseError.statementFailed(lastErrorMessageLocked())
            }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_double(stmt, 1, date.timeIntervalSince1970)
            sqlite3_bind_int64(stmt, 2, itemID)
            guard sqlite3_step(stmt) == SQLITE_DONE else {
                throw HistoryDatabaseError.statementFailed(lastErrorMessageLocked())
            }
        }
    }

    @discardableResult
    public func delete(itemID: Int64) throws -> [String] {
        try queue.sync {
            let candidate = try fetchByIDLocked(id: itemID)?.imageFilename
            let sql = "DELETE FROM items WHERE id = ?;"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
                throw HistoryDatabaseError.statementFailed(lastErrorMessageLocked())
            }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_int64(stmt, 1, itemID)
            guard sqlite3_step(stmt) == SQLITE_DONE else {
                throw HistoryDatabaseError.statementFailed(lastErrorMessageLocked())
            }
            guard let name = candidate, !name.isEmpty else { return [] }
            let remaining = try referencedImageFilenamesLocked()
            return remaining.contains(name) ? [] : [name]
        }
    }

    @discardableResult
    public func deleteRecent(since cutoff: Date) throws -> [String] {
        try queue.sync {
            let before = try referencedImageFilenamesLocked()
            let sql = "DELETE FROM items WHERE last_used_at >= ?;"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
                throw HistoryDatabaseError.statementFailed(lastErrorMessageLocked())
            }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_double(stmt, 1, cutoff.timeIntervalSince1970)
            guard sqlite3_step(stmt) == SQLITE_DONE else {
                throw HistoryDatabaseError.statementFailed(lastErrorMessageLocked())
            }
            let after = try referencedImageFilenamesLocked()
            return Array(before.subtracting(after))
        }
    }

    @discardableResult
    public func clearAll() throws -> [String] {
        try queue.sync {
            let before = try referencedImageFilenamesLocked()
            try executeLocked("DELETE FROM items;")
            return Array(before)
        }
    }

    @discardableResult
    public func purgeExpired(now: Date = Date(), retentionFor: (ClipKind) -> RetentionPeriod) throws -> [String] {
        try queue.sync {
            let before = try referencedImageFilenamesLocked()
            for kind in ClipKind.allCases {
                let cutoff = now.timeIntervalSince1970 - retentionFor(kind).duration
                let sql = "DELETE FROM items WHERE kind = ? AND last_used_at < ?;"
                var stmt: OpaquePointer?
                guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
                    throw HistoryDatabaseError.statementFailed(lastErrorMessageLocked())
                }
                defer { sqlite3_finalize(stmt) }
                sqlite3_bind_int(stmt, 1, kind.rawValue)
                sqlite3_bind_double(stmt, 2, cutoff)
                guard sqlite3_step(stmt) == SQLITE_DONE else {
                    throw HistoryDatabaseError.statementFailed(lastErrorMessageLocked())
                }
            }
            let after = try referencedImageFilenamesLocked()
            return Array(before.subtracting(after))
        }
    }

    public func referencedImageFilenames() throws -> Set<String> {
        try queue.sync {
            try referencedImageFilenamesLocked()
        }
    }

    public func count() throws -> Int {
        try queue.sync {
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, "SELECT COUNT(*) FROM items;", -1, &stmt, nil) == SQLITE_OK else {
                throw HistoryDatabaseError.statementFailed(lastErrorMessageLocked())
            }
            defer { sqlite3_finalize(stmt) }
            if sqlite3_step(stmt) == SQLITE_ROW {
                return Int(sqlite3_column_int64(stmt, 0))
            }
            return 0
        }
    }

    // MARK: - Private SQLite Helpers

    private func executeLocked(_ sql: String) throws {
        var errMsg: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(db, sql, nil, nil, &errMsg) != SQLITE_OK {
            let message = errMsg.map { String(cString: $0) } ?? lastErrorMessageLocked()
            sqlite3_free(errMsg)
            throw HistoryDatabaseError.statementFailed(message)
        }
    }

    private func lastErrorMessageLocked() -> String {
        db.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "unknown sqlite error"
    }

    private func findByHashLocked(kind: ClipKind, hash: String) throws -> ClipItem? {
        let sql = "SELECT * FROM items WHERE kind = ? AND content_hash = ? LIMIT 1;"
        return try queryItemsLocked(sql: sql) { stmt in
            sqlite3_bind_int(stmt, 1, kind.rawValue)
            bindText(stmt, 2, hash)
        }.first
    }

    private func fetchByIDLocked(id: Int64) throws -> ClipItem? {
        let sql = "SELECT * FROM items WHERE id = ? LIMIT 1;"
        return try queryItemsLocked(sql: sql) { stmt in
            sqlite3_bind_int64(stmt, 1, id)
        }.first
    }

    private func updateLastUsedLocked(
        id: Int64,
        timestamp: TimeInterval,
        sourceBundleID: String?,
        sourceAppName: String?
    ) throws {
        let sql = "UPDATE items SET last_used_at = ?, source_bundle_id = ?, source_app_name = ? WHERE id = ?;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw HistoryDatabaseError.statementFailed(lastErrorMessageLocked())
        }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_double(stmt, 1, timestamp)
        bindOptionalText(stmt, 2, sourceBundleID)
        bindOptionalText(stmt, 3, sourceAppName)
        sqlite3_bind_int64(stmt, 4, id)
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw HistoryDatabaseError.statementFailed(lastErrorMessageLocked())
        }
    }

    private func referencedImageFilenamesLocked() throws -> Set<String> {
        var result = Set<String>()
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(
            db,
            "SELECT DISTINCT image_filename FROM items WHERE image_filename IS NOT NULL AND image_filename != '';",
            -1,
            &stmt,
            nil
        ) == SQLITE_OK else {
            throw HistoryDatabaseError.statementFailed(lastErrorMessageLocked())
        }
        defer { sqlite3_finalize(stmt) }
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let cStr = sqlite3_column_text(stmt, 0) {
                result.insert(String(cString: cStr))
            }
        }
        return result
    }

    private func queryItemsLocked(sql: String, bind: (OpaquePointer?) -> Void) throws -> [ClipItem] {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw HistoryDatabaseError.statementFailed(lastErrorMessageLocked())
        }
        defer { sqlite3_finalize(stmt) }
        bind(stmt)

        var items: [ClipItem] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let id = sqlite3_column_int64(stmt, 0)
            let kindRaw = sqlite3_column_int(stmt, 1)
            let kind = ClipKind(rawValue: kindRaw) ?? .text
            let contentHash = columnText(stmt, 2) ?? ""
            let textContent = columnText(stmt, 3)
            let ocrText = columnText(stmt, 4)
            let imageFilename = columnText(stmt, 5)
            let imageWidth = Int(sqlite3_column_int(stmt, 6))
            let imageHeight = Int(sqlite3_column_int(stmt, 7))
            let filePaths = decodeFilePaths(columnText(stmt, 8))
            let sourceBundleID = columnText(stmt, 9)
            let sourceAppName = columnText(stmt, 10)
            let createdAt = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 11))
            let lastUsedAt = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 12))

            items.append(
                ClipItem(
                    id: id,
                    kind: kind,
                    contentHash: contentHash,
                    textContent: textContent,
                    ocrText: ocrText,
                    imageFilename: imageFilename,
                    imageWidth: imageWidth,
                    imageHeight: imageHeight,
                    filePaths: filePaths,
                    sourceAppBundleID: sourceBundleID,
                    sourceAppName: sourceAppName,
                    createdAt: createdAt,
                    lastUsedAt: lastUsedAt
                )
            )
        }
        return items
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

    private func encodeFilePaths(_ paths: [String]) -> String? {
        guard !paths.isEmpty, let data = try? JSONEncoder().encode(paths) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private func decodeFilePaths(_ raw: String?) -> [String] {
        guard let raw, let data = raw.data(using: .utf8),
              let paths = try? JSONDecoder().decode([String].self, from: data)
        else {
            return []
        }
        return paths
    }
}
