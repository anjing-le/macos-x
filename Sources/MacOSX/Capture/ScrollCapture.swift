import AppKit
import MacOSXCore
@preconcurrency import ScreenCaptureKit

/// Only a live, explicit F1 session owns this output. All image work and user
/// commands are ordered on the same queue. Never hand a screen buffer to AppKit.
@available(macOS 14, *)
final class ScrollFrames: NSObject, SCStreamOutput, SCStreamDelegate {
    struct Update {
        let height: Int
        let canUndo: Bool
        let preview: CGImage?
        let state: ScrollStitcher.Result
    }
    let queue = DispatchQueue(label: "cc.anjing.macos-x.scroll.stitch", qos: .userInitiated)
    private var stitcher: ScrollStitcher?
    private var lastState: ScrollStitcher.Result?
    private var frozen = false
    private let valid = CaptureImageService.Ticket()
    private let collecting = CaptureImageService.Ticket()
    var onUpdate: (@MainActor (Update) -> Void)?
    var onFailure: (@MainActor (Error?) -> Void)?

    func stream(_ stream: SCStream, didStopWithError error: Error) { fail(error) }
    private func fail(_ error: Error? = nil) {
        DispatchQueue.main.async { [weak self] in self?.onFailure?(error) }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard !frozen, collecting.valid, type == .screen, sample.isValid, CMSampleBufferDataIsReady(sample),
              let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              attachments.first?[.status] as? Int == SCFrameStatus.complete.rawValue,
              let buffer = sample.imageBuffer else { return }
        autoreleasepool {
            guard let image = Self.snapshot(buffer) else { fail(); return }
            accept(image)
        }
    }

    // Copy before unlocking. Retaining pool-backed buffers across frames can stall SCK.
    static func snapshot(_ buffer: CVPixelBuffer) -> CGImage? {
        let w = CVPixelBufferGetWidth(buffer), h = CVPixelBufferGetHeight(buffer)
        let stride = CVPixelBufferGetBytesPerRow(buffer)
        guard CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_32BGRA,
              w >= 48, h >= 64, w <= 12_000_000 / h, stride >= w * 4, stride <= 54_000_000 / h,
              CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let ptr = CVPixelBufferGetBaseAddress(buffer),
              let bytes = CFDataCreate(nil, ptr.assumingMemoryBound(to: UInt8.self), stride * h),
              let provider = CGDataProvider(data: bytes) else { return nil }
        let flags = CGBitmapInfo.byteOrder32Little.union(CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue))
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: stride,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: flags,
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    func accept(_ image: CGImage) {
        dispatchPrecondition(condition: .onQueue(queue))
        guard !frozen, collecting.valid else { return }
        if let stitcher {
            let state = stitcher.append(image)
            if state == .limit { frozen = true }
            // Idle frames never regenerate the preview or request a redraw.
            if state == .duplicate && lastState != .mismatch { return }
            if state == .mismatch && lastState == .mismatch { return }
            publish(stitcher, state: state, redraw: state == .appended)
        } else if let first = ScrollStitcher(image) {
            stitcher = first
            publish(first, state: .duplicate, redraw: true)
        } else { fail() }
    }

    private func publish(_ source: ScrollStitcher, state: ScrollStitcher.Result, redraw: Bool) {
        lastState = state
        let update = Update(height: source.height, canUndo: source.canUndo,
                            preview: redraw ? source.thumbnail(maxWidth: 128, maxHeight: 144) : nil,
                            state: state)
        DispatchQueue.main.async { [weak self] in self?.onUpdate?(update) }
    }

    func undo() {
        queue.async { [weak self] in
            guard let self, self.collecting.valid, let source = self.stitcher, source.undo() else { return }
            self.publish(source, state: .mismatch, redraw: true)
        }
    }

    func export(_ completion: @escaping @MainActor (Data?) -> Void) {
        queue.async { [weak self] in
            guard let self, self.valid.valid else { return }
            self.frozen = true
            let data = autoreleasepool { self.stitcher?.image().flatMap(CaptureEditor.pngData) }
            DispatchQueue.main.async { [weak self] in
                guard self?.valid.valid == true else { return }
                completion(data)
            }
        }
    }

