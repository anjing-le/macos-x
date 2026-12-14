import MacOSXCore
import AppKit

enum Tool: String, CaseIterable, Hashable {
    case capture
    case windowSwitcher
    case kaomoji
    case windowLayout
    case systemStatus
    case menuBarShelf
    case nearbyTransfer
    case fileActions

    var title: String {
        switch self {
        case .capture: return AppLanguage.text("截图录屏")
        case .windowSwitcher: return AppLanguage.text("窗口切换")
        case .kaomoji: return AppLanguage.text("提示词库")
        case .windowLayout:return AppLanguage.text("窗口布局")
        case .menuBarShelf:return AppLanguage.text("菜单栏收纳")
        case .systemStatus:return AppLanguage.text("电脑状态")
        case .fileActions:return AppLanguage.text("文件操作")
        case .nearbyTransfer:return AppLanguage.text("附近互传")
        }
    }

    var symbol: String {
        switch self {
        case .capture: return "camera.viewfinder"
        case .windowSwitcher: return "macwindow.on.rectangle"
        case .kaomoji: return "text.bubble"
        case .windowLayout:return "rectangle.split.2x1"
        case .menuBarShelf:return "menubar.rectangle"
        case .systemStatus:return "chart.xyaxis.line"
        case .fileActions:return "doc.badge.arrow.up"
        case .nearbyTransfer:return "folder.badge.person.crop"
        }
    }
}

/// Every bundled feature is visible. Migrate former membership into enablement
/// once, preserving the effective opt-in boundary and existing home order.
@MainActor
final class BuiltinTools {
    let tools: [Tool]
    init(defaults: UserDefaults = .standard) {
        let old = (defaults.stringArray(forKey: "addedTools") ?? []).compactMap(Tool.init(rawValue:))
        if !defaults.bool(forKey: "builtinToolsMigrated") {
            for tool in Tool.allCases {
                let key = "enabled.\(tool.rawValue)"
                let enabled = old.contains(tool) && (defaults.object(forKey: key) as? Bool ?? true)
                defaults.set(enabled, forKey: key)
            }
            defaults.set(true, forKey: "builtinToolsMigrated")
        }
        let saved = (defaults.stringArray(forKey: "homeToolOrder") ?? old.map(\.rawValue))
            .compactMap(Tool.init(rawValue:))
        var seen = Set<Tool>()
        tools = (saved + Tool.allCases).filter { seen.insert($0).inserted }
        defaults.set(tools.map(\.rawValue), forKey: "homeToolOrder")
        // Leave legacy preferences and module data intact; membership is no longer consulted.
    }
}

@MainActor
private final class CardGrid: NSView {
    override var isFlipped: Bool { true }
    private var cards: [ToolCard] = []

    func setCards(_ cards: [ToolCard]) {
        self.cards.forEach { $0.removeFromSuperview() }
        self.cards = cards
        cards.forEach { addSubview($0) }
    }

    func arrange(width: CGFloat, minimumHeight: CGFloat) {
        let inset: CGFloat = width < 420 ? 24 : 36
        let gap: CGFloat = 16
        let cardWidth = min(200, max(100, width - inset * 2))
        let cardHeight = cardWidth * 236 / 256
        let columns = max(1, Int((width - inset * 2 + gap) / (cardWidth + gap)))
        let rows = (cards.count + columns - 1) / columns
        let contentHeight = inset * 2 + CGFloat(rows) * (cardHeight + gap) - (rows > 0 ? gap : 0)
        frame = NSRect(x: 0, y: 0, width: width, height: max(minimumHeight, contentHeight))
        for (index, card) in cards.enumerated() {
            card.frame = NSRect(
                x: inset + CGFloat(index % columns) * (cardWidth + gap),
                y: inset + CGFloat(index / columns) * (cardHeight + gap),
                width: cardWidth, height: cardHeight
            )
        }
    }
}

