import AppKit
import BoltClipCore
import Foundation

/// Takes keyboard focus without activating BoltClip, so the app the user was in stays frontmost and receives the paste.
private final class FloatingViewerPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// The list never takes keyboard focus: typing always goes to the search field.
private final class ClipTableView: NSTableView {
    override var acceptsFirstResponder: Bool { false }
}

/// Draws the selection in the accent colour even though BoltClip is never the active app.
private final class ClipRowView: NSTableRowView {
    override var isEmphasized: Bool {
        get { true }
        set {}
    }

    override func drawSelection(in dirtyRect: NSRect) {
        guard selectionHighlightStyle != .none else { return }
        NSColor.controlAccentColor.setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 6, dy: 1), xRadius: 6, yRadius: 6).fill()
    }
}

private final class ClipRowCellView: NSTableCellView {
    let iconView = NSImageView()
    let titleLabel = NSTextField(labelWithString: "")
    let shortcutLabel = NSTextField(labelWithString: "")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.imageScaling = .scaleProportionallyUpOrDown

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.maximumNumberOfLines = 1
        titleLabel.font = .systemFont(ofSize: 13)
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        textField = titleLabel

        shortcutLabel.translatesAutoresizingMaskIntoConstraints = false
        shortcutLabel.font = .systemFont(ofSize: 12, weight: .medium)
        shortcutLabel.alignment = .right
        shortcutLabel.setContentHuggingPriority(.required, for: .horizontal)
        shortcutLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        addSubview(iconView)
        addSubview(titleLabel)
        addSubview(shortcutLabel)

        NSLayoutConstraint.activate([
            iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 20),
            iconView.heightAnchor.constraint(equalToConstant: 20),

            titleLabel.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 8),
            titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: shortcutLabel.leadingAnchor, constant: -6),

            shortcutLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            shortcutLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            shortcutLabel.widthAnchor.constraint(equalToConstant: 30),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override var backgroundStyle: NSView.BackgroundStyle {
        didSet { updateShortcutColor() }
    }

    func updateShortcutColor() {
        shortcutLabel.textColor = backgroundStyle == .emphasized ? .white : .secondaryLabelColor
    }
}

@MainActor
final class ViewerPanelController: NSObject, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate {
    private static let panelSize = NSSize(width: 780, height: 480)
    private static let listPaneWidth: CGFloat = 330
    private static let rowHeight: CGFloat = 32
    private static let pageSize = 200
    private static let loadMoreThreshold = 30
    private static let previewTextLimit = 40_000

    private let database: HistoryDatabase
    private let imageVault: ImageVault
    private let onPaste: (ClipItem, NSRunningApplication?) -> Void
    private let onType: (ClipItem, NSRunningApplication?) -> Void
    private let onOpenSettings: () -> Void
    private let onDelete: (ClipItem) -> Void

    private let panel: FloatingViewerPanel
    private let searchField = NSTextField()
    private let tableView = ClipTableView()
    private let scrollView = NSScrollView()
    private let headerIcon = NSImageView()
    private let headerLabel = NSTextField(labelWithString: "")
    private var headerHeight: NSLayoutConstraint!
    private let previewTextView = NSTextView()
    private let previewTextScroll = NSScrollView()
    private let previewImageView = NSImageView()
    private let previewOCRLabel = NSTextField(wrappingLabelWithString: "")
    private let previewMetaLabel = NSTextField(labelWithString: "")
    private let hintLabel = NSTextField(labelWithString: "↩ Paste    ⌘1–9 Paste Row    ⌦ Delete    ⌘, Settings    Esc Close")

    private var items: [ClipItem] = []
    private var query = ""
    private var hasMore = false
    private var target: NSRunningApplication?
    private var keyMonitor: Any?
    private var previewedID: Int64?
    private var iconCache: [String: NSImage] = [:]
    /// Whether an entry can be typed out with the current layout; cleared each time the viewer opens.
    private var typeableCache: [Int64: Bool] = [:]
    private var layoutMap: KeyboardLayoutMap?
    private let thumbnailCache = NSCache<NSString, NSImage>()

