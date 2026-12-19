import CoreGraphics
import Foundation

/// A single vertical scrolling session. Owned by the capture worker, never the main thread.
/// Rows are stored from top to bottom. Only the current mosaic and narrow row samples
/// survive an append. Cropped CGImages can otherwise retain the entire source display.
final class ScrollStitcher {
    enum Result: Equatable { case appended, duplicate, mismatch, limit }

    let width: Int
    private(set) var height: Int
    private(set) var appendedCount = 0
    private(set) var awaitingReturn = false
    var canUndo: Bool { !history.isEmpty }

    private let viewport: Int
    private let maxHeight: Int
    private var pixels: Data
    private var last: Samples
    private var history: [Undo] = []
    private static let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    private static let info = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue

    private struct Undo {
        let shift: Int
        let suffix: Data
        let samples: Samples
        var cost: Int { suffix.count + samples.rgb.count * MemoryLayout<UInt32>.stride }
    }

    init?(_ first: CGImage) {
        let w = first.width, h = first.height
        guard (48...16384).contains(w), (64...8192).contains(h), w * h <= 12_000_000,
              let data = Self.raster(first) else { return nil }
        width = w
        viewport = h
        height = h
        maxHeight = min(30_000, 24_000_000 / w)
        pixels = data
        last = Samples(data, w, h)
    }

    func append(_ frame: CGImage) -> Result {
        guard frame.width == width, frame.height == viewport,
              let incoming = Self.raster(frame) else { return .mismatch }
        let current = Samples(incoming, width, viewport)
        guard let match = last.match(current) else { return .mismatch }
        if match.shift <= 0 {
            // After undo, require a return to (or above) the retained viewport.
            // A stationary screen must not silently reinsert the discarded rows.
            awaitingReturn = false
            return match.shift == 0 ? .duplicate : .mismatch
        }
        guard !awaitingReturn else { return .mismatch }
        let dy = match.shift
        guard height + dy <= maxHeight else { return .limit }

        // Replace the suffix, including any pinned footer. Appending the bottom
        // dy rows verbatim would repeat that footer and lose the content beneath it.
        let cut = (height - viewport + match.seam) * width * 4
        let start = (match.seam - dy) * width * 4
        let edit = Undo(shift: dy, suffix: pixels.subdata(in: cut..<pixels.count), samples: last)
        history.append(edit)
        var bytes = history.reduce(0) { $0 + $1.cost }
        while history.count > 12 || bytes > 24_000_000 {
            bytes -= history.removeFirst().cost
        }
        pixels.replaceSubrange(cut..<pixels.count, with: incoming[start...])
        height += dy
        appendedCount += 1
        last = current
        return .appended
    }

    @discardableResult func undo() -> Bool {
        guard let edit = history.popLast() else { return false }
        height -= edit.shift
        let cut = width * height * 4 - edit.suffix.count
        pixels.replaceSubrange(cut..<pixels.count, with: edit.suffix)
        last = edit.samples
        appendedCount -= 1
        awaitingReturn = true
        return true
    }

    func image() -> CGImage? { Self.image(pixels, width, height) }

    /// Nearest-pixel preview reads only the visible thumbnail samples, even at the height cap.
    func thumbnail(maxWidth: Int, maxHeight: Int) -> CGImage? {
        guard maxWidth > 0, maxHeight > 0 else { return nil }
        let scale = min(1, Double(maxWidth) / Double(width), Double(maxHeight) / Double(height))
        let w = max(1, Int(Double(width) * scale)), h = max(1, Int(Double(height) * scale))
        var output = Data(count: w * h * 4)
        pixels.withUnsafeBytes { (source: UnsafeRawBufferPointer) in
            output.withUnsafeMutableBytes { (buffer: UnsafeMutableRawBufferPointer) in
                let src = source.bindMemory(to: UInt32.self), dest = buffer.bindMemory(to: UInt32.self)
                for y in 0..<h {
                    let base = (y * 2 + 1) * height / (2 * h) * width
                    for x in 0..<w {
                        dest[y * w + x] = src[base + (x * 2 + 1) * width / (2 * w)]
                    }
                }
            }
        }
        return Self.image(output, w, h)
    }

