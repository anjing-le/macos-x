import MacOSXCore
import AppKit
import os

@MainActor
final class CaptureModule: NSObject {
    var onPermissionNeeded: (() -> Void)?
    var onStatusChange: ((String) -> Void)?
    private let logger = Logger(subsystem:"cc.anjing.macos-x",category:"capture-pin")
    private let images: CaptureImageService
    private let selection = CaptureSelection()
    private var cancelScroll: (() -> Void)?
    private let pins = CapturePins()
    private let shelf = CaptureShelf()
    private var shelfAfterEditor = false
    private var recorderStorage: AnyObject?
    @available(macOS 13, *) private var recorder: CaptureRecorder {
        if let current = recorderStorage as? CaptureRecorder { return current }
        let current = CaptureRecorder()
        recorderStorage = current
        return current
    }
    private let recordingPresentation = RecordingPresentation()
    private let work = DispatchQueue(label: "cc.anjing.macos-x.capture.actions", qos: .userInitiated)
    private let status = NSTextField(wrappingLabelWithString: AppLanguage.text("未启用"))
    private var editor: CaptureEditor?
    private var running = false
    private var generation: UInt64 = 0
    private var captureRevision: UInt64 = 0
    private var captureTicket: CaptureImageService.Ticket?
    // Includes capture acquisition and export, when no selection/editor accepts
    // input yet. Repeated pin shortcuts must not fall back to old clipboard data.
    private var snapshotReady: (() -> Void)?
    private var captureInProgress = false
    private var editorPending = false, pinAfterEditor = false
    private var clipboardInFlight = false
    private var lastRegion: CGRect?
    private var copiedRegion: (changeCount: Int, frame: CGRect)?
    private enum RecordingState { case idle, choosing, starting, recording, finishing }
    private var recordingState: RecordingState = .idle
    private var recordingRevision: UInt64 = 0
    private var terminating = false
    private lazy var view: NSView = buildSettings()
    var settingsView: NSView { view }
    var isRecording: Bool { recordingState != .idle }
    var updateRestartBlockReason: String? {
        if isRecording { return AppLanguage.text("请先结束录屏并等待保存完成，再更新。") }
        if captureInProgress || editorPending || clipboardInFlight || editor != nil || selection.hasSession || pins.hasUpdateSensitiveContent {
            return AppLanguage.text("请先保存或关闭当前截图和贴图，再更新。")
        }
        return nil
    }
    /// Observed success in this process; a later actual refusal clears it.
    /// Never persisted or inferred from the permission UI/preflight alone.
    private(set) var hasConfirmedScreenCaptureAccess = false

    override convenience init() { self.init(images: CaptureImageService()) }
    init(images: CaptureImageService) {
        self.images = images
        super.init()
        pins.showsOutline = UserDefaults.standard.bool(forKey: "capture.pin-outline")
        pins.onStatus = { [weak self] in self?.setStatus($0) }
        shelf.onStatus = { [weak self] in self?.setStatus($0) }
        shelf.onPin = { [weak self] image, frame in
            guard let self else { return }
            guard self.pins.canAdd else { self.shelf.showMessage(AppLanguage.text("桌面最多 8 张贴图，请先关闭一张。")); return }
            self.pins.add(image, at: frame)
        }
        recordingPresentation.onStop = { [weak self] in self?.toggleRecording() }
    }
    func start() {
        guard !running, !terminating else { return }
        running = true
        shelf.start()
        recordingPresentation.resume()
        setStatus(recordingState == .idle ? AppLanguage.text("已就绪") : AppLanguage.text("正在保存录屏…"))
    }
    func stop() {
        cancelScroll?()
        running = false; generation &+= 1
        shelf.stop(); shelfAfterEditor = false
        images.cancel(); captureTicket?.cancel(); captureTicket = nil
        finishSnapshot()
        selection.dismiss(); editor?.close(); editor = nil; pins.closeAll(); lastRegion = nil
        copiedRegion = nil
        captureInProgress = false
        editorPending = false; pinAfterEditor = false
        if recordingState == .choosing { recordingState = .idle }
        if recordingState != .idle { recordingState = .finishing }
        recordingPresentation.dismiss()
        if #available(macOS 13, *) { recorder.stop() }
        setStatus(recordingState == .idle ? AppLanguage.text("已停用") : AppLanguage.text("正在保存录屏…"))
    }

