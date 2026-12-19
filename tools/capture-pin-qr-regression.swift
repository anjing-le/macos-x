import CoreImage

@MainActor private extension CapturePinQR {
    var isScanningFixture: Bool { request != nil }
    var choicesFixture: [String] { values }
    var messageFixture: String? { (panel.subviews.first as? NSTextField)?.stringValue }

    func chooseFixture(_ text: String) {
        let scroll = panel.subviews.first as! NSScrollView
        let index = values.firstIndex(of: text)!
        let button = scroll.documentView!.subviews.compactMap { $0 as? MinimalButton }.first { $0.tag == index }!
        precondition(!popover.isShown)
        precondition(button.sendAction(button.action, to: button.target))
    }
}

@MainActor private extension PinEntry {
    static func verifyQRFixture() {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let queue = DispatchQueue(label: "pin-qr-fixture")
        let link = "https://example.invalid/path?q=pin"
        let text = "pin fixture data"
        let context = CIContext(options: [.useSoftwareRenderer: true])
        func image(_ values: [String]) -> CGImage {
            let canvas = CGContext(data: nil, width: 280 * max(1, values.count), height: 280,
                                   bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                   bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            canvas.setFillColor(CGColor(gray: 1, alpha: 1))
            canvas.fill(CGRect(x: 0, y: 0, width: canvas.width, height: canvas.height))
            canvas.interpolationQuality = .none
            for (i, value) in values.enumerated() {
                let qr = CIFilter(name: "CIQRCodeGenerator", parameters: ["inputMessage": Data(value.utf8)])!.outputImage!
                let size = qr.extent.width * 6
                canvas.draw(context.createCGImage(qr, from: qr.extent)!,
                            in: CGRect(x: CGFloat(280 * i) + 140 - size / 2, y: 140 - size / 2, width: size, height: size))
            }
            return canvas.makeImage()!
        }
        func entry(_ values: [String]) -> PinEntry {
            let pin = PinEntry(image: image(values), frame: nil, queue: queue, clipboard: board)
            let menu = pin.menu()
            precondition(menu.items[1].title == AppLanguage.text("复制文字"))
            precondition(menu.items[2].title == AppLanguage.text("识别二维码") && pin.qrPreview == nil)
            return pin
        }
        func scan(_ pin: PinEntry) -> CapturePinQR {
            let menu = pin.menu()
            let item = menu.items[2]
            precondition(NSApp.sendAction(item.action!, to: item.target, from: item))
            let qr = pin.qrPreview!
            let deadline = Date().addingTimeInterval(15)
            while qr.isScanningFixture && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.01)) }
            precondition(!qr.isScanningFixture && pin.qrPreview === qr && !pin.window.isVisible)
            return qr
        }
        for values in [[], [link], [text, link, text]] {
            let pin = entry(values)
            defer { pin.dispose() }
            pin.perform(.rotate(true))
            let before = pin.window.frame
            board.clearContents()
            precondition(board.setString("keep", forType: .string))
            let revision = board.changeCount
            let qr = scan(pin)
            precondition(board.changeCount == revision && qr.choicesFixture == Array(values.prefix(2)))
            if values.isEmpty {
                precondition(qr.messageFixture == AppLanguage.text("未识别到二维码"))
            } else {
                qr.chooseFixture(link)
                precondition(board.string(forType: .string) == link && qr.choicesFixture.isEmpty)
            }
            precondition(pin.window.frame == before && !pin.closed && pin.editor == nil)
        }
        let pin = entry([link])
        defer { pin.dispose() }
        pin.perform(.horizontal)
        let qr = scan(pin)
        board.clearContents()
        precondition(board.setString("newer", forType: .string))
        qr.chooseFixture(link)
        precondition(board.string(forType: .string) == "newer")
        precondition(qr.messageFixture == AppLanguage.text("剪贴板已更新，请重新复制。"))
        precondition(pin.view.dismissPreview?() == true && pin.qrPreview == nil && !pin.closed)
        let gate = DispatchSemaphore(value: 0)
        queue.async { _ = gate.wait(timeout: .now() + 5) }
        pin.recognizeQR()
        let first = pin.qrPreview!
        pin.recognizeQR()
        precondition(first === pin.qrPreview)
        pin.perform(.horizontal)
        precondition(pin.qrPreview == nil)
        pin.recognizeQR()
        pin.hide()
        precondition(pin.qrPreview == nil)
        let closed = entry([text])
        closed.recognizeQR()
        closed.dispose()
        precondition(closed.qrPreview == nil)
        gate.signal()
        queue.sync {}
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        precondition(first.choicesFixture.isEmpty && pin.qrPreview == nil && board.string(forType: .string) == "newer")
        print("PASS pin QR: offscreen Vision, explicit copy, multiple, duplicate, empty, rotate, mirror, stale pasteboard, single-flight, hide, close and dismiss")
    }
}