    init(
        database: HistoryDatabase,
        imageVault: ImageVault,
        onPaste: @escaping (ClipItem, NSRunningApplication?) -> Void,
        onType: @escaping (ClipItem, NSRunningApplication?) -> Void,
        onOpenSettings: @escaping () -> Void,
        onDelete: @escaping (ClipItem) -> Void
    ) {
        self.database = database
        self.imageVault = imageVault
        self.onPaste = onPaste
        self.onType = onType
        self.onOpenSettings = onOpenSettings
        self.onDelete = onDelete

        self.panel = FloatingViewerPanel(
            contentRect: NSRect(origin: .zero, size: Self.panelSize),
            styleMask: [.nonactivatingPanel, .titled, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        super.init()
        thumbnailCache.countLimit = 40
        configurePanel()
        buildLayout()
        NotificationCenter.default.addObserver(
            self, selector: #selector(listDidScroll),
            name: NSView.boundsDidChangeNotification, object: scrollView.contentView
        )
    }

    var isVisible: Bool { panel.isVisible }

    func toggle() {
        if panel.isVisible {
            hide()
        } else {
            show()
        }
    }

    func show() {
        // The app that receives the paste. If BoltClip itself is in front (Settings open), keep the previous target.
        if let front = NSWorkspace.shared.frontmostApplication,
           front.processIdentifier != ProcessInfo.processInfo.processIdentifier
        {
            target = front
        }
        searchField.stringValue = ""
        query = ""
        typeableCache.removeAll()
        layoutMap = KeyboardLayoutMap.current()
        reload(selecting: 0)
        tableView.scrollRowToVisible(0)
        position()
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(searchField)
        installKeyMonitor()
    }

    func hide() {
        removeKeyMonitor()
        panel.orderOut(nil)
    }

    /// After any history change the list reloads and the same row position stays selected.
    func refreshIfVisible() {
        guard panel.isVisible else { return }
        reload(selecting: max(0, tableView.selectedRow))
    }

    // MARK: - Window setup

    private func configurePanel() {
        panel.delegate = self
        panel.appearance = nil
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.isFloatingPanel = true
        panel.becomesKeyOnlyIfNeeded = false
        panel.hidesOnDeactivate = false
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.standardWindowButton(.closeButton)?.isHidden = true
        panel.standardWindowButton(.miniaturizeButton)?.isHidden = true
        panel.standardWindowButton(.zoomButton)?.isHidden = true
        panel.isMovable = false
        panel.isMovableByWindowBackground = false
        panel.minSize = Self.panelSize
        panel.maxSize = Self.panelSize
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
    }

    private func buildLayout() {
        let rootView = NSVisualEffectView(frame: NSRect(origin: .zero, size: Self.panelSize))
        rootView.material = .windowBackground
        rootView.blendingMode = .withinWindow
        rootView.state = .active
        rootView.wantsLayer = true
        rootView.layer?.cornerRadius = 14
        rootView.layer?.masksToBounds = true
        panel.contentView = rootView

        let searchContainer = NSView()
        searchContainer.translatesAutoresizingMaskIntoConstraints = false

        let searchIcon = NSImageView()
        searchIcon.translatesAutoresizingMaskIntoConstraints = false
        searchIcon.image = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: "Search")
        searchIcon.contentTintColor = .secondaryLabelColor

        searchField.translatesAutoresizingMaskIntoConstraints = false
        searchField.placeholderString = "Search clipboard history and text in images"
        searchField.isBordered = false
        searchField.drawsBackground = false
        searchField.focusRingType = .none
        searchField.font = .systemFont(ofSize: 18, weight: .light)
        searchField.textColor = .labelColor
        searchField.usesSingleLineMode = true
        searchField.cell?.isScrollable = true
        searchField.cell?.wraps = false
        searchField.delegate = self

        let topSeparator = NSBox()
        topSeparator.translatesAutoresizingMaskIntoConstraints = false
        topSeparator.boxType = .separator

        searchContainer.addSubview(searchIcon)
        searchContainer.addSubview(searchField)

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("ClipColumn"))
        column.resizingMask = .autoresizingMask
        tableView.addTableColumn(column)
        tableView.headerView = nil
        tableView.rowHeight = Self.rowHeight
        tableView.intercellSpacing = NSSize(width: 0, height: 0)
        tableView.backgroundColor = .clear
        tableView.style = .plain
        tableView.selectionHighlightStyle = .regular
        tableView.allowsEmptySelection = false
        tableView.dataSource = self
        tableView.delegate = self
        tableView.target = self
        tableView.doubleAction = #selector(handleDoubleClick)

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.documentView = tableView
        scrollView.hasVerticalScroller = true
        scrollView.scrollerStyle = .overlay
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.contentView.postsBoundsChangedNotifications = true

        let middleSeparator = NSBox()
        middleSeparator.translatesAutoresizingMaskIntoConstraints = false
        middleSeparator.boxType = .separator

        let previewBox = NSBox()
        previewBox.translatesAutoresizingMaskIntoConstraints = false
        previewBox.boxType = .custom
        previewBox.borderWidth = 0
        previewBox.fillColor = .textBackgroundColor
        previewBox.contentViewMargins = .zero
        let previewContainer = previewBox.contentView ?? NSView()
        previewBox.contentView = previewContainer

        headerIcon.translatesAutoresizingMaskIntoConstraints = false
        headerIcon.imageScaling = .scaleProportionallyUpOrDown
        headerLabel.translatesAutoresizingMaskIntoConstraints = false
        headerLabel.font = .systemFont(ofSize: 12, weight: .medium)
        headerLabel.textColor = .labelColor
        headerLabel.lineBreakMode = .byTruncatingMiddle
        headerLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        previewTextView.isEditable = false
        previewTextView.isSelectable = false
        previewTextView.drawsBackground = false
        previewTextView.textColor = .labelColor
        previewTextView.font = .monospacedSystemFont(ofSize: 12.5, weight: .regular)
        previewTextView.textContainerInset = NSSize(width: 12, height: 10)
        previewTextView.autoresizingMask = [.width]

        previewTextScroll.translatesAutoresizingMaskIntoConstraints = false
        previewTextScroll.documentView = previewTextView
        previewTextScroll.hasVerticalScroller = true
        previewTextScroll.scrollerStyle = .overlay
        previewTextScroll.autohidesScrollers = true
        previewTextScroll.drawsBackground = false

        // Low priorities so large images never resize the panel.
        previewImageView.translatesAutoresizingMaskIntoConstraints = false
        previewImageView.imageScaling = .scaleProportionallyDown
        previewImageView.setContentHuggingPriority(.defaultLow, for: .horizontal)
        previewImageView.setContentHuggingPriority(.defaultLow, for: .vertical)
        previewImageView.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        previewImageView.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        previewImageView.isHidden = true

        previewOCRLabel.translatesAutoresizingMaskIntoConstraints = false
        previewOCRLabel.font = .systemFont(ofSize: 11.5)
        previewOCRLabel.textColor = .secondaryLabelColor
        previewOCRLabel.maximumNumberOfLines = 3
        previewOCRLabel.lineBreakMode = .byTruncatingTail
        previewOCRLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        previewOCRLabel.isHidden = true

        previewMetaLabel.translatesAutoresizingMaskIntoConstraints = false
        previewMetaLabel.font = .systemFont(ofSize: 11)
        previewMetaLabel.textColor = .secondaryLabelColor
        previewMetaLabel.alignment = .center
        previewMetaLabel.lineBreakMode = .byTruncatingMiddle
        previewMetaLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        for view in [headerIcon, headerLabel, previewTextScroll, previewImageView, previewOCRLabel, previewMetaLabel] as [NSView] {
            previewContainer.addSubview(view)
        }

        let bottomSeparator = NSBox()
        bottomSeparator.translatesAutoresizingMaskIntoConstraints = false
        bottomSeparator.boxType = .separator

        hintLabel.translatesAutoresizingMaskIntoConstraints = false
        hintLabel.font = .systemFont(ofSize: 11)
        hintLabel.textColor = .secondaryLabelColor
        hintLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        for view in [searchContainer, topSeparator, scrollView, middleSeparator, previewBox, bottomSeparator, hintLabel] as [NSView] {
            rootView.addSubview(view)
        }

        headerHeight = headerLabel.heightAnchor.constraint(equalToConstant: 0)

        NSLayoutConstraint.activate([
            rootView.widthAnchor.constraint(equalToConstant: Self.panelSize.width),
            rootView.heightAnchor.constraint(equalToConstant: Self.panelSize.height),

            searchContainer.topAnchor.constraint(equalTo: rootView.topAnchor, constant: 10),
            searchContainer.leadingAnchor.constraint(equalTo: rootView.leadingAnchor, constant: 14),
            searchContainer.trailingAnchor.constraint(equalTo: rootView.trailingAnchor, constant: -14),
            searchContainer.heightAnchor.constraint(equalToConstant: 36),

            searchIcon.leadingAnchor.constraint(equalTo: searchContainer.leadingAnchor, constant: 2),
            searchIcon.centerYAnchor.constraint(equalTo: searchContainer.centerYAnchor),
            searchIcon.widthAnchor.constraint(equalToConstant: 18),
            searchIcon.heightAnchor.constraint(equalToConstant: 18),

            searchField.leadingAnchor.constraint(equalTo: searchIcon.trailingAnchor, constant: 10),
            searchField.trailingAnchor.constraint(equalTo: searchContainer.trailingAnchor),
            searchField.centerYAnchor.constraint(equalTo: searchContainer.centerYAnchor),

            topSeparator.topAnchor.constraint(equalTo: searchContainer.bottomAnchor, constant: 8),
            topSeparator.leadingAnchor.constraint(equalTo: rootView.leadingAnchor),
            topSeparator.trailingAnchor.constraint(equalTo: rootView.trailingAnchor),

            scrollView.topAnchor.constraint(equalTo: topSeparator.bottomAnchor, constant: 4),
            scrollView.leadingAnchor.constraint(equalTo: rootView.leadingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomSeparator.topAnchor, constant: -4),
            scrollView.widthAnchor.constraint(equalToConstant: Self.listPaneWidth),

            middleSeparator.topAnchor.constraint(equalTo: topSeparator.bottomAnchor),
            middleSeparator.bottomAnchor.constraint(equalTo: bottomSeparator.topAnchor),
            middleSeparator.leadingAnchor.constraint(equalTo: scrollView.trailingAnchor),
            middleSeparator.widthAnchor.constraint(equalToConstant: 1),

            previewBox.topAnchor.constraint(equalTo: topSeparator.bottomAnchor),
            previewBox.leadingAnchor.constraint(equalTo: middleSeparator.trailingAnchor),
            previewBox.trailingAnchor.constraint(equalTo: rootView.trailingAnchor),
            previewBox.bottomAnchor.constraint(equalTo: bottomSeparator.topAnchor),

            headerLabel.topAnchor.constraint(equalTo: previewContainer.topAnchor, constant: 10),
            headerLabel.leadingAnchor.constraint(equalTo: headerIcon.trailingAnchor, constant: 6),
            headerLabel.trailingAnchor.constraint(equalTo: previewContainer.trailingAnchor, constant: -14),
            headerHeight,
            headerIcon.leadingAnchor.constraint(equalTo: previewContainer.leadingAnchor, constant: 14),
            headerIcon.centerYAnchor.constraint(equalTo: headerLabel.centerYAnchor),
            headerIcon.widthAnchor.constraint(equalToConstant: 18),
            headerIcon.heightAnchor.constraint(equalTo: headerLabel.heightAnchor),

            previewTextScroll.topAnchor.constraint(equalTo: headerLabel.bottomAnchor, constant: 0),
            previewTextScroll.leadingAnchor.constraint(equalTo: previewContainer.leadingAnchor, constant: 4),
            previewTextScroll.trailingAnchor.constraint(equalTo: previewContainer.trailingAnchor, constant: -4),
            previewTextScroll.bottomAnchor.constraint(equalTo: previewMetaLabel.topAnchor, constant: -6),

            previewImageView.topAnchor.constraint(equalTo: headerLabel.bottomAnchor, constant: 12),
            previewImageView.leadingAnchor.constraint(equalTo: previewContainer.leadingAnchor, constant: 16),
            previewImageView.trailingAnchor.constraint(equalTo: previewContainer.trailingAnchor, constant: -16),
            previewImageView.bottomAnchor.constraint(equalTo: previewOCRLabel.topAnchor, constant: -10),

            previewOCRLabel.leadingAnchor.constraint(equalTo: previewContainer.leadingAnchor, constant: 14),
            previewOCRLabel.trailingAnchor.constraint(equalTo: previewContainer.trailingAnchor, constant: -14),
            previewOCRLabel.bottomAnchor.constraint(equalTo: previewMetaLabel.topAnchor, constant: -8),

            previewMetaLabel.leadingAnchor.constraint(equalTo: previewContainer.leadingAnchor, constant: 14),
            previewMetaLabel.trailingAnchor.constraint(equalTo: previewContainer.trailingAnchor, constant: -14),
            previewMetaLabel.bottomAnchor.constraint(equalTo: previewContainer.bottomAnchor, constant: -8),

            bottomSeparator.leadingAnchor.constraint(equalTo: rootView.leadingAnchor),
            bottomSeparator.trailingAnchor.constraint(equalTo: rootView.trailingAnchor),
            bottomSeparator.bottomAnchor.constraint(equalTo: hintLabel.topAnchor, constant: -7),

            hintLabel.leadingAnchor.constraint(equalTo: rootView.leadingAnchor, constant: 14),
            hintLabel.trailingAnchor.constraint(equalTo: rootView.trailingAnchor, constant: -14),
            hintLabel.bottomAnchor.constraint(equalTo: rootView.bottomAnchor, constant: -8),
        ])
    }

