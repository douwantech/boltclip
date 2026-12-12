import AppKit
import BoltClipCore
import Foundation

/// Polls the general pasteboard and records each change that passes the capture rules.
@MainActor
final class PasteboardWatcher {
    private let pasteboard: NSPasteboard
    private let database: HistoryDatabase
    private let imageVault: ImageVault
    private let settingsStore: SettingsStore

    private var timer: Timer?
    private var lastChangeCount: Int
    private var tracker = SourceAppTracker()
    private var activationObserver: NSObjectProtocol?
    private let imageQueue = DispatchQueue(label: "com.boltclip.app.capture-images", qos: .userInitiated)

    var onHistoryChanged: (() -> Void)?

    init(
        pasteboard: NSPasteboard = .general,
        database: HistoryDatabase,
        imageVault: ImageVault,
        settingsStore: SettingsStore
    ) {
        self.pasteboard = pasteboard
        self.database = database
        self.imageVault = imageVault
        self.settingsStore = settingsStore
        self.lastChangeCount = pasteboard.changeCount
    }

    /// Whatever is on the clipboard at start is not recorded.
    func start(interval: TimeInterval = 0.5) {
        stop()
        lastChangeCount = pasteboard.changeCount
        tracker.didActivate(Self.identity(of: NSWorkspace.shared.frontmostApplication), at: Date())
        activationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.tracker.didActivate(Self.identity(of: NSWorkspace.shared.frontmostApplication), at: Date())
            }
        }
        let t = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.pollOnce() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        if let observer = activationObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
            activationObserver = nil
        }
    }

    /// Call right after BoltClip writes to the general pasteboard so the poller does not even look at it.
    func markSelfWrite() {
        lastChangeCount = pasteboard.changeCount
    }

    /// nil for BoltClip itself, so copies made inside BoltClip have no source app.
    static func identity(of app: NSRunningApplication?) -> AppIdentity? {
        guard let app, app.bundleIdentifier != Bundle.main.bundleIdentifier,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier
        else {
            return nil
        }
        return AppIdentity(bundleID: app.bundleIdentifier, name: app.localizedName, path: app.bundleURL?.path)
    }

    private func pollOnce() {
        let currentCount = pasteboard.changeCount
        guard currentCount != lastChangeCount else { return }
        // A skipped change is consumed, never retried (so un-pausing records nothing copied during the pause).
        lastChangeCount = currentCount

        let settings = settingsStore.current
        guard !settings.isPaused else { return }

        let frontmost = Self.identity(of: NSWorkspace.shared.frontmostApplication)
        let source = tracker.source(at: Date(), frontmost: frontmost)
        // Just after a switch the copy is credited to the previous app, so a password copied the moment a password
        // manager comes forward would slip through. Skip when either app is ignored.
        if settings.isIgnored(bundleID: source?.bundleID) || settings.isIgnored(bundleID: frontmost?.bundleID) { return }

        guard let content = PasteboardCapture.read(pasteboard, settings: settings) else { return }
        let now = Date()

        switch content {
        case .text(let text):
            record(ClipSnapshot(
                kind: .text, contentHash: ContentIdentity.text(text), textContent: text,
                sourceAppBundleID: source?.bundleID, sourceAppName: source?.name, sourceAppPath: source?.path,
                capturedAt: now
            ), imageFilename: nil)

        case .files(let paths):
            record(ClipSnapshot(
                kind: .files, contentHash: ContentIdentity.files(paths), filePaths: paths,
                sourceAppBundleID: source?.bundleID, sourceAppName: source?.name, sourceAppPath: source?.path,
                capturedAt: now
            ), imageFilename: nil)

        case .image(let data):
            // Hashing, lossless conversion and the file write happen off the main thread.
            let vault = imageVault
            let db = database
            imageQueue.async { [weak self] in
                // Storing and recording happen under the vault's file lock, so a concurrent delete can't remove the
                // (content-named) file between the two.
                let recorded: Bool = vault.withFileLock {
                    guard let stored = try? vault.store(rawImageData: data) else { return false }
                    let snapshot = ClipSnapshot(
                        kind: .image, contentHash: ContentIdentity.image(storedSHA256: stored.sha256),
                        imageWidth: stored.width, imageHeight: stored.height, byteSize: stored.capturedByteSize,
                        sourceAppBundleID: source?.bundleID, sourceAppName: source?.name, sourceAppPath: source?.path,
                        capturedAt: now
                    )
                    if (try? db.record(snapshot: snapshot, imageFilename: stored.filename)) != nil { return true }
                    // Nothing recorded: leave no file behind unless another entry already uses it.
                    if let refs = try? db.referencedImageFilenames(), !refs.contains(stored.filename) {
                        vault.remove(filenames: [stored.filename])
                    }
                    return false
                }
                guard recorded else { return }
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { self?.onHistoryChanged?() }
                }
            }
        }
    }

    private func record(_ snapshot: ClipSnapshot, imageFilename: String?) {
        guard (try? database.record(snapshot: snapshot, imageFilename: imageFilename)) != nil else { return }
        onHistoryChanged?()
    }
}