    func stopCollecting() { collecting.cancel() }
    func invalidate() { stopCollecting(); valid.cancel() }
}

@available(macOS 14, *)
@MainActor final class ScrollCapture {
    private final class Controls: NSPanel {
        override var canBecomeKey: Bool { true }
        override var canBecomeMain: Bool { false }
    }
    private let screen: CaptureScreen
    private let region: CGRect
    private let pixels: CGRect
    private var frames = ScrollFrames()
    private let panel: Controls
    private let border: NSPanel
    private let preview = NSImageView()
    private let status = NSTextField(labelWithString: AppLanguage.text("正在准备…"))
    private let size = NSTextField(labelWithString: "")
    private let copy = MinimalButton(title: AppLanguage.text("复制"), target: nil, action: nil, style: .primary)
    private let undo = MinimalButton(title: AppLanguage.text("撤销"), target: nil, action: nil, style: .quiet)
    private let cancelButton = MinimalButton(title: AppLanguage.text("取消"), target: nil, action: nil, style: .quiet)
    private var monitor: Any?
    private var stream: SCStream?
    private var timeout: Timer?
    private var completion: ((Bool) -> Void)?
    private var stopped = false
    private var exporting = false
    private var ready = false
    private var height = 0

    // Align both edges inward in display pixels. Rescaling the viewport independently
    // each frame introduces fractional offsets that cannot be stitched losslessly.
    static func pixelRect(screen: CaptureScreen, region: CGRect) -> CGRect? {
        let scale = screen.scale
        guard scale > 0, screen.frame.contains(region), region.width >= 80, region.height >= 100 else { return nil }
        let x = ceil((region.minX - screen.frame.minX) * scale)
        let y = ceil((screen.frame.maxY - region.maxY) * scale)
        let w = floor((region.maxX - screen.frame.minX) * scale) - x
        let h = floor((screen.frame.maxY - region.minY) * scale) - y
        guard w >= 48, h >= 64, w <= 16384, h <= 8192, w * h <= 12_000_000 else { return nil }
        return CGRect(x: x, y: y, width: w, height: h)
    }