    /// Centred horizontally on the screen with the pointer, top edge 22% below the top of its visible frame.
    private func position() {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        let size = Self.panelSize
        guard let visible = screen?.visibleFrame else {
            panel.setContentSize(size)
            panel.center()
            return
        }
        let x = visible.midX - size.width / 2
        let top = visible.maxY - visible.height * 0.22
        let y = max(visible.minY, top - size.height)
        panel.setFrame(NSRect(origin: NSPoint(x: round(x), y: round(y)), size: size), display: true)
    }

    // MARK: - Data, paging and selection

    private var selectedItem: ClipItem? {
        let row = tableView.selectedRow
        guard row >= 0, row < items.count else { return nil }
        return items[row]
    }

    func reload(selecting index: Int) {
        let limit = max(Self.pageSize, index + 1)
        items = (try? database.search(query: query, limit: limit, offset: 0)) ?? []
        hasMore = items.count == limit
        tableView.reloadData()
        if items.isEmpty {
            updatePreview()
        } else {
            selectRow(min(index, items.count - 1))
        }
    }

    private func loadMoreIfNeeded() {
        guard hasMore else { return }
        let visible = tableView.rows(in: tableView.visibleRect)
        let lastVisible = max(visible.location + visible.length - 1, tableView.selectedRow)
        guard lastVisible >= items.count - Self.loadMoreThreshold else { return }
        let next = (try? database.search(query: query, limit: Self.pageSize, offset: items.count)) ?? []
        hasMore = next.count == Self.pageSize
        guard !next.isEmpty else { return }
        let start = items.count
        items.append(contentsOf: next)
        tableView.insertRows(at: IndexSet(integersIn: start..<items.count), withAnimation: [])
    }

