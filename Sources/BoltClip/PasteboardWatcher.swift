import AppKit
import BoltClipCore
import Foundation

@MainActor
public final class PasteboardWatcher {
    private let pasteboard: NSPasteboard
    private let database: HistoryDatabase
    private let imageVault: ImageVault
    private let settingsStore: SettingsStore
    private let ocrService: OCRService

    private var timer: Timer?
    private var lastChangeCount: Int
    public var isPaused: Bool = false
    public var onHistoryChanged: (() -> Void)?

    public init(
        pasteboard: NSPasteboard = .general,
        database: HistoryDatabase,
        imageVault: ImageVault,
        settingsStore: SettingsStore,
        ocrService: OCRService
    ) {
        self.pasteboard = pasteboard
        self.database = database
        self.imageVault = imageVault
        self.settingsStore = settingsStore
        self.ocrService = ocrService
        self.lastChangeCount = pasteboard.changeCount
    }

    public func start(interval: TimeInterval = 0.35) {
        stop()
        lastChangeCount = pasteboard.changeCount
        let t = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.pollOnce()
            }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    public func stop() {
        timer?.invalidate()
        timer = nil
    }

    public func markCurrentChangeCountAsSeen() {
        lastChangeCount = pasteboard.changeCount
    }

    public func backfillPendingOCR() {
        guard let pending = try? database.itemsNeedingOCR(limit: 100) else { return }
        for item in pending {
            scheduleOCRIfNeeded(for: item)
        }
    }

    private func pollOnce() {
        let currentCount = pasteboard.changeCount
        guard currentCount != lastChangeCount else { return }
        lastChangeCount = currentCount
        guard !isPaused else { return }

        let settings = settingsStore.current
        let frontApp = NSWorkspace.shared.frontmostApplication
        let bundleID = frontApp?.bundleIdentifier
        let appName = frontApp?.localizedName

        // Ignore copies coming from BoltClip itself.
        if bundleID == BoltClipPaths.bundleIdentifier {
            return
        }

        guard let snapshot = PasteboardFilter.extractSnapshot(
            from: pasteboard,
            sourceBundleID: bundleID,
            sourceAppName: appName,
            settings: settings
        ) else {
            return
        }

        do {
            let finalSnapshot: ClipSnapshot
            let imageFilename: String?

            if snapshot.kind == .image, let rawData = snapshot.imageData {
                let stored = try imageVault.store(rawImageData: rawData)
                imageFilename = stored.filename
                finalSnapshot = ClipSnapshot(
                    kind: .image,
                    contentHash: "image:" + stored.sha256,
                    imageWidth: stored.width,
                    imageHeight: stored.height,
                    sourceAppBundleID: snapshot.sourceAppBundleID,
                    sourceAppName: snapshot.sourceAppName,
                    capturedAt: snapshot.capturedAt
                )
            } else {
                imageFilename = nil
                finalSnapshot = snapshot
            }

            let result = try database.record(
                snapshot: finalSnapshot,
                imageFilename: imageFilename,
                moveToTopIfDuplicate: true
            )
            onHistoryChanged?()

            if result.item.kind == .image && result.item.ocrText == nil {
                scheduleOCRIfNeeded(for: result.item)
            }
        } catch {
            // Silently ignore transient storage errors to keep the menu bar watcher resilient.
        }
    }

    private func scheduleOCRIfNeeded(for item: ClipItem) {
        guard item.kind == .image, let filename = item.imageFilename else { return }
        let url = imageVault.fileURL(for: filename)
        let db = database
        let itemID = item.id
        ocrService.recognizeText(at: url) { [weak self] recognized in
            try? db.updateOCRText(itemID: itemID, text: recognized)
            Task { @MainActor [weak self] in
                self?.onHistoryChanged?()
            }
        }
    }
}