@MainActor
private final class ToolboxContent: NSView {
    let grid = CardGrid()
    let header = SketchWindowHeader(frame: .zero)
    private let scroll = NSScrollView()
    private let detail = NSStackView()
    private lazy var detailWidth = detail.widthAnchor.constraint(equalToConstant:480)
    private let detailDocument = DetailDocument()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        addSubview(header); header.translatesAutoresizingMaskIntoConstraints = false
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = grid
        scroll.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scroll)
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            header.topAnchor.constraint(equalTo: topAnchor),
            header.leadingAnchor.constraint(equalTo: leadingAnchor),
            header.trailingAnchor.constraint(equalTo: trailingAnchor),
            header.heightAnchor.constraint(equalToConstant: 56),
            scroll.topAnchor.constraint(equalTo: header.bottomAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
        // This root stack is sized by layout(), not by an autoresizing-mask
        // constraint that pins its initial empty frame to zero.
        detail.translatesAutoresizingMaskIntoConstraints = false
        detailWidth.isActive = true
        detail.orientation = .vertical
        detail.alignment = .leading
        detail.spacing = 12
        detailDocument.addSubview(detail)
        updateBackground()
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateBackground()
    }

    private func updateBackground() {
        layer?.backgroundColor = SketchPalette.paper.cgColor
    }

    func showCards(_ cards: [ToolCard]) {
        clearDetail()
        scroll.documentView = grid
        grid.setCards(cards)
        scroll.contentView.scroll(to: .zero)
        needsLayout = true
        layoutSubtreeIfNeeded()
        window?.recalculateKeyViewLoop()
    }

    // Keep the original source controls visible on Catalina. Avoid building
    // radio overlays or measuring nested illustrated boards on this path.
    func showNativeSettings(_ tool: Tool, header: NSView, settings: NSView,
                            picker: (ShortcutAction) -> NSView) {
        var rows = [header]
        switch tool {
        case .capture:
            rows += [ShortcutAction.capture, .pin, .togglePins, .shelf].map(picker)
            rows.append(NSTextField(labelWithString: AppLanguage.text("录屏需要 macOS 13 或更高版本。")))
        case .windowSwitcher:
            rows.append(NSTextField(labelWithString: "⌘ Tab"))
        case .kaomoji:
            rows.append(picker(.wheel))
        case .windowLayout:
            rows += [ShortcutAction.layoutLeft, .layoutRight, .layoutUp, .layoutDown].map(picker)
        default: break
        }
        rows.append(settings)
        showDetail(rows)
    }

    func showDetail(_ views: [NSView]) {
        grid.setCards([])
        clearDetail()
        scroll.documentView = detailDocument
        views.forEach { view in
            detail.addArrangedSubview(view)
            // Every page follows the same available width. A class allow-list
            // left newer dashboards at their intrinsic desktop width on resize.
            view.widthAnchor.constraint(equalTo: detail.widthAnchor).isActive = true
        }
        scroll.contentView.scroll(to: .zero)
        needsLayout = true
        layoutSubtreeIfNeeded()
        window?.recalculateKeyViewLoop()
    }

    private func clearDetail() {
        detail.arrangedSubviews.forEach {
            detail.removeArrangedSubview($0)
            $0.removeFromSuperview()
        }
    }

    override func layout() {
        super.layout()
        let width = scroll.contentView.bounds.width
        let height = scroll.contentView.bounds.height
        if scroll.documentView === grid {
            grid.arrange(width: width, minimumHeight: height)
        } else {
            let inset: CGFloat = 24
            let contentWidth = max(220, width - inset * 2)
            detailWidth.constant = contentWidth
            detail.frame = NSRect(x: inset, y: inset, width: contentWidth, height: max(0, detail.fittingSize.height))
            detail.layoutSubtreeIfNeeded()
            let contentHeight = max(0, detail.fittingSize.height)
            detail.frame.size.height = contentHeight
            detailDocument.frame = NSRect(x: 0, y: 0, width: width, height: max(height, contentHeight + inset * 2))
        }
    }
}

@MainActor
private final class DetailDocument: SketchSurface {
    override var isFlipped: Bool { true }
    override init(frame: NSRect) { super.init(frame: frame); edge = nil; radius = 0 }
    required init?(coder: NSCoder) { nil }
}

@MainActor
final class ToolboxWindowController: NSWindowController {
    private enum Page {
        case home, settings(Tool)
    }

    func setUpdateStatus(_ status: UpdateStatus) { content.header.setUpdateStatus(status) }

    private let builtins = BuiltinTools()
    private let content = ToolboxContent(frame: NSRect(x: 0, y: 0, width: 960, height: 640))
    private var page: Page = .home
    private let onCheckUpdates: () -> Void
    private let canCheckUpdates: () -> Bool
    private let modules: ModuleCoordinator
    private var settingsHeader: ModuleSettingsHeader?
    private var homeCards:[Tool:ToolCard]=[:]