    init?(screen: CaptureScreen, region: CGRect) {
        guard let pixels = Self.pixelRect(screen: screen, region: region) else { return nil }
        self.screen = screen
        self.region = region
        self.pixels = pixels
        panel = Controls(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        border = NSPanel(contentRect: region.insetBy(dx: -2, dy: -2), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    }

    static func position(_ rect: CGRect, in area: CGRect) -> CGRect {
        let w: CGFloat = 350, h: CGFloat = 90
        var x = min(max(area.minX, rect.maxX - w), area.maxX - w)
        var y = rect.minY - h - 8
        if y < area.minY {
            if rect.maxY + h + 8 <= area.maxY { y = rect.maxY + 8 }
            else {
                if rect.maxX + w + 8 <= area.maxX { x = rect.maxX + 8 }
                else if rect.minX - w - 8 >= area.minX { x = rect.minX - w - 8 }
                y = min(area.maxY - h, max(area.minY, rect.maxY - h - 8))
            }
        }
        return CGRect(x: x, y: y, width: w, height: h)
    }

    func start(_ finish: @escaping (Bool) -> Void) {
        completion = finish
        let area = NSScreen.screens.first { $0.frame == screen.frame }?.visibleFrame ?? screen.frame
        for p in [border, panel] {
            p.isReleasedWhenClosed = false
            p.level = .screenSaver
            p.isOpaque = false
            p.hasShadow = false
            p.backgroundColor = .clear
            p.hidesOnDeactivate = false
            p.collectionBehavior = [.fullScreenAuxiliary, .stationary, .ignoresCycle]
            p.animationBehavior = .none
        }
        border.ignoresMouseEvents = true
        border.contentView?.wantsLayer = true
        border.contentView?.layer?.borderWidth = 2
        border.contentView?.layer?.borderColor = SketchPalette.blue.cgColor
        panel.appearance = NSAppearance(named: .aqua)
        panel.title = AppLanguage.text("滚动长截图")
        panel.setFrame(Self.position(region, in: area), display: false)
        let bar = CaptureToolbarSurface(frame: NSRect(origin: .zero, size: panel.frame.size))
        panel.contentView = bar
        preview.frame = NSRect(x: 9, y: 9, width: 64, height: 72)
        preview.imageScaling = .scaleProportionallyUpOrDown
        status.frame = NSRect(x: 83, y: 59, width: 257, height: 20)
        status.font = .systemFont(ofSize: 13, weight: .medium)
        size.frame = NSRect(x: 83, y: 40, width: 257, height: 17)
        size.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        size.textColor = .secondaryLabelColor
        for view in [preview, status, size] as [NSView] { bar.addSubview(view) }
        for (index, button) in [undo, cancelButton, copy].enumerated() {
            button.frame = NSRect(x: 80 + 88 * index, y: 8, width: 82, height: 29)
            button.target = self
            bar.addSubview(button)
        }
        copy.action = #selector(copyImage)
        undo.action = #selector(revert)
        cancelButton.action = #selector(cancel)
        copy.isEnabled = false
        undo.isEnabled = false
        border.orderFrontRegardless()
        panel.makeKeyAndOrderFront(nil)
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let handled = MainActor.assumeIsolated {
                guard let self, event.window === self.panel else { return false }
                let flags = event.modifierFlags.intersection([.command,.option,.shift,.control])
                switch (event.keyCode, flags) {
                case (53, []): self.cancel()
                case (36, []), (76, []), (8, .command): self.copyImage()
                case (6, .command): if !event.isARepeat { self.revert() }
                default: return false
                }
                return true
            }
            return handled ? nil : event
        }
        let ws = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification,
                     NSWorkspace.sessionDidResignActiveNotification, NSWorkspace.activeSpaceDidChangeNotification] {
            ws.addObserver(self, selector: #selector(environmentChanged(_:)), name: name, object: nil)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(environmentChanged(_:)),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(updateHint(_:)), name: name, object: panel)
        }
        prepare()
    }

    @objc private func environmentChanged(_ notification: Notification) { cancel() }
    @objc private func updateHint(_ notification: Notification? = nil) {
        guard ready else { return }
        size.stringValue = panel.isKeyWindow
            ? AppLanguage.text("{0} px · Enter 复制 · Esc 取消", String(height))
            : "\(height) px"
    }

    @objc private func retry() {
        guard stopped, !ready, completion != nil else { return }
        frames.invalidate()
        frames = ScrollFrames()
        stopped = false
        copy.title = AppLanguage.text("复制")
        copy.action = #selector(copyImage)
        copy.isEnabled = false
        message(AppLanguage.text("正在准备…"))
        prepare()
    }

    private func prepare() {
        frames.onUpdate = { [weak self, weak frames] value in
            guard let self, self.frames === frames else { return }
            self.show(value)
        }
        frames.onFailure = { [weak self, weak frames] error in
            guard let self, self.frames === frames else { return }
            self.interrupted(error)
        }
        armTimeout(10)
        requestWindows(retries: 2)
    }

    private func requestWindows(retries: Int) {
        SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: true) { [weak self, weak frames] content, error in
            DispatchQueue.main.async {
                guard let self, self.frames === frames, !self.stopped else { return }
                guard let content else { self.interrupted(error); return }
                self.begin(content, retries: retries)
            }
        }
    }

