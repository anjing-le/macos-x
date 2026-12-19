import CoreGraphics
import Foundation
import ImageIO

private func expect(_ test: @autoclosure () -> Bool, _ reason: String,
                    line: UInt = #line) {
    if !test() {
        fputs("FAIL scroll-stitch at \(line): \(reason)\n", stderr)
        exit(1)
    }
}

private struct Raster {
    let width: Int
    let height: Int
    private let bytes: Data
    static let info = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
    static let space = CGColorSpace(name: CGColorSpace.sRGB)!

    init(_ image: CGImage) {
        let w = image.width, h = image.height
        var data = Data(count: w * h * 4)
        data.withUnsafeMutableBytes { (buffer: UnsafeMutableRawBufferPointer) in
            let ctx = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                bytesPerRow: w * 4, space: Self.space, bitmapInfo: Self.info)!
            ctx.setBlendMode(.copy)
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        self.bytes = data
        width = w
        height = h
    }

    init(_ width: Int, _ height: Int, row: (Int, Int) -> UInt32) {
        var data = Data(count: width * height * 4)
        data.withUnsafeMutableBytes { (buffer: UnsafeMutableRawBufferPointer) in
            let pixels = buffer.bindMemory(to: UInt32.self)
            for y in 0..<height {
                for x in 0..<width { pixels[y * width + x] = row(x, y) | 0xff000000 }
            }
        }
        self.bytes = data
        self.width = width
        self.height = height
    }

    func image() -> CGImage {
        CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                bytesPerRow: width * 4, space: Self.space, bitmapInfo: CGBitmapInfo(rawValue: Self.info),
                provider: CGDataProvider(data: bytes as CFData)!, decode: nil,
                shouldInterpolate: false, intent: .defaultIntent)!
    }

    func frame(_ start: Int, _ count: Int, header: Int = 0, footer: Int = 0) -> CGImage {
        precondition(start + count <= height)
        var piece = bytes.subdata(in: start * width * 4..<(start + count) * width * 4)
        if header > 0 {
            piece.replaceSubrange(0..<(header * width * 4), with: bytes.prefix(header * width * 4))
        }
        if footer > 0 {
            let size = footer * width * 4
            piece.replaceSubrange((piece.count - size)..<piece.count, with: bytes.suffix(size))
        }
        return CGImage(width: width, height: count, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: width * 4, space: Self.space, bitmapInfo: CGBitmapInfo(rawValue: Self.info),
                       provider: CGDataProvider(data: piece as CFData)!, decode: nil,
                       shouldInterpolate: false, intent: .defaultIntent)!
    }

    func samePixels(_ image: CGImage?) -> Bool {
        guard let image, width == image.width, height == image.height else { return false }
        return Raster(image).bytes == bytes
    }
}

private func texture(_ x: Int, _ y: Int) -> UInt32 {
    var v = UInt32(truncatingIfNeeded: x + y * 317) &* 0x6d4d593b
    v ^= v >> 15
    v &*= 0xb3573d9d
    return v ^ (v >> 12)
}