    /// AppDelegate should return terminateLater and reply only after this callback.
    /// This also cancels region selection before it can start a new stream.
    func prepareToTerminate(completion: @escaping () -> Void) {
        terminating = true
        stop()
        if #available(macOS 13, *) { recorder.stop(completion: completion) } else { completion() }
    }

    @discardableResult
    func capture(snapshotReady: (() -> Void)? = nil) -> Bool {
        guard running, !terminating, cancelScroll == nil, recordingState != .choosing else { return false }
        finishSnapshot()
        self.snapshotReady = snapshotReady
        captureRevision &+= 1; let expected = generation, captureRevision = captureRevision
        selection.dismiss(); editor?.close(); editor = nil
        captureInProgress = true
        shelf.setSuspended(true); shelfAfterEditor = false
        editorPending = false; pinAfterEditor = false
        let timing = CaptureTiming()
        let screens = screenDescriptors()
        setStatus(AppLanguage.text("正在截图…"))
        let priority = screens.first { $0.frame.contains(NSEvent.mouseLocation) }?.id
        captureTicket = images.capture(screens, ownWindowIDs: CaptureImageService.localWindowIDs(),prioritizing: priority) { [weak self] result in
            MainActor.assumeIsolated {
                guard let self, self.running, self.generation == expected, self.captureRevision == captureRevision else { return }
                switch result {
                case .failure(let error): self.finishSnapshot(); self.captureInProgress = false; self.shelf.setSuspended(false); self.handle(error)
                case .success(let frames):
                    timing.record("f1-pixels-ready")
                    self.hasConfirmedScreenCaptureAccess = true
                    self.setStatus(AppLanguage.text("⌘C 复制 · ⌥C 取色 · Esc 取消"))
                    self.selection.present(frames, previousRegion: self.lastRegion,
                                           windows: frames.first?.windows ?? []) { [weak self] result in
                        guard let self, self.running, self.generation == expected, self.captureRevision == captureRevision else { return }
                        if case .copy = result {
                            // A new visible range replaces any previous crop UI.
                            self.editor?.onClose = nil; self.editor?.close(); self.editor = nil
                            self.editorPending = false; self.pinAfterEditor = false; self.shelfAfterEditor = false
                        }
                        // F1 freezes the visible desktop, including decorations,
                        // hover UI and occlusion. Every action crops those same
                        // pixels; a later live-window mask must not trim them.
                        self.finishSelection(result, frames: frames, generation: expected, revision: captureRevision)
                    }
                    timing.record("f1-selection-submitted")
                    self.finishSnapshot()
                }
            }
        }
        return true
    }

    private func finishSnapshot() {
        let completion = snapshotReady; snapshotReady = nil
        completion?()
    }

