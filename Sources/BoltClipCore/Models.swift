import Foundation

public enum ClipKind: Int32, Codable, Sendable, CaseIterable {
    case text = 1
    case image = 2
    case files = 3

    public var label: String {
        switch self {
        case .text: return "Text"
        case .image: return "Image"
        case .files: return "Files"
        }
    }
}

public enum RetentionPeriod: Int, Codable, Sendable, CaseIterable, Identifiable {
    case day = 1
    case week = 7
    case month = 30
    case threeMonths = 90

    public var id: Int { rawValue }

    public var duration: TimeInterval {
        TimeInterval(rawValue) * 86_400
    }

    public var displayName: String {
        switch self {
        case .day: return "24 Hours"
        case .week: return "7 Days"
        case .month: return "1 Month"
        case .threeMonths: return "3 Months"
        }
    }
}

public struct HotKeyCombo: Codable, Equatable, Hashable, Sendable {
    public var keyCode: UInt32
    public var carbonModifiers: UInt32

    public init(keyCode: UInt32, carbonModifiers: UInt32) {
        self.keyCode = keyCode
        self.carbonModifiers = carbonModifiers
    }

    // Default: Option + Command + C (kVK_ANSI_C = 8, cmdKey = 256, optionKey = 2048).
    public static let defaultViewer = HotKeyCombo(keyCode: 8, carbonModifiers: 256 | 2048)

    public var displayString: String {
        var out = ""
        if carbonModifiers & 4096 != 0 { out += "⌃" } // controlKey
        if carbonModifiers & 2048 != 0 { out += "⌥" } // optionKey
        if carbonModifiers & 512 != 0 { out += "⇧" }  // shiftKey
        if carbonModifiers & 256 != 0 { out += "⌘" }  // cmdKey
        out += Self.keyLabel(for: keyCode)
        return out
    }

    public static func keyLabel(for keyCode: UInt32) -> String {
        let map: [UInt32: String] = [
            0: "A", 1: "S", 2: "D", 3: "F", 4: "H", 5: "G", 6: "Z", 7: "X",
            8: "C", 9: "V", 11: "B", 12: "Q", 13: "W", 14: "E", 15: "R",
            16: "Y", 17: "T", 18: "1", 19: "2", 20: "3", 21: "4", 22: "6",
            23: "5", 24: "=", 25: "9", 26: "7", 27: "-", 28: "8", 29: "0",
            30: "]", 31: "O", 32: "U", 33: "[", 34: "I", 35: "P", 37: "L",
            38: "J", 39: "'", 40: "K", 41: ";", 42: "\\", 43: ",", 44: "/",
            45: "N", 46: "M", 47: ".", 49: "Space", 50: "`",
        ]
        return map[keyCode] ?? "Key(\(keyCode))"
    }
}

public struct ClipItem: Identifiable, Equatable, Hashable, Sendable {
    public let id: Int64
    public let kind: ClipKind
    public let contentHash: String
    public let textContent: String?
    public let ocrText: String?
    public let imageFilename: String?
    public let imageWidth: Int
    public let imageHeight: Int
    public let filePaths: [String]
    public let sourceAppBundleID: String?
    public let sourceAppName: String?
    public let createdAt: Date
    public let lastUsedAt: Date

    public init(
        id: Int64,
        kind: ClipKind,
        contentHash: String,
        textContent: String?,
        ocrText: String?,
        imageFilename: String?,
        imageWidth: Int,
        imageHeight: Int,
        filePaths: [String],
        sourceAppBundleID: String?,
        sourceAppName: String?,
        createdAt: Date,
        lastUsedAt: Date
    ) {
        self.id = id
        self.kind = kind
        self.contentHash = contentHash
        self.textContent = textContent
        self.ocrText = ocrText
        self.imageFilename = imageFilename
        self.imageWidth = imageWidth
        self.imageHeight = imageHeight
        self.filePaths = filePaths
        self.sourceAppBundleID = sourceAppBundleID
        self.sourceAppName = sourceAppName
        self.createdAt = createdAt
        self.lastUsedAt = lastUsedAt
    }

    public var singleLineTitle: String {
        switch kind {
        case .text:
            let raw = (textContent ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: "\r\n", with: " ")
                .replacingOccurrences(of: "\n", with: " ")
                .replacingOccurrences(of: "\t", with: " ")
            let collapsed = raw.split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
            if collapsed.isEmpty { return "(Whitespace)" }
            return String(collapsed.prefix(120))
        case .image:
            let dim = imageWidth > 0 && imageHeight > 0 ? "\(imageWidth)×\(imageHeight)" : "Image"
            if let ocr = ocrText?.trimmingCharacters(in: .whitespacesAndNewlines), !ocr.isEmpty {
                let compact = ocr.replacingOccurrences(of: "\n", with: " ")
                return "Image (\(dim)) — \(String(compact.prefix(70)))"
            }
            return "Image (\(dim))"
        case .files:
            if filePaths.count == 1, let first = filePaths.first {
                return URL(fileURLWithPath: first).lastPathComponent
            }
            let firstName = filePaths.first.map { URL(fileURLWithPath: $0).lastPathComponent } ?? "Files"
            return "\(firstName) (+\(max(0, filePaths.count - 1)) more)"
        }
    }

    public var subtitleSummary: String {
        let app = sourceAppName ?? "Unknown"
        switch kind {
        case .text:
            let count = textContent?.count ?? 0
            return "\(app) · \(count) chars"
        case .image:
            return "\(app) · \(imageWidth)×\(imageHeight)"
        case .files:
            return "\(app) · \(filePaths.count) \(filePaths.count == 1 ? "file" : "files")"
        }
    }

    public var typeableText: String? {
        guard kind == .text, let text = textContent, !text.isEmpty else { return nil }
        return text
    }
}

public struct ClipSnapshot: Sendable {
    public let kind: ClipKind
    public let contentHash: String
    public let textContent: String?
    public let imageData: Data?
    public let imageWidth: Int
    public let imageHeight: Int
    public let filePaths: [String]
    public let sourceAppBundleID: String?
    public let sourceAppName: String?
    public let capturedAt: Date

    public init(
        kind: ClipKind,
        contentHash: String,
        textContent: String? = nil,
        imageData: Data? = nil,
        imageWidth: Int = 0,
        imageHeight: Int = 0,
        filePaths: [String] = [],
        sourceAppBundleID: String? = nil,
        sourceAppName: String? = nil,
        capturedAt: Date = Date()
    ) {
        self.kind = kind
        self.contentHash = contentHash
        self.textContent = textContent
        self.imageData = imageData
        self.imageWidth = imageWidth
        self.imageHeight = imageHeight
        self.filePaths = filePaths
        self.sourceAppBundleID = sourceAppBundleID
        self.sourceAppName = sourceAppName
        self.capturedAt = capturedAt
    }
}

public enum BoltClipPaths {
    public static let bundleIdentifier = "com.boltclip.app"

    public static var appSupportDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support", isDirectory: true)
        return base.appendingPathComponent(bundleIdentifier, isDirectory: true)
    }

    public static var databaseURL: URL {
        appSupportDirectory.appendingPathComponent("history.sqlite", isDirectory: false)
    }

    public static var imagesDirectory: URL {
        appSupportDirectory.appendingPathComponent("Images", isDirectory: true)
    }
}