@main enum ScrollStitchRegression {
    static func main() {
        let page = Raster(311, 1900, row: texture)
        let h = 480
        for (header, footer) in [(0, 0), (73, 62), (55, 0), (0, 42)] {
            func frame(_ y: Int) -> CGImage { page.frame(y, h, header: header, footer: footer) }
            let s = ScrollStitcher(frame(0))!
            expect(s.width == page.width && s.height == h, "initial size")
            expect(!s.canUndo && !s.undo() && s.appendedCount == 0, "undo on first frame")
            expect(s.append(frame(0)) == .duplicate, "stationary frame")
            expect(s.append(frame(2)) == .appended && s.height == h + 2, "small delta")
            let snapshot = s.image()!
            expect(s.append(frame(142)) == .appended, "first join")
            expect(s.append(frame(142)) == .duplicate, "no movement after append")
            expect(s.append(frame(100)) == .mismatch, "normal upward scroll refused")
            expect(s.append(frame(634)) == .mismatch, "jump without overlap refused")
            expect(s.append(page.frame(220, h - 1)) == .mismatch, "size changed")
            expect(s.appendedCount == 2 && s.height == h + 142, "refused joins left result intact")
            expect(s.undo() && s.awaitingReturn, "undo last join")
            expect(s.append(frame(142)) == .mismatch && s.height == h + 2, "undo not reinserted")
            expect(s.append(frame(2)) == .duplicate && !s.awaitingReturn, "return to anchor")
            expect(Raster(snapshot).samePixels(s.image()), "exact undo")
            for pos in [85, 239, 395, 507, 710, 933, 1121, 1303, 1420] {
                expect(s.append(frame(pos)) == .appended && s.height == h + pos, "join at \(pos)")
            }
            expect(page.samePixels(s.image()), "no missing rows, repeated bars or inverted pixels")
            expect(s.appendedCount == 10, "append counter")
            let preview = s.thumbnail(maxWidth: 80, maxHeight: 120)!
            expect(preview.width == 19 && preview.height == 120, "bounded preview")
            expect(s.thumbnail(maxWidth: 0, maxHeight: 120) == nil, "invalid preview")
            for _ in 0..<10 { expect(s.undo(), "undo each edit") }
            expect(!s.undo() && s.height == h && s.appendedCount == 0, "undo count")
            expect(Raster(frame(0)).samePixels(s.image()), "original frame after undo")
        }

        let pattern = Raster(240, 1200) { x, y in texture(x, y % 48) }
        let repeated = ScrollStitcher(pattern.frame(0, 440))!
        expect(repeated.append(pattern.frame(141, 440)) == .mismatch, "ambiguous stripes refused")
        let blank = Raster(256, 512) { _, _ in .max }.image()
        let uniform = ScrollStitcher(blank)!
        expect(uniform.append(blank) == .duplicate, "solid frame is not motion")
        expect(uniform.append(Raster(256, 512, row: texture).image()) == .mismatch, "unrelated screen")
        let shifted = Raster(311, h) { x, y in texture(x + 1, y + 100) }
        expect(ScrollStitcher(page.frame(0, h))!.append(shifted.image()) == .mismatch, "horizontal motion")
        expect(ScrollStitcher(Raster(32, 32, row: texture).image()) == nil, "tiny selection")

        // The page moves while the scrollbar, a partial hover state and a pinned
        // strip change independently. The displacement must still be exact.
        let hover = Raster(800, 640) { x, y in
            if x > 785 || (x < 120 && (280..<295).contains(y)) { return 0x526730 }
            return texture(x, y + 122)
        }
        let noisy = ScrollStitcher(Raster(800, 640, row: texture).image())!
        expect(noisy.append(hover.image()) == .appended && noisy.height == 762, "nonmoving overlays")
        func changingFooter(_ offset: Int, _ height: Int, _ badge: Bool) -> Raster {
            Raster(512, height) { x, y in
                if y < height - 90 { return texture(x, y + offset) }
                return badge && y >= height - 15 && x < 40 ? 0x333333 : 0
            }
        }
        let banner = ScrollStitcher(changingFooter(0, 620, false).image())!
        expect(banner.append(changingFooter(150, 620, true).image()) == .appended, "dynamic footer")
        expect(changingFooter(0, 770, true).samePixels(banner.image()), "no embedded footer")
        let before = Raster(240, 400) { x, y in texture(x, y) & 0xfcfcfc }
        let jitter = Raster(240, 400) { x, y in (texture(x, y + 91) & 0xfcfcfc) + 0x020202 }
        let tolerant = ScrollStitcher(before.image())!
        expect(tolerant.append(jitter.image()) == .appended && tolerant.height == 491, "small channel noise")

        let cap = Raster(64, 32_000, row: texture)
        let long = ScrollStitcher(cap.frame(0, 1000))!
        for pos in stride(from: 500, through: 29_000, by: 500) {
            expect(long.append(cap.frame(pos, 1000)) == .appended, "cap fixture position \(pos)")
        }
        expect(long.append(cap.frame(29_001, 1000)) == .limit && long.height == 30_000, "height cap")
        var undoCount = 0
        while long.undo() { undoCount += 1 }
        expect(undoCount == 12, "bounded undo history")

        // Check the area cap independently of the maximum document height.
        do {
            func tile(_ y: Int) -> CGImage { Raster(2000, 1000) { x, row in texture(x, y + row) }.image() }
            let area = ScrollStitcher(tile(0))!
            for pos in stride(from: 550, through: 11_000, by: 550) {
                expect(area.append(tile(pos)) == .appended, "area fixture position \(pos)")
            }
            expect(area.height == 12000 && area.append(tile(11_001)) == .limit, "24 MP area cap")
        }

        // Real typeset text, icons, blank gutters, separators and repeating grids.
        for name in ["02-features", "02-features.en"] {
            let url = URL(fileURLWithPath: "assets/readme/\(name).png")
            let file = CGImageSourceCreateWithURL(url as CFURL, nil)!
            let article = Raster(CGImageSourceCreateImageAtIndex(file, 0, nil)!)
            let visible = 800
            let s = ScrollStitcher(article.frame(0, visible))!
            let offsets = [7, 13, 315, 580, 975, article.height - visible]
            var timings = [Double]()
            for pos in offsets {
                let tile = article.frame(pos, visible)
                let start = ProcessInfo.processInfo.systemUptime
                let result = s.append(tile)
                timings.append(1000 * (ProcessInfo.processInfo.systemUptime - start))
                expect(result == .appended && s.height == pos + visible, "\(name) \(pos) got \(result), height \(s.height)")
            }
            expect(article.samePixels(s.image()), "exact \(name) reconstruction")
            print("Stitched \(name) \(article.width)×\(article.height) in \(offsets.count) joins, mean \(Int(timings.reduce(0,+) / Double(timings.count))) ms per join")
        }
        print("PASS scroll stitch: pixel-exact crops, sticky bars, duplicates, undo, ambiguity and limits; no live capture")
    }
}
