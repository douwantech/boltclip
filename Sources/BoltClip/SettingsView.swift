import AppKit
import BoltClipCore
import Carbon.HIToolbox
import ServiceManagement
import SwiftUI

@MainActor
final class SettingsViewModel: ObservableObject {
    private let store: SettingsStore
    private let onHotKeyChanged: (HotKeyCombo) -> Bool
    private let onRecordingStarted: () -> Void
    private let onRetentionChanged: () -> Void
    private let onClearAll: () -> Void

    @Published var recordText: Bool { didSet { persist() } }
    @Published var recordImages: Bool { didSet { persist() } }
    @Published var recordFiles: Bool { didSet { persist() } }
    @Published var textRetention: RetentionPeriod { didSet { persistRetention() } }
    @Published var imageRetention: RetentionPeriod { didSet { persistRetention() } }
    @Published var filesRetention: RetentionPeriod { didSet { persistRetention() } }
    @Published var autoPasteOnReturn: Bool { didSet { persist() } }
    @Published var moveToTopOnUse: Bool { didSet { persist() } }
    @Published var ignoreConcealedContent: Bool { didSet { persist() } }
    @Published var ignoreRemoteTextAndImages: Bool { didSet { persist() } }
    @Published var ignoreRemoteFiles: Bool { didSet { persist() } }
    @Published var maxTextLength: Int { didSet { persist() } }
    @Published private(set) var ignoredApps: [String: String]
    @Published private(set) var viewerHotKey: HotKeyCombo
    @Published private(set) var hotKeyFailed: Bool
    @Published private(set) var launchAtLogin: Bool
    @Published private(set) var hasAccessibility: Bool
    @Published private(set) var isRecordingHotKey = false

    private var recordMonitor: Any?
    private var loading = false
    /// Key presses are recorded only from this window.
    weak var window: NSWindow?

    init(
        store: SettingsStore,
        hotKeyFailed: Bool,
        onHotKeyChanged: @escaping (HotKeyCombo) -> Bool,
        onRecordingStarted: @escaping () -> Void,
        onRetentionChanged: @escaping () -> Void,
        onClearAll: @escaping () -> Void
    ) {
        self.store = store
        self.onHotKeyChanged = onHotKeyChanged
        self.onRecordingStarted = onRecordingStarted
        self.onRetentionChanged = onRetentionChanged
        self.onClearAll = onClearAll
        let s = store.current
        recordText = s.recordText
        recordImages = s.recordImages
        recordFiles = s.recordFiles
        textRetention = s.textRetention
        imageRetention = s.imageRetention
        filesRetention = s.filesRetention
        autoPasteOnReturn = s.autoPasteOnReturn
        moveToTopOnUse = s.moveToTopOnUse
        ignoreConcealedContent = s.ignoreConcealedContent
        ignoreRemoteTextAndImages = s.ignoreRemoteTextAndImages
        ignoreRemoteFiles = s.ignoreRemoteFiles
        maxTextLength = s.maxTextLength
        ignoredApps = s.ignoredApps
        viewerHotKey = s.viewerHotKey
        self.hotKeyFailed = hotKeyFailed
        launchAtLogin = SMAppService.mainApp.status == .enabled
        hasAccessibility = KeySender.hasAccessibilityPermission(prompt: false)
    }

    var sortedIgnoredApps: [(bundleID: String, name: String)] {
        ignoredApps.map { ($0.key, $0.value) }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private func persist() {
        guard !loading else { return }
        store.update { s in
            s.recordText = recordText
            s.recordImages = recordImages
            s.recordFiles = recordFiles
            s.textRetention = textRetention
            s.imageRetention = imageRetention
            s.filesRetention = filesRetention
            s.autoPasteOnReturn = autoPasteOnReturn
            s.moveToTopOnUse = moveToTopOnUse
            s.ignoreConcealedContent = ignoreConcealedContent
            s.ignoreRemoteTextAndImages = ignoreRemoteTextAndImages
            s.ignoreRemoteFiles = ignoreRemoteFiles
            s.maxTextLength = maxTextLength
            s.ignoredApps = ignoredApps
            s.viewerHotKey = viewerHotKey
        }
    }

    /// Changing a retention period prunes right away.
    private func persistRetention() {
        guard !loading else { return }
        persist()
        onRetentionChanged()
    }

    func refresh(hotKeyFailed: Bool) {
        self.hotKeyFailed = hotKeyFailed
        launchAtLogin = SMAppService.mainApp.status == .enabled
        refreshPermissions()
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            // Fall through: the toggle snaps back to the real state.
        }
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }

    func refreshPermissions() {
        hasAccessibility = KeySender.hasAccessibilityPermission(prompt: false)
    }

    func requestAccessibility() {
        _ = KeySender.hasAccessibilityPermission(prompt: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            self?.refreshPermissions()
        }
    }

    func clearAll() {
        onClearAll()
    }

    // MARK: Shortcut recorder

    /// While recording, the global hotkey is unregistered so its own key combination can be recorded, and only
    /// key presses in the Settings window count. Stopping for any reason registers the saved hotkey again.
    func toggleHotKeyRecording() {
        if isRecordingHotKey {
            stopRecordingHotKey()
            return
        }
        isRecordingHotKey = true
        onRecordingStarted()
        recordMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, let window = self.window, event.window === window else { return event }
            let carbonMods = Self.carbonModifiers(from: event.modifierFlags)
            if event.keyCode == UInt16(kVK_Escape) && carbonMods == 0 {
                self.stopRecordingHotKey()
                return nil
            }
            // Needs ⌘, ⌥ or ⌃; only F1–F20 may be used on their own. Anything else is swallowed.
            guard HotKeyCombo.isAcceptable(keyCode: UInt32(event.keyCode), carbonModifiers: carbonMods) else { return nil }
            // Saved first, then registered when recording stops.
            self.viewerHotKey = HotKeyCombo(keyCode: UInt32(event.keyCode), carbonModifiers: carbonMods)
            self.persist()
            self.stopRecordingHotKey()
            return nil
        }
    }

    func resetHotKey() {
        stopRecordingHotKey()
        viewerHotKey = .defaultViewer
        persist()
        hotKeyFailed = !onHotKeyChanged(.defaultViewer)
    }

    /// If registration fails no hotkey is active and a warning is shown.
    func stopRecordingHotKey() {
        guard isRecordingHotKey else { return }
        isRecordingHotKey = false
        if let monitor = recordMonitor {
            NSEvent.removeMonitor(monitor)
            recordMonitor = nil
        }
        hotKeyFailed = !onHotKeyChanged(viewerHotKey)
    }

    // MARK: Ignored apps

    func addIgnoredAppFromPanel() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK,
              let url = panel.url,
              let bundleID = Bundle(url: url)?.bundleIdentifier
        else {
            return
        }
        ignoredApps[bundleID] = url.deletingPathExtension().lastPathComponent
        persist()
    }

    func removeIgnoredApp(_ bundleID: String) {
        ignoredApps[bundleID] = nil
        persist()
    }

    func restoreDefaultIgnoredApps() {
        ignoredApps = ClipSettings.defaultIgnoredApps
        persist()
    }

    private static func carbonModifiers(from flags: NSEvent.ModifierFlags) -> UInt32 {
        var mask: UInt32 = 0
        if flags.contains(.command) { mask |= HotKeyCombo.commandMask }
        if flags.contains(.option) { mask |= HotKeyCombo.optionMask }
        if flags.contains(.shift) { mask |= HotKeyCombo.shiftMask }
        if flags.contains(.control) { mask |= HotKeyCombo.controlMask }
        return mask
    }
}

struct SettingsView: View {
    @ObservedObject var viewModel: SettingsViewModel
    var onOpenAbout: () -> Void = {}

    private let maxLengthChoices: [(String, Int)] = [
        ("64k characters", 64_000),
        ("256k characters", 256_000),
        ("1M characters", 1_000_000),
        ("4M characters", 4_000_000),
    ]