    private func finishSelection(_ result: CaptureSelection.Result, frames: [CaptureFrame],
                                 generation expected: UInt64, revision: UInt64) {
        let region: CGRect
        switch result {
        case .cancel: captureTicket?.cancel(); editor?.close(); editor = nil; captureInProgress = false; shelf.setSuspended(false); shelfAfterEditor = false; setStatus(AppLanguage.text("已取消截图。")); return
        case .color(let value):
            editor?.close(); editor = nil
            captureInProgress = false
            shelf.setSuspended(false)
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(value, forType: .string)
            setStatus(AppLanguage.text("已复制 {0}", String(describing: (value)))); return
        case .copy(let rect), .pin(let rect), .shelf(let rect), .edit(let rect): region = rect
        }
        let ticket = captureTicket
        if case .edit = result { editorPending = true }
        let clipboardRevision: Int?
        if case .copy = result { clipboardRevision = NSPasteboard.general.changeCount } else { clipboardRevision = nil }
        setStatus(AppLanguage.text("正在处理…"))
        work.async { [weak self] in
            guard ticket?.valid == true else { return }
            let image = autoreleasepool { CaptureImageService.composite(frames, selection: region) }
            let data: Data?
            if case .copy = result, let image { data = autoreleasepool { CaptureEditor.pngData(image) } }
            else { data = nil }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.running, self.generation == expected,
                      self.captureRevision == revision, ticket?.valid == true else { return }
                guard let image else {
                    self.captureInProgress = false; self.editorPending = false; self.pinAfterEditor = false; self.shelfAfterEditor = false
                    if case .copy = result {
                        self.captureInProgress = true
                        self.selection.completeRangeCopy(error: AppLanguage.text("截图处理失败 · 可调整范围重试，Esc 退出"))
                        self.handle(CaptureFailure.oversized); return
                    }
                    self.selection.dismiss(); self.shelf.setSuspended(false); self.handle(CaptureFailure.oversized); return
                }
                switch result {
                case .copy:
                    self.captureInProgress = false
                    guard let data else {
                        self.captureInProgress = true
                        self.selection.completeRangeCopy(error: AppLanguage.text("截图编码失败 · ⌘C 重试，Esc 退出"))
                        self.setStatus(AppLanguage.text("截图编码失败，未修改剪贴板。")); return
                    }
                    guard NSPasteboard.general.changeCount == clipboardRevision else {
                        self.captureInProgress = true
                        self.selection.completeRangeCopy(error: AppLanguage.text("剪贴板已更新，请重新复制。"))
                        self.setStatus(AppLanguage.text("剪贴板已更新，请重新复制。")); return
                    }
                    NSPasteboard.general.clearContents()
                    guard NSPasteboard.general.setData(data, forType: .png) else {
                        self.captureInProgress = true
                        self.selection.completeRangeCopy(error: AppLanguage.text("复制失败 · ⌘C 重试，Esc 退出"))
                        self.setStatus(AppLanguage.text("复制失败。")); return
                    }
                    self.copiedRegion = (NSPasteboard.general.changeCount, region)
                    self.lastRegion = region
                    self.logger.info("range copy written png_bytes=\(data.count,privacy: .public)")
                    self.selection.completeRangeCopy()
                    self.shelf.setSuspended(false)
                    self.setStatus(AppLanguage.text("已复制截图。"))
                case .pin:
                    self.lastRegion = region
                    self.pins.add(image, at: region) { [weak self] shown in
                        guard let self, self.running, self.generation == expected, self.captureRevision == revision else { return }
                        self.captureInProgress = false; self.selection.dismiss(); self.shelf.setSuspended(false)
                        if !shown { self.setStatus(AppLanguage.text("贴图创建失败。")) }
                    }
                case .shelf:
                    self.shelf.add(image) { [weak self] saved in
                        guard let self, self.running, self.generation == expected, self.captureRevision == revision else { return }
                        self.captureInProgress = false; self.selection.dismiss(); self.shelf.setSuspended(false)
                        if !saved { self.openEditor(image, at: region) }
                    }
                case .edit:
                    self.openEditor(image, at: region)
                    self.editorPending = false
                    if self.selection.editorDidBecomeReady() { self.pinAfterEditor = false }
                    if self.shelfAfterEditor { self.shelfAfterEditor = false; self.shelve(); return }
                    if self.pinAfterEditor { self.pinAfterEditor = false; self.editor?.pinCurrentImage() }
                case .color, .cancel: break
                }
            }
        }
    }

    /// The configured global pin action follows the current screenshot session.
    /// Clipboard pinning remains available once that session has ended.
    func pinReceivedImage(_ image: CGImage) {
        guard running, !terminating else { return }
        pins.add(image)
    }
    func pin() {
        guard running, !terminating, cancelScroll == nil, recordingState != .choosing else { return }
        logger.info("F3 editor=\(self.editor != nil) capture_active=\(self.captureInProgress) pending=\(self.editorPending) capacity_available=\(self.pins.canAdd)")
        if pins.applyActiveEdit() { return }
        guard pins.canAdd else { logger.info("pin rejected: capacity"); setStatus("最多 8 张贴图，请先关闭一张。"); return }
        if editorPending { pinAfterEditor = true; shelfAfterEditor = false }
        else if let editor { editor.pinCurrentImage() }
        else if captureInProgress { selection.pinCurrentSelection() }
        else { pinClipboard() }
    }

    func shelve() {
        guard running, !terminating, cancelScroll == nil, recordingState != .choosing else { return }
        if shelf.focusIfAlreadyOpen() { return }
        guard shelf.canAdd else {
            if !shelf.showForKeyboard() { shelf.showMessage(AppLanguage.text("晾衣杆正在处理或已满，请稍后重试或整理。")) }; return
        }
        if editorPending { shelfAfterEditor = true; pinAfterEditor = false }
        else if let editor {
            editor.renderForShelf { [weak self] image, done in
                guard let self else { done(false); return }
                self.shelf.add(image, completion: done)
            }
        } else if captureInProgress { selection.shelveCurrentSelection() }
        else if pins.shelveActive({ [weak self] image, done in
            guard let self else { done(false); return }; self.shelf.add(image, completion: done)
        }) { return }
        else { pinClipboard(toShelf: true) }
    }

    func pinClipboard(toShelf: Bool = false) {
        guard running, !terminating, !clipboardInFlight else { return }
        if !toShelf, pins.restoreLastClosed() { return }
        let expected = generation, revision = captureRevision
        let board = NSPasteboard.general
        let placement = copiedRegion.flatMap { $0.changeCount == board.changeCount ? $0.frame : nil }
        let formats: [NSPasteboard.PasteboardType] = [.png,.tiff,.init("public.jpeg"),.init("public.heic")]
        var candidates = [Data](), bytes = 0
        let ownDocument = !toShelf && board.data(forType:.init("cc.anjing.macos-x.text-document")) == Data([1])
        for format in ownDocument ? [] : formats {
            guard let data = board.data(forType:format), !data.isEmpty,
                  data.count <= 64_000_000 - bytes else { continue }
            candidates.append(data); bytes += data.count
        }
        let text = toShelf ? nil : board.string(forType:.string)
        let rich = toShelf ? nil : board.data(forType:.rtf).flatMap { $0.count <= 4_000_000 ? $0 : nil }
        let html = toShelf ? nil : board.data(forType:.html).flatMap { $0.count <= CaptureTextDocument.maximumRichBytes ? $0 : nil }
        logger.info("clipboard candidates=\(candidates.count) image_bytes=\(bytes) text_characters=\(text?.count ?? 0) rtf_bytes=\(rich?.count ?? 0) html_bytes=\(html?.count ?? 0)")
        guard !candidates.isEmpty || text?.isEmpty == false || rich != nil || html != nil else {
            if toShelf { if !shelf.showForKeyboard() { shelf.showMessage(AppLanguage.text("剪贴板里没有可收纳的图片。")) } }
            else { handle(CaptureFailure.emptyClipboard) }; return
        }
        clipboardInFlight = true
        work.async { [weak self] in
            let decoded = autoreleasepool { CaptureClipboardContent.decode(images:candidates,text:text,rtf:rich,html:html) }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.clipboardInFlight = false
                guard self.running, self.generation == expected, self.captureRevision == revision else { return }
                if case .document(let document) = decoded {
                    self.logger.info("clipboard document characters=\(document.attributed.length)")
                    self.pins.add(document)
                } else if case let .image(image,isText) = decoded {
                    self.logger.info("clipboard decoded width=\(image.width) height=\(image.height) text=\(isText)")
                    var frame = placement
                    // Text cards need readable point sizes, rather than the 480-point image thumbnail cap.
                    if isText {
                        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
                        let available = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1000, height: 700)
                        let scale = min(1, min((available.width - 64) / CGFloat(image.width),
                                               (available.height - 64) / CGFloat(image.height)))
                        let size = CGSize(width: CGFloat(image.width) * max(0.1, scale),
                                          height: CGFloat(image.height) * max(0.1, scale))
                        frame = CGRect(x: available.midX - size.width / 2, y: available.midY - size.height / 2,
                                       width: size.width, height: size.height)
                    }
                    if toShelf { self.shelf.add(image) { _ in } }
                    else { self.pins.add(image, at: frame) }
                }
                else { self.logger.info("clipboard decode rejected: unsupported or bounded content"); self.setStatus("剪贴板内容无法解析或超过大小限制，未创建贴图。") }
            }
        }
    }

    func togglePins() {
        guard running, !terminating else { return }
        pins.toggleAll()
    }

    func toggleRecording() {
        guard cancelScroll == nil else { return }
        guard #available(macOS 13, *) else {
            handle(CaptureFailure.message(AppLanguage.text("录屏需要 macOS 13 或更高版本。")))
            return
        }
        guard running, !terminating else { return }
        if recordingState == .recording || recordingState == .starting {
            recordingState = .finishing; recordingPresentation.saving(); setStatus(AppLanguage.text("正在保存录屏…"))
            recorder.stop(); return
        }
        if recordingState == .choosing {
            selection.confirmRecordingSelection()
            return
        }
        guard recordingState == .idle else { return }
        guard let screen = screenDescriptors().first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? screenDescriptors().first else {
            handle(CaptureFailure.unavailable); return
        }
        captureRevision &+= 1
        selection.dismiss(); editor?.close(); editor = nil
        captureInProgress = false; editorPending = false; pinAfterEditor = false
        recordingState = .choosing; recordingRevision &+= 1
        let expected = generation, revision = recordingRevision
        setStatus(AppLanguage.text("选择录屏区域 · Esc 取消"))
        captureTicket = images.capture([screen], ownWindowIDs: CaptureImageService.localWindowIDs()) { [weak self] result in
            MainActor.assumeIsolated {
                guard let self, self.running, !self.terminating, self.generation == expected,
                      self.recordingRevision == revision, self.recordingState == .choosing else { return }
                switch result {
                case .failure(let error): self.recordingState = .idle; self.handle(error)
                case .success(let frames):
                    self.hasConfirmedScreenCaptureAccess = true
                    self.selection.present(frames, mode: .recording, windows: frames.first?.windows ?? []) { [weak self] result in
                        guard let self, self.running, !self.terminating, self.generation == expected,
                              self.recordingRevision == revision, self.recordingState == .choosing else { return }
                        self.selection.dismiss(); self.captureTicket = nil
                        guard case .edit(let region) = result else {
                            self.recordingState = .idle; self.setStatus(AppLanguage.text("已取消录屏。")); return
                        }
                        self.startRecording(screen: screen, region: region, generation: expected, revision: revision)
                    }
                }
            }
        }
    }

    @available(macOS 13, *) private func startRecording(screen: CaptureScreen, region: CGRect, generation expected: UInt64, revision: UInt64) {
        // File-system work is deferred until explicit Start; never hold the UI
        // or create files while the user is only selecting a region.
        setStatus(AppLanguage.text("正在启动录屏…"))
        let folder = recordingPresentation.recordingDirectory
        let audioOptions = RecordingAudioOptions(defaults: .standard)
        let quality = RecordingQuality.load(from: .standard)
        work.async { [weak self] in
            let result: Swift.Result<URL, Error> = Swift.Result {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let formatter = DateFormatter(); formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
                return folder.appendingPathComponent(AppLanguage.text("录屏 {0} {1}.mp4", String(describing: (formatter.string(from: Date()))), String(describing: (UUID().uuidString.prefix(6)))))
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.running, !self.terminating, self.generation == expected,
                      self.recordingRevision == revision, self.recordingState == .choosing else { return }
                guard case .success(let url) = result else {
                    self.recordingState = .idle
                    if case .failure(let error) = result { self.handle(error) }; return
                }
                self.recordingState = .starting; self.setStatus(AppLanguage.text("正在启动录屏…"))
                self.recorder.start(screen: screen, region: region, destination: url, audioOptions: audioOptions, quality: quality, started: { [weak self] result in
                    MainActor.assumeIsolated {
                        guard let self, self.recordingRevision == revision else { return }
                        switch result {
                        case .failure(let error):
                            self.recordingState = .idle
                            self.recordingPresentation.completed(nil, announce: false)
                            if self.running, !self.terminating, self.generation == expected { self.handle(error) }
                        case .success:
                            if !self.running || self.terminating || self.generation != expected || self.recordingState == .finishing {
                                self.recordingState = .finishing; self.recorder.stop()
                            } else {
                                self.hasConfirmedScreenCaptureAccess = true
                                self.recordingState = .recording
                                self.recordingPresentation.began()
                                self.setStatus(AppLanguage.text("录屏中"))
                            }
                        }
                    }
                }, finished: { [weak self] url, error in
                    MainActor.assumeIsolated {
                        guard let self, self.recordingRevision == revision else { return }
                        self.recordingState = .idle
                        self.recordingPresentation.completed(url, announce: self.running && !self.terminating && self.generation == expected)
                        guard self.running, !self.terminating, self.generation == expected else { return }
                        if let error, case CaptureFailure.permission = CaptureFailure.screenCaptureError(error) {
                            self.hasConfirmedScreenCaptureAccess = false
                        }
                        if url != nil {
                            if let error { self.setStatus(AppLanguage.text("录屏已保留：{0}", String(describing: (error.localizedDescription)))) }
                            else { self.setStatus(AppLanguage.text("已保存录屏")) }
                        } else { self.handle(error ?? CaptureFailure.message(AppLanguage.text("录屏未生成可保存的画面。"))) }
                    }
                })
            }
        }
    }

    private func openEditor(_ image: CGImage, at region: CGRect) {
        if let editor {
            editor.replaceSelectionImage(image, at: region)
            return
        }
        let editor = CaptureEditor(image: image, selectionFrame: region)
        let expected = generation, revision = captureRevision
        if #available(macOS 14, *) {
            editor.onScrollCapture = { [weak self, weak editor] rect in
                guard let self, let editor, self.editor === editor, self.running,
                      self.generation == expected, self.captureRevision == revision else { return nil }
                guard self.recordingState == .idle else { return AppLanguage.text("请先结束录屏。") }
                guard rect.width >= 80, rect.height >= 100,
                      let screen = self.screenDescriptors().first(where: { $0.frame.contains(rect) }) else {
                    return AppLanguage.text("请在同一屏幕内框选较大的滚动区域。")
                }
                guard let session = ScrollCapture(screen: screen, region: rect) else {
                    return AppLanguage.text("选区过大，请缩小范围。")
                }
                self.cancelScroll = { session.cancel() }
                editor.onClose = nil
                editor.close()
                self.editor = nil
                self.selection.dismiss()
                self.captureInProgress = true
                self.captureTicket?.cancel()
                self.captureTicket = nil
                session.start { [weak self] copied in
                    guard let self, self.generation == expected, self.captureRevision == revision else { return }
                    self.cancelScroll = nil
                    self.captureInProgress = false
                    self.shelf.setSuspended(false)
                    if copied {
                        self.lastRegion = rect
                        self.copiedRegion = nil
                    }
                    self.setStatus(copied ? AppLanguage.text("已复制截图。") : AppLanguage.text("已取消。"))
                }
                return nil
            }
        }
        editor.onCopied = { [weak self, weak editor] in
            guard let self, self.running, self.generation == expected,
                  self.captureRevision == revision, self.editor === editor else { return }
            self.copiedRegion = (NSPasteboard.general.changeCount, editor?.selectionFrame ?? region)
        }
        editor.onExport = { [weak self, weak editor] in
            guard let self, self.running, self.generation == expected,
                  self.captureRevision == revision, self.editor === editor else { return }
            self.lastRegion = editor?.selectionFrame ?? region
        }
        editor.onPin = { [weak self, weak editor] image in
            guard let self, self.running, self.generation == expected,
                  self.captureRevision == revision, self.editor === editor else { return }
            self.lastRegion = editor?.selectionFrame ?? region
            self.pins.add(image, at: editor?.selectionFrame ?? region) { [weak self, weak editor] shown in
                guard let self, self.running, self.generation == expected, self.captureRevision == revision,
                      let editor, self.editor === editor else { return }
                editor.close()
                if !shown { self.setStatus(AppLanguage.text("贴图创建失败。")) }
            }
        }
        editor.colorAtPointer = { [weak self] rgb in self?.selection.color(at: NSEvent.mouseLocation, rgb: rgb) }
        editor.onReselect = { [weak self, weak editor] in
            guard let self, let editor, self.editor === editor else { return }
            editor.onClose = nil; editor.close(); self.editor = nil
            self.selection.clearEditorCallbacks(); self.selection.resume()
        }
        editor.onClose = { [weak self, weak editor] in
            guard let self, self.editor === editor else { return }
            self.editor = nil; self.captureInProgress = false; self.selection.dismiss(); self.shelf.setSuspended(false)
        }
        editor.onEditingChanged = { [weak self] editing in self?.selection.setEditing(editing) }
        selection.onEditorKey = { [weak editor] in editor?.handleSelectionKey($0) ?? false }
        selection.onEditorCopy = { [weak editor] in editor?.copyCurrentImage() }
        selection.onEditorActivate = { [weak editor] in editor?.activateEditing() }
        selection.onEditorRecognize = { [weak editor] in editor?.copyRecognizedText() }
        selection.onEditorCancel = { [weak editor] in editor?.close() }
        selection.onAdjustmentStarted = { [weak editor] in editor?.beginRegionAdjustment() }
        selection.onSelectionTranslated = { [weak editor] delta in editor?.translateSelection(by: delta) }
        self.editor = editor; editor.present()
        setStatus(AppLanguage.text("Enter / ⌘C 复制"))
    }
    private func handle(_ error: Error) {
        let error = CaptureFailure.screenCaptureError(error)
        if case CaptureFailure.permission = error { hasConfirmedScreenCaptureAccess = false }
        setStatus(error.localizedDescription)
        if case CaptureFailure.permission = error { onPermissionNeeded?() }
    }
    private func setStatus(_ value: String) {
        status.stringValue = value
        status.isHidden = [AppLanguage.text("未启用"), AppLanguage.text("已就绪"), AppLanguage.text("已停用"), AppLanguage.text("录屏中"), AppLanguage.text("已保存录屏")].contains(value)
        onStatusChange?(value)
    }
    private func screenDescriptors() -> [CaptureScreen] {
        NSScreen.screens.compactMap { screen in
            guard let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? UInt32 else { return nil }
            return CaptureScreen(id: id, frame: screen.frame, scale: screen.backingScaleFactor)
        }
    }
    @objc private func setPinOutline(_ sender: NSButton) {
        pins.showsOutline = sender.state == .on
        UserDefaults.standard.set(pins.showsOutline, forKey: "capture.pin-outline")
    }
    @objc private func setRecordingAudio(_ sender: NSButton) {
        var options = RecordingAudioOptions(defaults: .standard)
        if sender.tag == 0 { options.system = sender.state == .on }
        else { options.microphone = sender.state == .on }
        options.save(to: .standard)
    }
    private func buildSettings() -> NSView {
        status.font = .systemFont(ofSize: 12); status.textColor = .secondaryLabelColor
        status.preferredMaxLayoutWidth = 600
        status.isHidden = [AppLanguage.text("未启用"), AppLanguage.text("已就绪"), AppLanguage.text("已停用"), AppLanguage.text("录屏中"), AppLanguage.text("已保存录屏")].contains(status.stringValue)
        let outline = MinimalToggle(title: AppLanguage.text("贴图白光边缘"), target: self, action: #selector(setPinOutline(_:)))
        outline.identifier = .init("capture-pin-outline")
        outline.state = pins.showsOutline ? .on : .off
        let hint = NSTextField(wrappingLabelWithString: AppLanguage.text("开启后，贴图显示白色柔光边缘；复制与保存不带边缘。选中贴图后，空格切换编辑状态。"))
        hint.identifier = .init("capture-pin-help")
        hint.font = .systemFont(ofSize: 12); hint.textColor = .secondaryLabelColor
        hint.preferredMaxLayoutWidth = 600
        if #unavailable(macOS 11) {
            let stack = NSStackView(views: [outline, hint, status])
            stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 14
            return stack
        }
        let options = RecordingAudioOptions(defaults: .standard)
        let audioButtons = [AppLanguage.text("系统声音"), AppLanguage.text("麦克风")].enumerated().map { index, title in
            let button = MinimalToggle(title: title, target: self, action: #selector(setRecordingAudio(_:)))
            button.tag = index; button.font = .systemFont(ofSize: 13)
            button.state = (index == 0 ? options.system : options.microphone) ? .on : .off
            button.identifier = .init(index == 0 ? "recording-system-audio" : "recording-microphone")
            button.setAccessibilityLabel(AppLanguage.text("录屏：保留{0}", String(describing: (title))))
            button.toolTip = index == 0 ? AppLanguage.text("下次录屏保留电脑播放的声音；不包含麦克风。") : AppLanguage.text("下次录屏录制默认麦克风；开始录制时才请求授权。")
            return button
        }
        let audioRow = NSStackView(views: audioButtons); audioRow.spacing = 12
        audioRow.identifier = .init("capture-recording-audio")
        let stack = NSStackView(views: [outline, hint, recordingPresentation.settingsView, audioRow, status])
        stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 14
        recordingPresentation.settingsView.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        return stack
    }
}
