import MacOSXCore
import AppKit
import UniformTypeIdentifiers
@preconcurrency import Vision

@MainActor
final class CapturePins {
    private enum Content { case image(CGImage), text(CaptureTextDocument, CGRect) }
    private struct Request { let content: Content; let frame: CGRect?; let onPresent: ((Bool) -> Void)? }
    private var entries: [any CapturePinnedItem] = []
    private var pending: [Request] = []
    private var adding = false
    private var recovered: (CapturePinRecovery, Int)?
    private let queue = DispatchQueue(label: "cc.anjing.macos-x.capture.pins", qos: .userInitiated)
    private var generation: UInt64 = 0
    private var ticket = CaptureImageService.Ticket()
    var onStatus: ((String) -> Void)?
    var showsOutline = false {
        didSet {
            guard showsOutline != oldValue else { return }
            entries.forEach { $0.setOutline(showsOutline) }
        }
    }
    var count: Int { entries.count }
    var hasUpdateSensitiveContent: Bool { !entries.isEmpty || !pending.isEmpty || adding }
    var canAdd: Bool { entries.count + pending.count + (adding ? 1 : 0) < 8 }

    func add(_ image: CGImage, at frame: CGRect? = nil, onPresent: ((Bool) -> Void)? = nil) {
        guard canAdd else { onStatus?(AppLanguage.text("最多 8 张贴图。")); onPresent?(false); return }
        recovered = nil
        pending.append(Request(content: .image(image), frame: frame, onPresent: onPresent))
        addNext()
    }
    func add(_ document: CaptureTextDocument) {
        guard canAdd else { onStatus?(AppLanguage.text("最多 8 张贴图，请先关闭一张。")); return }
        recovered = nil
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        let available = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1100, height: 800)
        pending.append(Request(content: .text(document, available), frame: nil, onPresent: nil))
        onStatus?(AppLanguage.text("正在生成完整长图…"))
        addNext()
    }
    private func addNext() {
        guard !adding, !pending.isEmpty else { return }
        adding = true
        let request = pending.removeFirst(), expected = generation, ticket = ticket
        queue.async { [weak self] in
            let image: CGImage? = autoreleasepool {
                guard ticket.valid else { return nil }
                switch request.content {
                case .image(let original):
                    return CaptureRaster.downsample(original, maximumPixels: CaptureRaster.pinMaximumPixels(for: original))
                case let .text(document, available):
                    return CaptureTextPin.image(document: document, width: available.width - 64, ticket: ticket)
                }
            }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.adding = false
                if self.generation == expected, ticket.valid, let image {
                    let frame: CGRect?
                    if case .text(_, let available) = request.content {
                        frame = CaptureTextPin.initialFrame(image: image, available: available)
                    } else { frame = request.frame }
                    self.insert(PinEntry(image: image, frame: frame, queue: self.queue))
                    request.onPresent?(true)
                } else {
                    if self.generation == expected, ticket.valid { self.onStatus?(AppLanguage.text("贴图生成失败，内容未截断，请重试。")) }
                    request.onPresent?(false)
                }
                self.addNext()
            }
        }
    }
    private func insert(_ entry: any CapturePinnedItem) {
        guard entries.count < 8 else { return }
        entry.onClose = { [weak self, weak entry] in
            guard let self, let entry, self.entries.contains(where: { $0 === entry }) else { return }
            self.recovered = (entry.recovery, NSPasteboard.general.changeCount)
            self.entries.removeAll { $0 === entry }
            self.onStatus?(AppLanguage.text("贴图 {0}/8", String(describing: (self.entries.count))))
        }
        entry.onStatus = { [weak self] in self?.onStatus?($0) }
        entry.setOutline(showsOutline)
        entries.append(entry); entry.present(focus:true)
        onStatus?(AppLanguage.text("贴图 {0}/8 · ⌘C 复制 · ⌘W 关闭", String(describing: (entries.count))))
    }
    func restoreLastClosed() -> Bool {
        guard let (snapshot, changeCount) = recovered else { return false }
        guard changeCount == NSPasteboard.general.changeCount else { recovered = nil; return false }
        guard canAdd else { return false }
        recovered = nil
        switch snapshot { case .image(let image): insert(PinEntry(snapshot:image,queue:queue)) }
        return true
    }
    func shelveActive(_ save: @escaping (CGImage, @escaping (Bool) -> Void) -> Void) -> Bool {
        guard let entry = entries.first(where: { $0.isActive }) else { return false }
        entry.shelve { [weak self] image, done in
            save(image) { [weak self] saved in
                done(saved)
                if saved { self?.recovered = nil }
            }
        }
        return true
    }
    func applyActiveEdit() -> Bool { entries.contains { $0.applyEditIfKey() } }
    func toggleAll() { entries.contains(where: { $0.isVisible }) ? hideAll() : showAll() }
    func hideAll() { entries.forEach { $0.hide() }; onStatus?(AppLanguage.text("贴图已隐藏 · ⇧F3 显示")) }
    func showAll() {
        entries.forEach { $0.present(focus: false) }
        onStatus?(AppLanguage.text("已显示贴图。"))
    }
    func closeAll() {
        generation &+= 1; ticket.cancel(); ticket = CaptureImageService.Ticket()
        let cancelled = pending; pending.removeAll(); recovered = nil
        cancelled.forEach { $0.onPresent?(false) }
        let old = entries; entries.removeAll()
        old.forEach { $0.dispose() }
    }
}


