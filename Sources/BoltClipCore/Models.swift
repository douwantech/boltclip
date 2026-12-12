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

    public var displayName: String {
        switch self {
        case .day: return "24 Hours"
        case .week: return "7 Days"
        case .month: return "1 Month"
        case .threeMonths: return "3 Months"
        }
    }

    /// Entries last used before this moment expire. 24 hours is elapsed time; the others are calendar
    /// arithmetic in the user's calendar, so "1 month" before Oct 31 is Sep 30.
    public func cutoff(before now: Date, calendar: Calendar = .current) -> Date {
        let shifted: Date?
        switch self {
        case .day: return now.addingTimeInterval(-86_400)
        case .week: shifted = calendar.date(byAdding: .day, value: -7, to: now)
        case .month: shifted = calendar.date(byAdding: .month, value: -1, to: now)
        case .threeMonths: shifted = calendar.date(byAdding: .month, value: -3, to: now)
        }
        return shifted ?? now.addingTimeInterval(-TimeInterval(rawValue) * 86_400)
    }
}

public struct HotKeyCombo: Codable, Equatable, Hashable, Sendable {
    public var keyCode: UInt32
    public var carbonModifiers: UInt32

    public init(keyCode: UInt32, carbonModifiers: UInt32) {
        self.keyCode = keyCode
        self.carbonModifiers = carbonModifiers
    }

    // Carbon modifier masks (cmdKey, shiftKey, optionKey, controlKey).
    public static let commandMask: UInt32 = 256
    public static let shiftMask: UInt32 = 512
    public static let optionMask: UInt32 = 2048
    public static let controlMask: UInt32 = 4096

    // Default: Option + Command + C (kVK_ANSI_C = 8).
    public static let defaultViewer = HotKeyCombo(keyCode: 8, carbonModifiers: commandMask | optionMask)

    public static let functionKeyCodes: [UInt32: String] = [
        122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6", 98: "F7", 100: "F8",
        101: "F9", 109: "F10", 103: "F11", 111: "F12", 105: "F13", 107: "F14", 113: "F15",
        106: "F16", 64: "F17", 79: "F18", 80: "F19", 90: "F20",
    ]

    /// A global hotkey needs ⌘, ⌥ or ⌃ (⇧ alone is not enough). Only F1–F20 may be used bare, so that arrows,
    /// Home/End or Page keys can never be hijacked system-wide.
    public static func isAcceptable(keyCode: UInt32, carbonModifiers: UInt32) -> Bool {
        if carbonModifiers & (commandMask | optionMask | controlMask) != 0 { return true }
        return functionKeyCodes[keyCode] != nil
    }

    public var displayString: String {
        var out = ""
        if carbonModifiers & Self.controlMask != 0 { out += "⌃" }
        if carbonModifiers & Self.optionMask != 0 { out += "⌥" }
        if carbonModifiers & Self.shiftMask != 0 { out += "⇧" }
        if carbonModifiers & Self.commandMask != 0 { out += "⌘" }
        out += Self.keyLabel(for: keyCode)
        return out
    }

    public static func keyLabel(for keyCode: UInt32) -> String {
        if let name = functionKeyCodes[keyCode] { return name }
        let map: [UInt32: String] = [
            0: "A", 1: "S", 2: "D", 3: "F", 4: "H", 5: "G", 6: "Z", 7: "X",
            8: "C", 9: "V", 10: "§", 11: "B", 12: "Q", 13: "W", 14: "E", 15: "R",
            16: "Y", 17: "T", 18: "1", 19: "2", 20: "3", 21: "4", 22: "6",
            23: "5", 24: "=", 25: "9", 26: "7", 27: "-", 28: "8", 29: "0",
            30: "]", 31: "O", 32: "U", 33: "[", 34: "I", 35: "P", 36: "↩", 37: "L",
            38: "J", 39: "'", 40: "K", 41: ";", 42: "\\", 43: ",", 44: "/",
            45: "N", 46: "M", 47: ".", 48: "⇥", 49: "Space", 50: "`", 51: "⌫", 53: "Esc",
            65: "Keypad .", 67: "Keypad *", 69: "Keypad +", 71: "Clear", 75: "Keypad /", 76: "⌤",
            78: "Keypad -", 81: "Keypad =", 82: "Keypad 0", 83: "Keypad 1", 84: "Keypad 2",
            85: "Keypad 3", 86: "Keypad 4", 87: "Keypad 5", 88: "Keypad 6", 89: "Keypad 7",
            91: "Keypad 8", 92: "Keypad 9", 114: "Help", 115: "↖", 116: "⇞", 117: "⌦", 119: "↘",
            121: "⇟", 123: "←", 124: "→", 125: "↓", 126: "↑",
        ]
        return map[keyCode] ?? "Key\(keyCode)"
    }
}

