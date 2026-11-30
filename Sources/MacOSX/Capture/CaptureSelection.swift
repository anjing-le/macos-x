import MacOSXCore
import AppKit
import os

@MainActor final class CaptureSelection: NSObject {
    enum Mode { case screenshot, recording }
    enum Result { case copy(CGRect), pin(CGRect), shelf(CGRect), edit(CGRect), color(String), cancel }
    private final class Panel: NSPanel {
        var acceptsSelectionInput = true {
            didSet {
                guard oldValue != acceptsSelectionInput else { return }
                if acceptsSelectionInput { enableCursorRects() } else { disableCursorRects() }
            }
        }
        var onKey: ((NSEvent) -> Bool)?
        var onCopy: (() -> Void)?
        var onSelectAll: (() -> Void)?
        override var canBecomeKey: Bool { acceptsSelectionInput }
        override var canBecomeMain: Bool { false }
        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            if !event.modifierFlags.intersection([.command, .option]).isEmpty, onKey?(event) == true { return true }
            return super.performKeyEquivalent(with: event)
        }
        override func keyDown(with event: NSEvent) {
            if onKey?(event) != true { super.keyDown(with: event) }
        }
        @objc func copy(_ sender: Any?) { onCopy?() }
        override func selectAll(_ sender: Any?) { onSelectAll?() }
    }
    private enum Drag { case create(CGPoint), move(CGPoint, CGRect), resize(Int, CGPoint, CGRect) }
    private var panels = [NSPanel](), views = [SelectionView]()
    private var frames = [CaptureFrame]()
    private var selection = CGRect.null
    private var previousRegion: CGRect?
    private var candidates = [CGRect]()
    private var snappedWindow: CaptureWindow?
    private(set) var completedWindow: CaptureWindow?
    private var drag: Drag?
    private var dragMoved = false
    private var spaceDown = false
    private var spaceAnchor = CGPoint.zero
    private var spaceRegion = CGRect.null
    private var pointer = CGPoint.zero
    private var option = false, shiftDown = false, rgbFormat = false
    private var candidateIndex = 0
    private var completion: ((Result) -> Void)?
    var onEditorKey: ((NSEvent) -> Bool)?
    var onEditorCopy: (() -> Void)?
    var onEditorActivate: (() -> Void)?
    var onEditorRecognize: (() -> Void)?
    var onEditorCancel: (() -> Void)?
    var onAdjustmentStarted: (() -> Void)?
    var onSelectionTranslated: ((CGSize) -> Void)?
    var hasSession: Bool { !panels.isEmpty || completion != nil }
    private var acceptsInput = false
    private var mode: Mode = .screenshot
    private var recordingControls: NSPanel?
    private var copyMonitor: Any?
    private var awaitingEditor = false
    private var pendingCopy = false
    private var pendingRecognition = false
    private var copyingRange = false
    private static let copyLog = Logger(subsystem: "cc.anjing.macos-x",category: "capture-copy")

    private func installCopyMonitor() {
        guard mode == .screenshot, copyMonitor == nil else { return }
        // F1 owns Command-C/T for this session, before menu key equivalents or
        // a text field can consume it. No global listener or idle polling.
        copyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let handled = MainActor.assumeIsolated { (self?.handleRecognitionShortcut(event) ?? false) || (self?.handleCopyShortcut(event) ?? false) }
            return handled ? nil : event
        }
    }
    private func handleCopyShortcut(_ event: NSEvent) -> Bool {
        guard mode == .screenshot, completion != nil, !frames.isEmpty, event.keyCode == 8,
              event.modifierFlags.intersection([.command,.control,.option,.shift]) == .command else { return false }
        if !event.isARepeat {
            Self.copyLog.info("shortcut accepted waiting=\(self.awaitingEditor,privacy: .public) dragging=\(self.drag != nil,privacy: .public) valid_region=\(self.validRegion() != nil,privacy: .public)")
            copyPressed()
        }
        return true
    }
    @discardableResult func editorDidBecomeReady() -> Bool {
        awaitingEditor = false
        if pendingRecognition {
            pendingRecognition = false
            recognizePressed()
            return true
        }
        guard pendingCopy else { return false }
        pendingCopy = false
        copyPressed()
        return true
    }

    func present(_ frames: [CaptureFrame], mode: Mode = .screenshot, previousRegion: CGRect? = nil, windows: [CGRect] = [],
                 completion: @escaping (Result) -> Void) {
        dismiss()
        self.mode = mode
        snappedWindow = nil; completedWindow = nil
        self.frames = Array(frames.prefix(16)); self.previousRegion = previousRegion
        self.completion = completion
        acceptsInput = true
        pointer = NSEvent.mouseLocation
        option = NSEvent.modifierFlags.contains(.option); shiftDown = NSEvent.modifierFlags.contains(.shift)
        rgbFormat = false; candidateIndex = 0
        candidates = windows.prefix(256).map { CaptureSelectionGeometry.clamped($0, to: desktop) }.filter { !$0.isNull }
        guard !self.frames.isEmpty else { finish(.cancel); return }
        for frame in self.frames {
            let panel = Panel(contentRect: frame.screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
            panel.title = mode == .recording ? AppLanguage.text("选择录屏区域") : AppLanguage.text("截图"); panel.animationBehavior = .none
            panel.onKey = { [weak self] in self?.keyDown($0) ?? false }
            panel.onCopy = { [weak self] in self?.copyPressed() }
            panel.onSelectAll = { [weak self] in self?.selectFullScreen() }
            panel.level = .screenSaver; panel.isOpaque = true; panel.backgroundColor = .black
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            panel.isReleasedWhenClosed = false; panel.acceptsMouseMovedEvents = true
            let view = SelectionView(frame: CGRect(origin: .zero, size: frame.screen.frame.size), snapshot: frame)
            view.hint = mode == .recording ? AppLanguage.text("Enter 开始 · Esc 取消") : AppLanguage.text("点击编辑 · Enter / ⌘C 复制 · 拖动调整 · Esc 退出")
            view.recording = mode == .recording
            view.region = { [weak self] in self?.visibleRegion ?? .null }
            view.pointer = { [weak self] in self?.pointer ?? .zero }
            view.magnifierVisible = { [weak self] in self?.magnifierVisible ?? false }
            view.rgbFormat = { [weak self] in self?.rgbFormat ?? false }
            view.onPointer = { [weak self] in self?.pointerMoved($0) }
            view.cursorAt = { [weak self] in self?.cursor(at: $0) }
            view.onDown = { [weak self] point in self?.mouseDown(point) }
            view.onDrag = { [weak self] in self?.mouseDragged($0) }
            view.onUp = { [weak self] in self?.mouseUp($0) }
            view.onReset = { [weak self] in self?.resetOrCancel() }
            view.onKey = { [weak self] in self?.keyDown($0) ?? false }
            view.onFlags = { [weak self] in self?.flagsChanged($0) }
            view.onKeyUp = { [weak self] in if $0.keyCode == 49 { self?.releaseSpace() } }
            panel.contentView = view; panel.makeFirstResponder(view); panel.orderFrontRegardless()
            panels.append(panel); views.append(view)
        }
        let index = self.frames.firstIndex { $0.screen.frame.contains(pointer) } ?? 0
        panels[index].makeKeyAndOrderFront(nil)
        installCopyMonitor()
        NSApp.activate(ignoringOtherApps: true)
        refreshCursor()
    }

    func dismiss() {
        if let copyMonitor { NSEvent.removeMonitor(copyMonitor); self.copyMonitor = nil }
        completion = nil; acceptsInput = false; copyingRange = false
        clearEditorCallbacks()
        recordingControls?.orderOut(nil); recordingControls?.close(); recordingControls = nil
        panels.forEach { $0.orderOut(nil); $0.close() }
        panels.removeAll(); views.removeAll(); frames.removeAll(); candidates.removeAll()
        drag = nil; dragMoved = false; spaceDown = false; spaceRegion = .null; selection = .null; previousRegion = nil
    }

    func pinCurrentSelection() {
        guard mode == .screenshot, acceptsInput, let region = validRegion() else { return }
        finish(.pin(region))
    }

    func shelveCurrentSelection() {
        guard mode == .screenshot, acceptsInput, let region = validRegion() else { return }
        finish(.shelf(region))
    }

    private func targetWindow(for rect: CGRect) -> CaptureWindow? {
        frames.first?.windowTargets.first { CaptureSelectionGeometry.clamped($0.frame, to: desktop) == rect }
    }
    private var desktop: CGRect { frames.reduce(.null) { $0.union($1.screen.frame) } }
    private var hovered: CGRect { candidates.first { $0.contains(pointer) } ?? .null }
    private var visibleRegion: CGRect { selection.isNull ? hovered : selection }
    private var magnifierVisible: Bool { mode == .screenshot && acceptsInput && (option || selection.isNull || drag != nil) }
    private func step(at point: CGPoint) -> CGSize {
        guard let frame = frames.first(where: { $0.screen.frame.contains(point) }) ?? frames.first else { return CGSize(width: 1, height: 1) }
        return CGSize(width: frame.screen.frame.width / CGFloat(frame.image.width), height: frame.screen.frame.height / CGFloat(frame.image.height))
    }
    private func redraw() { views.forEach { $0.needsDisplay = true }; refreshCursor() }
    private func cursor(at point: CGPoint) -> NSCursor? {
        guard acceptsInput else { return nil }
        if spaceDown, drag != nil { return .closedHand }
        switch drag {
        case .move: return dragMoved ? .closedHand : .arrow
        case let .resize(handle, _, _): return SelectionView.resizeCursor(for: handle)
        case .create: return .crosshair
        case nil: break
        }
        guard !selection.isNull else { return .crosshair }
        if let handle = SelectionView.resizeHandle(at: point, in: selection) { return SelectionView.resizeCursor(for: handle) }
        return selection.contains(point) ? .arrow : .crosshair
    }
    private func refreshCursor() {
        guard acceptsInput, let index = frames.firstIndex(where: { $0.screen.frame.contains(pointer) }),
              views.indices.contains(index), views[index].window?.isKeyWindow == true else { return }
        views[index].refreshCursor(at: pointer)
    }
    private func pointerMoved(_ point: CGPoint) {
        guard acceptsInput else { return }
        pointer = point
        // A fixed idle selection changes no displayed pixels as the pointer moves.
        if selection.isNull || magnifierVisible { redraw() }
    }
    private func finish(_ result: Result) {
        if !acceptsInput {
            guard mode == .screenshot, completion != nil, !frames.isEmpty else { return }
            guard case .copy = result else { return }
        }
        let callback = completion
        if mode == .screenshot {
            let region = visibleRegion
            completedWindow = selection.isNull ? targetWindow(for: region) : snappedWindow
        }
        if case .copy(let region) = result {
            copyingRange = true
            // Retain the exact frozen range until the clipboard acknowledges
            // success; failed copies can retry without changing its identity.
            selection = region; snappedWindow = completedWindow; retainBackdrop()
        } else if case .edit = result {
            awaitingEditor = true
            retainBackdrop()
        } else if case .pin = result {
            retainBackdrop()
        } else if case .shelf = result {
            retainBackdrop()
        } else { dismiss() }
        callback?(result)
    }
    private func retainBackdrop() {
        // Keep the frozen desktop visible until the editor/pin is ready.
        acceptsInput = false; drag = nil; dragMoved = false; spaceDown = false; spaceRegion = .null
        views.forEach { $0.tracksPointer = false }
        for panel in panels { (panel as? Panel)?.acceptsSelectionInput = false; panel.acceptsMouseMovedEvents = false }
        redraw()
    }
    func clearEditorCallbacks() {
        onEditorKey = nil; onEditorCopy = nil; onEditorActivate = nil; onEditorRecognize = nil; onEditorCancel = nil; onAdjustmentStarted = nil; onSelectionTranslated = nil
        awaitingEditor = false; pendingCopy = false; pendingRecognition = false
    }
    func setEditing(_ editing: Bool) {
        if editing { retainBackdrop() } else { resume() }
    }
    func resume() {
        guard !panels.isEmpty, completion != nil else { return }
        acceptsInput = true
        pointer = NSEvent.mouseLocation
        views.forEach { $0.tracksPointer = true }
        for panel in panels { (panel as? Panel)?.acceptsSelectionInput = true; panel.acceptsMouseMovedEvents = true }
        let index = frames.firstIndex { $0.screen.frame.contains(NSEvent.mouseLocation) } ?? 0
        panels[index].makeKeyAndOrderFront(nil); panels[index].makeFirstResponder(views[index]); redraw()
    }
    func completeRangeCopy(error: String? = nil) {
        guard copyingRange else { return }
        if let error {
            copyingRange = false
            views.forEach { $0.hint = error }
            resume()
        } else { dismiss() }
    }
    func color(at point: CGPoint, rgb: Bool = false) -> String? {
        guard let frame = frames.first(where: { $0.screen.frame.contains(point) }),
              let sample = frame.sampler?.sample(globalPoint: point, in: frame.screen.frame) else { return nil }
        return rgb ? sample.rgb : sample.hex
    }
    private func validRegion() -> CGRect? {
        let value = CaptureSelectionGeometry.clamped(visibleRegion, to: desktop), unit = step(at: pointer)
        return !value.isNull && value.width >= unit.width && value.height >= unit.height ? value : nil
    }

    private func mouseDown(_ point: CGPoint) {
        guard acceptsInput else { return }
        pointer = point
        recordingControls?.orderOut(nil)
        // A click enters editing on release. Do not hide/lock the existing editor
        // until this gesture actually becomes a drag.
        dragMoved = false
        if !selection.isNull, let handle = SelectionView.resizeHandle(at: point, in: selection) {
            drag = .resize(handle, point, selection)
        } else if !selection.isNull, selection.contains(point) { drag = .move(point, selection) }
        else { drag = .create(point); selection = .null }
        redraw()
    }
    private func mouseDragged(_ point: CGPoint) {
        guard acceptsInput, let drag else { return }
        pointer = point
        if !dragMoved {
            let start: CGPoint
            switch drag {
            case .create(let point), .move(let point, _), .resize(_, let point, _): start = point
            }
            let distance = hypot(point.x - start.x, point.y - start.y)
            if case .resize = drag {
                guard distance > 0 else { return } // Keep single-pixel edge adjustments.
            } else if distance < 3 { return }
            dragMoved = true; onAdjustmentStarted?()
        }
        snappedWindow = nil
        if spaceDown, !spaceRegion.isNull {
            let previous = selection
            selection = CaptureSelectionGeometry.moved(spaceRegion, dx: point.x - spaceAnchor.x, dy: point.y - spaceAnchor.y, in: desktop)
            reportTranslation(from: previous)
            redraw(); return
        }
        switch drag {
        case let .create(start):
            selection = CaptureSelectionGeometry.clamped(CGRect(x: min(start.x, point.x), y: min(start.y, point.y),
                    width: abs(start.x - point.x), height: abs(start.y - point.y)), to: desktop)
        case let .move(start, original):
            let previous = selection
            selection = CaptureSelectionGeometry.moved(original, dx: point.x - start.x, dy: point.y - start.y, in: desktop)
            reportTranslation(from: previous)
        case let .resize(handle, start, original):
            let dx = point.x - start.x, dy = point.y - start.y
            var x0 = original.minX, x1 = original.maxX, y0 = original.minY, y1 = original.maxY
            if [0, 6, 7].contains(handle) { x0 += dx }; if [2, 3, 4].contains(handle) { x1 += dx }
            if [0, 1, 2].contains(handle) { y0 += dy }; if [4, 5, 6].contains(handle) { y1 += dy }
            selection = CaptureSelectionGeometry.clamped(CGRect(x: min(x0, x1), y: min(y0, y1), width: abs(x1 - x0), height: abs(y1 - y0)), to: desktop)
        }
        redraw()
    }
    private func reportTranslation(from previous: CGRect) {
        guard !previous.isNull, !selection.isNull else { return }
        let delta = CGSize(width: selection.minX - previous.minX, height: selection.minY - previous.minY)
        if delta != .zero { onSelectionTranslated?(delta) }
    }
    private func mouseUp(_ point: CGPoint) {
        guard acceptsInput, let drag else { return }
        mouseDragged(point)
        let wasMoved = dragMoved
        if case .create = drag, !wasMoved {
            selection = hovered; snappedWindow = targetWindow(for: selection)
        }
        self.drag = nil; dragMoved = false
        spaceDown = false; spaceRegion = .null
        if mode == .screenshot, !wasMoved {
            switch drag {
            case .create:
                // A new magnetized range needs its own crop, never the old editor.
                beginInlineEditing()
            case .move:
                if let onEditorActivate { onEditorActivate() }
                else { beginInlineEditing() }
            case .resize: redraw() // An edge click alone does not confirm.
            }
            return
        }
        let unit = step(at: point)
        if !selection.isNull && (selection.width < unit.width || selection.height < unit.height) { selection = .null }
        if snappedWindow == nil, let frame = frames.first(where: { $0.screen.frame.contains(selection) }) {
            let previous = selection
            selection = CaptureSelectionGeometry.pixelAligned(selection,in:frame.screen.frame,width:frame.image.width,height:frame.image.height)
            if case .move = drag { reportTranslation(from: previous) }
        }
        redraw(); beginInlineEditing(adjustmentStarted: wasMoved)
    }
    private func resetOrCancel() {
        guard acceptsInput else { return }
        if let onEditorCancel { onEditorCancel(); return }
        if !selection.isNull || drag != nil { selection = .null; snappedWindow = nil; drag = nil; recordingControls?.orderOut(nil); redraw() }
        else { finish(.cancel) }
    }
    private func releaseSpace() {
        guard spaceDown else { return }
        let dx = selection.isNull || spaceRegion.isNull ? 0 : selection.minX - spaceRegion.minX
        let dy = selection.isNull || spaceRegion.isNull ? 0 : selection.minY - spaceRegion.minY
        switch drag {
        case let .create(start): drag = .create(CGPoint(x: start.x + dx, y: start.y + dy))
        case .move: drag = .move(pointer, selection)
        case let .resize(handle, _, _): drag = .resize(handle, pointer, selection)
        case nil: break
        }
        spaceDown = false; spaceRegion = .null
    }
    private func selectFullScreen() {
        guard acceptsInput else { return }
        if let frame = frames.first(where: { $0.screen.frame.contains(pointer) }) ?? frames.first {
            snappedWindow = nil
            selection = selection == frame.screen.frame && frames.count > 1 ? desktop : frame.screen.frame
            drag = nil; spaceDown = false; spaceRegion = .null; redraw(); beginInlineEditing()
        }
    }
    private func flagsChanged(_ flags: NSEvent.ModifierFlags) {
        guard acceptsInput else { return }
        option = flags.contains(.option)
        let nextShift = flags.contains(.shift)
        if nextShift && !shiftDown && magnifierVisible { rgbFormat.toggle() }
        shiftDown = nextShift; redraw()
    }
    private func keyDown(_ event: NSEvent) -> Bool {
        if handleRecognitionShortcut(event) || handleCopyShortcut(event) { return true }
        if copyingRange, event.keyCode == 53 {
            let callback = completion
            dismiss(); callback?(.cancel); return true
        }
        guard acceptsInput else { return false }
        if mode == .screenshot, drag == nil, onEditorKey?(event) == true { return true }
        let command = event.modifierFlags.contains(.command), shift = event.modifierFlags.contains(.shift)
        if mode == .recording {
            if event.keyCode == 48 || event.keyCode == 125,
               let panel=recordingControls,panel.isVisible,let bar=panel.contentView as? RecordingStartBar {
                bar.focusOptions(backwards:shift); return true
            }
            if [36, 76].contains(event.keyCode) { startRecordingPressed(nil); return true }
            if event.keyCode == 8 || (event.keyCode == 17 && command) { return true }
        }
        switch event.keyCode {
        case 53: finish(.cancel)
        case 36, 76: copyPressed()
        case 8 where command: copyPressed()
        case 8 where event.modifierFlags.contains(.option):
            if let frame = frames.first(where: { $0.screen.frame.contains(pointer) }),
               let sample = frame.sampler?.sample(globalPoint: pointer, in: frame.screen.frame) {
                finish(.color(rgbFormat ? sample.rgb : sample.hex))
            }
        case 17 where command: pinCurrentSelection()
        case 0 where command: selectFullScreen()
        case 15 where !command:
            if let previousRegion { snappedWindow = nil; selection = CaptureSelectionGeometry.clamped(previousRegion, to: desktop); drag = nil; redraw(); beginInlineEditing() }
        case 48:
            let matches = candidates.filter { $0.contains(pointer) }
            let choices = matches.isEmpty ? candidates : matches
            if !choices.isEmpty {
                candidateIndex = (candidateIndex + (shift ? choices.count - 1 : 1)) % choices.count
                selection = choices[candidateIndex]; snappedWindow = targetWindow(for: selection); drag = nil; redraw(); beginInlineEditing()
            }
        case 49:
            if drag != nil {
                if !spaceDown { spaceDown = true; spaceAnchor = pointer; spaceRegion = selection }
            } else if let region = validRegion() {
                if mode == .recording { selection = region; beginInlineEditing() }
                else {
                    if selection.isNull { selection = region; snappedWindow = targetWindow(for: region) }
                    finish(.edit(region))
                }
            }
        case 123...126:
            snappedWindow = nil
            guard let region = validRegion() else { return true }
            let unit = step(at: CGPoint(x: region.midX, y: region.midY))
            if command || shift { selection = CaptureSelectionGeometry.adjusted(region, key: event.keyCode, enlarge: command, step: unit, in: desktop) }
            else { selection = CaptureSelectionGeometry.moved(region,
                dx: event.keyCode == 123 ? -unit.width : event.keyCode == 124 ? unit.width : 0,
                dy: event.keyCode == 125 ? -unit.height : event.keyCode == 126 ? unit.height : 0, in: desktop) }
            drag = nil; redraw()
            beginInlineEditing(translation: command || shift ? nil : CGSize(width: selection.minX - region.minX, height: selection.minY - region.minY))
        default: return false
        }
        return true
    }

    private func beginInlineEditing(adjustmentStarted: Bool = false, translation: CGSize? = nil) {
        guard drag == nil, !selection.isNull, let region = validRegion() else { return }
        if mode == .recording { showRecordingControls(at: region); return }
        if !adjustmentStarted { onAdjustmentStarted?() }
        if let translation, translation != .zero { onSelectionTranslated?(translation) }
        // Keep the complete tool strip while replacing the crop from frozen pixels.
        finish(.edit(region))
    }
    @objc private func startRecordingPressed(_ sender: Any?) {
        guard mode == .recording, let region = validRegion() else { return }
        recordingControls?.orderOut(nil)
        finish(.edit(region))
    }
    @discardableResult func confirmRecordingSelection() -> Bool {
        guard mode == .recording, acceptsInput, completion != nil, drag == nil,
              recordingControls != nil, validRegion() != nil else { return false }
        startRecordingPressed(nil)
        return true
    }
    private func showRecordingControls(at region: CGRect) {
        let bounds = frames.first?.screen.frame ?? desktop
        let size = CGSize(width: min(RecordingStartBar.expandedSize.width, bounds.width), height: RecordingStartBar.expandedSize.height)
        let x = min(max(region.maxX - size.width, bounds.minX), bounds.maxX - size.width)
        let below = region.minY - size.height - 10
        let y = below >= bounds.minY ? below : min(region.maxY + 10, bounds.maxY - size.height)
        let panel: NSPanel
        if let existing = recordingControls { panel = existing }
        else {
            let control = Panel(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: false)
            control.title = AppLanguage.text("开始录屏"); control.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
            control.animationBehavior = .none; control.isReleasedWhenClosed = false
            control.isOpaque = false; control.backgroundColor = .clear; control.hasShadow = false
            control.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            control.onKey = { [weak self] in self?.keyDown($0) ?? false }
            let bar = RecordingStartBar(target: self, start: #selector(startRecordingPressed(_:)),
                cancel: #selector(cancelRecordingPressed(_:)))
            bar.frame = CGRect(origin: .zero, size: size)
            bar.autoresizingMask = [.width, .height]
            control.contentView = bar; control.initialFirstResponder = bar
            panel = control; recordingControls = control
        }
        let expandedFrame=CGRect(origin:CGPoint(x:x,y:y),size:size)
        if let bar=panel.contentView as? RecordingStartBar {
            bar.resetPresentation()
            bar.onExpansionChanged = { [weak panel] expanded in
                guard let panel,panel.isVisible else { return }
                let frame=RecordingStartBar.presentationFrame(expanded:expanded,in:expandedFrame)
                panel.setFrame(frame,display:true)
            }
        }
        panel.setFrame(RecordingStartBar.presentationFrame(expanded:false,in:expandedFrame),display:true)
        panel.makeKeyAndOrderFront(nil)
    }
    @objc private func cancelRecordingPressed(_ sender: Any?) {
        guard mode == .recording else { return }
        finish(.cancel)
    }
    private func handleRecognitionShortcut(_ event: NSEvent) -> Bool {
        guard mode == .screenshot, completion != nil, !frames.isEmpty, event.keyCode == 17,
              event.modifierFlags.intersection([.command,.control,.option,.shift]) == .command else { return false }
        if !event.isARepeat { recognizePressed() }
        return true
    }
    private func recognizePressed() {
        guard mode == .screenshot, !copyingRange, completion != nil, let region = validRegion() else { return }
        pendingCopy = false
        if drag != nil {
            pendingRecognition = true
            mouseUp(pointer)
            if pendingRecognition, !awaitingEditor { recognizePressed() }
            return
        }
        if awaitingEditor { pendingRecognition = true; return }
        pendingRecognition = false
        if let onEditorRecognize { onEditorRecognize() }
        else {
            pendingRecognition = true
            if selection.isNull { selection = region; snappedWindow = targetWindow(for: region) }
            finish(.edit(region))
        }
    }
    private func copyPressed() {
        guard mode == .screenshot, !copyingRange, completion != nil, let region = validRegion() else { return }
        pendingRecognition = false
        if drag != nil {
            pendingCopy = true
            mouseUp(pointer)
            if pendingCopy, !awaitingEditor { copyPressed() }
            return
        }
        if awaitingEditor { pendingCopy = true; return }
        pendingCopy = false; pendingRecognition = false
        if let onEditorCopy { onEditorCopy() } else { finish(.copy(region)) }
    }
}

@MainActor private final class SelectionView: NSView {
    var hint = ""
    var recording = false
    private let snapshot: CaptureFrame
    private let displayImage: NSImage
    private let creationTiming = CaptureTiming()
    private var firstDraw = true
    private var tracking: NSTrackingArea?
    private var cursorTracking: NSTrackingArea?
    var tracksPointer = true {
        didSet { if oldValue != tracksPointer { updateTrackingAreas() } }
    }
    var region: (() -> CGRect)?
    var pointer: (() -> CGPoint)?
    var magnifierVisible: (() -> Bool)?
    var rgbFormat: (() -> Bool)?
    var onPointer: ((CGPoint) -> Void)?
    var cursorAt: ((CGPoint) -> NSCursor?)?
    var onDown: ((CGPoint) -> Void)?
    var onDrag: ((CGPoint) -> Void)?
    var onUp: ((CGPoint) -> Void)?
    var onReset: (() -> Void)?
    var onKey: ((NSEvent) -> Bool)?
    var onFlags: ((NSEvent.ModifierFlags) -> Void)?
    var onKeyUp: ((NSEvent) -> Void)?
    override var acceptsFirstResponder: Bool { true }
    init(frame: CGRect, snapshot: CaptureFrame) {
        self.snapshot = snapshot; displayImage = NSImage(cgImage: snapshot.image, size: snapshot.screen.frame.size)
        super.init(frame: frame)
    }
    required init?(coder: NSCoder) { nil }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking); self.tracking = nil }
        if let cursorTracking { removeTrackingArea(cursorTracking); self.cursorTracking = nil }
        guard tracksPointer else { return }
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
        tracking = area; addTrackingArea(area)
        // AppKit does not support cursorUpdate with activeAlways. Keep cursor
        // refresh in the key window while movement still works across displays.
        let cursorArea = NSTrackingArea(rect: .zero, options: [.cursorUpdate, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: nil)
        cursorTracking = cursorArea; addTrackingArea(cursorArea)
    }
    // Tracking owns hover feedback; a blanket crosshair cursor rect would
    // overwrite the edge cursor on entry or when AppKit refreshes cursor state.
    func refreshCursor(at point: CGPoint) { if tracksPointer { cursorAt?(point)?.set() } }
    override func cursorUpdate(with event: NSEvent) { refreshCursor(at: global(event)) }
    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }
    private func global(_ event: NSEvent) -> CGPoint { window?.convertPoint(toScreen: event.locationInWindow) ?? .zero }
    override func mouseMoved(with event: NSEvent) { let point = global(event); onPointer?(point); refreshCursor(at: point) }
    override func mouseDown(with event: NSEvent) { window?.makeKey(); window?.makeFirstResponder(self); onDown?(global(event)); refreshCursor(at: global(event)) }
    override func mouseDragged(with event: NSEvent) { onDrag?(global(event)); refreshCursor(at: global(event)) }
    override func mouseUp(with event: NSEvent) { onUp?(global(event)); refreshCursor(at: global(event)) }
    override func rightMouseDown(with event: NSEvent) { onReset?() }
    override func flagsChanged(with event: NSEvent) { onFlags?(event.modifierFlags) }
    override func keyDown(with event: NSEvent) { if onKey?(event) != true { super.keyDown(with: event) } }
    override func keyUp(with event: NSEvent) { onKeyUp?(event) }
    /// Share this exact hit test with mouseDown so a resize cursor always means
    /// the same edge can actually be dragged. Corners win over neighboring edges.
    static func resizeHandle(at point: CGPoint, in rect: CGRect) -> Int? {
        guard !rect.isNull, !rect.isInfinite, rect.width > 0, rect.height > 0,
              point.x.isFinite, point.y.isFinite, rect.insetBy(dx: -7, dy: -7).contains(point) else { return nil }
        let corners: [(Int, CGPoint)] = [(0, CGPoint(x: rect.minX, y: rect.minY)), (2, CGPoint(x: rect.maxX, y: rect.minY)),
            (4, CGPoint(x: rect.maxX, y: rect.maxY)), (6, CGPoint(x: rect.minX, y: rect.maxY))]
        if let corner = corners.filter({ abs($0.1.x - point.x) <= 7 && abs($0.1.y - point.y) <= 7 })
            .min(by: { hypot($0.1.x - point.x, $0.1.y - point.y) < hypot($1.1.x - point.x, $1.1.y - point.y) }) { return corner.0 }
        let edges: [(Int, CGFloat)] = [(1, abs(point.y - rect.minY)), (3, abs(point.x - rect.maxX)),
                (5, abs(point.y - rect.maxY)), (7, abs(point.x - rect.minX))]
        return edges.filter { $0.1 <= 7 }.min { $0.1 < $1.1 }?.0
    }
    private static let resizeCursors: [NSCursor] = {
        if #available(macOS 15.0, *) {
            let positions: [NSCursor.FrameResizePosition] = [.bottomLeft, .bottom, .bottomRight, .right, .topRight, .top, .topLeft, .left]
            return positions.map { NSCursor.frameResize(position: $0, directions: .all) }
        }
        let rising = diagonalCursor(rising: true), falling = diagonalCursor(rising: false)
        return [rising, .resizeUpDown, falling, .resizeLeftRight, rising, .resizeUpDown, falling, .resizeLeftRight]
    }()
    static func resizeCursor(for handle: Int) -> NSCursor { resizeCursors[handle] }
    private static func diagonalCursor(rising: Bool) -> NSCursor {
        let image = NSImage(size: CGSize(width: 24, height: 24), flipped: false) { _ in
            NSGraphicsContext.saveGraphicsState(); defer { NSGraphicsContext.restoreGraphicsState() }
            if !rising { let transform = AffineTransform(translationByX: 24, byY: 0); var mirrored = transform; mirrored.scale(x: -1, y: 1); (mirrored as NSAffineTransform).concat() }
            let path = NSBezierPath(); path.lineCapStyle = .round; path.lineJoinStyle = .round
            path.move(to: CGPoint(x: 5, y: 5)); path.line(to: CGPoint(x: 19, y: 19))
            path.move(to: CGPoint(x: 5, y: 11)); path.line(to: CGPoint(x: 5, y: 5)); path.line(to: CGPoint(x: 11, y: 5))
            path.move(to: CGPoint(x: 13, y: 19)); path.line(to: CGPoint(x: 19, y: 19)); path.line(to: CGPoint(x: 19, y: 13))
            NSColor.white.setStroke(); path.lineWidth = 4.5; path.stroke()
            NSColor.black.setStroke(); path.lineWidth = 2; path.stroke(); return true
        }
        return NSCursor(image: image, hotSpot: CGPoint(x: 12, y: 12))
    }
    static func handles(_ rect: CGRect) -> [CGRect] {
        [(rect.minX, rect.minY), (rect.midX, rect.minY), (rect.maxX, rect.minY), (rect.maxX, rect.midY),
         (rect.maxX, rect.maxY), (rect.midX, rect.maxY), (rect.minX, rect.maxY), (rect.minX, rect.midY)]
            .map { CGRect(x: $0.0 - 3, y: $0.1 - 3, width: 6, height: 6) }
    }
    override func draw(_ dirtyRect: NSRect) {
        let drawingTiming = firstDraw ? CaptureTiming() : nil
        defer {
            if let drawingTiming {
                drawingTiming.record("selection-first-draw")
                creationTiming.record("selection-created-to-drawn")
                firstDraw = false
            }
        }
        displayImage.draw(in: bounds)
        let globalRegion = region?() ?? .null, overlap = globalRegion.intersection(snapshot.screen.frame)
        let local = overlap.offsetBy(dx: -snapshot.screen.frame.minX, dy: -snapshot.screen.frame.minY)
        let shade = NSBezierPath(rect: bounds); if !overlap.isNull { shade.appendRect(local) }
        shade.windingRule = .evenOdd; NSColor.black.withAlphaComponent(0.3).setFill(); shade.fill()
        if !overlap.isNull {
            if recording {
                let outline = SketchPencil.outline(in: local, radius: 3)
                outline.setLineDash([6, 4], count: 2, phase: 0)
                SketchPencil.stroke(outline, color: SketchPalette.coral, width: 2)
            } else {
                NSColor.white.setStroke(); let outline = NSBezierPath(rect: local); outline.lineWidth = 1; outline.stroke()
            }
            for handle in Self.handles(globalRegion) {
                let rect = handle.offsetBy(dx: -snapshot.screen.frame.minX, dy: -snapshot.screen.frame.minY)
                NSColor.white.setFill(); rect.fill()
                (recording ? SketchPalette.coral : NSColor.controlAccentColor).setStroke(); NSBezierPath(rect: rect).stroke()
            }
            label("\(Int((globalRegion.width * CGFloat(snapshot.image.width) / snapshot.screen.frame.width).rounded())) × \(Int((globalRegion.height * CGFloat(snapshot.image.height) / snapshot.screen.frame.height).rounded()))",
                  at: CGPoint(x: max(8, local.minX), y: min(bounds.maxY - 26, local.maxY + 6)))
        }
        let point = pointer?() ?? .zero
        if magnifierVisible?() == true, snapshot.screen.frame.contains(point),
           let sampler = snapshot.sampler, let sample = sampler.sample(globalPoint: point, in: snapshot.screen.frame), let patch = sampler.magnifier(sample: sample) {
            let cursor = CGPoint(x: point.x - snapshot.screen.frame.minX, y: point.y - snapshot.screen.frame.minY)
            let box = CGRect(x: min(max(8, cursor.x + 22), bounds.maxX - 162), y: min(max(8, cursor.y - 196), bounds.maxY - 192), width: 154, height: 184)
            NSColor.black.withAlphaComponent(0.88).setFill(); NSBezierPath(roundedRect: box, xRadius: 8, yRadius: 8).fill()
            let pixels = CGRect(x: box.minX + 11, y: box.maxY - 143, width: 132, height: 132)
            NSGraphicsContext.current?.imageInterpolation = .none
            NSImage(cgImage: patch, size: CGSize(width: 11, height: 11)).draw(in: pixels)
            NSColor.white.setStroke(); NSBezierPath(rect: CGRect(x: pixels.midX - 6, y: pixels.midY - 6, width: 12, height: 12)).stroke()
            label("\(sample.pixelX), \(sample.pixelY)", at: CGPoint(x: box.minX + 11, y: box.minY + 25), background: false)
            label(rgbFormat?() == true ? sample.rgb : sample.hex, at: CGPoint(x: box.minX + 11, y: box.minY + 7), background: false)
        }
        label(hint, at: CGPoint(x: max(12, bounds.midX - 115), y: 24))
    }
    private func label(_ value: String, at point: CGPoint, background: Bool = true) {
        let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedSystemFont(ofSize: 11, weight: .medium), .foregroundColor: NSColor.white]
        let rect = CGRect(origin: point, size: (value as NSString).size(withAttributes: attributes))
        if background { NSColor.black.withAlphaComponent(0.7).setFill(); NSBezierPath(roundedRect: rect.insetBy(dx: -6, dy: -4), xRadius: 5, yRadius: 5).fill() }
        (value as NSString).draw(in: rect, withAttributes: attributes)
    }
}