    private func selectRow(_ row: Int) {
        guard !items.isEmpty else {
            updatePreview()
            return
        }
        let clamped = max(0, min(row, items.count - 1))
        let changed = tableView.selectedRow != clamped
        tableView.selectRowIndexes(IndexSet(integer: clamped), byExtendingSelection: false)
        tableView.scrollRowToVisible(clamped)
        // A changed selection is handled by tableViewSelectionDidChange; refresh here only when it stayed put
        // (the data under it may have changed).
        if !changed {
            updatePreview()
            refreshShortcutLabels()
            loadMoreIfNeeded()
        }
    }

    private var rowsPerPage: Int {
        max(1, Int(scrollView.contentView.bounds.height / Self.rowHeight))
    }

    /// Row index shown as ⌘1: the row under the point half a row below the top of the visible area.
    private var firstScreenRow: Int {
        let visible = scrollView.contentView.bounds
        let row = tableView.row(at: NSPoint(x: 1, y: visible.minY + Self.rowHeight / 2))
        return max(0, row)
    }

    private func shortcutText(forRow row: Int) -> String {
        if row == tableView.selectedRow { return "↩" }
        let position = row - firstScreenRow
        return (0..<9).contains(position) ? "⌘\(position + 1)" : ""
    }

    private func refreshShortcutLabels() {
        tableView.enumerateAvailableRowViews { rowView, row in
            if let cell = rowView.view(atColumn: 0) as? ClipRowCellView {
                cell.shortcutLabel.stringValue = self.shortcutText(forRow: row)
                cell.updateShortcutColor()
            }
        }
    }