    private static func image(_ data: Data, _ w: Int, _ h: Int) -> CGImage? {
        guard let source = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                       space: colorSpace, bitmapInfo: CGBitmapInfo(rawValue: info), provider: source,
                       decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    private static func raster(_ image: CGImage) -> Data? {
        let w = image.width, h = image.height
        var data = Data(count: w * h * 4)
        let ok = data.withUnsafeMutableBytes { (buffer: UnsafeMutableRawBufferPointer) -> Bool in
            guard let ctx = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                      bytesPerRow: w * 4, space: colorSpace, bitmapInfo: info) else { return false }
            ctx.setBlendMode(.copy)
            ctx.interpolationQuality = .none
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        return ok ? data : nil
    }

    private struct Samples {
        let columns: Int
        let rows: Int
        let rgb: [UInt32]

        init(_ data: Data, _ w: Int, _ h: Int) {
            // Avoid the vertical scrollbar and selection edges. Keep every row
            // so a one-pixel scroll can be recovered without rounding.
            let margin = max(2, w / 32)
            let count = min(128, w - 2 * margin)
            let xs = (0..<count).map { margin + ($0 * 2 + 1) * (w - 2 * margin) / (count * 2) }
            columns = count
            rows = h
            rgb = data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
                let pixels = bytes.bindMemory(to: UInt32.self)
                var values = [UInt32]()
                values.reserveCapacity(count * h)
                for y in 0..<h {
                    let base = y * w
                    for x in xs { values.append(pixels[base + x]) }
                }
                return values
            }
        }

        /// Cap the influence of blinking carets, hover effects and video thumbnails.
        @inline(__always) private func distance(_ a: UInt32, _ b: UInt32) -> Int {
            if a == b { return 0 }
            let r = abs(Int(a & 255) - Int(b & 255))
            let g = abs(Int((a >> 8) & 255) - Int((b >> 8) & 255))
            let blue = abs(Int((a >> 16) & 255) - Int((b >> 16) & 255))
            return min(64, r + g + blue)
        }

        func match(_ next: Samples) -> (shift: Int, seam: Int)? {
            var changed = [Int]()
            for y in 0..<rows {
                let offset = y * columns
                var n = 0
                for x in offset..<(offset + columns) where distance(rgb[x], next.rgb[x]) >= 12 {
                    n += 1
                    if n >= 2 { changed.append(y); break }
                }
            }
            guard changed.count >= 3 else { return (0, 0) }
            let top = changed[0], end = changed.last! + 1
            let limit = end - top - max(rows / 5, 24)
            guard limit > 0 else { return nil }

            // Only match changed points. White paper and stationary chrome can
            // dwarf the actual text. Vote in BOTH directions to avoid finding
            // a plausible but reversed or repeated alignment.
            var points = [Int]()
            let count = min(64, changed.count)
            for k in 0..<count {
                let base = changed[k * (changed.count - 1) / (count - 1)] * columns
                let xs = (base..<(base + columns)).filter { distance(rgb[$0], next.rgb[$0]) >= 12 }
                let n = min(xs.count, 8)
                for i in 0..<n { points.append(xs[(2 * i + 1) * xs.count / (2 * n)]) }
            }
            var best = Int.max, second = Int.max, shift = 0
            let start = top * columns, stop = end * columns
            for delta in -limit...limit where delta != 0 {
                var sum = 0, n = 0
                let step = delta * columns
                for p in points {
                    if p - step >= start && p - step < stop {
                        sum += distance(rgb[p], next.rgb[p - step]); n += 1
                    }
                    if p + step >= start && p + step < stop {
                        sum += distance(rgb[p + step], next.rgb[p]); n += 1
                    }
                }
                guard n >= max(16, points.count / 4) else { continue }
                let cost = 256 * sum / n
                if cost < best {
                    second = best; best = cost; shift = delta
                } else if cost < second { second = cost }
            }
            guard best < 256 * 14, second > best + max(4, best / 6) else { return nil }

            // Independently verify the entire inferred overlap, not only the
            // anchors. Sparse repeating rules must not stand in for real motion.
            let a = top + max(shift, 0), b = top + max(-shift, 0)
            let overlap = end - top - abs(shift)
            var error = 0, signal = 0, support = 0
            var cumulative = [Int]()
            for row in 0..<overlap {
                var residual = 0, motion = 0
                for col in 0..<columns {
                    let x = (a + row) * columns + col, y = (b + row) * columns + col
                    residual += distance(rgb[x], next.rgb[y])
                    motion += distance(rgb[x], next.rgb[x]) + distance(rgb[y], next.rgb[y])
                }
                error += residual
                signal += motion
                support += max(0, motion - 5 * residual)
                cumulative.append(support)
            }
            guard signal >= 1024, error * 5 < signal else { return nil }
            // Cut within the moving content, close to its end. A clock or badge
            // changing on a fixed footer can make the last changed row unreliable.
            let target = support - support / 8
            guard let cut = cumulative.firstIndex(where: { $0 >= target }) else { return nil }
            return (shift, a + cut + 1)
        }
    }
}
