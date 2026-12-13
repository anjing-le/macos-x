import MacOSXCore
import AppKit
import os
@preconcurrency import ScreenCaptureKit

/// Metadata-only, monotonic stage timings; never records pixels or window titles.
struct CaptureTiming {
    private static let logger = Logger(subsystem: "cc.anjing.macos-x", category: "capture-latency")
    private let start = DispatchTime.now().uptimeNanoseconds
    func record(_ stage: String) {
        let milliseconds = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
        Self.logger.info("\(stage, privacy: .public) elapsed_ms=\(milliseconds, privacy: .public)")
    }
}

struct CaptureScreen: Equatable {
    let id: CGDirectDisplayID
    let frame: CGRect // AppKit global points, including negative display origins
    let scale: CGFloat
}

struct CaptureWindow {
    let id: CGWindowID
    let frame: CGRect
}

struct CaptureFrame {
    let screen: CaptureScreen
    let image: CGImage
    let windows: [CGRect]
    let windowTargets: [CaptureWindow]
    let sampler: CapturePixelSampler?

    init(screen: CaptureScreen, image: CGImage, windows: [CGRect] = [], sampler: CapturePixelSampler? = nil, windowTargets: [CaptureWindow] = []) {
        self.screen = screen; self.image = image; self.windows = windows; self.sampler = sampler; self.windowTargets = windowTargets
    }
}

enum CaptureFailure: LocalizedError {
    case permission, cancelled, unavailable, oversized, emptyClipboard
    case message(String)
    /// Only ScreenCaptureKit's documented refusal is an authorization failure.
    /// A false CoreGraphics preflight is advisory, not a capture result.
    static func screenCaptureError(_ error: Error) -> Error {
        guard #available(macOS 12.3, *) else { return error }
        let value = error as NSError
        return value.domain == SCStreamErrorDomain && value.code == SCStreamError.Code.userDeclined.rawValue
            ? CaptureFailure.permission : error
    }
    var errorDescription: String? {
        switch self {
        case .permission: return AppLanguage.text("需要屏幕录制权限；授权后再试。")
        case .cancelled: return AppLanguage.text("已取消。")
        case .unavailable: return AppLanguage.text("当前没有可捕获的显示器。")
        case .oversized: return AppLanguage.text("图像超过内存上限，请选择较小区域。")
        case .emptyClipboard: return AppLanguage.text("剪贴板没有可贴出的图像或文字。")
        case .message(let value): return value
        }
    }
}

/// Serial, latest-request-wins capture. Issued screenshot calls cannot be
/// cancelled by macOS 14, so their callback must return before another begins.
/// At most one screenshot request and 32 million desktop pixels are retained.
final class CaptureImageService {
    final class Ticket: @unchecked Sendable {
        private let lock = NSLock()
        private var cancelled = false
        func cancel() { lock.lock(); cancelled = true; lock.unlock() }
        var valid: Bool { lock.lock(); defer { lock.unlock() }; return !cancelled }
    }
    private struct Request {
        let timing: CaptureTiming
        let screens: [CaptureScreen]
        let window: CaptureWindow?
        let frozenFrames: [CaptureFrame]?
        let ownWindowIDs: Set<CGWindowID>
        let priorityDisplay: CGDirectDisplayID?
        let ticket: Ticket
        let completion: (Result<[CaptureFrame], Error>) -> Void
    }
    /// Accessed only on the serial capture queue. The next native screenshot can
    /// run while this queue prepares the previous image's immutable sampler.
    private final class DisplayFrames {
        var frames: [CaptureFrame] = []
        var finished = false
        var windows = [CaptureWindow]()
    }
    private static let windowBackground = CGColor(gray: 1, alpha: 1)
    private static let transparentWindowBackground = CGColor(gray: 0, alpha: 0)
    private let queue = DispatchQueue(label: "cc.anjing.macos-x.capture.images", qos: .userInitiated)
    private var pending: Request?
    private var busy = false
    private var latest: Ticket?
    private let lock = NSLock()
    private let reuseDisplayMetadata: Bool
    #if !MX_COMPAT
    private var displayCache: (screens: [CaptureScreen], displays: [SCDisplay])?

    #endif
    init(reuseDisplayMetadata: Bool = true) { self.reuseDisplayMetadata = reuseDisplayMetadata }