private enum PinCommand { case copy, recognize, save, edit, close, hide, zoom(CGFloat), opacity(CGFloat), rotate(Bool), horizontal, vertical, thumbnail }

@MainActor
private final class PinEntry: NSObject, NSWindowDelegate, CapturePinnedItem {
    private final class Panel: NSPanel {
        override var canBecomeKey: Bool { true }
        override var canBecomeMain: Bool { false }
        override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
    }
    let window: NSPanel
    private var image: CGImage
    private let view: PinView
    private let queue: DispatchQueue
    private let clipboard: NSPasteboard
    private let textRecognizer: (CGImage, VNRecognizeTextRequest) throws -> String
    private var recognition: VNRecognizeTextRequest?
    private var recognitionTicket: CaptureImageService.Ticket?
    private var qrPreview: CapturePinQR?
    private var transform = CapturePinTransform()
    private var baseSize: CGSize
    private var zoom: CGFloat = 1
    private var thumbnail = false
    private var closed = false
    private var exporting = false
    private var samplingPending = false
    private var samplingTicket: CaptureImageService.Ticket?
    private let lifetime = CaptureImageService.Ticket()
    private var savePanel: NSSavePanel?
    private var editor: CaptureEditor?
    private var preparingEditor = false
    private var hidden = false
    private let presentWindow: ((NSWindow, Bool) -> Void)?
    private let defaults: UserDefaults
    var onClose: (() -> Void)?
    var onStatus: ((String) -> Void)?
    var snapshot: PinSnapshot {
        PinSnapshot(image: image, baseSize: baseSize, frame: window.frame, transform: transform,
                    zoom: zoom, thumbnail: thumbnail, opacity: window.alphaValue)
    }
    var recovery: CapturePinRecovery { .image(snapshot) }