    private func begin(_ content: SCShareableContent, retries: Int) {
        guard let display = content.displays.first(where: { $0.displayID == screen.id }) else {
            interrupted(); return
        }
        // Other macos-x windows (including pins) are part of the visible desktop.
        // Only filter our controls. Never expose what is behind an unrelated pin.
        let overlays = content.windows.filter { Int($0.windowID) == panel.windowNumber || Int($0.windowID) == border.windowNumber }
        if region.intersects(panel.frame) && !overlays.contains(where: { Int($0.windowID) == panel.windowNumber }) {
            guard retries > 0 else { interrupted(); return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self, weak frames] in
                guard let self, self.frames === frames, !self.stopped else { return }
                self.requestWindows(retries: retries - 1)
            }
            return
        }
        let config = SCStreamConfiguration()
        config.sourceRect = pixels.applying(CGAffineTransform(scaleX: 1 / screen.scale, y: 1 / screen.scale))
        config.width = Int(pixels.width)
        config.height = Int(pixels.height)
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.colorSpaceName = CGColorSpace.sRGB
        config.showsCursor = false
        config.capturesAudio = false
        config.queueDepth = 3
        config.minimumFrameInterval = CMTime(value: 1, timescale: 8)
        let filter = SCContentFilter(display: display, excludingWindows: overlays)
        if #available(macOS 14.2, *) {
            config.includeChildWindows = true
            filter.includeMenuBar = true
        }
        let stream = SCStream(filter: filter, configuration: config, delegate: frames)
        self.stream = stream
        do {
            try stream.addStreamOutput(frames, type: .screen, sampleHandlerQueue: frames.queue)
            stream.startCapture { [weak self, weak stream] error in
                DispatchQueue.main.async {
                    guard let self, !self.stopped, self.stream === stream else { stream?.stopCapture(completionHandler: nil); return }
                    if let error { self.interrupted(error) }
                }
            }
        } catch { interrupted(error) }
    }

    private func armTimeout(_ seconds: TimeInterval) {
        timeout?.invalidate()
        timeout = Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.stopped { self.cancel() }
                else if self.ready { self.pause(AppLanguage.text("已停止滚动截图，可复制已有部分")) }
                else { self.interrupted() }
            }
        }
    }

    private func message(_ text: String) { status.stringValue = text; status.toolTip = text }
    private func show(_ update: ScrollFrames.Update) {
        guard completion != nil, !stopped || ready else { return }
        height = update.height
        ready = true
        if let image = update.preview { preview.image = NSImage(cgImage: image, size: .zero) }
        updateHint()
        // A join already in progress when Stop was pressed is also included in export.
        guard !stopped else { return }
        if update.preview != nil { armTimeout(120) }
        copy.isEnabled = true
        undo.isEnabled = update.canUndo
        switch update.state {
        case .mismatch: message(AppLanguage.text("未接上，请往回滚一点"))
        case .limit: pause(AppLanguage.text("已到上限，请复制"))
        default: message(AppLanguage.text("在框内缓慢向下滚动"))
        }
    }

    private func interrupted(_ error: Error? = nil) {
        guard !stopped, completion != nil else { return }
        if ready { pause(AppLanguage.text("截图中断，可复制已有部分")); return }
        if let error, case CaptureFailure.permission = CaptureFailure.screenCaptureError(error) {
            pause(AppLanguage.text("无法截图，请检查录屏权限"))
        } else {
            pause(AppLanguage.text("无法开始滚动截图，请重试"))
        }
        copy.title = AppLanguage.text("重试")
        copy.action = #selector(retry)
        copy.isEnabled = true
    }
    private func pause(_ text: String) {
        stopped = true
        frames.stopCollecting()
        stream?.stopCapture(completionHandler: nil)
        stream = nil
        undo.isEnabled = false
        message(text)
        armTimeout(ready ? 120 : 30)
    }

    @objc private func revert() {
        guard undo.isEnabled, !stopped else { return }
        undo.isEnabled = false
        frames.undo()
    }

    @objc private func copyImage() {
        guard ready, !exporting, completion != nil else { return }
        exporting = true
        copy.isEnabled = false
        pause(AppLanguage.text("正在处理…"))
        let revision = NSPasteboard.general.changeCount
        frames.export { [weak self] data in
            guard let self, self.completion != nil else { return }
            self.exporting = false
            self.copy.isEnabled = true
            guard NSPasteboard.general.changeCount == revision else {
                self.message(AppLanguage.text("剪贴板已更新，请重新复制。")); return
            }
            guard let data else { self.message(AppLanguage.text("复制失败")); return }
            let board = NSPasteboard.general
            board.clearContents()
            guard board.setData(data, forType: .png) else { self.message(AppLanguage.text("复制失败")); return }
            self.finish(true)
        }
    }

    @objc func cancel() { finish(false) }
    private func finish(_ copied: Bool) {
        guard let callback = completion else { return }
        completion = nil
        frames.invalidate()
        stopped = true
        stream?.stopCapture(completionHandler: nil)
        stream = nil
        timeout?.invalidate()
        if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        NotificationCenter.default.removeObserver(self)
        for p in [border, panel] { p.orderOut(nil); p.close() }
        callback(copied)
    }
}