    @objc private func listDidScroll(_ note: Notification) {
        refreshShortcutLabels()
        loadMoreIfNeeded()
    }

    // MARK: - Preview

    private func updatePreview() {
        guard let item = selectedItem else {
            previewedID = nil
            setHeader(icon: nil, text: nil)
            previewTextScroll.isHidden = true
            previewImageView.isHidden = true
            previewImageView.image = nil
            previewOCRLabel.isHidden = true
            previewMetaLabel.stringValue = ""
            return
        }
        previewedID = item.id

        var meta = CopiedTimeFormatter.string(for: item.lastUsedAt)
        if let app = item.sourceAppName, !app.isEmpty {
            meta = "\(app)  ·  \(meta)"
        }
        if isTypeable(item) {
            meta += "  ·  ⌥↩ Type out"
        }
        previewMetaLabel.stringValue = meta

        switch item.kind {
        case .text:
            setHeader(icon: nil, text: nil)
            showText(String((item.textContent ?? "").prefix(Self.previewTextLimit)))

        case .files where item.filePaths.count == 1:
            let path = item.filePaths[0]
            let icon = NSWorkspace.shared.icon(forFile: path)
            setHeader(icon: icon, text: (path as NSString).abbreviatingWithTildeInPath)
            let large = icon.copy() as? NSImage ?? icon
            large.size = NSSize(width: 128, height: 128)
            showImage(large, ocr: nil)
            loadThumbnail(for: item.id, url: URL(fileURLWithPath: path), cacheKey: "file:" + path)

        case .files:
            let first = item.filePaths.first ?? ""
            setHeader(icon: NSWorkspace.shared.icon(forFile: first), text: "\(item.filePaths.count) files")
            showText(item.filePaths.map { ($0 as NSString).abbreviatingWithTildeInPath }.joined(separator: "\n"))

        case .image:
            setHeader(icon: nil, text: nil)
            let ocr = item.ocrText?.trimmingCharacters(in: .whitespacesAndNewlines)
            showImage(nil, ocr: (ocr?.isEmpty == false) ? ocr : nil)
            if let filename = item.imageFilename {
                loadThumbnail(for: item.id, url: imageVault.fileURL(for: filename), cacheKey: filename)
            }
        }
    }

