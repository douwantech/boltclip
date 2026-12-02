import Foundation

public struct ClipSettings: Equatable, Sendable {
    public var recordText: Bool
    public var recordImages: Bool
    public var recordFiles: Bool
    public var textRetention: RetentionPeriod
    public var imageRetention: RetentionPeriod
    public var filesRetention: RetentionPeriod
    public var autoPasteOnReturn: Bool
    public var moveToTopOnUse: Bool
    public var ignoreConcealedContent: Bool
    public var ignoreUniversalClipboard: Bool
    public var maxTextLength: Int
    public var ignoredBundleIDs: [String]
    public var viewerHotKey: HotKeyCombo

    public static let defaultIgnoredBundleIDs: [String] = [
        "com.1password.1password",
        "com.agilebits.onepassword7",
        "com.bitwarden.desktop",
        "com.apple.keychainaccess",
    ]

    public static let `default` = ClipSettings(
        recordText: true,
        recordImages: true,
        recordFiles: true,
        textRetention: .month,
        imageRetention: .week,
        filesRetention: .week,
        autoPasteOnReturn: true,
        moveToTopOnUse: true,
        ignoreConcealedContent: true,
        ignoreUniversalClipboard: false,
        maxTextLength: 500_000,
        ignoredBundleIDs: defaultIgnoredBundleIDs,
        viewerHotKey: .defaultViewer
    )

    public init(
        recordText: Bool,
        recordImages: Bool,
        recordFiles: Bool,
        textRetention: RetentionPeriod,
        imageRetention: RetentionPeriod,
        filesRetention: RetentionPeriod,
        autoPasteOnReturn: Bool,
        moveToTopOnUse: Bool,
        ignoreConcealedContent: Bool,
        ignoreUniversalClipboard: Bool,
        maxTextLength: Int,
        ignoredBundleIDs: [String],
        viewerHotKey: HotKeyCombo
    ) {
        self.recordText = recordText
        self.recordImages = recordImages
        self.recordFiles = recordFiles
        self.textRetention = textRetention
        self.imageRetention = imageRetention
        self.filesRetention = filesRetention
        self.autoPasteOnReturn = autoPasteOnReturn
        self.moveToTopOnUse = moveToTopOnUse
        self.ignoreConcealedContent = ignoreConcealedContent
        self.ignoreUniversalClipboard = ignoreUniversalClipboard
        self.maxTextLength = maxTextLength
        self.ignoredBundleIDs = ignoredBundleIDs
        self.viewerHotKey = viewerHotKey
    }

    public func retention(for kind: ClipKind) -> RetentionPeriod {
        switch kind {
        case .text: return textRetention
        case .image: return imageRetention
        case .files: return filesRetention
        }
    }

    public func records(_ kind: ClipKind) -> Bool {
        switch kind {
        case .text: return recordText
        case .image: return recordImages
        case .files: return recordFiles
        }
    }
}

public final class SettingsStore: @unchecked Sendable {
    private let defaults: UserDefaults
    private let lock = NSLock()
    private var cached: ClipSettings
    public var onChange: (@Sendable (ClipSettings) -> Void)?

    private enum Key {
        static let recordText = "boltclip.recordText"
        static let recordImages = "boltclip.recordImages"
        static let recordFiles = "boltclip.recordFiles"
        static let textRetention = "boltclip.textRetention"
        static let imageRetention = "boltclip.imageRetention"
        static let filesRetention = "boltclip.filesRetention"
        static let autoPasteOnReturn = "boltclip.autoPasteOnReturn"
        static let moveToTopOnUse = "boltclip.moveToTopOnUse"
        static let ignoreConcealedContent = "boltclip.ignoreConcealedContent"
        static let ignoreUniversalClipboard = "boltclip.ignoreUniversalClipboard"
        static let maxTextLength = "boltclip.maxTextLength"
        static let ignoredBundleIDs = "boltclip.ignoredBundleIDs"
        static let viewerHotKey = "boltclip.viewerHotKey"
    }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.cached = Self.load(from: defaults)
    }

    public var current: ClipSettings {
        lock.lock()
        defer { lock.unlock() }
        return cached
    }

    public func update(_ transform: (inout ClipSettings) -> Void) {
        let updated: ClipSettings
        let callback: (@Sendable (ClipSettings) -> Void)?
        lock.lock()
        transform(&cached)
        cached.maxTextLength = max(1_000, cached.maxTextLength)
        Self.save(cached, to: defaults)
        updated = cached
        callback = onChange
        lock.unlock()
        callback?(updated)
    }

    private static func load(from d: UserDefaults) -> ClipSettings {
        var s = ClipSettings.default
        if d.object(forKey: Key.recordText) != nil { s.recordText = d.bool(forKey: Key.recordText) }
        if d.object(forKey: Key.recordImages) != nil { s.recordImages = d.bool(forKey: Key.recordImages) }
        if d.object(forKey: Key.recordFiles) != nil { s.recordFiles = d.bool(forKey: Key.recordFiles) }
        if let r = RetentionPeriod(rawValue: d.integer(forKey: Key.textRetention)) { s.textRetention = r }
        if let r = RetentionPeriod(rawValue: d.integer(forKey: Key.imageRetention)) { s.imageRetention = r }
        if let r = RetentionPeriod(rawValue: d.integer(forKey: Key.filesRetention)) { s.filesRetention = r }
        if d.object(forKey: Key.autoPasteOnReturn) != nil { s.autoPasteOnReturn = d.bool(forKey: Key.autoPasteOnReturn) }
        if d.object(forKey: Key.moveToTopOnUse) != nil { s.moveToTopOnUse = d.bool(forKey: Key.moveToTopOnUse) }
        if d.object(forKey: Key.ignoreConcealedContent) != nil { s.ignoreConcealedContent = d.bool(forKey: Key.ignoreConcealedContent) }
        if d.object(forKey: Key.ignoreUniversalClipboard) != nil { s.ignoreUniversalClipboard = d.bool(forKey: Key.ignoreUniversalClipboard) }
        let maxLen = d.integer(forKey: Key.maxTextLength)
        if maxLen >= 1_000 { s.maxTextLength = maxLen }
        if let list = d.stringArray(forKey: Key.ignoredBundleIDs) { s.ignoredBundleIDs = list }
        if let data = d.data(forKey: Key.viewerHotKey),
           let combo = try? JSONDecoder().decode(HotKeyCombo.self, from: data)
        {
            s.viewerHotKey = combo
        }
        return s
    }

    private static func save(_ s: ClipSettings, to d: UserDefaults) {
        d.set(s.recordText, forKey: Key.recordText)
        d.set(s.recordImages, forKey: Key.recordImages)
        d.set(s.recordFiles, forKey: Key.recordFiles)
        d.set(s.textRetention.rawValue, forKey: Key.textRetention)
        d.set(s.imageRetention.rawValue, forKey: Key.imageRetention)
        d.set(s.filesRetention.rawValue, forKey: Key.filesRetention)
        d.set(s.autoPasteOnReturn, forKey: Key.autoPasteOnReturn)
        d.set(s.moveToTopOnUse, forKey: Key.moveToTopOnUse)
        d.set(s.ignoreConcealedContent, forKey: Key.ignoreConcealedContent)
        d.set(s.ignoreUniversalClipboard, forKey: Key.ignoreUniversalClipboard)
        d.set(s.maxTextLength, forKey: Key.maxTextLength)
        d.set(s.ignoredBundleIDs, forKey: Key.ignoredBundleIDs)
        if let data = try? JSONEncoder().encode(s.viewerHotKey) {
            d.set(data, forKey: Key.viewerHotKey)
        }
    }
}
