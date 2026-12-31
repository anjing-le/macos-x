import AppKit
import OSLog
import ApplicationServices
import MacOSXCore

@MainActor
final class ModuleCoordinator {
    var onStateChanged: ((Tool) -> Void)?
    var onScreenCapturePermissionNeeded: (() -> Void)?
    private let defaults: UserDefaults
    let shortcuts: ShortcutStore
    private let input = GlobalInput()
    private var tools = Set(Tool.allCases)
    private var fileActions: FileActionsModule?
    private var finishingFileActions:[UUID:FileActionsModule]=[:]
    private var wheel: PhraseWheelModule?
    private var capture: CaptureModule?
    private var finishingCaptures: [UUID: CaptureModule] = [:]
    private var switcher: WindowSwitcherModule?
    private var layout:WindowLayoutModule?
    private var systemStatus: SystemStatusModule?
    private var menuBarShelf: MenuBarShelfModule?
    private var nearbyTransfer: NearbyTransferModule?
    private var finishingTransfers: [UUID: NearbyTransferModule] = [:]
    var onNearbySettings: (() -> Void)?
    var onNearbyOpen: (() -> Void)?
    var onFileActionsFeedbackChanged: ((FileActionFeedback?) -> Void)?
    func cancelFileAction() { fileActions?.cancelCurrent() }
    func revealFileActionResult() { fileActions?.revealResult() }
    var menuBarAnchor: (() -> CGRect?)?
    var repairMenuBarApple: (() -> Bool)?
    var menuBarCoveredEvent: ((NSEvent) -> Void)?
    func menuBarHover(_ frame: CGRect, inside: Bool) {
        if nearbyTransfer?.isDrawerVisible == true {
            if !inside { menuBarShelf?.appleHover(frame, inside: false) }
            return
        }
        menuBarShelf?.appleHover(frame, inside: inside)
    }
    func menuBarClick() {
        if isEnabled(.nearbyTransfer) { nearbyTransfer?.toggle() }
        else { menuBarShelf?.appleClick() }
    }
    func dismissMenuBarDrawer() { nearbyTransfer?.hide() }
    func showNearbyDrawer() {
        guard isEnabled(.nearbyTransfer) else { return }
        nearbyTransfer?.show(focus: true)
    }
    private var issues: [ShortcutAction: String] = [:]
    private var tapIssue: String?
    private var activeObserver: NSObjectProtocol?
    private var synchronizing = false
    private var terminating = false