    init(image: CGImage, frame: CGRect?, queue: DispatchQueue, clipboard: NSPasteboard = .general, textRecognizer: @escaping (CGImage, VNRecognizeTextRequest) throws -> String = CaptureTextRecognition.recognize, presentWindow: ((NSWindow, Bool) -> Void)? = nil, defaults: UserDefaults = .standard) {
        self.presentWindow = presentWindow
        self.defaults = defaults
        self.image = image; view = PinView(image: image); self.queue = queue; self.clipboard = clipboard; self.textRecognizer = textRecognizer
        let validFrame = frame.flatMap { rect -> CGRect? in
            guard [rect.minX, rect.minY, rect.width, rect.height].allSatisfy({ $0.isFinite }),
                rect.width > 0, rect.height > 0, rect.width <= 32_768, rect.height <= 32_768 else { return nil }
            return rect
        }
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        let available = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1000, height: 700)
        let factor = min(1, min(480 / CGFloat(max(image.width, image.height)),
                                min(available.width / CGFloat(image.width), available.height / CGFloat(image.height))))
        baseSize = validFrame?.size ?? CGSize(width: CGFloat(image.width) * factor, height: CGFloat(image.height) * factor)
        let rect = validFrame ?? CGRect(x: available.midX - baseSize.width / 2, y: available.midY - baseSize.height / 2,
                                      width: baseSize.width, height: baseSize.height)
        window = Panel(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        super.init()
        window.title = AppLanguage.text("贴图"); window.isReleasedWhenClosed = false; window.delegate = self
        window.animationBehavior = .none
        window.acceptsMouseMovedEvents = true
        window.level = .floating; window.isOpaque = false; window.backgroundColor = .clear
        window.hasShadow = false; window.hidesOnDeactivate = false
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        window.contentView = view; window.initialFirstResponder = view
        window.setFrame(rect, display: false)
        view.onCommand = { [weak self] in self?.perform($0) }
        view.dismissPreview = { [weak self] in
            guard let preview = self?.qrPreview else { return false }
            preview.dismiss()
            return true
        }
        view.onMenu = { [weak self] in self?.menu() ?? NSMenu() }
        view.onSampling = { [weak self] in self?.setSampling($0) }
        view.onColor = { [weak self] color in
            guard let self, !self.closed else { return }
            self.cancelRecognition()
            self.clipboard.clearContents(); self.clipboard.setString(color, forType: .string)
            self.onStatus?(AppLanguage.text("已复制 {0}", String(describing: (color))))
        }
    }
    convenience init(snapshot: PinSnapshot, queue: DispatchQueue) {
        self.init(image: snapshot.image, frame: snapshot.frame, queue: queue)
        baseSize = snapshot.baseSize; transform = snapshot.transform
        zoom = snapshot.zoom; thumbnail = snapshot.thumbnail; window.alphaValue = snapshot.opacity
        view.transform = transform; view.needsDisplay = true
    }
    var isActive: Bool { window.isKeyWindow || editor?.window.isKeyWindow == true }
    var isVisible: Bool { window.isVisible || editor?.window.isVisible == true }
    func shelve(_ save: @escaping (CGImage, @escaping (Bool) -> Void) -> Void) {
        guard !closed, !exporting, !preparingEditor else { return }
        if let editor {
            editor.renderForShelf { [weak self] image, done in
                save(image) { [weak self] saved in
                    if saved { self?.editor?.onClose = nil }
                    done(saved)
                    if saved { self?.editor = nil; self?.window.close() }
                }
            }
            return
        }
        cancelRecognition()
        exporting = true
        let original = image, transform = transform, lifetime = lifetime
        queue.async { [weak self] in
            let image = lifetime.valid ? transform.render(original) : nil
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.closed, lifetime.valid else { return }
                guard let image else { self.exporting = false; self.onStatus?(AppLanguage.text("贴图收纳失败。")); return }
                save(image) { [weak self] saved in
                    guard let self, !self.closed else { return }
                    self.exporting = false
                    if saved { self.window.close() }
                }
            }
        }
    }
    func setOutline(_ visible: Bool) { view.showsOutline = visible }
    func present(focus: Bool = true) {
        guard !closed else { return }
        hidden = false
        if let editor { editor.present(focus: focus); return }
        if let presentWindow { presentWindow(window, focus) }
        else if focus { window.makeKeyAndOrderFront(nil); window.makeFirstResponder(view) }
        else { window.orderFrontRegardless() }
        window.displayIfNeeded()
    }
    func hide() {
        guard !closed else { return }
        hidden = true; cancelRecognition(); samplingTicket?.cancel(); view.sampler = nil
        view.pauseSampling(); editor?.hide(); window.orderOut(nil)
    }
    func applyEditIfKey() -> Bool {
        guard !closed, let editor, editor.window.isKeyWindow else { return false }
        editor.pinCurrentImage(); return true
    }
    func windowDidResignKey(_ notification: Notification) { view.pauseSampling() }
    func windowWillClose(_ notification: Notification) {
        guard !closed else { return }
        closed = true; cancelRecognition(); lifetime.cancel(); samplingTicket?.cancel(); samplingTicket = nil
        editor?.onClose = nil; editor?.close(); editor = nil
        savePanel?.cancel(nil); savePanel = nil; view.stopTracking(); window.acceptsMouseMovedEvents = false
        onClose?(); onClose = nil; onStatus = nil
        view.onCommand = nil; view.onMenu = nil; view.onSampling = nil; view.onColor = nil; view.dismissPreview = nil
        window.delegate = nil
    }
    func dispose() { onClose = nil; window.close(); if !closed { windowWillClose(Notification(name: NSWindow.willCloseNotification)) } }
    private func resize() {
        let rotated = transform.turns % 2 != 0
        let size = rotated ? CGSize(width: baseSize.height, height: baseSize.width) : baseSize
        let factor = thumbnail ? min(1, 150 / max(size.width, size.height)) : zoom
        let newSize = CGSize(width: max(8, size.width * factor), height: max(8, size.height * factor))
        let frame = window.frame
        window.setFrame(CGRect(x: frame.midX - newSize.width / 2, y: frame.midY - newSize.height / 2,
                               width: newSize.width, height: newSize.height), display: true)
        view.transform = transform; view.needsDisplay = true
    }
    private func perform(_ command: PinCommand) {
        guard !closed else { return }
        if preparingEditor {
            if case .close = command { window.close() }
            return
        }
        switch command {
        case .rotate,.horizontal,.vertical: cancelRecognition()
        default: break
        }
        switch command {
        case .copy: copyImage()
        case .recognize: copyRecognizedText()
        case .save: saveImage()
        case .edit: editImage()
        case .close: window.close()
        case .hide: window.close()
        case let .zoom(factor):
            thumbnail = false
            zoom = min(CaptureTextPin.maximumZoom(image: image, baseSize: baseSize), max(0.15, zoom * factor)); resize()
            view.showZoom(zoom)
        case let .opacity(delta): window.alphaValue = min(1, max(0.1, window.alphaValue + delta))
        case let .rotate(clockwise): transform.rotate(clockwise: clockwise); resize()
        case .horizontal: transform.horizontalFlip.toggle(); resize()
        case .vertical: transform.verticalFlip.toggle(); resize()
        case .thumbnail: thumbnail.toggle(); resize()
        }
    }
    private func setSampling(_ enabled: Bool) {
        if !enabled { samplingTicket?.cancel(); samplingTicket = nil; view.sampler = nil; view.needsDisplay = true; return }
        guard !closed, !samplingPending, view.sampler == nil else { return }
        samplingPending = true
        let ticket = CaptureImageService.Ticket(), image = image, lifetime = lifetime
        samplingTicket = ticket
        queue.async { [weak self] in
            let bytes = CaptureRaster.pinMaximumPixels(for: image) * 4
            let sampler = ticket.valid && lifetime.valid ? CapturePixelSampler(image: image, maximumBytes: bytes,
                tiled: bytes > 16_000_000, maximumDimension: CaptureRaster.maximumDimension) : nil
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.samplingPending = false
                if ticket.valid, lifetime.valid, self.view.isSampling {
                    self.view.sampler = sampler; self.view.needsDisplay = true
                } else if !self.closed, self.view.isSampling { self.setSampling(true) }
            }
        }
    }
    private func cancelRecognition() {
        qrPreview?.dismiss()
        guard let request=recognition else { return }
        request.cancel(); recognition=nil; recognitionTicket?.cancel();recognitionTicket=nil
        if !closed { onStatus?(AppLanguage.text("已取消文字提取")) }
    }
    @objc private func recognizeQR() {
        guard !closed, !hidden, !exporting, !preparingEditor, editor == nil, qrPreview == nil else { return }
        cancelRecognition()
        let preview = CapturePinQR(clipboard: clipboard)
        qrPreview = preview
        preview.onDismiss = { [weak self] in self?.qrPreview = nil }
        preview.start(image: image, transform: transform, anchor: view, queue: queue)
    }
    @objc private func copyRecognizedText() {
        guard !closed,!exporting,!preparingEditor,editor == nil,recognition == nil else { return }
        qrPreview?.dismiss()
        let request=CaptureTextRecognition.request(), original=image, transform=transform, lifetime=lifetime, recognize=textRecognizer
        let ticket=CaptureImageService.Ticket();recognitionTicket=ticket
        let clipboardRevision = clipboard.changeCount
        recognition=request; onStatus?(AppLanguage.text("正在提取文字…"))
        queue.async { [weak self] in
            let result:Result<String,Error> = autoreleasepool {
                Result {
                    guard lifetime.valid,ticket.valid,let image=transform.render(original),ticket.valid else { throw CaptureFailure.cancelled }
                    return try recognize(image,request)
                }
            }
            DispatchQueue.main.async { [weak self] in
                guard let self,!self.closed,lifetime.valid,ticket.valid,self.recognition === request else { return }
                self.recognition=nil;self.recognitionTicket=nil
                switch result {
                case .success(let text) where !text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty:
                    guard self.clipboard.changeCount == clipboardRevision else { self.onStatus?(AppLanguage.text("剪贴板已更新，请重新复制。")); return }
                    self.clipboard.clearContents()
                    let copied = self.clipboard.setString(text,forType:.string)
                    self.onStatus?(copied ? AppLanguage.text("文字已复制") : AppLanguage.text("复制失败"))
                case .success: self.onStatus?(AppLanguage.text("未识别到文字"))
                case .failure: self.onStatus?(AppLanguage.text("文字提取失败，请重试"))
                }
            }
        }
    }
    @objc private func copyImage() { encode(to: nil) }
    @objc private func editImage() {
        guard !closed, editor == nil, !preparingEditor, !exporting else { return }
        cancelRecognition()
        preparingEditor = true; view.pauseSampling()
        let image = image, transform = transform, lifetime = lifetime
        queue.async { [weak self] in
            let rendered = lifetime.valid ? transform.render(image) : nil
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.closed, lifetime.valid else { return }
                self.preparingEditor = false
                guard let rendered else { self.onStatus?(AppLanguage.text("贴图编辑失败。")); return }
                let editor = CaptureEditor(image: rendered, selectionFrame: self.window.frame, editingPin: true, defaults: self.defaults, clipboard: self.clipboard, textRecognizer: self.textRecognizer, presentWindow: self.presentWindow)
                self.editor = editor
                editor.onApply = { [weak self] result in
                    guard let self, !self.closed else { return }
                    self.applyEdit(result)
                }
                editor.onClose = { [weak self] in
                    guard let self, !self.closed else { return }
                    self.editor = nil
                    if !self.hidden { self.present() }
                }
                if !self.hidden { editor.present() }
                self.window.orderOut(nil)
            }
        }
    }
    private func applyEdit(_ result: CGImage) {
        cancelRecognition()
        image = result; view.image = result
        // Rotation is baked into the edited pixels, but magnification keeps its
        // original reference size rather than becoming a new 100% baseline.
        if transform.turns % 2 != 0 { baseSize = CGSize(width: baseSize.height, height: baseSize.width) }
        transform = CapturePinTransform(); view.transform = transform
        samplingTicket?.cancel(); view.sampler = nil; view.needsDisplay = true
    }
    @objc private func saveImage() {
        guard !closed, !exporting else { return }
        cancelRecognition()
        exporting = true
        let panel = NSSavePanel(); if #available(macOS 11, *) { panel.allowedContentTypes = [.png] } else { panel.allowedFileTypes = ["png"] }; panel.nameFieldStringValue = AppLanguage.text("贴图.png")
        savePanel = panel
        panel.begin { [weak self] response in
            guard let self, !self.closed else { return }
            self.savePanel = nil; self.exporting = false
            if response == .OK, let url = panel.url { self.encode(to: url) }
        }
    }
    private func encode(to url: URL?) {
        guard !closed, !exporting else { return }
        cancelRecognition()
        exporting = true
        let clipboardRevision = url == nil ? clipboard.changeCount : nil
        let image = image, transform = transform, lifetime = lifetime
        queue.async { [weak self] in
            let data: Data? = autoreleasepool {
                guard lifetime.valid, let rendered = transform.render(image), lifetime.valid else { return nil }
                return CaptureEditor.pngData(rendered)
            }
            var saved = false
            if lifetime.valid, let url, let data { saved = (try? data.write(to: url, options: .atomic)) != nil }
            let didSave = saved
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.closed, lifetime.valid else { return }
                self.exporting = false
                guard let data else { self.onStatus?(AppLanguage.text("贴图导出失败。")); return }
                if url != nil { self.onStatus?(didSave ? AppLanguage.text("已保存贴图。") : AppLanguage.text("贴图保存失败。")) }
                else {
                    guard self.clipboard.changeCount == clipboardRevision else { self.onStatus?(AppLanguage.text("剪贴板已更新，请重新复制。")); return }
                    self.clipboard.clearContents()
                    let copied = self.clipboard.setData(data, forType: .png)
                    self.onStatus?(copied ? AppLanguage.text("已复制贴图。") : AppLanguage.text("复制失败"))
                }
            }
        }
    }
    @objc private func menuCommand(_ sender: NSMenuItem) {
        switch sender.tag {
        case 1: perform(.zoom(1.2)); case 2: perform(.zoom(1 / 1.2))
        case 3: perform(.rotate(true)); case 4: perform(.rotate(false))
        case 5: perform(.horizontal); case 6: perform(.vertical); case 7: perform(.thumbnail)
        case 9: perform(.close)
        default: break
        }
    }
    private func menu() -> NSMenu {
        let menu = NSMenu()
        for (title, selector, key) in [(AppLanguage.text("复制"), #selector(copyImage), "c"), (AppLanguage.text("编辑"), #selector(editImage), "e"), (AppLanguage.text("另存为…"), #selector(saveImage), "s")] {
            let item = NSMenuItem(title: title, action: selector, keyEquivalent: key); item.target = self; menu.addItem(item)
        }
        let text=NSMenuItem(title:AppLanguage.text("复制文字"),action:#selector(copyRecognizedText),keyEquivalent:"c")
        text.keyEquivalentModifierMask=[.command,.shift];text.target=self
        menu.insertItem(text,at:1)
        let qr = NSMenuItem(title: AppLanguage.text("识别二维码"), action: #selector(recognizeQR), keyEquivalent: "")
        qr.target = self
        menu.insertItem(qr, at: 2)
        menu.addItem(.separator())
        for (tag, title) in [(1, AppLanguage.text("放大")), (2, AppLanguage.text("缩小")), (3, AppLanguage.text("顺时针旋转")), (4, AppLanguage.text("逆时针旋转")),
                             (5, AppLanguage.text("水平翻转")), (6, AppLanguage.text("垂直翻转")), (7, thumbnail ? AppLanguage.text("恢复尺寸") : AppLanguage.text("缩略图")), (9, AppLanguage.text("关闭"))] {
            let item = NSMenuItem(title: title, action: #selector(menuCommand(_:)), keyEquivalent: "")
            item.tag = tag; item.target = self; menu.addItem(item)
        }
        return menu
    }
}

@MainActor
private final class PinView: NSView {
    var image: CGImage
    var showsOutline = false { didSet { if showsOutline != oldValue { needsDisplay = true } } }
    var transform = CapturePinTransform()
    var sampler: CapturePixelSampler?
    private(set) var isSampling = false
    private var rgbFormat = false
    private var shiftDown = false
    private var samplePoint: CGPoint?
    private var tracking: NSTrackingArea?
    private var zoomLabel: String?
    private var zoomDismissal: Task<Void, Never>?
    var onCommand: ((PinCommand) -> Void)?
    var onMenu: (() -> NSMenu)?
    var dismissPreview: (() -> Bool)?
    var onSampling: ((Bool) -> Void)?
    var onColor: ((String) -> Void)?
    private var drag: CapturePinDrag?
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    init(image: CGImage) {
        self.image = image; super.init(frame: .zero)
        setAccessibilityLabel(AppLanguage.text("贴图")); setAccessibilityRole(.image)
        toolTip = AppLanguage.text("非编辑时：1 左转 90° · 2 右转 90° · 3 左右镜像 · 4 上下镜像")
        setAccessibilityHelp(toolTip)
    }
    required init?(coder: NSCoder) { nil }
    func showZoom(_ scale: CGFloat) {
        zoomLabel = "\(Int((scale * 100).rounded()))%"
        zoomDismissal?.cancel()
        needsDisplay = true
        zoomDismissal = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: 1_000_000_000) } catch { return }
            guard let self else { return }
            self.zoomLabel = nil; self.zoomDismissal = nil; self.needsDisplay = true
        }
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area); tracking = area
    }
    func stopTracking() {
        zoomDismissal?.cancel(); zoomDismissal = nil; zoomLabel = nil
        if let tracking { removeTrackingArea(tracking); self.tracking = nil }
        sampler = nil; samplePoint = nil; isSampling = false; drag = nil
    }
    func pauseSampling(cancelDrag: Bool = true) {
        updateModifiers([]); samplePoint = nil
        if cancelDrag { drag = nil }
    }
    override func mouseDown(with event: NSEvent) {
        window?.makeKey(); window?.makeFirstResponder(self)
        updateModifiers(event.modifierFlags)
        samplePoint = convert(event.locationInWindow, from: nil)
        if event.clickCount == 2 {
            onCommand?(event.modifierFlags.contains(.shift) ? .thumbnail : .hide)
        } else if !isSampling, let window {
            drag = CapturePinDrag(anchor: window.convertPoint(toScreen: event.locationInWindow), original: window.frame)
        }
        needsDisplay = true
    }
    override func mouseDragged(with event: NSEvent) {
        guard !isSampling, let window, var drag else { return }
        let frame = drag.frame(at: window.convertPoint(toScreen: event.locationInWindow))
        self.drag = drag
        if let frame { window.setFrame(frame, display: false) }
    }
    override func mouseUp(with event: NSEvent) { drag = nil }
    override func mouseMoved(with event: NSEvent) {
        updateModifiers(event.modifierFlags)
        samplePoint = convert(event.locationInWindow, from: nil)
        if isSampling { needsDisplay = true }
    }
    override func mouseEntered(with event: NSEvent) { updateModifiers(event.modifierFlags); samplePoint = convert(event.locationInWindow, from: nil) }
    // Tracking-area exits can occur while the dragged window crosses a screen
    // boundary or changes backing scale. They end hover sampling, not the drag.
    override func mouseExited(with event: NSEvent) { pauseSampling(cancelDrag: false); needsDisplay = true }
    override func flagsChanged(with event: NSEvent) { updateModifiers(event.modifierFlags) }
    override func resignFirstResponder() -> Bool { updateModifiers([]); return super.resignFirstResponder() }
    private func updateModifiers(_ flags: NSEvent.ModifierFlags) {
        let wasSampling = isSampling, wasRGB = rgbFormat
        let active = flags.contains(.option)
        let nextShift = flags.contains(.shift)
        if active && !wasSampling {
            window?.makeKey()
            if window?.firstResponder !== self { window?.makeFirstResponder(self) }
        }
        if active && !wasSampling { rgbFormat = false }
        if active && nextShift && !shiftDown { rgbFormat.toggle() }
        shiftDown = nextShift
        if isSampling != active { isSampling = active; onSampling?(active) }
        if active, samplePoint == nil, let window { samplePoint = convert(window.mouseLocationOutsideOfEventStream, from: nil) }
        if wasSampling != isSampling || (isSampling && wasRGB != rgbFormat) { needsDisplay = true }
    }
    override func scrollWheel(with event: NSEvent) {
        let delta = max(-10, min(10, event.scrollingDeltaY))
        guard abs(delta) > 0.01 else { return }
        onCommand?(event.modifierFlags.contains(.command) ? .opacity(delta * 0.025) : .zoom(pow(1.025, delta)))
    }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.modifierFlags.contains(.command) else { return super.performKeyEquivalent(with: event) }
        switch event.charactersIgnoringModifiers?.lowercased() {
        case "c": onCommand?(event.modifierFlags.contains(.shift) ? .recognize : .copy)
        case "s": onCommand?(.save)
        case "e": onCommand?(.edit)
        case "w": onCommand?(.close)
        case "+", "=": onCommand?(.opacity(0.1))
        case "-", "_": onCommand?(.opacity(-0.1))
        default: return super.performKeyEquivalent(with: event)
        }
        return true
    }
    @objc func copy(_ sender: Any?) { onCommand?(.copy) }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 49, event.modifierFlags.intersection([.command, .control, .option]).isEmpty {
            if !event.isARepeat { onCommand?(.edit) }
            return
        }
        if event.keyCode == 53 {
            if dismissPreview?() != true { onCommand?(.close) }
            return
        }
        if event.keyCode == 36 || event.keyCode == 76 { onCommand?(.copy); return }
        if event.modifierFlags.intersection([.command,.control,.option,.shift]).isEmpty,
           let key=event.charactersIgnoringModifiers,["1","2","3","4"].contains(key) {
            // One press is one transformation; do not repeatedly flip while the key is held.
            guard !event.isARepeat else { return }
            switch key {
            case "1": onCommand?(.rotate(false))
            case "2": onCommand?(.rotate(true))
            case "3": onCommand?(.horizontal)
            default: onCommand?(.vertical)
            }
            return
        }
        if event.modifierFlags.contains(.command) {
            if !performKeyEquivalent(with: event) { super.keyDown(with: event) }
            return
        }
        if event.modifierFlags.contains(.option), event.keyCode == 8, isSampling, let sample = currentSample() {
            onColor?(rgbFormat ? sample.rgb : sample.hex); return
        }
        switch event.charactersIgnoringModifiers {
        case "+", "=": onCommand?(.zoom(1.2)); case "-", "_": onCommand?(.zoom(1 / 1.2))
        default: super.keyDown(with: event)
        }
    }
    override func menu(for event: NSEvent) -> NSMenu? { onMenu?() }
    private func currentSample() -> CapturePixelSample? {
        guard let point = samplePoint, let pixel = transform.pixel(at: point, in: bounds, image: image) else { return nil }
        return sampler?.sample(x: Int(pixel.x), y: Int(pixel.y))
    }
    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.saveGState()
        context.concatenate(transform.matrix(in: bounds, image: image))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        context.restoreGState()
        if showsOutline { CapturePinHighlight.draw(in: context, bounds: bounds) }
        if let zoomLabel, bounds.width >= 48, bounds.height >= 28 {
            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .medium),
                .foregroundColor: NSColor(white: 0.22, alpha: 1)
            ]
            let text = zoomLabel as NSString, size = text.size(withAttributes: attributes)
            let width = min(bounds.width - 8, size.width + 20)
            let rect = CGRect(x: bounds.midX - width / 2, y: bounds.minY + 4, width: width, height: 24)
            let path = NSBezierPath(roundedRect: rect, xRadius: 7, yRadius: 7)
            NSColor(white: 1, alpha: 0.94).setFill(); path.fill()
            NSColor(white: 0.45, alpha: 0.35).setStroke(); path.lineWidth = 0.75; path.stroke()
            text.draw(at: CGPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2), withAttributes: attributes)
        }
        guard isSampling, let point = samplePoint, let sample = currentSample(), let sampler,
              let rawPatch = sampler.magnifier(sample: sample, radius: 5), let patch = transform.render(rawPatch) else { return }
        let width = min(150, bounds.width), height = min(136, bounds.height)
        guard width >= 88, height >= 110 else { return }
        let rect = CGRect(x: min(max(bounds.minX, point.x + 18), bounds.maxX - width),
                          y: min(max(bounds.minY, point.y + 18), bounds.maxY - height), width: width, height: height)
        NSColor.windowBackgroundColor.withAlphaComponent(0.97).setFill(); NSBezierPath(roundedRect: rect, xRadius: 8, yRadius: 8).fill()
        let patchRect = CGRect(x: rect.midX - 44, y: rect.maxY - 96, width: 88, height: 88)
        context.saveGState(); context.interpolationQuality = .none; context.draw(patch, in: patchRect); context.restoreGState()
        NSColor.white.setStroke(); let path = NSBezierPath(rect: CGRect(x: patchRect.midX - 4, y: patchRect.midY - 4, width: 8, height: 8)); path.lineWidth = 1; path.stroke()
        let text = rgbFormat ? sample.rgb : sample.hex
        (text as NSString).draw(in: CGRect(x: rect.minX + 6, y: rect.minY + 8, width: rect.width - 12, height: 20),
                               withAttributes: [.font: NSFont.monospacedSystemFont(ofSize: rgbFormat ? 10 : 12, weight: .medium), .foregroundColor: NSColor.labelColor])
    }
}