    private func isTypeable(_ item: ClipItem) -> Bool {
        if let cached = typeableCache[item.id] { return cached }
        let result = item.typeableText.map { layoutMap?.canType($0) ?? false } ?? false
        typeableCache[item.id] = result
        return result
    }

    private func setHeader(icon: NSImage?, text: String?) {
        let visible = text != nil
        headerIcon.image = icon
        headerLabel.stringValue = text ?? ""
        headerIcon.isHidden = !visible
        headerLabel.isHidden = !visible
        headerHeight.constant = visible ? 18 : 0
    }

    private func showText(_ text: String) {
        previewImageView.isHidden = true
        previewImageView.image = nil
        previewOCRLabel.isHidden = true
        previewTextScroll.isHidden = false
        previewTextView.string = text
        previewTextView.scroll(.zero)
    }

    private func showImage(_ image: NSImage?, ocr: String?) {
        previewTextScroll.isHidden = true
        previewImageView.isHidden = false
        previewImageView.image = image
        if let ocr {
            previewOCRLabel.stringValue = "Text in image: " + ocr.replacingOccurrences(of: "\n", with: " ")
            previewOCRLabel.isHidden = false
        } else {
            previewOCRLabel.stringValue = ""
            previewOCRLabel.isHidden = true
        }
    }