    init(defaults: UserDefaults = .standard) {
        _ = BuiltinTools(defaults: defaults)
        self.defaults = defaults; shortcuts = ShortcutStore(defaults: defaults)
        input.onShortcut = { [weak self] action in
            guard let self else { return }
            switch action {
            case .fileActions:self.fileActions?.summonSelection()
            case .wheel: self.wheel?.summon()
            case .capture:
                self.layout?.cancelDrag()
                self.input.endSwitcherSession()
                let finished = self.switcher?.freezeForCapture()
                if self.capture?.capture(snapshotReady: finished) != true { finished?() }
            case .pin: self.capture?.pin()
            case .shelf: self.capture?.shelve()
            case .recording: self.capture?.toggleRecording()
            case .togglePins: self.capture?.togglePins()
            case .layoutLeft:self.layout?.perform(.left)
            case .layoutRight:self.layout?.perform(.right)
            case .layoutUp:self.layout?.perform(.top)
            case .layoutDown:self.layout?.perform(.bottom)
            }
        }
        input.onAdvance = { [weak self] reverse in self?.switcher?.advance(reverse: reverse) }
        input.onRelease = { [weak self] in self?.switcher?.releaseCommand() }
        input.onCancel = { [weak self] in self?.switcher?.cancel() }
        input.onMove = { [weak self] horizontal, vertical in self?.switcher?.moveSelection(horizontal: horizontal, vertical: vertical) }
        input.onConfirm = { [weak self] in self?.switcher?.confirmSelection() }
        input.onTapUnavailable = { [weak self] in
            self?.tapIssue = AppLanguage.text("快捷键监听失败 · 当前使用原生 ⌘Tab")
            self?.switcher?.setInputAvailable(false)
            self?.onStateChanged?(.windowSwitcher); self?.onStateChanged?(.kaomoji); self?.onStateChanged?(.fileActions)
        }
        input.onTapAvailable = { [weak self] in
            self?.tapIssue = nil
            self?.switcher?.setInputAvailable(true)
            self?.onStateChanged?(.windowSwitcher); self?.onStateChanged?(.kaomoji); self?.onStateChanged?(.fileActions)
        }
        activeObserver = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification,
            object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshPermissions() }
            }
    }

    func isEnabled(_ tool: Tool) -> Bool {
        tools.contains(tool) && (defaults.object(forKey: "enabled.\(tool.rawValue)") as? Bool ?? false)
    }

    func setEnabled(_ enabled: Bool, tool: Tool) {
        guard !terminating, tools.contains(tool) else { return }
        defaults.set(enabled, forKey: "enabled.\(tool.rawValue)")
        if enabled { start(tool) } else { stop(tool, remove: false) }
        configureInput(); onStateChanged?(tool)
    }

    private func ensure(_ tool: Tool) {
        switch tool {
        case .fileActions:
            if fileActions == nil {
                fileActions=FileActionsModule()
                fileActions?.beforeOpen={ [weak self] in self?.onNearbyOpen?() }
                fileActions?.onFeedbackChanged={ [weak self] in self?.onFileActionsFeedbackChanged?($0) }
            }
        case .nearbyTransfer:
            if nearbyTransfer == nil {
                let module = NearbyTransferModule()
                module.anchor = { [weak self] in self?.menuBarAnchor?() }
                module.onSettings = { [weak self] in self?.onNearbySettings?() }
                module.onOpen = { [weak self] in
                    self?.menuBarShelf?.collapseForTransfer(); self?.onNearbyOpen?()
                }
                nearbyTransfer = module
            }
            refreshNearbyPinAction()
        case .menuBarShelf:
            if menuBarShelf == nil {
                menuBarShelf = MenuBarShelfModule(defaults: defaults)
                menuBarShelf?.anchorProvider = { [weak self] in self?.menuBarAnchor?() }
                menuBarShelf?.configureShelf = { [weak self] shelf in
                    shelf.repairApple = { [weak self] in
                        guard let self, !self.terminating, self.nearbyTransfer?.isDrawerVisible != true,
                              self.capture?.isRecording != true,
                              !self.finishingCaptures.values.contains(where: { $0.isRecording }) else { return false }
                        return self.repairMenuBarApple?() ?? false
                    }
                }
                menuBarShelf?.onAppleEvent = { [weak self] in self?.menuBarCoveredEvent?($0) }
                menuBarShelf?.onStatusChange = { [weak self] in self?.onStateChanged?(.menuBarShelf) }
            }
        case .systemStatus:
            if systemStatus == nil {
                let module = SystemStatusModule()
                module.onStatusChange = { [weak self] in self?.onStateChanged?(.systemStatus) }
                systemStatus = module
            }
        case .windowLayout:
            if layout == nil { layout=WindowLayoutModule(); layout?.onStatusChange={ [weak self] in self?.onStateChanged?(.windowLayout) } }
        case .kaomoji: if wheel == nil { wheel = PhraseWheelModule(defaults: defaults) }
        case .capture:
            if capture == nil {
                capture = CaptureModule()
                capture?.onPermissionNeeded = { [weak self] in self?.onScreenCapturePermissionNeeded?() }
                capture?.onStatusChange = { [weak self] _ in self?.onStateChanged?(.capture) }
            }
        case .windowSwitcher:
            if switcher == nil {
                switcher = WindowSwitcherModule(defaults: defaults)
                switcher?.onPreviewSettingsChanged = { [weak self] in self?.onStateChanged?(.windowSwitcher) }
                switcher?.onReadinessChanged = { [weak self] _ in
                    guard let self, !self.synchronizing else { return }
                    self.configureInput(); self.onStateChanged?(.windowSwitcher)
                }
            }
        }
    }

    private func start(_ tool: Tool) {
        ensure(tool)
        switch tool { case .fileActions:fileActions?.start();case .kaomoji: wheel?.start(); case .capture: capture?.start(); case .windowSwitcher: switcher?.start();case .windowLayout:layout?.start(); case .systemStatus: systemStatus?.start(); case .menuBarShelf: menuBarShelf?.start(); case .nearbyTransfer: nearbyTransfer?.start() }
        refreshNearbyPinAction()
    }
    private func stop(_ tool: Tool, remove: Bool) {
        switch tool {
        case .fileActions:
            fileActions?.stop()
            if remove,let retiring=fileActions {
                fileActions=nil;let id=UUID();finishingFileActions[id]=retiring
                retiring.prepareToTerminate { [weak self] in self?.finishingFileActions[id]=nil }
            }
        case .nearbyTransfer:
            nearbyTransfer?.stop()
            if remove, let retiring = nearbyTransfer {
                nearbyTransfer = nil
                let id = UUID(); finishingTransfers[id] = retiring
                retiring.prepareToTerminate { [weak self] in self?.finishingTransfers[id] = nil }
            }
        case .menuBarShelf: menuBarShelf?.stop(); if remove { menuBarShelf = nil }
        case .systemStatus: systemStatus?.stop(); if remove { systemStatus = nil }
        case .kaomoji: wheel?.stop(); if remove { wheel = nil }
        case .capture:
            capture?.stop()
            if remove, let retiring = capture {
                capture = nil
                let id = UUID(); finishingCaptures[id] = retiring
                retiring.prepareToTerminate { [weak self] in self?.finishingCaptures[id] = nil }
            }
        case .windowSwitcher: switcher?.stop(); if remove { switcher = nil }
        case .windowLayout:layout?.stop(); if remove { layout=nil }
        }
        refreshNearbyPinAction()
    }

    private func refreshNearbyPinAction() {
        nearbyTransfer?.service.onPin = isEnabled(.capture) ? { [weak self] image in self?.capture?.pinReceivedImage(image) } : nil
    }

    func refreshPermissions() {
        guard !terminating, !synchronizing else { return }
        synchronizing = true
        for tool in tools where isEnabled(tool) { start(tool) }
        synchronizing = false
        configureInput()
        for tool in tools { onStateChanged?(tool) }
    }

    private func configureInput() {
        guard !terminating else { return }
        var bindings: [ShortcutAction: ShortcutBinding] = [:]
        let activeActions=Set(ShortcutAction.allCases.filter { isEnabled(Tool(rawValue:$0.moduleKey)!) })
        for action in ShortcutAction.allCases {
            let tool=Tool(rawValue:action.moduleKey)!
            guard isEnabled(tool) else { continue }
            let binding = shortcuts.binding(for: action)
            if let issue = shortcuts.conflict(binding, action: action,activeActions:activeActions) {
                issues[action] = issue
            } else { bindings[action] = binding; issues[action] = nil }
        }
        let registrationIssues = input.configure(bindings: bindings,
            switcherReady: isEnabled(.windowSwitcher) && (switcher?.isReady ?? false))
        switcher?.setInputAvailable(input.hasActiveTap)
        issues.merge(registrationIssues) { _, current in current }
    }

    func settingsView(for tool: Tool) -> NSView {
        ensure(tool)
        switch tool {
        case .fileActions:return fileActions!.makeGuide(shortcut:shortcutPicker(.fileActions, showsTitle: false))
        case .nearbyTransfer:return nearbyTransfer!.makeDashboard()
        case .kaomoji: return wheel!.settingsView
        case .capture: return capture!.settingsView
        case .windowSwitcher: return switcher!.settingsView
        case .windowLayout:return layout!.settingsView
        case .menuBarShelf:return menuBarShelf!.makeDashboard()
        case .systemStatus:return systemStatus!.makeDashboard()
        }
    }

    func refreshSystemStatusDisplay() { systemStatus?.refreshDashboard() }

    func shortcutPicker(_ action: ShortcutAction, showsTitle: Bool = true) -> NSView {
        let label=action == .wheel ? AppLanguage.text("唤起") : action.title
        let picker = ShortcutPicker(title: showsTitle ? label : "",
            binding: shortcuts.binding(for: action), allowsDoubleTap: action == .wheel || action == .fileActions,
            recordingChanged: { [weak self] value in
                guard let self, !self.terminating else { return }
                self.input.setRecordingShortcut(value)
                if !value {
                    self.configureInput()
                    self.onStateChanged?(.kaomoji); self.onStateChanged?(.capture); self.onStateChanged?(.windowLayout)
                }
            },
            accepts: { [weak self] value in
                guard let self else { return AppLanguage.text("请重试") }
                return self.shortcuts.conflict(value, action: action,activeActions:Set(ShortcutAction.allCases.filter { self.isEnabled(Tool(rawValue:$0.moduleKey)!) })) ?? self.input.probe(value, for: action)
            }, didChange: { [weak self] value in
                guard let self else { return }
                self.shortcuts.set(value, for: action); self.configureInput()
                self.onStateChanged?(Tool(rawValue:action.moduleKey)!)
            })
        if action == .togglePins { picker.toolTip = AppLanguage.text("暂时隐藏或显示桌面的全部贴图，不会删除图片。") }
        if action == .pin { picker.toolTip = AppLanguage.text("框选或标注时固定当前区域；其他时候贴出剪贴板内容。") }
        return picker
    }

    func needsAccessibility(_ tool: Tool) -> Bool {
        (tool == .windowSwitcher || tool == .windowLayout || (tool == .menuBarShelf && ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27) || ([Tool.kaomoji,.fileActions].contains(tool) && shortcuts.binding(for: tool == .kaomoji ? .wheel : .fileActions).kind == .doubleModifier))
            && !AXIsProcessTrusted()
    }
    func needsScreenCapture(_ tool: Tool) -> Bool {
        let needed = tool == .capture ? capture?.hasConfirmedScreenCaptureAccess != true
            : tool == .windowSwitcher && switcher?.thumbnailsEnabled == true && switcher?.hasConfirmedThumbnailAccess != true
        return needed && (!CGPreflightScreenCaptureAccess() || (tool == .windowSwitcher && switcher?.thumbnailPermissionDenied == true))
    }
    func issue(for tool: Tool) -> String? {
        if !isEnabled(tool) { return nil }
        if tool == .menuBarShelf { return nil } // The dashboard owns actionable status.
        if tool == .systemStatus { return systemStatus?.issue }
        if tool == .nearbyTransfer { return nil }
        if tool == .fileActions {return issues[.fileActions] ?? (needsAccessibility(tool) ? nil : tapIssue)}
        if tool == .kaomoji {
            let usesTap = shortcuts.binding(for: .wheel).kind == .doubleModifier
            return issues[.wheel] ?? (usesTap && !needsAccessibility(tool) ? tapIssue : nil)
        }
        if tool == .capture {
            return [ShortcutAction.capture, .pin, .togglePins, .recording, .shelf].compactMap { issues[$0] }.first
        }
        if tool == .windowLayout { return [ShortcutAction.layoutLeft,.layoutRight,.layoutUp,.layoutDown].compactMap { issues[$0] }.first }
        return needsAccessibility(tool) ? nil : tapIssue
    }

    func requestAccessibility() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }
    func requestScreenCapture() {
        guard !terminating else { return }
        let granted = CGRequestScreenCaptureAccess()
        if granted { switcher?.retryThumbnailPermission() }
        if !granted,
            let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
        refreshPermissions()
    }

    func stop() {
        terminating = true
        if let activeObserver { NotificationCenter.default.removeObserver(activeObserver); self.activeObserver = nil }
        input.stop()
        for tool in tools { stop(tool, remove: true) }
        tools.removeAll()
    }

    var updateRestartBlockReason: String? {
        for module in Array(finishingCaptures.values) + (capture.map { [$0] } ?? []) {
            if let reason = module.updateRestartBlockReason { return reason }
        }
        if (Array(finishingTransfers.values) + (nearbyTransfer.map { [$0] } ?? [])).contains(where: { $0.service.hasActiveTransfers }) {
            return AppLanguage.text("请先等待文件或剪贴板传输完成，再更新。")
        }
        if (Array(finishingFileActions.values) + (fileActions.map { [$0] } ?? [])).contains(where: { $0.service.busy }) {
            return AppLanguage.text("请先等待文件操作完成，再更新。")
        }
        return nil
    }
    func prepareToTerminate(completion: @escaping () -> Void) {
        let logger = Logger(subsystem: "cc.anjing.macos-x", category: "lifecycle")
        terminating = true
        if let activeObserver { NotificationCenter.default.removeObserver(activeObserver); self.activeObserver = nil }
        let stops: [(String, () -> Void)] = [
            ("input", input.stop), ("file", { self.fileActions?.stop() }),
            ("wheel", { self.wheel?.stop() }), ("switcher", { self.switcher?.stop() }),
            ("layout", { self.layout?.stop() }), ("monitor", { self.systemStatus?.stop() }),
            ("shelf", { self.menuBarShelf?.stop() }), ("transfer", { self.nearbyTransfer?.stop() })
        ]
        for (name, stop) in stops {
            let start = ProcessInfo.processInfo.systemUptime
            logger.info("Quit synchronous stop begin name=\(name, privacy: .public)")
            stop()
            logger.info("Quit synchronous stop end name=\(name, privacy: .public) elapsed=\(ProcessInfo.processInfo.systemUptime - start)")
        }
        let fileTasks=Array(finishingFileActions.values)+(fileActions.map {[$0]} ?? [])
        let captures = Array(finishingCaptures.values) + (capture.map { [$0] } ?? [])
        let transfers = Array(finishingTransfers.values) + (nearbyTransfer.map { [$0] } ?? [])
        var tasks: [(String, (@escaping () -> Void) -> Void)] = []
        for (index, module) in fileTasks.enumerated() { tasks.append(("file-\(index)", module.prepareToTerminate)) }
        for (index, module) in transfers.enumerated() { tasks.append(("transfer-\(index)", { module.prepareToTerminate(completion: $0) })) }
        for (index, module) in captures.enumerated() { tasks.append(("capture-\(index)", { module.prepareToTerminate(completion: $0) })) }
        guard !tasks.isEmpty else { logger.info("Quit module cleanup empty"); completion(); return }
        var pending = Set(tasks.indices)
        for (index, task) in tasks.enumerated() {
            let start = ProcessInfo.processInfo.systemUptime
            logger.info("Quit module begin name=\(task.0, privacy: .public)")
            task.1 {
                guard pending.remove(index) != nil else { return }
                logger.info("Quit module end name=\(task.0, privacy: .public) elapsed=\(ProcessInfo.processInfo.systemUptime - start) remaining=\(pending.count)")
                if pending.isEmpty { completion() }
            }
        }
    }
}

