import AppKit
import MacOSXCore
@preconcurrency import Vision

/// A single, user-initiated scan. Nothing is copied until a result is chosen.
@MainActor
final class CapturePinQR: NSObject, NSPopoverDelegate {
    private let clipboard: NSPasteboard
    private let revision: Int
    private let ticket = CaptureImageService.Ticket()
    private let popover = NSPopover()
    private let panel = SketchSurface(frame: .zero)
    private var request: VNDetectBarcodesRequest?
    private var values: [String] = []
    var onDismiss: (() -> Void)?

    init(clipboard: NSPasteboard) {
        self.clipboard = clipboard
        revision = clipboard.changeCount
        super.init()
        popover.animates = false
        popover.behavior = .transient
        popover.delegate = self
        let controller = NSViewController()
        controller.view = panel
        popover.contentViewController = controller
        showMessage(AppLanguage.text("正在识别二维码…"))
    }

    func start(image: CGImage, transform: CapturePinTransform, anchor: NSView, queue: DispatchQueue) {
        let request = VNDetectBarcodesRequest()
        request.symbologies = [.qr]
        self.request = request
        let ticket = ticket
        // Let AppKit finish dismissing the pin's context menu first.
        DispatchQueue.main.async { [weak self, weak anchor] in
            guard let self, ticket.valid, let anchor, let window = anchor.window, window.isVisible else { return }
            let screen = window.screen?.visibleFrame ?? window.frame
            let rect = anchor.convert(window.convertFromScreen(screen), from: nil).intersection(anchor.bounds)
            guard !rect.isEmpty else { self.dismiss(); return }
            self.popover.show(relativeTo: rect, of: anchor, preferredEdge: .maxY)
        }
        queue.async { [weak self] in
            let result: Result<[String], Error> = autoreleasepool {
                Result {
                    // Bound Vision input even on long scrolling text pins.
                    guard ticket.valid,
                          let source = CaptureRaster.downsample(image, maximumPixels: 4_000_000),
                          ticket.valid, let pixels = transform.render(source), ticket.valid
                    else { throw CaptureFailure.cancelled }
                    try VNImageRequestHandler(cgImage: pixels, options: [:]).perform([request])
                    var seen = Set<Data>()
                    return (request.results ?? []).sorted {
                        $0.boundingBox.midY == $1.boundingBox.midY
                            ? $0.boundingBox.midX < $1.boundingBox.midX
                            : $0.boundingBox.midY > $1.boundingBox.midY
                    }.compactMap { item in
                        guard let text = item.payloadStringValue, !text.isEmpty,
                              seen.insert(Data(text.utf8)).inserted else { return nil }
                        return text
                    }
                }
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, ticket.valid else { return }
                self.request = nil
                switch result {
                case .success(let values) where !values.isEmpty: self.showChoices(values)
                case .success: self.finish(AppLanguage.text("未识别到二维码"))
                case .failure: self.finish(AppLanguage.text("二维码识别失败，请重试"))
                }
            }
        }
    }

    func dismiss() {
        guard ticket.valid else { return }
        ticket.cancel()
        request?.cancel()
        request = nil
        values.removeAll()
        popover.delegate = nil
        if popover.isShown { popover.close() }
        onDismiss?()
        onDismiss = nil
    }

    func popoverDidClose(_ notification: Notification) {
        dismiss()
    }

    private func finish(_ message: String) {
        values.removeAll()
        showMessage(message)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) { [weak self] in self?.dismiss() }
    }

    private func showMessage(_ message: String) {
        let label = NSTextField(labelWithString: message)
        label.textColor = SketchPalette.ink
        label.sizeToFit()
        label.setFrameOrigin(NSPoint(x: 14, y: 12))
        panel.subviews = [label]
        popover.contentSize = NSSize(width: label.frame.width + 28, height: label.frame.height + 24)
    }

    private func showChoices(_ results: [String]) {
        values = results
        let rowHeight: CGFloat = 42
        let height = rowHeight * CGFloat(min(4, results.count))
        let scroll = NSScrollView(frame: NSRect(x: 8, y: 7, width: 316, height: height))
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = results.count > 4
        scroll.autohidesScrollers = true
        let list = NSView(frame: NSRect(x: 0, y: 0, width: 296, height: rowHeight * CGFloat(results.count)))
        for (index, value) in results.enumerated() {
            let y = list.frame.height - CGFloat(index + 1) * rowHeight
            let preview = value.components(separatedBy: .controlCharacters).joined(separator: " ")
            let label = NSTextField(labelWithString: preview)
            label.frame = NSRect(x: 6, y: y + 12, width: 220, height: 18)
            label.textColor = SketchPalette.ink
            label.lineBreakMode = .byTruncatingMiddle
            label.toolTip = preview
            let copy = MinimalButton(title: AppLanguage.text("复制"), target: self, action: #selector(copyValue), style: .standard)
            copy.frame = NSRect(x: 234, y: y + 6, width: 62, height: 30)
            copy.tag = index
            copy.setAccessibilityHelp(preview)
            list.addSubview(label)
            list.addSubview(copy)
        }
        scroll.documentView = list
        panel.subviews = [scroll]
        popover.contentSize = NSSize(width: 332, height: height + 14)
        list.scroll(NSPoint(x: 0, y: list.frame.height - height))
    }

    @objc private func copyValue(_ sender: NSButton) {
        guard ticket.valid, values.indices.contains(sender.tag) else { return }
        guard clipboard.changeCount == revision else {
            finish(AppLanguage.text("剪贴板已更新，请重新复制。"))
            return
        }
        let value = values[sender.tag]
        clipboard.clearContents()
        let copied = clipboard.setString(value, forType: .string)
        finish(copied ? AppLanguage.text("已复制二维码内容") : AppLanguage.text("复制失败"))
    }
}