    init(modules: ModuleCoordinator, onCheckUpdates: @escaping () -> Void, canCheckUpdates: @escaping () -> Bool) {
        self.modules = modules
        self.onCheckUpdates = onCheckUpdates
        self.canCheckUpdates = canCheckUpdates
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 960, height: 640),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false
        )
        window.title = "macos-x"
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.appearance = NSAppearance(named: .aqua)
        window.backgroundColor = SketchPalette.paper
        for kind in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] { window.standardWindowButton(kind)?.isHidden = true }
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 360, height: 320)
        window.contentView = content
        if #available(macOS 11, *) { window.toolbarStyle = .unifiedCompact }
        window.center()
        super.init(window: window)
        content.header.onBack = { [weak self] in self?.goBack() }
        content.header.onUpdate = { [weak self] in self?.checkUpdates() }
        modules.onStateChanged = { [weak self] tool in
            guard let self else { return }
            self.homeCards[tool]?.updateEnabled(self.modules.isEnabled(tool))
            if case let .settings(current)=self.page,current == tool {
                self.settingsHeader?.refresh(); self.content.needsLayout=true
            }
        }
        modules.onScreenCapturePermissionNeeded = { [weak self] in
            guard let self, self.builtins.tools.contains(.capture) else { return }
            self.showSettings(.capture)
            self.present()
        }
        modules.refreshPermissions()
        showHome()
    }

    required init?(coder: NSCoder) { nil }

    func present() {
        modules.dismissMenuBarDrawer()
        NSApp.unhide(nil)
        NSApp.activate(ignoringOtherApps: true)
        window?.deminiaturize(nil)
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        modules.refreshSystemStatusDisplay()
    }

    private func navigate(_ page: Page, title: String) {
        if case .home=page {} else { homeCards.removeAll() }
        content.header.accessory = nil
        self.page = page
        window?.title = title
        content.header.title = title
        if case .home = page { content.header.back.isHidden = true }
        else { content.header.back.isHidden = false }

    }

    private func showHome() {
        settingsHeader = nil
        navigate(.home, title: "macos-x")
        homeCards.removeAll()
        let cards = builtins.tools.map { tool in
            let card=ToolCard(title:tool.title,symbol:tool.symbol) { [weak self] in
                guard let self else { return }
                if tool == .nearbyTransfer, self.modules.isEnabled(tool) { self.modules.showNearbyDrawer() }
                else { self.showSettings(tool) }
            }
            card.configureEnabled(modules.isEnabled(tool)) { [weak self] enabled in self?.modules.setEnabled(enabled,tool:tool) }
            homeCards[tool]=card
            return card
        }
        content.showCards(cards)
    }

    func showSettings(_ tool: Tool) {
        modules.dismissMenuBarDrawer()
        navigate(.settings(tool), title: tool.title)
        let header = ModuleSettingsHeader(tool: tool, module: modules)
        settingsHeader = header
        header.placeEnableControl(in: content.header)
        if tool == .systemStatus || tool == .menuBarShelf || tool == .nearbyTransfer || tool == .fileActions {
            content.showDetail([header, modules.settingsView(for: tool)])
            return
        }
        if SettingsPresentation.usesNativeControls {
            content.showNativeSettings(tool, header: header, settings: modules.settingsView(for: tool)) {
                modules.shortcutPicker($0)
            }
            return
        }
        let shortcuts: [NSView]
        switch tool {
        case .kaomoji: shortcuts = [modules.shortcutPicker(.wheel)]
        case .capture: shortcuts = [ShortcutAction.capture, .pin, .togglePins, .recording, .shelf].map { modules.shortcutPicker($0, showsTitle: false) }
        case .windowLayout:shortcuts=[ShortcutAction.layoutLeft,.layoutRight,.layoutUp,.layoutDown].map { modules.shortcutPicker($0, showsTitle: false) }
        case .windowSwitcher:
            let label = NSTextField(labelWithString: "⌘ Tab")
            label.font = .systemFont(ofSize:16); label.textColor = SketchPalette.ink; label.alignment = .center
            label.toolTip = AppLanguage.text("Tab 选择 · Shift 反向 · 松开 Command 确认")
            shortcuts = [label]
        case .systemStatus, .menuBarShelf, .nearbyTransfer, .fileActions: shortcuts = []
        }
        let board = SettingsBoardView(kind: tool.rawValue, settings: modules.settingsView(for: tool), shortcuts: shortcuts)
        content.showDetail([header, board])
    }

    @objc private func goBack() { showHome() }

    @objc private func checkUpdates() {
        guard canCheckUpdates() else { return }
        onCheckUpdates()
    }

}