    var body: some View {
        Form {
            Section("Clipboard History") {
                retentionRow("Keep plain text", isOn: $viewModel.recordText, period: $viewModel.textRetention)
                retentionRow("Keep images (text in images is searchable)", isOn: $viewModel.recordImages, period: $viewModel.imageRetention)
                retentionRow("Keep file lists", isOn: $viewModel.recordFiles, period: $viewModel.filesRetention)
                Picker("Maximum length per item", selection: $viewModel.maxTextLength) {
                    ForEach(maxLengthChoices, id: \.1) { title, value in
                        Text(title).tag(value)
                    }
                }
            }

            Section {
                HStack {
                    Text("Viewer hotkey")
                    Spacer()
                    Button(viewModel.isRecordingHotKey ? "Press shortcut… (Esc to cancel)" : viewModel.viewerHotKey.displayString) {
                        viewModel.toggleHotKeyRecording()
                    }
                    .buttonStyle(.bordered)
                    .foregroundStyle(viewModel.isRecordingHotKey ? Color.orange : Color.primary)
                    Button("Reset") {
                        viewModel.resetHotKey()
                    }
                    .buttonStyle(.borderless)
                }
                if viewModel.hotKeyFailed {
                    Text("This shortcut is used by another app. Pick another one, or remove it there first.")
                        .font(.callout)
                        .foregroundStyle(.red)
                }
                Toggle(
                    "Launch BoltClip at login",
                    isOn: Binding(get: { viewModel.launchAtLogin }, set: { viewModel.setLaunchAtLogin($0) })
                )
            }

            Section("Paste") {
                Toggle("Paste into the current app on Return (↩)", isOn: $viewModel.autoPasteOnReturn)
                Toggle("Move used items to the top of the list", isOn: $viewModel.moveToTopOnUse)
            }

            Section("Other Apple Devices") {
                Toggle("Ignore text and images from other devices", isOn: $viewModel.ignoreRemoteTextAndImages)
                Toggle("Ignore file lists from other devices", isOn: $viewModel.ignoreRemoteFiles)
            }

            Section("Privacy") {
                Toggle("Ignore content marked as concealed (passwords)", isOn: $viewModel.ignoreConcealedContent)
                ForEach(viewModel.sortedIgnoredApps, id: \.bundleID) { app in
                    HStack {
                        Text(app.name)
                        Text(app.bundleID)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Remove") {
                            viewModel.removeIgnoredApp(app.bundleID)
                        }
                        .buttonStyle(.link)
                    }
                }
                HStack {
                    Button("Add App…") {
                        viewModel.addIgnoredAppFromPanel()
                    }
                    Button("Restore Defaults") {
                        viewModel.restoreDefaultIgnoredApps()
                    }
                }
            }

            Section("Accessibility") {
                HStack {
                    Label(
                        viewModel.hasAccessibility ? "Accessibility granted" : "Accessibility is needed for auto-paste and ⌥↩ typing",
                        systemImage: viewModel.hasAccessibility ? "checkmark.circle.fill" : "exclamationmark.triangle.fill"
                    )
                    .foregroundStyle(viewModel.hasAccessibility ? .green : .orange)
                    Spacer()
                    Button(viewModel.hasAccessibility ? "Recheck" : "Grant Access") {
                        if viewModel.hasAccessibility {
                            viewModel.refreshPermissions()
                        } else {
                            viewModel.requestAccessibility()
                        }
                    }
                }
            }

            Section {
                HStack {
                    Button("Clear All History Now…", role: .destructive) {
                        viewModel.clearAll()
                    }
                    Spacer()
                    Button("Reveal Data Folder") {
                        NSWorkspace.shared.open(BoltClipPaths.appSupportDirectory)
                    }
                    Button("About…") {
                        onOpenAbout()
                    }
                }
                Text("BoltClip \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev") · MIT License · DouwanTech")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 560, height: 620)
        .onAppear { viewModel.refreshPermissions() }
        .onDisappear { viewModel.stopRecordingHotKey() }
    }

    private func retentionRow(_ title: String, isOn: Binding<Bool>, period: Binding<RetentionPeriod>) -> some View {
        HStack {
            Toggle(title, isOn: isOn)
            Spacer()
            Picker("", selection: period) {
                ForEach(RetentionPeriod.allCases) { option in
                    Text(option.displayName).tag(option)
                }
            }
            .labelsHidden()
            .frame(width: 120)
            .disabled(!isOn.wrappedValue)
        }
    }
}
