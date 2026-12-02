import AppKit
import BoltClipCore
import Foundation

private final class FloatingViewerPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

private final class ClipRowCellView: NSTableCellView {
    let iconView = NSImageView()
    let titleLabel = NSTextField(labelWithString: "")
    let shortcutLabel = NSTextField(labelWithString: "")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.imageScaling = .scaleProportionallyDown

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.maximumNumberOfLines = 1
        titleLabel.font = .systemFont(ofSize: 13)

        shortcutLabel.translatesAutoresizingMaskIntoConstraints = false
        shortcutLabel.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        shortcutLabel.textColor = .secondaryLabelColor
        shortcutLabel.alignment = .right
        shortcutLabel.setContentHuggingPriority(.required, for: .horizontal)
        shortcutLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        addSubview(iconView)
        addSubview(titleLabel)
        addSubview(shortcutLabel)

        NSLayoutConstraint.activate([
            iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 16),
            iconView.heightAnchor.constraint(equalToConstant: 16),

            titleLabel.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 8),
            titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: shortcutLabel.leadingAnchor, constant: -8),

            shortcutLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            shortcutLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            shortcutLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 26),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }
}

@MainActor
public final class ViewerPanelController: NSObject, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate {
    private let database: HistoryDatabase
    private let imageVault: ImageVault
    private let settingsStore: SettingsStore
    private let onPaste: (ClipItem) -> Void
    private let onType: (ClipItem) -> Void
    private let onOpenSettings: () -> Void
    private let onDelete: (ClipItem) -> Void

    private let panel: FloatingViewerPanel
    private let searchField = NSTextField()
    private let tableView = NSTableView()
    private let scrollView = NSScrollView()
    private let previewTextView = NSTextView()
    private let previewTextScroll = NSScrollView()
    private let previewImageView = NSImageView()
    private let previewOCRLabel = NSTextField(wrappingLabelWithString: "")
    private let previewMetaLabel = NSTextField(labelWithString: "")
    private let hintLabel = NSTextField(labelWithString: "↩ Paste   ⌥↩ Type   ⌘1–9 Quick Paste   fn⌫ Delete   ⌘, Settings")

    private var items: [ClipItem] = []
    private var previousFrontApp: NSRunningApplication?
    private var keyMonitor: Any?

