import AppKit
import BoltClipCore
import Carbon.HIToolbox
import ServiceManagement
import SwiftUI

@MainActor
final class SettingsViewModel: ObservableObject {
    private let store: SettingsStore
    private let onHotKeyChanged: (HotKeyCombo) -> Void

    @Published var recordText: Bool
    @Published var recordImages: Bool
    @Published var recordFiles: Bool
    @Published var textRetention: RetentionPeriod
    @Published var imageRetention: RetentionPeriod
    @Published var filesRetention: RetentionPeriod
    @Published var autoPasteOnReturn: Bool
    @Published var moveToTopOnUse: Bool
    @Published var ignoreConcealedContent: Bool
    @Published var ignoreUniversalClipboard: Bool
    @Published var maxTextLength: Int
    @Published var ignoredBundleIDs: [String]
    @Published var viewerHotKey: HotKeyCombo
    @Published var launchAtLogin: Bool
    @Published var hasAccessibility: Bool
    @Published var isRecordingHotKey: Bool = false

    private var recordMonitor: Any?

    init(store: SettingsStore, onHotKeyChanged: @escaping (HotKeyCombo) -> Void) {
        self.store = store
        self.onHotKeyChanged = onHotKeyChanged
        let s = store.current
        self.recordText = s.recordText
        self.recordImages = s.recordImages
        self.recordFiles = s.recordFiles
        self.textRetention = s.textRetention
        self.imageRetention = s.imageRetention
        self.filesRetention = s.filesRetention
        self.autoPasteOnReturn = s.autoPasteOnReturn
        self.moveToTopOnUse = s.moveToTopOnUse
        self.ignoreConcealedContent = s.ignoreConcealedContent
        self.ignoreUniversalClipboard = s.ignoreUniversalClipboard
        self.maxTextLength = s.maxTextLength
        self.ignoredBundleIDs = s.ignoredBundleIDs
        self.viewerHotKey = s.viewerHotKey
        self.launchAtLogin = SMAppService.mainApp.status == .enabled
        self.hasAccessibility = PasteDispatcher.hasAccessibilityPermission(prompt: false)
    }

    func persist() {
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
            s.ignoreUniversalClipboard = ignoreUniversalClipboard
            s.maxTextLength = maxTextLength
            s.ignoredBundleIDs = ignoredBundleIDs
            s.viewerHotKey = viewerHotKey
        }
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            // Reflect actual system state if registration fails (e.g., unsigned debug run).
        }
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }

    func refreshPermissions() {
        hasAccessibility = PasteDispatcher.hasAccessibilityPermission(prompt: false)
    }

    func requestAccessibility() {
        _ = PasteDispatcher.hasAccessibilityPermission(prompt: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            self?.refreshPermissions()
        }
    }

    func toggleHotKeyRecording() {
        if isRecordingHotKey {
            stopRecordingHotKey()
            return
        }
        isRecordingHotKey = true
        recordMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            if event.keyCode == 53 {
                self.stopRecordingHotKey()
                return nil
            }
            let carbonMods = Self.carbonModifiers(from: event.modifierFlags)
            guard carbonMods != 0 else { return nil }
            let combo = HotKeyCombo(keyCode: UInt32(event.keyCode), carbonModifiers: carbonMods)
            self.viewerHotKey = combo
            self.persist()
            self.onHotKeyChanged(combo)
            self.stopRecordingHotKey()
            return nil
        }
    }

    func resetHotKey() {
        stopRecordingHotKey()
        viewerHotKey = .defaultViewer
        persist()
        onHotKeyChanged(.defaultViewer)
    }

    func stopRecordingHotKey() {
        isRecordingHotKey = false
        if let monitor = recordMonitor {
            NSEvent.removeMonitor(monitor)
            recordMonitor = nil
        }
    }

    func addIgnoredAppFromPanel() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK,
           let url = panel.url,
           let bundleID = Bundle(url: url)?.bundleIdentifier,
           !ignoredBundleIDs.contains(bundleID)
        {
            ignoredBundleIDs.append(bundleID)
            persist()
        }
    }

    func removeIgnoredApp(_ bundleID: String) {
        ignoredBundleIDs.removeAll { $0 == bundleID }
        persist()
    }

    private static func carbonModifiers(from flags: NSEvent.ModifierFlags) -> UInt32 {
        var mask: UInt32 = 0
        if flags.contains(.command) { mask |= UInt32(cmdKey) }
        if flags.contains(.option) { mask |= UInt32(optionKey) }
        if flags.contains(.shift) { mask |= UInt32(shiftKey) }
        if flags.contains(.control) { mask |= UInt32(controlKey) }
        return mask
    }
}

struct SettingsView: View {
    @ObservedObject var viewModel: SettingsViewModel
    var onOpenAbout: () -> Void = {}

