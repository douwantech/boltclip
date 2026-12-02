import AppKit
import BoltClipCore
import Foundation
import ServiceManagement
import SwiftUI

@MainActor
public final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private var settingsStore: SettingsStore!
    private var imageVault: ImageVault!
    private var database: HistoryDatabase!
    private var ocrService: OCRService!
    private var watcher: PasteboardWatcher!
    private var hotKey: GlobalHotKey!
    private var viewer: ViewerPanelController!
    private var settingsWindow: NSWindow?
    private var settingsViewModel: SettingsViewModel?
    private var aboutWindow: NSWindow?
    private var purgeTimer: Timer?

    private var pauseMenuItem: NSMenuItem?
    private var openMenuItem: NSMenuItem?

    public func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        settingsStore = SettingsStore()
        do {
            imageVault = try ImageVault()
            database = try HistoryDatabase()
        } catch {
            let alert = NSAlert()
            alert.alertStyle = .critical
            alert.messageText = "BoltClip failed to initialize storage"
            alert.informativeText = String(describing: error)
            alert.runModal()
            NSApp.terminate(nil)
            return
        }

        ocrService = OCRService()
        watcher = PasteboardWatcher(
            database: database,
            imageVault: imageVault,
            settingsStore: settingsStore,
            ocrService: ocrService
        )

        viewer = ViewerPanelController(
            database: database,
            imageVault: imageVault,
            settingsStore: settingsStore,
            onPaste: { [weak self] item in self?.pasteItem(item) },
            onType: { [weak self] item in self?.typeItem(item) },
            onOpenSettings: { [weak self] in self?.openSettings() },
            onDelete: { [weak self] item in self?.deleteItem(item) }
        )

        watcher.onHistoryChanged = { [weak self] in
            self?.viewer.refreshIfVisible()
        }

        hotKey = GlobalHotKey { [weak self] in
            self?.viewer.toggle()
        }
        _ = hotKey.register(settingsStore.current.viewerHotKey)

        setupStatusItem()
        runRetentionPurge()
        watcher.start()
        watcher.backfillPendingOCR()

        // Hourly cleanup of expired entries and orphaned images.
        purgeTimer = Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.runRetentionPurge()
            }
        }

        // First launch bootstrap: prompt for Accessibility if missing.
        if !PasteDispatcher.hasAccessibilityPermission(prompt: false) {
            _ = PasteDispatcher.hasAccessibilityPermission(prompt: true)
        }
    }

    public func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        // Double-clicking BoltClip in /Applications opens Settings even when the menu bar icon is behind a notch.
        openSettings()
        return false
    }

    public func applicationWillTerminate(_ notification: Notification) {
        watcher?.stop()
        purgeTimer?.invalidate()
        hotKey?.unregister()
    }

    // MARK: - Status Bar Menu

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        updateStatusIcon()

        let menu = NSMenu()
        menu.delegate = self

        let openItem = NSMenuItem(
            title: "Open BoltClip (\(settingsStore.current.viewerHotKey.displayString))",
            action: #selector(handleOpenViewer),
            keyEquivalent: ""
        )
        openItem.target = self
        openMenuItem = openItem
        menu.addItem(openItem)

        let pauseItem = NSMenuItem(title: "Pause Recording", action: #selector(handleTogglePause), keyEquivalent: "")
        pauseItem.target = self
        pauseMenuItem = pauseItem
        menu.addItem(pauseItem)

        menu.addItem(.separator())

        let clear5m = NSMenuItem(title: "Clear Last 5 Minutes", action: #selector(handleClear5Min), keyEquivalent: "")
        clear5m.target = self
        menu.addItem(clear5m)

        let clear15m = NSMenuItem(title: "Clear Last 15 Minutes", action: #selector(handleClear15Min), keyEquivalent: "")
        clear15m.target = self
        menu.addItem(clear15m)

        let clearAll = NSMenuItem(title: "Clear All History…", action: #selector(handleClearAll), keyEquivalent: "")
        clearAll.target = self
        menu.addItem(clearAll)

        menu.addItem(.separator())

        let aboutItem = NSMenuItem(title: "About BoltClip", action: #selector(handleOpenAbout), keyEquivalent: "")
        aboutItem.target = self
        menu.addItem(aboutItem)

        let settingsItem = NSMenuItem(title: "Settings…", action: #selector(handleOpenSettings), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)

        let quitItem = NSMenuItem(title: "Quit BoltClip", action: #selector(handleQuit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem.menu = menu
    }

    public func menuWillOpen(_ menu: NSMenu) {
        openMenuItem?.title = "Open BoltClip (\(settingsStore.current.viewerHotKey.displayString))"
        pauseMenuItem?.title = watcher.isPaused ? "Resume Recording" : "Pause Recording"
    }

    private func updateStatusIcon() {
        guard let button = statusItem.button else { return }
        let symbol = watcher?.isPaused == true ? "bolt.slash" : "bolt.fill"
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: "BoltClip")
        image?.isTemplate = true
        button.image = image
    }

    // MARK: - Actions

    @objc private func handleOpenViewer() {
        viewer.show()
    }

    @objc private func handleTogglePause() {
        watcher.isPaused.toggle()
        updateStatusIcon()
    }

    @objc private func handleClear5Min() {
        clearRecent(minutes: 5)
    }

    @objc private func handleClear15Min() {
        clearRecent(minutes: 15)
    }

    @objc private func handleClearAll() {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Clear all BoltClip history?"
        alert.informativeText = "All saved text snippets, images, and file entries will be permanently removed."
        alert.addButton(withTitle: "Clear All")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        if let orphaned = try? database.clearAll() {
            imageVault.remove(filenames: orphaned)
            viewer.refreshIfVisible()
        }
    }

    @objc private func handleOpenAbout() {
        openAbout()
    }

    @objc private func handleOpenSettings() {
        openSettings()
    }

    @objc private func handleQuit() {
        NSApp.terminate(nil)
    }

    private func clearRecent(minutes: Int) {
        let cutoff = Date().addingTimeInterval(-TimeInterval(minutes * 60))
        if let orphaned = try? database.deleteRecent(since: cutoff) {
            imageVault.remove(filenames: orphaned)
            viewer.refreshIfVisible()
        }
    }

    private func pasteItem(_ item: ClipItem) {
        let settings = settingsStore.current
        guard PasteDispatcher.writeToPasteboard(item: item, imageVault: imageVault) else { return }
        watcher.markCurrentChangeCountAsSeen()
        try? database.markUsed(itemID: item.id, moveToTop: settings.moveToTopOnUse)
        if settings.autoPasteOnReturn {
            PasteDispatcher.sendCommandV()
        }
    }

    private func typeItem(_ item: ClipItem) {
        guard let text = item.typeableText else { return }
        try? database.markUsed(itemID: item.id, moveToTop: settingsStore.current.moveToTopOnUse)
        PasteDispatcher.typeKeystrokes(text)
    }

    private func deleteItem(_ item: ClipItem) {
        if let orphaned = try? database.delete(itemID: item.id) {
            imageVault.remove(filenames: orphaned)
        }
    }

    private func runRetentionPurge() {
        let settings = settingsStore.current
        if let orphaned = try? database.purgeExpired(retentionFor: { settings.retention(for: $0) }) {
            imageVault.remove(filenames: orphaned)
        }
        if let kept = try? database.referencedImageFilenames() {
            imageVault.pruneUnreferenced(keeping: kept)
        }
    }

    private func openAbout() {
        if let existing = aboutWindow {
            NSApp.activate(ignoringOtherApps: true)
            existing.makeKeyAndOrderFront(nil)
            return
        }

        let hosting = NSHostingController(rootView: AboutView())
        let window = NSWindow(contentViewController: hosting)
        window.title = "About BoltClip"
        window.styleMask = [.titled, .closable]
        window.isReleasedWhenClosed = false
        window.center()
        aboutWindow = window

        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    private func openSettings() {
        if let existing = settingsWindow {
            settingsViewModel?.refreshPermissions()
            NSApp.activate(ignoringOtherApps: true)
            existing.makeKeyAndOrderFront(nil)
            return
        }

        let vm = SettingsViewModel(store: settingsStore) { [weak self] newCombo in
            _ = self?.hotKey.register(newCombo)
        }
        settingsViewModel = vm

        let hosting = NSHostingController(rootView: SettingsView(viewModel: vm, onOpenAbout: { [weak self] in
            self?.openAbout()
        }))
        let window = NSWindow(contentViewController: hosting)
        window.title = "BoltClip Settings"
        window.styleMask = [.titled, .closable]
        window.isReleasedWhenClosed = false
        window.center()
        settingsWindow = window

        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }
}
