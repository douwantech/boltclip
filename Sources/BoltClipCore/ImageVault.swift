import AppKit
import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

public struct StoredImage: Sendable {
    public let filename: String
    public let width: Int
    public let height: Int
    public let sha256: String
}

public enum ImageVaultError: Error {
    case unreadableImage
    case encodeFailed
}

public final class ImageVault: Sendable {
    public let directory: URL

    public init(directory: URL = BoltClipPaths.imagesDirectory) throws {
        self.directory = directory
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    public func store(rawImageData: Data) throws -> StoredImage {
        guard let source = CGImageSourceCreateWithData(rawImageData as CFData, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else {
            throw ImageVaultError.unreadableImage
        }

        let width = cgImage.width
        let height = cgImage.height

        // Preserve original PNG bytes untouched; convert TIFF/other pasteboard formats to lossless PNG.
        let pngData: Data
        if let sourceType = CGImageSourceGetType(source) as String?, sourceType == UTType.png.identifier {
            pngData = rawImageData
        } else {
            let buffer = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(
                buffer as CFMutableData,
                UTType.png.identifier as CFString,
                1,
                nil
            ) else {
                throw ImageVaultError.encodeFailed
            }
            CGImageDestinationAddImage(destination, cgImage, nil)
            guard CGImageDestinationFinalize(destination) else {
                throw ImageVaultError.encodeFailed
            }
            pngData = buffer as Data
        }

        let hash = SHA256.hash(data: pngData).map { String(format: "%02x", $0) }.joined()
        let filename = "\(hash).png"
        let destinationURL = directory.appendingPathComponent(filename, isDirectory: false)
        if !FileManager.default.fileExists(atPath: destinationURL.path) {
            try pngData.write(to: destinationURL, options: .atomic)
        }
        return StoredImage(filename: filename, width: width, height: height, sha256: hash)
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

    public func remove(filenames: [String]) {
        for name in filenames where !name.isEmpty {
            try? FileManager.default.removeItem(at: fileURL(for: name))
        }
    }

    public func pruneUnreferenced(keeping referenced: Set<String>) {
        guard let entries = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else {
            return
        }
        for name in entries where !referenced.contains(name) {
            try? FileManager.default.removeItem(at: fileURL(for: name))
        }
    }
}
