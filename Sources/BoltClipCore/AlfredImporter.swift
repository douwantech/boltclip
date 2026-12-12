import Foundation
import SQLite3

public struct AlfredImportResult: Equatable, Sendable {
    public var imported = 0
    public var duplicates = 0
    public var unreadable = 0
    /// Rows the capture settings would have refused: a kind that isn't recorded, an ignored app, or text over the
    /// length limit.
    public var excluded = 0

    public init(imported: Int = 0, duplicates: Int = 0, unreadable: Int = 0, excluded: Int = 0) {
        self.imported = imported
        self.duplicates = duplicates
        self.unreadable = unreadable
        self.excluded = excluded
    }
}

public enum AlfredImportError: Error, Equatable {
    case openFailed(String)
    case queryFailed(String)
    /// The user cleared all history while the import was running.
    case cancelled
}

/// Imports Alfred's Clipboard History. Alfred's files are opened read-only and never modified.
/// Re-running adds only what is missing, so an interrupted import simply resumes.
public final class AlfredImporter: @unchecked Sendable {
    public struct Row: Sendable, Equatable {
        public var item: String?
        public var timestamp: Date
        public var app: String?
        public var appPath: String?
        public var dataType: Int
        public var dataHash: String?
    }

    public static var defaultDatabaseURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Alfred/Databases/clipboard.alfdb")
    }

    private let databaseURL: URL
    private let dataDirectory: URL
    private let history: HistoryDatabase
    private let imageVault: ImageVault

    public init(databaseURL: URL = AlfredImporter.defaultDatabaseURL, history: HistoryDatabase, imageVault: ImageVault) {
        self.databaseURL = databaseURL
        self.dataDirectory = URL(fileURLWithPath: databaseURL.path + ".data", isDirectory: true)
        self.history = history
        self.imageVault = imageVault
    }

    public var databaseExists: Bool {
        FileManager.default.fileExists(atPath: databaseURL.path)
    }

    /// Rows newest first. Rows with no `item` or an unknown `dataType` are skipped.
    public func readRows() throws -> [Row] {
        var handle: OpaquePointer?
        guard sqlite3_open_v2(databaseURL.path, &handle, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
            let message = handle.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "unknown error"
            sqlite3_close(handle)
            throw AlfredImportError.openFailed(message)
        }
        defer { sqlite3_close(handle) }

        var stmt: OpaquePointer?
        let sql = "SELECT item, ts, app, apppath, dataType, dataHash FROM clipboard ORDER BY ts DESC;"
        guard sqlite3_prepare_v2(handle, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw AlfredImportError.queryFailed(String(cString: sqlite3_errmsg(handle)))
        }
        defer { sqlite3_finalize(stmt) }

        func text(_ i: Int32) -> String? {
            guard let raw = sqlite3_column_text(stmt, i) else { return nil }
            let value = String(cString: raw)
            return value.isEmpty ? nil : value
        }

        var rows: [Row] = []
        while true {
            let status = sqlite3_step(stmt)
            if status == SQLITE_DONE { break }
            guard status == SQLITE_ROW else {
                throw AlfredImportError.queryFailed(String(cString: sqlite3_errmsg(handle)))
            }
            guard sqlite3_column_type(stmt, 0) != SQLITE_NULL else { continue }
            let dataType = Int(sqlite3_column_int(stmt, 4))
            guard (0...2).contains(dataType) else { continue }
            let rawItem = sqlite3_column_text(stmt, 0).map { String(cString: $0) }
            rows.append(Row(
                item: rawItem,
                timestamp: Date(timeIntervalSinceReferenceDate: sqlite3_column_double(stmt, 1)),
                app: text(2),
                appPath: text(3),
                dataType: dataType,
                dataHash: text(5)
            ))
        }
        return rows
    }

    /// Imports text and file lists first (batches of 500), then images (up to 4 converted at once, batches of 20).
    /// Progress is (done, total), where duplicates, unreadable and excluded rows count as done. Rows the capture
    /// `settings` would refuse are skipped. `isCancelled` is checked before every batch; once it returns true the
    /// run throws `AlfredImportError.cancelled`.
    public func run(
        settings: ClipSettings = .default,
        isCancelled: @escaping @Sendable () -> Bool = { false },
        progress: @escaping @Sendable (Int, Int) -> Void = { _, _ in }
    ) throws -> AlfredImportResult {
        let rows = try readRows()
        let total = rows.count
        var seen = try history.allContentHashes()
        var result = AlfredImportResult()
        var done = 0
        var bundleIDs: [String: String?] = [:]

        func source(for row: Row) -> (bundleID: String?, name: String?, path: String?) {
            guard let path = row.appPath else { return (nil, row.app, nil) }
            if bundleIDs[path] == nil {
                bundleIDs[path] = .some(Bundle(path: path)?.bundleIdentifier)
            }
            return (bundleIDs[path] ?? nil, row.app, path)
        }

        // Text and file lists.
        var batch: [(snapshot: ClipSnapshot, imageFilename: String?)] = []
        // Rows copied meanwhile are skipped by insertBatch and count as duplicates.
        func flush() throws {
            if isCancelled() { throw AlfredImportError.cancelled }
            let inserted = try history.insertBatch(batch)
            result.imported += inserted
            result.duplicates += batch.count - inserted
            batch.removeAll(keepingCapacity: true)
            progress(done, total)
        }
        for row in rows where row.dataType != 1 {
            defer { done += 1 }
            let app = source(for: row)
            let snapshot: ClipSnapshot
            if !(row.dataType == 0 ? settings.recordText : settings.recordFiles) || settings.isIgnored(bundleID: app.bundleID) {
                result.excluded += 1
                continue
            }
            if row.dataType == 0 {
                guard let text = row.item, text.contains(where: { !$0.isWhitespace }) else {
                    result.unreadable += 1
                    continue
                }
                if text.utf16.count > settings.maxTextLength {
                    result.excluded += 1
                    continue
                }
                snapshot = ClipSnapshot(
                    kind: .text, contentHash: ContentIdentity.text(text), textContent: text,
                    sourceAppBundleID: app.bundleID, sourceAppName: app.name, sourceAppPath: app.path,
                    capturedAt: row.timestamp
                )
            } else {
                guard let paths = readFileList(dataHash: row.dataHash) else {
                    result.unreadable += 1
                    continue
                }
                snapshot = ClipSnapshot(
                    kind: .files, contentHash: ContentIdentity.files(paths), filePaths: paths,
                    sourceAppBundleID: app.bundleID, sourceAppName: app.name, sourceAppPath: app.path,
                    capturedAt: row.timestamp
                )
            }
            guard seen.insert(snapshot.contentHash).inserted else {
                result.duplicates += 1
                continue
            }
            batch.append((snapshot, nil))
            if batch.count >= 500 { try flush() }
        }
        try flush()

        // Images.
        let imageRows = rows.filter { $0.dataType == 1 }
        var pending: [(row: Row, identity: String)] = []
        for row in imageRows {
            if !settings.recordImages || settings.isIgnored(bundleID: source(for: row).bundleID) {
                result.excluded += 1
                done += 1
                continue
            }
            guard let hash = row.dataHash else {
                result.unreadable += 1
                done += 1
                continue
            }
            let identity = ContentIdentity.alfredImage(dataHash: hash)
            guard seen.insert(identity).inserted else {
                result.duplicates += 1
                done += 1
                continue
            }
            pending.append((row, identity))
        }
        progress(done, total)

        var index = 0
        while index < pending.count {
            if isCancelled() { throw AlfredImportError.cancelled }
            let chunk = Array(pending[index..<min(index + 20, pending.count)])
            index += chunk.count
            // Files stored in this chunk stay protected from removal until their rows are in.
            try imageVault.withFileLock {
                let results = ImageResults(count: chunk.count)
                let semaphore = DispatchSemaphore(value: 4)
                let group = DispatchGroup()
                for (i, entry) in chunk.enumerated() {
                    semaphore.wait()
                    group.enter()
                    DispatchQueue.global(qos: .utility).async { [imageVault, dataDirectory] in
                        defer {
                            semaphore.signal()
                            group.leave()
                        }
                        let url = dataDirectory.appendingPathComponent(entry.row.dataHash ?? "")
                        let image: StoredImage? = autoreleasepool {
                            guard let data = try? Data(contentsOf: url) else { return nil }
                            return try? imageVault.store(rawImageData: data)
                        }
                        results.set(i, image)
                    }
                }
                group.wait()

                for (i, entry) in chunk.enumerated() {
                    done += 1
                    guard let image = results.get(i) else {
                        result.unreadable += 1
                        continue
                    }
                    let app = source(for: entry.row)
                    batch.append((
                        ClipSnapshot(
                            kind: .image, contentHash: entry.identity,
                            imageWidth: image.width, imageHeight: image.height, byteSize: image.capturedByteSize,
                            sourceAppBundleID: app.bundleID, sourceAppName: app.name, sourceAppPath: app.path,
                            capturedAt: entry.row.timestamp
                        ),
                        image.filename
                    ))
                }
                try flush()
            }
        }
        progress(total, total)
        return result
    }

    private final class ImageResults: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [StoredImage?]

        init(count: Int) {
            values = Array(repeating: nil, count: count)
        }

        func set(_ index: Int, _ value: StoredImage?) {
            lock.lock()
            values[index] = value
            lock.unlock()
        }

        func get(_ index: Int) -> StoredImage? {
            lock.lock()
            defer { lock.unlock() }
            return values[index]
        }
    }

    private func readFileList(dataHash: String?) -> [String]? {
        guard let dataHash,
              let data = try? Data(contentsOf: dataDirectory.appendingPathComponent(dataHash)),
              let list = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String],
              !list.isEmpty
        else {
            return nil
        }
        return list
    }
}
