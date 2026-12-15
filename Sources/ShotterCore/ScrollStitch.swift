import Foundation

/// The pure part of scrolling capture: given two consecutive frames of the
/// same screen region, work out how far the content scrolled, and keep a
/// plan of which rows of which frame make up the final tall image.
///
/// Frames are described by per-row feature vectors (a few column averages
/// of luminance per row), so matching tolerates small rendering noise.
public enum ScrollStitch {
    public typealias Rows = [[Float]]

    /// Reduce a grayscale bitmap (row-major, `bytesPerRow` stride) to `buckets`
    /// column averages per row, in 0...255.
    public static func rowFeatures(gray: UnsafeBufferPointer<UInt8>, width: Int, height: Int, bytesPerRow: Int,
                                   buckets: Int = 48) -> Rows {
        let b = max(1, min(buckets, width))
        var rows = Rows()
        rows.reserveCapacity(height)
        for y in 0..<height {
            var f = [Float](repeating: 0, count: b)
            let base = y * bytesPerRow
            for i in 0..<b {
                let x0 = i * width / b, x1 = max(x0 + 1, (i + 1) * width / b)
                var sum = 0
                for x in x0..<x1 { sum += Int(gray[base + x]) }
                f[i] = Float(sum) / Float(x1 - x0)
            }
            rows.append(f)
        }
        return rows
    }

    /// Mean absolute difference between two rows.
    @inline(__always)
    static func diff(_ a: [Float], _ b: [Float]) -> Float {
        var s: Float = 0
        for i in 0..<min(a.count, b.count) { s += abs(a[i] - b[i]) }
        return s / Float(max(1, min(a.count, b.count)))
    }

    /// Rows at the top and bottom that didn't change between frames: sticky
    /// headers, toolbars, status bars. They're kept once, not repeated.
    public static func staticBands(_ a: Rows, _ b: Rows, tolerance: Float = 0.6) -> (top: Int, bottom: Int) {
        let n = min(a.count, b.count)
        var top = 0
        while top < n, diff(a[top], b[top]) <= tolerance { top += 1 }
        if top == n { return (n, 0) }
        var bottom = 0
        while bottom < n - top, diff(a[n - 1 - bottom], b[n - 1 - bottom]) <= tolerance { bottom += 1 }
        return (top, bottom)
    }

    public struct Match: Equatable {
        /// Rows the content moved up (0: nothing scrolled).
        public var offset: Int
        public var top: Int
        public var bottom: Int
        public init(offset: Int, top: Int, bottom: Int) { self.offset = offset; self.top = top; self.bottom = bottom }
    }

    /// How far `b` is scrolled down relative to `a`, so that b[i] ≈ a[i + offset]
    /// inside the moving (non-static) part. nil when no offset fits well:
    /// the content changed rather than scrolled, or it scrolled more than a
    /// frame (too fast to stitch).
    public static func match(previous a: Rows, current b: Rows, maxError: Float = 4, minOverlapFraction: Double = 0.12) -> Match? {
        let n = min(a.count, b.count)
        guard n > 8 else { return nil }
        let (top, bottom) = staticBands(a, b)
        if top >= n { return Match(offset: 0, top: n, bottom: 0) }
        let lo = top, hi = n - bottom          // moving region [lo, hi)
        let m = hi - lo
        guard m > 4 else { return Match(offset: 0, top: top, bottom: bottom) }
        let minOverlap = max(4, Int(Double(m) * minOverlapFraction))
        // Sample rows for speed, but every row near the edges of the overlap.
        let step = max(1, m / 400)
        var best: (d: Int, err: Float)? = nil
        for d in 1...(m - minOverlap) {
            let overlap = m - d
            var total: Float = 0, count = 0
            var i = 0
            var bail = false
            while i < overlap {
                total += diff(b[lo + i], a[lo + i + d])
                count += 1
                // Early out: this offset is already worse than the best.
                if count % 16 == 0, let best, total / Float(count) > best.err * 3 + maxError { bail = true; break }
                i += step
            }
            if bail || count == 0 { continue }
            let err = total / Float(count)
            if best == nil || err < best!.err - 0.001 { best = (d, err) }
        }
        guard let best, best.err <= maxError else { return nil }
        // A blank region matches any offset equally well: if offset 0 is
        // as good, nothing moved.
        var zero: Float = 0
        for i in stride(from: 0, to: m, by: step) { zero += diff(b[lo + i], a[lo + i]) }
        zero /= Float((m + step - 1) / step)
        if zero <= best.err + 0.05 { return Match(offset: 0, top: top, bottom: bottom) }
        return Match(offset: best.d, top: top, bottom: bottom)
    }

    /// Which rows of each frame end up in the final image.
    public struct Plan: Equatable {
        public struct Piece: Equatable {
            public var frame: Int
            public var start: Int   // first row in that frame
            public var end: Int     // one past the last row
            public var height: Int { end - start }
        }
        public private(set) var pieces: [Piece] = []
        /// Rows at the end that are the current footer (replaced by the next frame's).
        private var footer = 0
        public var frameHeight: Int

        public init(firstFrameHeight h: Int) {
            frameHeight = h
            pieces = [Piece(frame: 0, start: 0, end: h)]
        }

        public var totalHeight: Int { pieces.reduce(0) { $0 + $1.height } }

        /// Add frame `index`, which scrolled by `match.offset` rows past the previous one.
        public mutating func append(frame index: Int, match: Match) {
            guard match.offset > 0 else { return }
            let n = frameHeight
            // The previous footer (static bottom band) goes; the new frame
            // brings the newly revealed rows plus its own footer.
            trimEnd(match.bottom)
            pieces.append(Piece(frame: index, start: max(0, n - match.bottom - match.offset), end: n))
            footer = match.bottom
        }

        private mutating func trimEnd(_ rows: Int) {
            var r = rows
            while r > 0, var last = pieces.last {
                let cut = min(r, last.height)
                last.end -= cut
                r -= cut
                pieces.removeLast()
                if last.height > 0 { pieces.append(last) }
            }
        }
    }
}