    @discardableResult
    func capture(_ screens: [CaptureScreen], window: CaptureWindow? = nil, frozenFrames: [CaptureFrame]? = nil, ownWindowIDs: Set<CGWindowID> = [], prioritizing priorityDisplay: CGDirectDisplayID? = nil,
                 completion: @escaping (Result<[CaptureFrame], Error>) -> Void) -> Ticket {
        let ticket = Ticket()
        let timing = CaptureTiming()
        lock.lock(); latest?.cancel(); latest = ticket; lock.unlock()
        queue.async { [self] in
            pending = Request(timing: timing, screens: screens, window: window, frozenFrames: frozenFrames, ownWindowIDs: ownWindowIDs, priorityDisplay: priorityDisplay, ticket: ticket, completion: completion)
            beginNext()
        }
        return ticket
    }

    func cancel() {
        lock.lock(); latest?.cancel(); latest = nil; lock.unlock()
        queue.async { [self] in
            pending = nil
            #if !MX_COMPAT
            displayCache = nil
            #endif
        }
    }

    private func beginNext() {
        guard !busy, let request = pending else { return }
        pending = nil
        guard request.ticket.valid else { beginNext(); return }
        busy = true
        request.timing.record("request-start")
        #if MX_COMPAT
        guard CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess() else {
            finish(request, .failure(CaptureFailure.permission)); return
        }
        let windows = Self.windowRegions(primaryTop: request.screens.first?.frame.maxY ?? 0, ownWindowIDs: request.ownWindowIDs)
        if let target = request.window {
            guard windows.contains(where: { $0.id == target.id && $0.frame == target.frame }),
                  let screen = request.screens.first(where: { $0.frame.intersects(target.frame) }),
                  let shape = CGWindowListCreateImage(.null, .optionIncludingWindow, target.id, [.boundsIgnoreFraming, .bestResolution]) else {
                finish(request, .failure(CaptureFailure.unavailable)); return
            }
            let output: CGImage?
            if let frozen = request.frozenFrames {
                let region = target.frame.intersection(frozen.reduce(CGRect.null) { $0.union($1.screen.frame) })
                output = Self.composite(frozen, selection: target.frame).flatMap {
                    CaptureRaster.frozenWindow($0, region: region, window: target.frame, shape: shape)
                }
            } else { output = CaptureRaster.opaqueWhite(shape) }
            guard let image = output else { finish(request, .failure(CaptureFailure.unavailable)); return }
            let descriptor = CaptureScreen(id: screen.id, frame: target.frame, scale: CGFloat(image.width) / target.frame.width)
            finish(request, .success([CaptureFrame(screen: descriptor, image: image)]))
            return
        }
        let total = request.screens.reduce(CGFloat(0)) { $0 + $1.frame.width * $1.frame.height * $1.scale * $1.scale }
        let factor = min(1, 32_000_000 / max(1, total))
        var frames = [CaptureFrame]()
        for screen in request.screens {
            guard request.ticket.valid, let full = CGDisplayCreateImage(screen.id),
                  let image = CaptureRaster.downsample(full, maximumPixels: Int(CGFloat(full.width * full.height) * factor)) else {
                finish(request, .failure(CaptureFailure.unavailable)); return
            }
            frames.append(CaptureFrame(screen: screen, image: image, windows: windows.map(\.frame),
                                       sampler: CapturePixelSampler(image: image, tiled: true), windowTargets: windows))
        }
        finish(request, frames.isEmpty ? .failure(CaptureFailure.unavailable) : .success(frames))
        #else
        beginModern(request)
        #endif
    }

    #if !MX_COMPAT
    private func beginModern(_ request: Request) {
        if request.window == nil, let cached = displayCache, cached.screens == request.screens {
            request.timing.record("display-metadata-reused")
            captureDisplays(request,displays: cached.displays)
            return
        }
        let contentTiming = CaptureTiming()
        // An already-selected window may be behind our frozen selection
        // panels. Resolve its exact ID without an onscreen-only filter;
        // geometry validation and isolated capture still apply below.
        SCShareableContent.getExcludingDesktopWindows(true, onScreenWindowsOnly: request.window == nil) { [weak self] content, error in
            self?.queue.async { [weak self] in
                guard let self else { return }
                contentTiming.record("shareable-content")
                guard request.ticket.valid else { self.finish(request, .failure(CaptureFailure.cancelled)); return }
                guard let content else { self.finish(request, .failure(error ?? CaptureFailure.unavailable)); return }
                if let window = request.window {
                    self.captureWindow(request, target: window, content: content)
                    return
                }
                let displays = content.displays.filter { display in request.screens.contains { $0.id == display.displayID } }
                if self.reuseDisplayMetadata, request.screens.count <= 16,
                   request.screens.allSatisfy({ screen in displays.contains { $0.displayID == screen.id } }) {
                    self.displayCache = (request.screens, displays)
                }
                self.captureDisplays(request,displays: displays)
            }
        }
    }