    private let maxLengthChoices: [(String, Int)] = [
        ("100,000 chars", 100_000),
        ("500,000 chars", 500_000),
        ("2,000,000 chars", 2_000_000),
    ]

    var body: some View {
        Form {
            Section("History") {
                HStack {
                    Toggle("Keep Plain Text", isOn: $viewModel.recordText)
                    Spacer()
                    Picker("", selection: $viewModel.textRetention) {
                        ForEach(RetentionPeriod.allCases) { period in
                            Text(period.displayName).tag(period)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 120)
                    .disabled(!viewModel.recordText)
                }
                HStack {
                    Toggle("Keep Images (with offline OCR)", isOn: $viewModel.recordImages)
                    Spacer()
                    Picker("", selection: $viewModel.imageRetention) {
                        ForEach(RetentionPeriod.allCases) { period in
                            Text(period.displayName).tag(period)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 120)
                    .disabled(!viewModel.recordImages)
                }
                HStack {
                    Toggle("Keep File Lists", isOn: $viewModel.recordFiles)
                    Spacer()
                    Picker("", selection: $viewModel.filesRetention) {
                        ForEach(RetentionPeriod.allCases) { period in
                            Text(period.displayName).tag(period)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 120)
                    .disabled(!viewModel.recordFiles)
                }
                Picker("Maximum Text Length", selection: $viewModel.maxTextLength) {
                    ForEach(maxLengthChoices, id: \.1) { title, value in
                        Text(title).tag(value)
                    }
                }
            }

            Section("Shortcut & Behavior") {
                HStack {
                    Text("Viewer Hotkey")
                    Spacer()
                    Button(viewModel.isRecordingHotKey ? "Press shortcut… (Esc to cancel)" : viewModel.viewerHotKey.displayString) {
                        viewModel.toggleHotKeyRecording()
                    }
                    .buttonStyle(.bordered)
                    Button("Reset") {
                        viewModel.resetHotKey()
                    }
                    .buttonStyle(.borderless)
                }

                Toggle("Auto-paste on Return (↩)", isOn: $viewModel.autoPasteOnReturn)
                Toggle("Move item to top when used", isOn: $viewModel.moveToTopOnUse)
                Toggle("Ignore concealed / password-manager entries", isOn: $viewModel.ignoreConcealedContent)
                Toggle("Ignore Universal Clipboard from other Apple devices", isOn: $viewModel.ignoreUniversalClipboard)
                Toggle(
                    "Launch BoltClip at login",
                    isOn: Binding(
                        get: { viewModel.launchAtLogin },
                        set: { viewModel.setLaunchAtLogin($0) }
                    )
                )
            }

            Section("Accessibility") {
                HStack {
                    Label(
                        viewModel.hasAccessibility ? "Accessibility granted" : "Accessibility needed for auto-paste and ⌥↩ typing",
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

            Section("Ignored Apps") {
                ForEach(viewModel.ignoredBundleIDs, id: \.self) { bundleID in
                    HStack {
                        Text(bundleID)
                            .font(.system(.body, design: .monospaced))
                        Spacer()
                        Button(role: .destructive) {
                            viewModel.removeIgnoredApp(bundleID)
                        } label: {
                            Image(systemName: "minus.circle")
                        }
                        .buttonStyle(.plain)
                    }
                }
                Button("Add Application…") {
                    viewModel.addIgnoredAppFromPanel()
                }
            }

            Section("Storage & About") {
                HStack {
                    Text("BoltClip \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev") · MIT License · DouwanTech")
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("About…") {
                        onOpenAbout()
                    }
                    Button("Reveal Data Folder") {
                        NSWorkspace.shared.open(BoltClipPaths.appSupportDirectory)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 520, height: 560)
        .onChange(of: viewModel.recordText) { _, _ in viewModel.persist() }
        .onChange(of: viewModel.recordImages) { _, _ in viewModel.persist() }
        .onChange(of: viewModel.recordFiles) { _, _ in viewModel.persist() }
        .onChange(of: viewModel.textRetention) { _, _ in viewModel.persist() }
        .onChange(of: viewModel.imageRetention) { _, _ in viewModel.persist() }
        .onChange(of: viewModel.filesRetention) { _, _ in viewModel.persist() }
        .onChange(of: viewModel.autoPasteOnReturn) { _, _ in viewModel.persist() }
        .onChange(of: viewModel.moveToTopOnUse) { _, _ in viewModel.persist() }
        .onChange(of: viewModel.ignoreConcealedContent) { _, _ in viewModel.persist() }
        .onChange(of: viewModel.ignoreUniversalClipboard) { _, _ in viewModel.persist() }
        .onChange(of: viewModel.maxTextLength) { _, _ in viewModel.persist() }
        .onAppear { viewModel.refreshPermissions() }
        .onDisappear { viewModel.stopRecordingHotKey() }
    }
}
