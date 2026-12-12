import AppKit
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
    /// Universal Clipboard text and images from another Apple device.
    public var ignoreRemoteTextAndImages: Bool
    /// Universal Clipboard file lists from another Apple device.
    public var ignoreRemoteFiles: Bool
    /// Counted in UTF-16 code units. Longer text is skipped entirely, never truncated.
    public var maxTextLength: Int
    /// Bundle ID → display name.
    public var ignoredApps: [String: String]
    public var viewerHotKey: HotKeyCombo
    public var isPaused: Bool

    public static let maxTextLengthChoices: [Int] = [64_000, 256_000, 1_000_000, 4_000_000]

    /// Password managers and system credential UIs, as Alfred ignores them.
    public static let defaultIgnoredApps: [String: String] = [
        "com.apple.keychainaccess": "Keychain Access",
        "com.apple.SecurityAgent": "SecurityAgent",
        "com.apple.Passwords": "Passwords",
        "com.1password.1password": "1Password",
        "com.agilebits.onepassword7": "1Password 7",
        "com.bitwarden.desktop": "Bitwarden",
    ]

    public static let `default` = ClipSettings(
        recordText: true,
        recordImages: true,
        recordFiles: true,
        textRetention: .threeMonths,
        imageRetention: .threeMonths,
        filesRetention: .threeMonths,
        autoPasteOnReturn: true,
        moveToTopOnUse: true,
        ignoreConcealedContent: true,
        ignoreRemoteTextAndImages: false,
        ignoreRemoteFiles: true,
        maxTextLength: 256_000,
        ignoredApps: defaultIgnoredApps,
        viewerHotKey: .defaultViewer,
        isPaused: false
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
        ignoreRemoteTextAndImages: Bool,
        ignoreRemoteFiles: Bool,
        maxTextLength: Int,
        ignoredApps: [String: String],
        viewerHotKey: HotKeyCombo,
        isPaused: Bool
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
        self.ignoreRemoteTextAndImages = ignoreRemoteTextAndImages
        self.ignoreRemoteFiles = ignoreRemoteFiles
        self.maxTextLength = maxTextLength
        self.ignoredApps = ignoredApps
        self.viewerHotKey = viewerHotKey
        self.isPaused = isPaused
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

    public func isIgnored(bundleID: String?) -> Bool {
        guard let bundleID = bundleID?.lowercased() else { return false }
        return ignoredApps.keys.contains { $0.lowercased() == bundleID }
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
        static let ignoreRemoteTextAndImages = "boltclip.ignoreRemoteTextAndImages"
        static let ignoreRemoteFiles = "boltclip.ignoreRemoteFiles"
        static let maxTextLength = "boltclip.maxTextLength"
        static let ignoredApps = "boltclip.ignoredApps"
        static let viewerHotKey = "boltclip.viewerHotKey"
        static let isPaused = "boltclip.isPaused"
        static let alfredImportDone = "boltclip.alfredImportDone"
        static let loginItemConfigured = "boltclip.loginItemConfigured"

        // Keys written by BoltClip 1.0.x, migrated on load.
        static let legacyIgnoreUniversalClipboard = "boltclip.ignoreUniversalClipboard"
        static let legacyIgnoredBundleIDs = "boltclip.ignoredBundleIDs"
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

    public var alfredImportDone: Bool {
        get { defaults.bool(forKey: Key.alfredImportDone) }
        set { defaults.set(newValue, forKey: Key.alfredImportDone) }
    }

    public var loginItemConfigured: Bool {
        get { defaults.bool(forKey: Key.loginItemConfigured) }
        set { defaults.set(newValue, forKey: Key.loginItemConfigured) }
    }

    private static func load(from d: UserDefaults) -> ClipSettings {
        var s = ClipSettings.default
        func bool(_ key: String, _ apply: (Bool) -> Void) {
            if d.object(forKey: key) != nil { apply(d.bool(forKey: key)) }
        }
        bool(Key.recordText) { s.recordText = $0 }
        bool(Key.recordImages) { s.recordImages = $0 }
        bool(Key.recordFiles) { s.recordFiles = $0 }
        if let r = RetentionPeriod(rawValue: d.integer(forKey: Key.textRetention)) { s.textRetention = r }
        if let r = RetentionPeriod(rawValue: d.integer(forKey: Key.imageRetention)) { s.imageRetention = r }
        if let r = RetentionPeriod(rawValue: d.integer(forKey: Key.filesRetention)) { s.filesRetention = r }
        bool(Key.autoPasteOnReturn) { s.autoPasteOnReturn = $0 }
        bool(Key.moveToTopOnUse) { s.moveToTopOnUse = $0 }
        bool(Key.ignoreConcealedContent) { s.ignoreConcealedContent = $0 }
        bool(Key.isPaused) { s.isPaused = $0 }

        if d.object(forKey: Key.ignoreRemoteTextAndImages) != nil || d.object(forKey: Key.ignoreRemoteFiles) != nil {
            bool(Key.ignoreRemoteTextAndImages) { s.ignoreRemoteTextAndImages = $0 }
            bool(Key.ignoreRemoteFiles) { s.ignoreRemoteFiles = $0 }
        } else if d.object(forKey: Key.legacyIgnoreUniversalClipboard) != nil {
            // 1.0.x had one switch for everything from other devices.
            let ignoreAll = d.bool(forKey: Key.legacyIgnoreUniversalClipboard)
            s.ignoreRemoteTextAndImages = ignoreAll
            s.ignoreRemoteFiles = ignoreAll || s.ignoreRemoteFiles
        }

        // 1.0.x offered 100k / 500k / 2M; anything outside today's choices falls back to the default.
        let maxLen = d.integer(forKey: Key.maxTextLength)
        if ClipSettings.maxTextLengthChoices.contains(maxLen) {
            s.maxTextLength = maxLen
        }

        if let map = d.dictionary(forKey: Key.ignoredApps) as? [String: String] {
            s.ignoredApps = map
        } else if let legacy = d.stringArray(forKey: Key.legacyIgnoredBundleIDs) {
            var map: [String: String] = [:]
            for id in legacy {
                map[id] = ClipSettings.defaultIgnoredApps[id] ?? appDisplayName(bundleID: id)
            }
            // 1.0.x's defaults lacked these; nobody can have removed them, so upgraded users get them too.
            for id in ["com.apple.SecurityAgent", "com.apple.Passwords"] where map[id] == nil {
                map[id] = ClipSettings.defaultIgnoredApps[id]
            }
            s.ignoredApps = map
        }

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
        d.set(s.ignoreRemoteTextAndImages, forKey: Key.ignoreRemoteTextAndImages)
        d.set(s.ignoreRemoteFiles, forKey: Key.ignoreRemoteFiles)
        d.set(s.maxTextLength, forKey: Key.maxTextLength)
        d.set(s.ignoredApps, forKey: Key.ignoredApps)
        d.set(s.isPaused, forKey: Key.isPaused)
        if let data = try? JSONEncoder().encode(s.viewerHotKey) {
            d.set(data, forKey: Key.viewerHotKey)
        }
        d.removeObject(forKey: Key.legacyIgnoreUniversalClipboard)
        d.removeObject(forKey: Key.legacyIgnoredBundleIDs)
    }

    public static func appDisplayName(bundleID: String) -> String {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            return url.deletingPathExtension().lastPathComponent
        }
        return bundleID
    }
}
