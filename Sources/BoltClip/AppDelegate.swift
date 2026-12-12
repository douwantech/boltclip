import AppKit
import BoltClipCore
import Foundation
import os
import ServiceManagement
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate {
    private var statusItem: NSStatusItem!
    private var settingsStore: SettingsStore!
    private var imageVault: ImageVault!
    private var database: HistoryDatabase!
    private var ocrIndexer: OCRIndexer!
    private var watcher: PasteboardWatcher!
    private var hotKey: GlobalHotKey!
    private var viewer: ViewerPanelController!
    private var settingsWindow: NSWindow?
    private var settingsViewModel: SettingsViewModel?
    private var aboutWindow: NSWindow?
    private var purgeTimer: Timer?

    private var hotKeyFailed = false
    private var importStatus: String?
    private var importRunning = false
    /// Set when the user clears all history during the first-launch import, which then stops at its next batch.
    private let importCancelled = OSAllocatedUnfairLock(initialState: false)

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        installMainMenu()

        settingsStore = SettingsStore()
        do {
            imageVault = try ImageVault()
            database = try HistoryDatabase()
        } catch {
            let alert = NSAlert()
            alert.alertStyle = .critical
            alert.messageText = "BoltClip couldn't open its history"
            alert.informativeText = "Your data was left untouched.\n\n\(error)"
            NSApp.setActivationPolicy(.regular)
            NSApp.activate(ignoringOtherApps: true)
            alert.runModal()
            NSApp.terminate(nil)
            return
        }

        ocrIndexer = OCRIndexer(database: database, imageVault: imageVault)
        watcher = PasteboardWatcher(database: database, imageVault: imageVault, settingsStore: settingsStore)
        watcher.onHistoryChanged = { [weak self] in self?.historyChanged() }

        viewer = ViewerPanelController(
            database: database,
            imageVault: imageVault,
            onPaste: { [weak self] item, target in self?.paste(item, target: target) },
            onType: { [weak self] item, target in self?.typeOut(item, target: target) },
            onOpenSettings: { [weak self] in self?.openSettings() },
            onDelete: { [weak self] item in self?.delete(item) }
        )
        hotKey = GlobalHotKey { [weak self] in self?.viewer.toggle() }

        setupStatusItem()

        // Order matters: sweep and prune before monitoring starts.
        sweepOrphanedImages()
        runRetentionPurge()
        watcher.start()
        purgeTimer = Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.runRetentionPurge() }
        }
        ocrIndexer.kick()
        backfillImageSizes()
        registerHotKey(settingsStore.current.viewerHotKey)
        configureLoginItemOnFirstRun()
        _ = KeySender.hasAccessibilityPermission(prompt: true)
        startAlfredImportIfNeeded()
    }

    /// Double-clicking BoltClip in Finder (or opening it from Spotlight) while it runs shows Settings, since the
    /// menu bar icon may be hidden behind the notch.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openSettings()
        return false
    }

    func applicationWillTerminate(_ notification: Notification) {
        watcher?.stop()
        purgeTimer?.invalidate()
        hotKey?.unregister()
    }

    // MARK: - Menus

    /// Text fields in a menu-bar app get no editing shortcuts without an Edit menu.
    private func installMainMenu() {
        let main = NSMenu()
        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Quit BoltClip", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        main.addItem(appItem)

        let editItem = NSMenuItem()
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        let redo = edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit
        main.addItem(editItem)
        NSApp.mainMenu = main
    }

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        updateStatusIcon()
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        statusItem.menu = menu
    }

    /// Rebuilt every time it opens.
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let combo = settingsStore.current.viewerHotKey.displayString

        let open = item("Open BoltClip", #selector(handleOpenViewer))
        open.toolTip = combo
        menu.addItem(open)
        if hotKeyFailed {
            menu.addItem(disabled("⚠️ \(combo) is used by another app"))
        }
        if let importStatus {
            menu.addItem(disabled(importStatus))
        }
        menu.addItem(.separator())

        let pause = item("Pause Recording", #selector(handleTogglePause))
        pause.state = settingsStore.current.isPaused ? .on : .off
        menu.addItem(pause)

        let clear = NSMenuItem(title: "Clear", action: nil, keyEquivalent: "")
        let clearMenu = NSMenu()
        clearMenu.autoenablesItems = false
        clearMenu.addItem(item("Last 5 Minutes", #selector(handleClear5Min)))
        clearMenu.addItem(item("Last 15 Minutes", #selector(handleClear15Min)))
        clearMenu.addItem(item("All History…", #selector(handleClearAll)))
        clear.submenu = clearMenu
        menu.addItem(clear)
        menu.addItem(.separator())

        menu.addItem(item("About BoltClip", #selector(handleOpenAbout)))
        menu.addItem(item("Settings…", #selector(handleOpenSettings), key: ","))
        menu.addItem(item("Quit BoltClip", #selector(handleQuit), key: "q"))
    }

    private func item(_ title: String, _ action: Selector, key: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        return item
    }

    private func disabled(_ title: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        return item
    }

    private func updateStatusIcon() {
        guard let button = statusItem?.button else { return }
        let symbol = settingsStore.current.isPaused ? "bolt.slash" : "bolt.fill"
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: "BoltClip")
        image?.isTemplate = true
        button.image = image
    }

    @objc private func handleOpenViewer() {
        viewer.show()
    }

    @objc private func handleTogglePause() {
        settingsStore.update { $0.isPaused.toggle() }
        updateStatusIcon()
    }

    @objc private func handleClear5Min() {
        clearRecent(minutes: 5)
    }

    @objc private func handleClear15Min() {
        clearRecent(minutes: 15)
    }

    @objc private func handleClearAll() {
        confirmClearAll()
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

    // MARK: - History actions

    private func historyChanged() {
        viewer.refreshIfVisible()
        ocrIndexer.kick()
    }

    private func paste(_ item: ClipItem, target: NSRunningApplication?) {
        // The row may refer to an entry deleted in the meantime; then nothing happens.
        guard let fresh = try? database.item(id: item.id) else { return }
        let settings = settingsStore.current
        guard PasteboardWriter.write(fresh, to: .general, targetBundleID: target?.bundleIdentifier, imageVault: imageVault) else {
            NSSound.beep()
            return
        }
        watcher.markSelfWrite()
        try? database.markUsed(itemID: fresh.id, moveToTop: settings.moveToTopOnUse)
        viewer.hide()
        if settings.autoPasteOnReturn, KeySender.hasAccessibilityPermission(prompt: true) {
            KeySender.sendPaste(to: target?.processIdentifier)
        }
    }

    /// ⌥↩: types the text key by key with the current keyboard layout, never touching the pasteboard. Beeps
    /// (and keeps the viewer open) if any character can't be typed with a single key press.
    private func typeOut(_ item: ClipItem, target: NSRunningApplication?) {
        guard KeySender.hasAccessibilityPermission(prompt: true) else {
            NSSound.beep()
            return
        }
        guard let fresh = try? database.item(id: item.id),
              let text = fresh.typeableText,
              let strokes = KeyboardLayoutMap.current()?.strokes(for: text),
              !strokes.isEmpty
        else {
            NSSound.beep()
            return
        }
        try? database.markUsed(itemID: fresh.id, moveToTop: settingsStore.current.moveToTopOnUse)
        viewer.hide()
        KeySender.send(strokes, to: target?.processIdentifier)
    }

    private func delete(_ item: ClipItem) {
        if let orphaned = try? database.delete(itemID: item.id) {
            removeImageFiles(orphaned)
        }
    }

    /// Removes image files left without an entry, off the main thread. Each name is checked again under the vault's
    /// file lock, because the same image may have been copied again since its old entry was deleted.
    private func removeImageFiles(_ names: [String]) {
        guard !names.isEmpty else { return }
        let vault = imageVault!
        let db = database!
        DispatchQueue.global(qos: .utility).async {
            vault.removeUnreferenced(names) { try? db.referencedImageFilenames() }
        }
    }

    private func clearRecent(minutes: Int) {
        let cutoff = Date().addingTimeInterval(-TimeInterval(minutes * 60))
        if let orphaned = try? database.deleteRecent(since: cutoff) {
            removeImageFiles(orphaned)
        }
        historyChanged()
    }

    private func confirmClearAll() {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Clear all clipboard history?"
        alert.informativeText = "All text, image and file list entries will be deleted. This can't be undone."
        alert.addButton(withTitle: "Clear")
        alert.addButton(withTitle: "Cancel")
        bringToFront()
        let confirmed = alert.runModal() == .alertFirstButtonReturn
        returnToAccessoryIfNoWindows()
        guard confirmed else { return }
        if importRunning {
            // Cleared history must stay cleared: stop the Alfred import and never run it again.
            importCancelled.withLock { $0 = true }
            settingsStore.alfredImportDone = true
            importStatus = nil
        }
        if let orphaned = try? database.clearAll() {
            removeImageFiles(orphaned)
        }
        historyChanged()
    }

    private func runRetentionPurge() {
        let settings = settingsStore.current
        if let orphaned = try? database.purgeExpired(retentionFor: { settings.retention(for: $0) }) {
            removeImageFiles(orphaned)
        }
        historyChanged()
    }

    /// Deletes unreferenced files before monitoring or an import can write any. Files are named by content hash,
    /// so a deletion still pending when the same image is stored again would take a live entry's file with it.
    /// If the reference query fails, nothing is deleted.
    private func sweepOrphanedImages() {
        imageVault.sweepOrphans(referenced: try? database.referencedImageFilenames())
    }

    /// Entries from 1.0.x have no stored size or folded search text; fill both in once, in the background.
    private func backfillImageSizes() {
        let db = database!
        let vault = imageVault!
        DispatchQueue.global(qos: .utility).async {
            if let rows = try? db.imagesMissingByteSize() {
                for row in rows {
                    if let size = vault.fileSize(filename: row.filename), size > 0 {
                        try? db.setByteSize(itemID: row.id, byteSize: size)
                    }
                }
            }
            _ = try? db.backfillSearchText()
        }
    }

    // MARK: - Hotkey, login item, Alfred import

    @discardableResult
    private func registerHotKey(_ combo: HotKeyCombo) -> Bool {
        hotKeyFailed = !hotKey.register(combo)
        return !hotKeyFailed
    }

    /// The first run from /Applications adds BoltClip as a login item; afterwards it is the user's setting.
    private func configureLoginItemOnFirstRun() {
        guard !settingsStore.loginItemConfigured, Bundle.main.bundlePath.hasPrefix("/Applications/") else { return }
        try? SMAppService.mainApp.register()
        settingsStore.loginItemConfigured = true
    }

    private func startAlfredImportIfNeeded() {
        let importer = AlfredImporter(history: database, imageVault: imageVault)
        guard !settingsStore.alfredImportDone, importer.databaseExists else { return }
        importStatus = "Importing Alfred history…"
        importRunning = true
        let settings = settingsStore.current
        let cancelled = importCancelled
        DispatchQueue.global(qos: .utility).async { [weak self] in
            do {
                _ = try importer.run(
                    settings: settings,
                    isCancelled: { cancelled.withLock { $0 } },
                    progress: { done, total in
                        DispatchQueue.main.async {
                            MainActor.assumeIsolated {
                                guard let self, !cancelled.withLock({ $0 }) else { return }
                                self.importStatus = "Importing Alfred history \(done)/\(total)"
                            }
                        }
                    }
                )
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        self.importRunning = false
                        self.settingsStore.alfredImportDone = true
                        self.importStatus = nil
                        self.runRetentionPurge()
                        self.historyChanged()
                    }
                }
            } catch {
                let wasCancelled = (error as? AlfredImportError) == .cancelled
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        self.importRunning = false
                        self.importStatus = wasCancelled ? nil : "Alfred history import failed; will retry at next launch"
                        self.historyChanged()
                    }
                }
            }
        }
    }

    // MARK: - Windows

    /// A menu-bar app without a Dock icon can't take focus on macOS 14+, so while one of its windows is shown
    /// BoltClip switches to a regular app, and back to accessory when the last one closes.
    private func bringToFront() {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func returnToAccessoryIfNoWindows(closing: NSWindow? = nil) {
        let open = [settingsWindow, aboutWindow].contains { window in
            guard let window, window !== closing else { return false }
            return window.isVisible
        }
        if !open {
            NSApp.setActivationPolicy(.accessory)
        }
    }

    /// A shortcut recording never outlives the Settings window's focus.
    func windowDidResignKey(_ notification: Notification) {
        if (notification.object as? NSWindow) === settingsWindow {
            settingsViewModel?.stopRecordingHotKey()
        }
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        if window === settingsWindow {
            settingsViewModel?.stopRecordingHotKey()
        }
        returnToAccessoryIfNoWindows(closing: window)
    }

    private func openAbout() {
        let window: NSWindow
        if let existing = aboutWindow {
            window = existing
        } else {
            window = NSWindow(contentViewController: NSHostingController(rootView: AboutView()))
            window.title = "About BoltClip"
            window.styleMask = [.titled, .closable]
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.center()
            aboutWindow = window
        }
        bringToFront()
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
    }

    private func openSettings() {
        let window: NSWindow
        if let existing = settingsWindow {
            window = existing
            settingsViewModel?.refresh(hotKeyFailed: hotKeyFailed)
        } else {
            let vm = SettingsViewModel(
                store: settingsStore,
                hotKeyFailed: hotKeyFailed,
                onHotKeyChanged: { [weak self] combo in self?.registerHotKey(combo) ?? false },
                onRecordingStarted: { [weak self] in self?.hotKey.unregister() },
                onRetentionChanged: { [weak self] in self?.runRetentionPurge() },
                onClearAll: { [weak self] in self?.confirmClearAll() }
            )
            settingsViewModel = vm
            let hosting = NSHostingController(rootView: SettingsView(viewModel: vm, onOpenAbout: { [weak self] in
                self?.openAbout()
            }))
            window = NSWindow(contentViewController: hosting)
            window.title = "BoltClip Settings"
            window.styleMask = [.titled, .closable, .miniaturizable]
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.center()
            vm.window = window
            settingsWindow = window
        }
        bringToFront()
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
    }
}
