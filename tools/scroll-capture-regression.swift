import CoreVideo
import ImageIO

// No screen stream, visible panel or general pasteboard access in this test.
@available(macOS 14, *)
@MainActor private func verifyScrollCaptureFixture() {
    let screen = CaptureScreen(id: 2, frame: CGRect(x: -2000, y: -100, width: 2000, height: 1800), scale: 2)
    let selection = CGRect(x: -1700.25, y: 70.25, width: 500.5, height: 320.5)
    precondition(ScrollCapture.pixelRect(screen: screen, region: selection) ==
                 CGRect(x: 600, y: 2619, width: 1000, height: 640))
    precondition(ScrollCapture.pixelRect(screen: screen, region: screen.frame) == nil)
    precondition(ScrollCapture.pixelRect(screen: screen, region: selection.offsetBy(dx: 2000, dy: 0)) == nil)
    precondition(ScrollCapture.pixelRect(screen: screen, region: CGRect(x: -100, y: 0, width: 40, height: 50)) == nil)
    for rect in [screen.frame, selection, CGRect(x: -500, y: -100, width: 500, height: 1700)] {
        precondition(screen.frame.contains(ScrollCapture.position(rect, in: screen.frame)))
    }
    let width = 133, height = 180
    var buffer: CVPixelBuffer?
    precondition(CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, nil, &buffer) == kCVReturnSuccess)
    let pixels = buffer!
    func frame(_ offset: Int) -> CGImage {
        precondition(CVPixelBufferLockBaseAddress(pixels, []) == kCVReturnSuccess)
        for y in 0..<height {
            var row = CVPixelBufferGetBaseAddress(pixels)!.advanced(by: y * CVPixelBufferGetBytesPerRow(pixels))
            for x in 0..<width {
                let n = UInt32((y + offset) * width + x) &* 2_654_435_761
                row.storeBytes(of: n | 0xff000000, as: UInt32.self)
                row += 4
            }
        }
        CVPixelBufferUnlockBaseAddress(pixels, [])
        return ScrollFrames.snapshot(pixels)!
    }
    let frames = ScrollFrames()
    let first = frame(0), second = frame(46)
    var heights = [Int]()
    var output: Data?
    frames.onUpdate = { update in
        precondition(update.preview != nil && update.canUndo == !heights.isEmpty)
        heights.append(update.height)
    }
    frames.queue.sync {
        frames.accept(first)
        frames.accept(first)
        frames.accept(second)
    }
    frames.export { data in output = data }
    let deadline = Date().addingTimeInterval(4)
    while output == nil && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.01)) }
    precondition(heights == [height, height + 46])
    let source = CGImageSourceCreateWithData(output! as CFData, nil)!
    let image = CGImageSourceCreateImageAtIndex(source, 0, nil)!
    precondition(image.width == width && image.height == height + 46)
    frames.invalidate()
    frames.export { _ in preconditionFailure("Cancelled captures must not export") }
    frames.queue.sync {}
    RunLoop.current.run(until: Date().addingTimeInterval(0.02))
    print("PASS scrolling capture geometry, buffer ownership, duplicate suppression and PNG export")
}

@available(macOS 14, *)
@MainActor private extension CaptureEditor {
    func verifyScrollingEntry() {
        func buttons(_ view: NSView) -> [CaptureToolButton] {
            if let button = view as? CaptureToolButton { return [button] }
            return view.subviews.flatMap(buttons)
        }
        let controls = buttons(toolbar.contentView!).filter { $0.glyph == .scroll }
        if editingPin { precondition(controls.isEmpty); return }
        precondition(controls.count == 1 && controls[0].action == #selector(startScrollCapture))
        var selections: [CGRect] = []
        onScrollCapture = { rect in selections.append(rect); return nil }
        annotations = [CaptureAnnotation(tool: .rectangle, points: [CGPoint(x: 10, y: 10), CGPoint(x: 80, y: 40)], ink: .red, width: 2)]
        startScrollCapture()
        precondition(selections.isEmpty && !status.isHidden && !annotations.isEmpty)
        annotations.removeAll()
        startScrollCapture()
        precondition(selections == [selectionFrame] && !window.isVisible && !toolbar.isVisible)
    }
}