@MainActor
final class ModuleSettingsHeader: NSView {
    private let module: ModuleCoordinator
    private let tool: Tool
    private let toggle = ModuleEnableButton(title:AppLanguage.text("功能"),target:nil,action:nil)
    private let accessibility = MinimalButton(title: AppLanguage.text("允许辅助功能"), target: nil, action: nil, style: .standard)
    private let screenCapture = MinimalButton(title: AppLanguage.text("屏幕权限"), target: nil, action: nil, style: .standard)
    private let issue = NSTextField(wrappingLabelWithString: "")

    init(tool: Tool, module: ModuleCoordinator) {
        self.tool = tool; self.module = module
        super.init(frame: .zero)
        toggle.target = self; toggle.action = #selector(changeEnabled); toggle.setAccessibilityLabel(AppLanguage.text("启用{0}", String(describing: (tool.title))))
        addSubview(toggle)
        for button in [accessibility, screenCapture] { button.target = self; addSubview(button) }
        accessibility.action = #selector(allowAccessibility); screenCapture.action = #selector(allowScreenCapture)
        issue.font = .systemFont(ofSize: 11); issue.textColor = .secondaryLabelColor; issue.maximumNumberOfLines = 0
        addSubview(issue)
        refresh()
    }
    required init?(coder: NSCoder) { nil }
    func placeEnableControl(in header: SketchWindowHeader) {
        toggle.removeFromSuperview()
        header.accessory = toggle
        refresh()
    }
    func refresh() {
        let active = module.isEnabled(tool)
        toggle.state = active ? .on : .off
        accessibility.isHidden = !active || !module.needsAccessibility(tool)
        screenCapture.isHidden = !active || !module.needsScreenCapture(tool)
        issue.stringValue = module.issue(for: tool) ?? ""
        issue.isHidden = issue.stringValue.isEmpty
        issue.toolTip = issue.stringValue.isEmpty ? nil : issue.stringValue
        isHidden = toggle.superview !== self && accessibility.isHidden && screenCapture.isHidden && issue.isHidden
        invalidateIntrinsicContentSize(); needsLayout = true; superview?.needsLayout = true
    }
    override var isFlipped: Bool { true }
    private var visibleButtons: [NSButton] {
        [toggle, accessibility, screenCapture].filter { $0.superview === self && !$0.isHidden }
    }
    private var messageHeight: CGFloat {
        guard !issue.isHidden else { return 0 }
        let width = max(1, bounds.width > 0 ? bounds.width : 840)
        return ceil((issue.stringValue as NSString).boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: issue.font ?? NSFont.systemFont(ofSize: 11)]).height) + 4
    }
    override var intrinsicContentSize: NSSize {
        let row: CGFloat = visibleButtons.isEmpty ? 0 : 30
        return CGSize(width: 840, height: row + (messageHeight > 0 && row > 0 ? 6 : 0) + messageHeight)
    }
    override func layout() {
        super.layout()
        var x: CGFloat = 0
        for button in visibleButtons {
            let width = min(max(68, button.intrinsicContentSize.width), max(1, bounds.width - x))
            button.frame = CGRect(x: x, y: 0, width: width, height: 30); x += width + 8
        }
        let top: CGFloat = visibleButtons.isEmpty ? 0 : 36
        issue.frame = CGRect(x: 0, y: top, width: bounds.width, height: messageHeight)
    }
    @objc private func changeEnabled() { module.setEnabled(toggle.state == .on, tool: tool); refresh() }
    @objc private func allowAccessibility() { module.requestAccessibility() }
    @objc private func allowScreenCapture() { module.requestScreenCapture(); refresh() }
}
