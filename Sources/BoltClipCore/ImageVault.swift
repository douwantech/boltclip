import AppKit
import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

public struct StoredImage: Sendable {
    public let filename: String
    public let width: Int
    public let height: Int
    /// SHA-256 of the stored bytes.
    public let sha256: String
    /// Size of the bytes as captured, before any conversion.
    public let capturedByteSize: Int
}

public enum ImageVaultError: Error {
    case unreadableImage
    case writeFailed
}

public final class ImageVault: Sendable {
    public let directory: URL

    public init(directory: URL = BoltClipPaths.imagesDirectory) throws {
        self.directory = directory
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    /// Stores captured image bytes. TIFF becomes PNG only when the conversion is pixel-identical; every other
    /// format (PNG, JPEG, HEIC, …) is kept byte-for-byte.
    public func store(rawImageData: Data) throws -> StoredImage {
        guard let source = CGImageSourceCreateWithData(rawImageData as CFData, nil),
              CGImageSourceGetCount(source) > 0,
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = props[kCGImagePropertyPixelWidth] as? Int,
              let height = props[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0
        else {
            throw ImageVaultError.unreadableImage
        }

        var stored = rawImageData
        if LosslessPNG.isTIFF(rawImageData), let png = LosslessPNG.convertTIFF(rawImageData) {
            stored = png
        }

        let hash = Hashing.sha256Hex(stored)
        let filename = "\(hash).\(Self.fileExtension(for: stored))"
        let destinationURL = fileURL(for: filename)
        if !FileManager.default.fileExists(atPath: destinationURL.path) {
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                try stored.write(to: destinationURL, options: .atomic)
            } catch {
                throw ImageVaultError.writeFailed
            }
        }
        return StoredImage(filename: filename, width: width, height: height, sha256: hash, capturedByteSize: rawImageData.count)
    }

    static func fileExtension(for data: Data) -> String {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let type = CGImageSourceGetType(source) as String?,
              let ext = UTType(type)?.preferredFilenameExtension
        else {
            return "img"
        }
        return ext
    }

    public func fileURL(for filename: String) -> URL {
        directory.appendingPathComponent(filename, isDirectory: false)
    }

    public func loadData(filename: String) -> Data? {
        try? Data(contentsOf: fileURL(for: filename))
    }

    public func loadNSImage(filename: String) -> NSImage? {
        NSImage(contentsOf: fileURL(for: filename))
    }

    public func fileSize(filename: String) -> Int? {
        let attrs = try? FileManager.default.attributesOfItem(atPath: fileURL(for: filename).path)
        return (attrs?[.size] as? NSNumber)?.intValue
    }

    /// Streams a downscaled, orientation-corrected thumbnail, so even a 100 MB TIFF stays cheap to preview.
    public static func thumbnail(at url: URL, maxPixelSize: Int = 1024) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else {
            return nil
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            kCGImageSourceShouldCacheImmediately: false,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    private let fileLock = NSLock()

    /// Files are named by content hash, so "store a file, then record the entry that uses it" must not interleave
    /// with "remove files no entry uses": the removal could take the file a new entry just started pointing at.
    /// Writers hold this lock from `store` through the database insert; `removeUnreferenced` holds it too.
    public func withFileLock<T>(_ body: () throws -> T) rethrows -> T {
        fileLock.lock()
        defer { fileLock.unlock() }
        return try body()
    }

    /// Removes those of `filenames` that no entry refers to, checked under the file lock. If the reference query
    /// fails (nil), nothing is removed.
    public func removeUnreferenced(_ filenames: [String], referenced: () -> Set<String>?) {
        guard !filenames.isEmpty else { return }
        withFileLock {
            guard let refs = referenced() else { return }
            remove(filenames: filenames.filter { !refs.contains($0) })
        }
    }

    public func remove(filenames: [String]) {
        for name in filenames where !name.isEmpty {
            try? FileManager.default.removeItem(at: fileURL(for: name))
        }
    }

    /// Deletes files no entry refers to, comparing by file name. Callers pass nil when the reference query failed,
    /// and then nothing is deleted: a failed query must never look like "no references".
    public func sweepOrphans(referenced: Set<String>?) {
        remove(filenames: orphanFilenames(referenced: referenced))
    }

    /// Files in the folder that no entry refers to. Take this list before monitoring starts, so an image copied
    /// moments later can never be mistaken for an orphan.
    public func orphanFilenames(referenced: Set<String>?) -> [String] {
        guard let referenced,
              let entries = try? FileManager.default.contentsOfDirectory(atPath: directory.path)
        else {
            return []
        }
        return entries.filter { !referenced.contains($0) && !$0.hasPrefix(".") }
    }
}