    private func captureDisplays(_ request: Request, displays: [SCDisplay]) {
        let totalPixels = request.screens.reduce(CGFloat(0)) { $0 + $1.frame.width * $1.frame.height * $1.scale * $1.scale }
        let reduction = min(1,sqrt(32_000_000 / max(1,totalPixels)))
        let order = request.screens.filter { $0.id == request.priorityDisplay } + request.screens.filter { $0.id != request.priorityDisplay }
        let state = DisplayFrames()
        // Issue the time-sensitive native call first. This metadata query runs
        // on the same serial worker while macOS obtains the first image.
        captureDisplay(request,displays: displays,screens: order,index: 0,reduction: reduction,state: state)
        let timing = CaptureTiming()
        state.windows = Self.windowRegions(primaryTop: request.screens.first?.frame.maxY ?? 0,ownWindowIDs: request.ownWindowIDs)
        timing.record("window-metadata")
    }

    private func captureDisplay(_ request: Request, displays: [SCDisplay], screens: [CaptureScreen],
                                index: Int, reduction: CGFloat, state: DisplayFrames) {
        guard !state.finished else { return }
        guard request.ticket.valid else { completeDisplay(request, state, .failure(CaptureFailure.cancelled)); return }
        guard index < screens.count else { completeDisplay(request,state,.failure(CaptureFailure.unavailable)); return }
        let screen = screens[index]
        guard let display = displays.first(where: { $0.displayID == screen.id }) else {
            completeDisplay(request, state, .failure(CaptureFailure.unavailable)); return
        }
        let configuration = SCStreamConfiguration()
        configuration.width = max(1, Int((screen.frame.width * screen.scale * reduction).rounded(.down)))
        configuration.height = max(1, Int((screen.frame.height * screen.scale * reduction).rounded(.down)))
        configuration.showsCursor = false
        // Preserve the composed desktop's original framing. The single-window
        // flag defaults to true on current macOS; never inherit it for F1.
        configuration.ignoreShadowsDisplay = false
        configuration.ignoreShadowsSingleWindow = false
        let filter = SCContentFilter(display: display, excludingWindows: [])
        if #available(macOS 14.2, *) {
            configuration.includeChildWindows = true
            filter.includeMenuBar = true
        }
        let screenshotTiming = CaptureTiming()
        SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration) { [weak self] image, error in
            self?.queue.async { [weak self] in
                guard let self else { return }
                guard !state.finished else { return }
                screenshotTiming.record("display-screenshot")
                guard let image else { self.completeDisplay(request, state, .failure(error ?? CaptureFailure.unavailable)); return }
                guard request.ticket.valid else { self.completeDisplay(request, state, .failure(CaptureFailure.cancelled)); return }
                if index == 0 { request.timing.record("first-display-pixels") }
                state.frames.append(CaptureFrame(screen: screen,image: image))
                if index + 1 < screens.count {
                    self.captureDisplay(request,displays: displays,screens: screens,index: index + 1,reduction: reduction,state: state)
                    return
                }
                request.timing.record("all-display-pixels")
                var prepared = [CaptureFrame]()
                // All pixels are frozen before creating the bounded colour tiles.
                // Keep the original primary-display order for coordinates.
                for screen in request.screens {
                    guard request.ticket.valid else { self.completeDisplay(request,state,.failure(CaptureFailure.cancelled)); return }
                    guard let raw = state.frames.first(where: { $0.screen.id == screen.id }) else { self.completeDisplay(request,state,.failure(CaptureFailure.unavailable)); return }
                    let samplingTiming = CaptureTiming()
                    let sampler = CapturePixelSampler(image: raw.image,tiled: true)
                    samplingTiming.record("pixel-sampler")
                    prepared.append(CaptureFrame(screen: screen,image: raw.image,windows: state.windows.map(\.frame),sampler: sampler,windowTargets: state.windows))
                }
                self.completeDisplay(request,state,.success(prepared))
            }
        }
    }

    private func completeDisplay(_ request: Request, _ state: DisplayFrames, _ result: Result<[CaptureFrame], Error>) {
        guard !state.finished else { return }
        state.finished = true; finish(request, result)
    }

    /// A single isolated window capture only after explicit window selection.
    /// Refuse stale/moved windows; never fall back to pixels from behind rounded corners.
    private func captureWindow(_ request: Request, target: CaptureWindow, content: SCShareableContent) {
        guard let window = content.windows.first(where: { $0.windowID == target.id }) else {
            request.timing.record("window-target-missing")
            finish(request, .failure(CaptureFailure.message(AppLanguage.text("窗口已关闭，请重新截图。")))); return
        }
        let top = request.screens.first?.frame.maxY ?? 0
        let current = CGRect(x: window.frame.minX, y: top - window.frame.maxY,
                             width: window.frame.width, height: window.frame.height)
        guard abs(current.minX - target.frame.minX) < 1, abs(current.minY - target.frame.minY) < 1,
              abs(current.width - target.frame.width) < 1, abs(current.height - target.frame.height) < 1,
              let screen = request.screens.first(where: { $0.frame.contains(CGPoint(x: current.midX, y: current.midY)) }) ?? request.screens.first else {
            request.timing.record("window-target-moved")
            finish(request, .failure(CaptureFailure.message(AppLanguage.text("窗口位置已变化，请重新截图。")))); return
        }
        let outputRegion = request.frozenFrames == nil ? current : target.frame
        var scale = min(screen.scale, sqrt(8_000_000 / max(1, outputRegion.width * outputRegion.height)))
        let frozen: (image: CGImage, region: CGRect)?
        if let frames = request.frozenFrames {
            let region = outputRegion.intersection(frames.reduce(CGRect.null) { $0.union($1.screen.frame) })
            guard let image = Self.composite(frames, selection: outputRegion), !region.isNull else {
                finish(request, .failure(CaptureFailure.unavailable)); return
            }
            // Window shape may be read later, but its RGB content must never
            // replace the immutable desktop already shown by the F1 panels.
            frozen = (image, region)
            scale = min(scale, CGFloat(image.width) / region.width, CGFloat(image.height) / region.height)
        } else { frozen = nil }
        let configuration = SCStreamConfiguration()
        configuration.width = max(1, Int((outputRegion.width * scale).rounded()))
        configuration.height = max(1, Int((outputRegion.height * scale).rounded()))
        configuration.showsCursor = false
        let filter: SCContentFilter
        if let display = content.displays.first(where: { $0.displayID == screen.id && $0.frame.contains(window.frame) }) {
            // Independent-window capture can return a padded fullscreen surface.
            // A display-local source rect fixes the extent while including only
            // this window, never the desktop or our selection panels.
            filter = SCContentFilter(display: display, including: [window])
            configuration.sourceRect = window.frame.offsetBy(dx: -display.frame.minX, dy: -display.frame.minY)
            configuration.ignoreShadowsDisplay = true
        } else {
            // Keep the complete window when it spans displays or screen edges.
            filter = SCContentFilter(desktopIndependentWindow: window)
        }
        configuration.scalesToFit = true
        configuration.preservesAspectRatio = true
        configuration.ignoreShadowsSingleWindow = true
        configuration.ignoreGlobalClipSingleWindow = true
        configuration.shouldBeOpaque = frozen == nil
        configuration.backgroundColor = frozen == nil ? Self.windowBackground : Self.transparentWindowBackground
        SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration) { [weak self] image, error in
            self?.queue.async { [weak self] in
                guard let self else { return }
                guard request.ticket.valid else { self.finish(request, .failure(CaptureFailure.cancelled)); return }
                let opaque: CGImage?
                if let shape = image, let frozen {
                    opaque = CaptureRaster.frozenWindow(frozen.image, region: frozen.region, window: outputRegion, shape: shape)
                } else { opaque = image.flatMap(CaptureRaster.opaqueWhite) }
                guard let opaque else {
                    request.timing.record("window-image-failed")
                    self.finish(request, .failure(error ?? CaptureFailure.unavailable)); return
                }
                let frame = CaptureFrame(screen: CaptureScreen(id: screen.id, frame: outputRegion, scale: scale), image: opaque)
                self.finish(request, .success([frame]))
            }
        }
    }

    #endif
    /// One ordered metadata snapshot per user capture, never an idle scan or AX query.
    private static func windowRegions(primaryTop: CGFloat, ownWindowIDs: Set<CGWindowID>) -> [CaptureWindow] {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                   kCGNullWindowID) as? [[String: Any]] else { return [] }
        return list.prefix(256).compactMap {
            windowTarget($0, primaryTop: primaryTop, ownPID: ProcessInfo.processInfo.processIdentifier, ownWindowIDs: ownWindowIDs)
        }
    }

    /// Own main/settings windows are opted in by main-thread AppKit metadata.
    /// Panels, pins and screenshot surfaces remain excluded, with no AX query.
    @MainActor static func localWindowIDs() -> Set<CGWindowID> {
        Set((NSApp?.windows ?? []).filter {
            $0.isVisible && !$0.isMiniaturized && $0.level == .normal && !($0 is NSPanel)
                && $0.styleMask.contains(.titled) && $0.windowNumber > 0
        }.map { CGWindowID($0.windowNumber) })
    }

    static func windowTarget(_ item: [String: Any], primaryTop: CGFloat, ownPID: pid_t,
                             ownWindowIDs: Set<CGWindowID>) -> CaptureWindow? {
        guard (item[kCGWindowLayer as String] as? NSNumber)?.intValue == 0,
              let pid = (item[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
              let id = (item[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
              pid != ownPID || ownWindowIDs.contains(id),
              let bounds = item[kCGWindowBounds as String] as? [String: Any],
              let rect = CGRect(dictionaryRepresentation: bounds as CFDictionary),
              rect.width > 1, rect.height > 1 else { return nil }
        return CaptureWindow(id: id, frame: CGRect(x: rect.minX, y: primaryTop - rect.maxY, width: rect.width, height: rect.height))
    }

    private func finish(_ request: Request, _ result: Result<[CaptureFrame], Error>) {
        busy = false
        #if !MX_COMPAT
        if case .failure = result { displayCache = nil }
        #endif
        let result = result.mapError(CaptureFailure.screenCaptureError)
        if request.ticket.valid {
            DispatchQueue.main.async {
                if request.ticket.valid {
                    request.timing.record("capture-delivered")
                    request.completion(result)
                }
            }
        }
        beginNext()
    }

    static func composite(_ frames: [CaptureFrame], selection: CGRect) -> CGImage? {
        guard !frames.isEmpty,
              [selection.origin.x, selection.origin.y, selection.width, selection.height].allSatisfy(\.isFinite),
              frames.allSatisfy({ frame in
                  let rect = frame.screen.frame
                  return [rect.minX, rect.minY, rect.maxX, rect.maxY, rect.width, rect.height].allSatisfy(\.isFinite)
                      && rect.width > 0 && rect.height > 0 && frame.image.width > 0 && frame.image.height > 0
              }) else { return nil }
        let available = frames.map(\.screen.frame).reduce(CGRect.null) { $0.union($1) }
        let region = selection.standardized.intersection(available)
        let participating = frames.filter { frame in
            let overlap = region.intersection(frame.screen.frame)
            return !overlap.isNull && overlap.width > 0 && overlap.height > 0
        }
        let nativeScale = participating.map { CGFloat($0.image.width) / $0.screen.frame.width }.max() ?? 0
        let verticalScale = participating.map { CGFloat($0.image.height) / $0.screen.frame.height }.max() ?? 0
        // Match Selection.step's direct division: the reciprocal of the image
        // scale can round one ULP above an otherwise valid one-pixel region.
        let minimumWidth = participating.map { $0.screen.frame.width / CGFloat($0.image.width) }.min() ?? 0
        let minimumHeight = participating.map { $0.screen.frame.height / CGFloat($0.image.height) }.min() ?? 0
        guard !region.isNull,
              [region.minX, region.minY, region.maxX, region.maxY, region.width, region.height,
               nativeScale, verticalScale, minimumWidth, minimumHeight].allSatisfy(\.isFinite),
              nativeScale > 0, verticalScale > 0, minimumWidth > 0, minimumHeight > 0,
              region.width >= minimumWidth, region.height >= minimumHeight else { return nil }
        let area = region.width * region.height
        guard area.isFinite, area > 0 else { return nil }
        // A single-display selection is a pixel crop, not a resize. Previously
        // an integral crop was drawn back into a fractional/floored destination,
        // blending neighbouring pixels even without annotations.
        if participating.count == 1, let frame = participating.first {
            let sx = CGFloat(frame.image.width)/frame.screen.frame.width
            let sy = CGFloat(frame.image.height)/frame.screen.frame.height
            let pixels = CGRect(x:(region.minX-frame.screen.frame.minX)*sx,
                                y:(frame.screen.frame.maxY-region.maxY)*sy,
                                width:region.width*sx,height:region.height*sy).integral
                .intersection(CGRect(x:0,y:0,width:frame.image.width,height:frame.image.height))
            if pixels.width > 0, pixels.height > 0, pixels.width <= 16_000, pixels.height <= 16_000,
               pixels.width*pixels.height <= CGFloat(CaptureRaster.maximumPixels) {
                return frame.image.cropping(to:pixels)
            }
        }
        let scale = min(nativeScale, sqrt(CGFloat(CaptureRaster.maximumPixels) / area))
        let scaledWidth = region.width * scale, scaledHeight = region.height * scale
        guard scale.isFinite, scale > 0, scaledWidth.isFinite, scaledHeight.isFinite,
              scaledWidth > 0, scaledHeight > 0, scaledWidth <= 16_000, scaledHeight <= 16_000 else { return nil }
        // Rounding upward could exceed the pixel ceiling by one output row.
        let width = max(1, Int(scaledWidth.rounded(.down)))
        let height = max(1, Int(scaledHeight.rounded(.down)))
        guard let context = CaptureRaster.context(width: width, height: height) else { return nil }
        for frame in frames {
            let overlap = region.intersection(frame.screen.frame)
            guard !overlap.isNull, overlap.width > 0, overlap.height > 0 else { continue }
            let sx = CGFloat(frame.image.width) / frame.screen.frame.width
            let sy = CGFloat(frame.image.height) / frame.screen.frame.height
            let pixels = CGRect(x: (overlap.minX - frame.screen.frame.minX) * sx,
                                y: (frame.screen.frame.maxY - overlap.maxY) * sy,
                                width: overlap.width * sx, height: overlap.height * sy).integral
            guard let piece = frame.image.cropping(to: pixels) else { continue }
            context.draw(piece, in: CGRect(x: (overlap.minX - region.minX) * scale,
                                          y: (overlap.minY - region.minY) * scale,
                                          width: overlap.width * scale, height: overlap.height * scale))
        }
        return context.makeImage()
    }
}

enum CaptureRaster {
    static let maximumPixels = 16_000_000
    static let maximumDimension = 32_768
    static func pinMaximumPixels(for image: CGImage) -> Int {
        max(image.width, image.height) > 2 * min(image.width, image.height) ? maximumPixels : 4_000_000
    }
    static func context(width: Int, height: Int) -> CGContext? {
        guard width > 0, height > 0, width <= maximumDimension, height <= maximumDimension,
              width <= maximumPixels / height else { return nil }
        guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                         space: space,
                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)
    }
    static func opaqueWhite(_ image: CGImage) -> CGImage? {
        guard let context = context(width: image.width, height: image.height) else { return nil }
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: image.width, height: image.height))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return context.makeImage()
    }
    /// Use only the later window's alpha. Visible content comes exclusively
    /// from the F1 raster; transparent corners/offscreen pixels become white.
    static func frozenWindow(_ image: CGImage, region: CGRect, window: CGRect, shape: CGImage) -> CGImage? {
        guard window.width > 0, window.height > 0,
              let context = context(width: shape.width, height: shape.height) else { return nil }
        let bounds = CGRect(x: 0, y: 0, width: shape.width, height: shape.height)
        let sx = CGFloat(shape.width) / window.width, sy = CGFloat(shape.height) / window.height
        context.interpolationQuality = .none
        context.draw(image, in: CGRect(x: (region.minX-window.minX)*sx, y: (region.minY-window.minY)*sy,
                                      width: region.width*sx, height: region.height*sy))
        context.setBlendMode(.destinationIn)
        context.draw(shape, in: bounds)
        context.setBlendMode(.destinationOver)
        context.setFillColor(CGColor(gray: 1, alpha: 1)); context.fill(bounds)
        return context.makeImage()
    }
    static func downsample(_ image: CGImage, maximumPixels: Int) -> CGImage? {
        let total = image.width * image.height
        guard total > maximumPixels else { return image }
        let scale = sqrt(Double(maximumPixels) / Double(total))
        let width = max(1, Int(Double(image.width) * scale)), height = max(1, Int(Double(image.height) * scale))
        guard let context = context(width: width, height: height) else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }
}