    private static let relativeDateFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateStyle = .medium
        df.timeStyle = .short
        return df
    }()

    public init(
        database: HistoryDatabase,
        imageVault: ImageVault,
        settingsStore: SettingsStore,
        onPaste: @escaping (ClipItem) -> Void,
        onType: @escaping (ClipItem) -> Void,
        onOpenSettings: @escaping () -> Void,
        onDelete: @escaping (ClipItem) -> Void
    ) {
        self.database = database
        self.imageVault = imageVault
        self.settingsStore = settingsStore
        self.onPaste = onPaste
        self.onType = onType
        self.onOpenSettings = onOpenSettings
        self.onDelete = onDelete

        self.panel = FloatingViewerPanel(
            contentRect: NSRect(x: 0, y: 0, width: 780, height: 470),
            styleMask: [.nonactivatingPanel, .titled, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        super.init()
        configurePanel()
        buildLayout()
    }

    public var isVisible: Bool { panel.isVisible }

    public func toggle() {
        if panel.isVisible {
            hide(restoreFocus: true)
        } else {
            show()
        }
    }

    public func show() {
        previousFrontApp = NSWorkspace.shared.frontmostApplication
        searchField.stringValue = ""
        reloadItems(selectingFirst: true)
        centerOnActiveScreen()
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(searchField)
        installKeyMonitor()
    }

    public func hide(restoreFocus: Bool) {
        removeKeyMonitor()
        panel.orderOut(nil)
        if restoreFocus, let prev = previousFrontApp, prev.bundleIdentifier != BoltClipPaths.bundleIdentifier {
            prev.activate(options: [])
        }
    }

    public func refreshIfVisible() {
        guard panel.isVisible else { return }
        let selectedID = selectedItem?.id
        reloadItems(selectingFirst: false)
        if let selectedID, let idx = items.firstIndex(where: { $0.id == selectedID }) {
            selectRow(idx)
        } else if !items.isEmpty {
            selectRow(0)
        } else {
            updatePreview()
        }
    }

    // MARK: - Window Setup

    private func configurePanel() {
        panel.delegate = self
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.standardWindowButton(.closeButton)?.isHidden = true
        panel.standardWindowButton(.miniaturizeButton)?.isHidden = true
        panel.standardWindowButton(.zoomButton)?.isHidden = true
        panel.isMovableByWindowBackground = true
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
    }

    private func buildLayout() {
        let visualEffect = NSVisualEffectView()
        visualEffect.material = .hudWindow
        visualEffect.blendingMode = .behindWindow
        visualEffect.state = .active
        visualEffect.wantsLayer = true
        visualEffect.layer?.cornerRadius = 14
        visualEffect.layer?.masksToBounds = true
        panel.contentView = visualEffect

        // Search bar
        let searchContainer = NSView()
        searchContainer.translatesAutoresizingMaskIntoConstraints = false

        let searchIcon = NSImageView()
        searchIcon.translatesAutoresizingMaskIntoConstraints = false
        searchIcon.image = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: "Search")
        searchIcon.contentTintColor = .secondaryLabelColor

        searchField.translatesAutoresizingMaskIntoConstraints = false
        searchField.placeholderString = "Search BoltClip history and image text..."
        searchField.isBordered = false
        searchField.drawsBackground = false
        searchField.focusRingType = .none
        searchField.font = .systemFont(ofSize: 17)
        searchField.delegate = self

        let topSeparator = NSBox()
        topSeparator.translatesAutoresizingMaskIntoConstraints = false
        topSeparator.boxType = .separator

        searchContainer.addSubview(searchIcon)
        searchContainer.addSubview(searchField)

        // Left table
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("ClipColumn"))
        column.resizingMask = .autoresizingMask
        tableView.addTableColumn(column)
        tableView.headerView = nil
        tableView.rowHeight = 32
        tableView.intercellSpacing = NSSize(width: 0, height: 2)
        tableView.backgroundColor = .clear
        tableView.selectionHighlightStyle = .regular
        tableView.dataSource = self
        tableView.delegate = self
        tableView.target = self
        tableView.doubleAction = #selector(handleDoubleClick)

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.documentView = tableView
        scrollView.hasVerticalScroller = true
        scrollView.drawsBackground = false

        let middleSeparator = NSBox()
        middleSeparator.translatesAutoresizingMaskIntoConstraints = false
        middleSeparator.boxType = .separator

        // Right preview pane
        let previewContainer = NSView()
        previewContainer.translatesAutoresizingMaskIntoConstraints = false

        previewTextView.isEditable = false
        previewTextView.isSelectable = true
        previewTextView.drawsBackground = false
        previewTextView.font = .monospacedSystemFont(ofSize: 12.5, weight: .regular)
        previewTextView.textContainerInset = NSSize(width: 10, height: 10)
        previewTextView.autoresizingMask = [.width]

        previewTextScroll.translatesAutoresizingMaskIntoConstraints = false
        previewTextScroll.documentView = previewTextView
        previewTextScroll.hasVerticalScroller = true
        previewTextScroll.drawsBackground = false

        previewImageView.translatesAutoresizingMaskIntoConstraints = false
        previewImageView.imageScaling = .scaleProportionallyDown
        previewImageView.isHidden = true

        previewOCRLabel.translatesAutoresizingMaskIntoConstraints = false
        previewOCRLabel.font = .systemFont(ofSize: 11.5)
        previewOCRLabel.textColor = .secondaryLabelColor
        previewOCRLabel.maximumNumberOfLines = 4
        previewOCRLabel.lineBreakMode = .byTruncatingTail
        previewOCRLabel.isHidden = true

        previewMetaLabel.translatesAutoresizingMaskIntoConstraints = false
        previewMetaLabel.font = .systemFont(ofSize: 11)
        previewMetaLabel.textColor = .secondaryLabelColor
        previewMetaLabel.lineBreakMode = .byTruncatingMiddle

        previewContainer.addSubview(previewTextScroll)
        previewContainer.addSubview(previewImageView)
        previewContainer.addSubview(previewOCRLabel)
        previewContainer.addSubview(previewMetaLabel)

        // Bottom hint bar
        let bottomSeparator = NSBox()
        bottomSeparator.translatesAutoresizingMaskIntoConstraints = false
        bottomSeparator.boxType = .separator

        hintLabel.translatesAutoresizingMaskIntoConstraints = false
        hintLabel.font = .systemFont(ofSize: 11)
        hintLabel.textColor = .secondaryLabelColor

        visualEffect.addSubview(searchContainer)
        visualEffect.addSubview(topSeparator)
        visualEffect.addSubview(scrollView)
        visualEffect.addSubview(middleSeparator)
        visualEffect.addSubview(previewContainer)
        visualEffect.addSubview(bottomSeparator)
        visualEffect.addSubview(hintLabel)

        NSLayoutConstraint.activate([
            searchContainer.topAnchor.constraint(equalTo: visualEffect.topAnchor, constant: 10),
            searchContainer.leadingAnchor.constraint(equalTo: visualEffect.leadingAnchor, constant: 14),
            searchContainer.trailingAnchor.constraint(equalTo: visualEffect.trailingAnchor, constant: -14),
            searchContainer.heightAnchor.constraint(equalToConstant: 36),

            searchIcon.leadingAnchor.constraint(equalTo: searchContainer.leadingAnchor, constant: 2),
            searchIcon.centerYAnchor.constraint(equalTo: searchContainer.centerYAnchor),
            searchIcon.widthAnchor.constraint(equalToConstant: 18),
            searchIcon.heightAnchor.constraint(equalToConstant: 18),

            searchField.leadingAnchor.constraint(equalTo: searchIcon.trailingAnchor, constant: 10),
            searchField.trailingAnchor.constraint(equalTo: searchContainer.trailingAnchor),
            searchField.centerYAnchor.constraint(equalTo: searchContainer.centerYAnchor),

            topSeparator.topAnchor.constraint(equalTo: searchContainer.bottomAnchor, constant: 8),
            topSeparator.leadingAnchor.constraint(equalTo: visualEffect.leadingAnchor),
            topSeparator.trailingAnchor.constraint(equalTo: visualEffect.trailingAnchor),

            scrollView.topAnchor.constraint(equalTo: topSeparator.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: visualEffect.leadingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomSeparator.topAnchor),
            scrollView.widthAnchor.constraint(equalToConstant: 350),

            middleSeparator.topAnchor.constraint(equalTo: topSeparator.bottomAnchor),
            middleSeparator.bottomAnchor.constraint(equalTo: bottomSeparator.topAnchor),
            middleSeparator.leadingAnchor.constraint(equalTo: scrollView.trailingAnchor),
            middleSeparator.widthAnchor.constraint(equalToConstant: 1),

            previewContainer.topAnchor.constraint(equalTo: topSeparator.bottomAnchor),
            previewContainer.leadingAnchor.constraint(equalTo: middleSeparator.trailingAnchor),
            previewContainer.trailingAnchor.constraint(equalTo: visualEffect.trailingAnchor),
            previewContainer.bottomAnchor.constraint(equalTo: bottomSeparator.topAnchor),

            previewTextScroll.topAnchor.constraint(equalTo: previewContainer.topAnchor, constant: 4),
            previewTextScroll.leadingAnchor.constraint(equalTo: previewContainer.leadingAnchor, constant: 4),
            previewTextScroll.trailingAnchor.constraint(equalTo: previewContainer.trailingAnchor, constant: -4),
            previewTextScroll.bottomAnchor.constraint(equalTo: previewMetaLabel.topAnchor, constant: -6),

            previewImageView.topAnchor.constraint(equalTo: previewContainer.topAnchor, constant: 14),
            previewImageView.leadingAnchor.constraint(equalTo: previewContainer.leadingAnchor, constant: 14),
            previewImageView.trailingAnchor.constraint(equalTo: previewContainer.trailingAnchor, constant: -14),
            previewImageView.bottomAnchor.constraint(equalTo: previewOCRLabel.topAnchor, constant: -10),

            previewOCRLabel.leadingAnchor.constraint(equalTo: previewContainer.leadingAnchor, constant: 14),
            previewOCRLabel.trailingAnchor.constraint(equalTo: previewContainer.trailingAnchor, constant: -14),
            previewOCRLabel.bottomAnchor.constraint(equalTo: previewMetaLabel.topAnchor, constant: -8),

            previewMetaLabel.leadingAnchor.constraint(equalTo: previewContainer.leadingAnchor, constant: 14),
            previewMetaLabel.trailingAnchor.constraint(equalTo: previewContainer.trailingAnchor, constant: -14),
            previewMetaLabel.bottomAnchor.constraint(equalTo: previewContainer.bottomAnchor, constant: -8),

            bottomSeparator.leadingAnchor.constraint(equalTo: visualEffect.leadingAnchor),
            bottomSeparator.trailingAnchor.constraint(equalTo: visualEffect.trailingAnchor),
            bottomSeparator.bottomAnchor.constraint(equalTo: hintLabel.topAnchor, constant: -7),

            hintLabel.leadingAnchor.constraint(equalTo: visualEffect.leadingAnchor, constant: 14),
            hintLabel.trailingAnchor.constraint(equalTo: visualEffect.trailingAnchor, constant: -14),
            hintLabel.bottomAnchor.constraint(equalTo: visualEffect.bottomAnchor, constant: -8),
        ])
    }

    private func centerOnActiveScreen() {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        guard let visible = screen?.visibleFrame else {
            panel.center()
            return
        }
        let size = panel.frame.size
        let x = visible.midX - size.width / 2
        let y = visible.minY + (visible.height - size.height) * 0.62
        panel.setFrameOrigin(NSPoint(x: round(x), y: round(y)))
    }

    // MARK: - Data & Selection

    private var selectedItem: ClipItem? {
        let row = tableView.selectedRow
        guard row >= 0, row < items.count else { return nil }
        return items[row]
    }

    private func reloadItems(selectingFirst: Bool) {
        items = (try? database.search(query: searchField.stringValue, limit: 250)) ?? []
        tableView.reloadData()
        if selectingFirst && !items.isEmpty {
            selectRow(0)
        } else if items.isEmpty {
            updatePreview()
        }
    }

    private func selectRow(_ row: Int) {
        guard !items.isEmpty else {
            updatePreview()
            return
        }
        let clamped = max(0, min(row, items.count - 1))
        tableView.selectRowIndexes(IndexSet(integer: clamped), byExtendingSelection: false)
        tableView.scrollRowToVisible(clamped)
        updatePreview()
    }

    private func updatePreview() {
        guard let item = selectedItem else {
            previewTextScroll.isHidden = false
            previewImageView.isHidden = true
            previewOCRLabel.isHidden = true
            previewTextView.string = items.isEmpty ? "No clipboard items match." : ""
            previewMetaLabel.stringValue = ""
            return
        }

        let dateStr = Self.relativeDateFormatter.string(from: item.lastUsedAt)
        previewMetaLabel.stringValue = "\(item.subtitleSummary) · \(dateStr)"

        switch item.kind {
        case .text:
            previewTextScroll.isHidden = false
            previewImageView.isHidden = true
            previewOCRLabel.isHidden = true
            previewTextView.string = item.textContent ?? ""
        case .files:
            previewTextScroll.isHidden = false
            previewImageView.isHidden = true
            previewOCRLabel.isHidden = true
            previewTextView.string = item.filePaths.joined(separator: "\n")
        case .image:
            previewTextScroll.isHidden = true
            previewImageView.isHidden = false
            previewImageView.image = item.imageFilename.flatMap { imageVault.loadNSImage(filename: $0) }
            if let ocr = item.ocrText?.trimmingCharacters(in: .whitespacesAndNewlines), !ocr.isEmpty {
                previewOCRLabel.stringValue = "OCR: " + ocr.replacingOccurrences(of: "\n", with: " ")
                previewOCRLabel.isHidden = false
            } else {
                previewOCRLabel.stringValue = ""
                previewOCRLabel.isHidden = true
            }
        }
    }

    // MARK: - Keyboard Monitoring

    private func installKeyMonitor() {
        removeKeyMonitor()
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.panel.isVisible else { return event }
            return self.handleKeyEvent(event) ? nil : event
        }
    }

    private func removeKeyMonitor() {
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
        }
    }

    private func handleKeyEvent(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])

        // Esc
        if event.keyCode == 53 {
            hide(restoreFocus: true)
            return true
        }

        // Cmd+, -> Settings
        if flags == .command && event.charactersIgnoringModifiers == "," {
            hide(restoreFocus: false)
            onOpenSettings()
            return true
        }

        // Cmd+1..9 -> quick paste visible items 1..9
        if flags == .command, let ch = event.charactersIgnoringModifiers, let digit = Int(ch), (1...9).contains(digit) {
            let idx = digit - 1
            if idx < items.count {
                let item = items[idx]
                hide(restoreFocus: true)
                onPaste(item)
            }
            return true
        }

        // Return / Option+Return
        if event.keyCode == 36 || event.keyCode == 76 {
            guard let item = selectedItem else { return true }
            if flags == .option {
                guard item.typeableText != nil else { return true }
                hide(restoreFocus: true)
                onType(item)
            } else if flags.isEmpty {
                hide(restoreFocus: true)
                onPaste(item)
            }
            return true
        }

        // Forward Delete (fn+Backspace, keyCode 117) or Cmd+Backspace (keyCode 51)
        if event.keyCode == 117 || (flags == .command && event.keyCode == 51) {
            if let item = selectedItem {
                let currentRow = tableView.selectedRow
                onDelete(item)
                reloadItems(selectingFirst: false)
                if !items.isEmpty {
                    selectRow(min(currentRow, items.count - 1))
                }
            }
            return true
        }

        // Arrow navigation
        switch event.keyCode {
        case 125: // Down
            selectRow(tableView.selectedRow + 1)
            return true
        case 126: // Up
            selectRow(tableView.selectedRow - 1)
            return true
        case 121: // Page Down
            selectRow(tableView.selectedRow + 10)
            return true
        case 116: // Page Up
            selectRow(tableView.selectedRow - 10)
            return true
        case 115: // Home
            selectRow(0)
            return true
        case 119: // End
            selectRow(items.count - 1)
            return true
        default:
            return false
        }
    }

    @objc private func handleDoubleClick() {
        guard let item = selectedItem else { return }
        hide(restoreFocus: true)
        onPaste(item)
    }

    // MARK: - NSTextFieldDelegate & NSWindowDelegate

    public func controlTextDidChange(_ obj: Notification) {
        reloadItems(selectingFirst: true)
    }

    public func windowDidResignKey(_ notification: Notification) {
        hide(restoreFocus: false)
    }

    // MARK: - NSTableViewDataSource & Delegate

    public func numberOfRows(in tableView: NSTableView) -> Int {
        items.count
    }

    public func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard row < items.count else { return nil }
        let item = items[row]
        let identifier = NSUserInterfaceItemIdentifier("ClipRowCell")
        let cell = (tableView.makeView(withIdentifier: identifier, owner: self) as? ClipRowCellView)
            ?? ClipRowCellView()
        cell.identifier = identifier

        let symbolName: String
        switch item.kind {
        case .text: symbolName = "doc.text"
        case .image: symbolName = "photo"
        case .files: symbolName = "doc"
        }
        cell.iconView.image = NSImage(systemSymbolName: symbolName, accessibilityDescription: item.kind.label)
        cell.iconView.contentTintColor = .secondaryLabelColor
        cell.titleLabel.stringValue = item.singleLineTitle
        cell.shortcutLabel.stringValue = row < 9 ? "⌘\(row + 1)" : ""
        return cell
    }

    public func tableViewSelectionDidChange(_ notification: Notification) {
        updatePreview()
    }
}