/// The single-line titles shown in the viewer list. They are also searched.
public enum ListTitle {
    public static func text(_ text: String) -> String {
        // Look at no more than 800 characters so a multi-megabyte clip never gets scanned whole.
        let head = text.prefix(800)
        var out = ""
        var pendingSpace = false
        for ch in head {
            if ch.isWhitespace {
                pendingSpace = !out.isEmpty
                continue
            }
            if pendingSpace {
                out.append(" ")
                pendingSpace = false
            }
            out.append(ch)
            if out.count >= 200 { break }
        }
        return String(out.prefix(200))
    }

    public static func files(_ paths: [String]) -> String {
        let names = paths.map { URL(fileURLWithPath: $0).lastPathComponent }
        if names.count == 1 { return "File: \(names[0])" }
        return "\(names.count) Files: \(names.joined(separator: ", "))"
    }

    public static func image(width: Int, height: Int, byteSize: Int) -> String {
        "Image: \(width)x\(height) (\(formattedSize(byteSize)))"
    }

    /// Decimal units: ≥ 1,000,000 bytes as MB with one decimal, otherwise whole KB.
    public static func formattedSize(_ bytes: Int) -> String {
        if bytes >= 1_000_000 {
            return String(format: "%.1f MB", Double(bytes) / 1_000_000)
        }
        return String(format: "%.0f KB", Double(bytes) / 1_000)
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
    public let byteSize: Int
    public let filePaths: [String]
    public let sourceAppBundleID: String?
    public let sourceAppName: String?
    public let sourceAppPath: String?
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
        byteSize: Int = 0,
        filePaths: [String],
        sourceAppBundleID: String?,
        sourceAppName: String?,
        sourceAppPath: String? = nil,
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
        self.byteSize = byteSize
        self.filePaths = filePaths
        self.sourceAppBundleID = sourceAppBundleID
        self.sourceAppName = sourceAppName
        self.sourceAppPath = sourceAppPath
        self.createdAt = createdAt
        self.lastUsedAt = lastUsedAt
    }

    public var listTitle: String {
        Self.listTitle(
            kind: kind, text: textContent, filePaths: filePaths,
            imageWidth: imageWidth, imageHeight: imageHeight, byteSize: byteSize
        )
    }

    public static func listTitle(
        kind: ClipKind, text: String?, filePaths: [String], imageWidth: Int, imageHeight: Int, byteSize: Int
    ) -> String {
        switch kind {
        case .text: return ListTitle.text(text ?? "")
        case .files: return ListTitle.files(filePaths)
        case .image: return ListTitle.image(width: imageWidth, height: imageHeight, byteSize: byteSize)
        }
    }

    /// Longest text ⌥↩ will type (about 20 s at one key per 20 ms). Typing can't be stopped once started, so a
    /// long single-line clip such as minified JSON would otherwise keep typing for minutes.
    public static let maxTypeOutLength = 1_000

    public var typeableText: String? {
        guard kind == .text, let text = textContent, !text.isEmpty,
              text.utf8.count <= Self.maxTypeOutLength * 4, text.count <= Self.maxTypeOutLength
        else {
            return nil
        }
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
    public let byteSize: Int
    public let filePaths: [String]
    public let sourceAppBundleID: String?
    public let sourceAppName: String?
    public let sourceAppPath: String?
    public let capturedAt: Date

    public init(
        kind: ClipKind,
        contentHash: String,
        textContent: String? = nil,
        imageData: Data? = nil,
        imageWidth: Int = 0,
        imageHeight: Int = 0,
        byteSize: Int = 0,
        filePaths: [String] = [],
        sourceAppBundleID: String? = nil,
        sourceAppName: String? = nil,
        sourceAppPath: String? = nil,
        capturedAt: Date = Date()
    ) {
        self.kind = kind
        self.contentHash = contentHash
        self.textContent = textContent
        self.imageData = imageData
        self.imageWidth = imageWidth
        self.imageHeight = imageHeight
        self.byteSize = byteSize
        self.filePaths = filePaths
        self.sourceAppBundleID = sourceAppBundleID
        self.sourceAppName = sourceAppName
        self.sourceAppPath = sourceAppPath
        self.capturedAt = capturedAt
    }
}

/// Identity hashes. Kept identical to the scheme already used in existing databases so that re-copying migrated
/// history de-duplicates instead of adding a second row.
public enum ContentIdentity {
    public static func text(_ text: String) -> String {
        Hashing.sha256Hex("text:" + text)
    }

    public static func files(_ paths: [String]) -> String {
        Hashing.sha256Hex("files:" + paths.joined(separator: "\0"))
    }

    public static func image(storedSHA256: String) -> String {
        "image:" + storedSHA256
    }

    public static func alfredImage(dataHash: String) -> String {
        "alfred:" + dataHash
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