    /// Thumbnails load off the main thread; a late result never lands on another entry.
    private func loadThumbnail(for id: Int64, url: URL, cacheKey: String) {
        if let cached = thumbnailCache.object(forKey: cacheKey as NSString) {
            previewImageView.image = cached
            return
        }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let cgImage = ImageVault.thumbnail(at: url) else { return }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    let scale = self.panel.backingScaleFactor
                    let image = NSImage(
                        cgImage: cgImage,
                        size: NSSize(width: CGFloat(cgImage.width) / scale, height: CGFloat(cgImage.height) / scale)
                    )
                    self.thumbnailCache.setObject(image, forKey: cacheKey as NSString)
                    if self.previewedID == id {
                        self.previewImageView.image = image
                    }
                }
            }
        }
    }

    private func icon(for item: ClipItem) -> NSImage {
        if let path = item.sourceAppPath, !path.isEmpty, FileManager.default.fileExists(atPath: path) {
            return cachedIcon("path:" + path) { NSWorkspace.shared.icon(forFile: path) }
        }
        if let bundleID = item.sourceAppBundleID, !bundleID.isEmpty,
           let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
        {
            return cachedIcon("bundle:" + bundleID) { NSWorkspace.shared.icon(forFile: url.path) }
        }
        let symbol: String
        switch item.kind {
        case .text: symbol = "doc.text"
        case .image: symbol = "photo"
        case .files: symbol = "doc"
        }
        return cachedIcon("kind:" + symbol) {
            NSImage(systemSymbolName: symbol, accessibilityDescription: item.kind.label) ?? NSImage()
        }
    }

    private func cachedIcon(_ key: String, make: () -> NSImage) -> NSImage {
        if let icon = iconCache[key] { return icon }
        let icon = make()
        iconCache[key] = icon
        return icon
    }

    // MARK: - Actions

    private func paste(row: Int) {
        guard row >= 0, row < items.count else { return }
        onPaste(items[row], target)
    }

    private func typeOutSelected() {
        guard let item = selectedItem else { return }
        onType(item, target)
    }

    private func deleteSelected() {
        guard let item = selectedItem else { return }
        let row = tableView.selectedRow
        onDelete(item)
        reload(selecting: row)
    }

    @objc private func handleDoubleClick() {
        let row = tableView.clickedRow
        guard row >= 0 else { return }
        paste(row: row)
    }

    // MARK: - Keyboard

    /// Viewer actions hook the standard text-editing commands, so an input method keeps every key it is using
    /// (Return and arrows while composing Pinyin) and everything else edits the query.
    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if textView.hasMarkedText() { return false }
        switch selector {
        case #selector(NSResponder.moveUp(_:)):
            selectRow(tableView.selectedRow - 1)
        case #selector(NSResponder.moveDown(_:)):
            selectRow(tableView.selectedRow + 1)
        case #selector(NSResponder.pageUp(_:)), #selector(NSResponder.scrollPageUp(_:)):
            selectRow(tableView.selectedRow - rowsPerPage)
        case #selector(NSResponder.pageDown(_:)), #selector(NSResponder.scrollPageDown(_:)):
            selectRow(tableView.selectedRow + rowsPerPage)
        case #selector(NSResponder.moveToBeginningOfDocument(_:)), #selector(NSResponder.scrollToBeginningOfDocument(_:)):
            selectRow(0)
        case #selector(NSResponder.moveToEndOfDocument(_:)), #selector(NSResponder.scrollToEndOfDocument(_:)):
            selectRow(items.count - 1)
        case #selector(NSResponder.insertNewline(_:)):
            paste(row: tableView.selectedRow)
        case #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)):
            typeOutSelected()
        case #selector(NSResponder.cancelOperation(_:)):
            hide()
        case #selector(NSResponder.deleteForward(_:)):
            deleteSelected()
        default:
            return false
        }
        return true
    }

    private func installKeyMonitor() {
        removeKeyMonitor()
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.panel.isKeyWindow else { return event }
            return self.handleCommandKey(event) ? nil : event
        }
    }

    private func removeKeyMonitor() {
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
        }
    }

    private static let digitKeyCodes: [UInt16: Int] = [18: 1, 19: 2, 20: 3, 21: 4, 23: 5, 22: 6, 26: 7, 28: 8, 25: 9]

    /// Exactly-⌘ shortcuts. The key is read from the characters typed *with* ⌘ held: Pinyin reports a full-width
    /// comma for the comma key otherwise.
    private func handleCommandKey(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        guard flags == .command else { return false }
        if let editor = searchField.currentEditor() as? NSTextView, editor.hasMarkedText() { return false }
        let chars = event.characters?.lowercased() ?? ""

        if let digit = Int(chars) ?? Self.digitKeyCodes[event.keyCode], (1...9).contains(digit) {
            paste(row: firstScreenRow + digit - 1)
            return true
        }
        switch chars {
        case ",":
            hide()
            onOpenSettings()
        case ".":
            hide()
        case "a":
            NSApp.sendAction(#selector(NSText.selectAll(_:)), to: nil, from: self)
        case "c":
            NSApp.sendAction(#selector(NSText.copy(_:)), to: nil, from: self)
        case "x":
            NSApp.sendAction(#selector(NSText.cut(_:)), to: nil, from: self)
        case "v":
            NSApp.sendAction(#selector(NSText.paste(_:)), to: nil, from: self)
        case "z":
            NSApp.sendAction(Selector(("undo:")), to: nil, from: self)
        default:
            return false
        }
        return true
    }

    // MARK: - NSTextFieldDelegate & NSWindowDelegate

    func controlTextDidChange(_ obj: Notification) {
        // Ignore uncommitted input-method text (Pinyin being composed); search once it is committed.
        if let editor = searchField.currentEditor() as? NSTextView, editor.hasMarkedText() { return }
        let newQuery = searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard newQuery != query else { return }
        query = newQuery
        reload(selecting: 0)
        tableView.scrollRowToVisible(0)
    }

    func windowDidResignKey(_ notification: Notification) {
        hide()
    }

    // MARK: - NSTableViewDataSource & Delegate

    func numberOfRows(in tableView: NSTableView) -> Int {
        items.count
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        ClipRowView()
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard row < items.count else { return nil }
        let item = items[row]
        let identifier = NSUserInterfaceItemIdentifier("ClipRowCell")
        let cell = (tableView.makeView(withIdentifier: identifier, owner: self) as? ClipRowCellView) ?? ClipRowCellView()
        cell.identifier = identifier
        let image = icon(for: item)
        cell.iconView.image = image
        cell.iconView.contentTintColor = image.isTemplate ? .secondaryLabelColor : nil
        cell.titleLabel.stringValue = item.listTitle
        cell.shortcutLabel.stringValue = shortcutText(forRow: row)
        cell.updateShortcutColor()
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        updatePreview()
        refreshShortcutLabels()
        loadMoreIfNeeded()
    }
}
