import Foundation

public enum RecordingFormat: String, CaseIterable, Codable {
    case mp4, gif
    public var fileExtension: String { rawValue }
    public var title: String { self == .mp4 ? "Video" : "GIF" }
}

/// Maps capture (host clock) time to time in the finished file, leaving out
/// pauses. All values are seconds.
///
/// It keeps every stretch that was recorded rather than one running offset,
/// because audio arrives a little late: a buffer from just before a pause can
/// turn up after it and still belongs in the file.
public struct RecordingTimeline: Equatable {
    public struct Segment: Equatable {
        public var start: Double
        public var end: Double?
    }
    public private(set) var segments: [Segment] = []

    public init() {}

    public var hasStarted: Bool { !segments.isEmpty }
    /// Recording right now: started, and neither paused nor stopped.
    public var isOpen: Bool { segments.last.map { $0.end == nil } ?? false }

    /// Start, or resume after a pause.
    public mutating func open(at t: Double) {
        guard !isOpen else { return }
        segments.append(Segment(start: max(t, segments.last?.end ?? t), end: nil))
    }

    /// Pause or stop.
    public mutating func close(at t: Double) {
        guard isOpen, let last = segments.indices.last else { return }
        segments[last].end = max(t, segments[last].start)
    }

    /// Seconds recorded by `t`, not counting pauses.
    public func duration(at t: Double) -> Double {
        segments.reduce(0) { $0 + max(0, min($1.end ?? t, t) - $1.start) }
    }

    /// What to subtract from a sample's capture time to get its time in the
    /// file, or nil when the sample falls (partly) in a pause and must be dropped.
    public func offset(forSampleAt t: Double, lasting length: Double = 0) -> Double? {
        var before = 0.0
        for s in segments {
            if t >= s.start, s.end.map({ t + length <= $0 }) ?? true { return s.start - before }
            if let end = s.end { before += end - s.start }
        }
        return nil
    }
}

public enum RecordingMath {
    /// The largest H.264 picture Mac hardware encoders take.
    static let maxSide = 4096.0
    static let maxPixels = 4096.0 * 2304.0

    /// Pixel size for recording a region of `width` × `height` points at
    /// `scale` pixels per point. H.264 needs even sizes, and very large
    /// regions (a 5K display) are scaled down to what the encoder takes.
    /// `scale` in the result is the one actually used.
    public static func outputSize(width: Double, height: Double, scale: Double) -> (width: Int, height: Int, scale: Double) {
        guard width > 0, height > 0, scale > 0 else { return (2, 2, 1) }
        let k = min(scale, maxSide / max(width, height), (maxPixels / (width * height)).squareRoot())
        func even(_ v: Double) -> Int { max(2, Int((v * k / 2 + 1e-6).rounded(.down)) * 2) }
        return (even(width), even(height), k)
    }

    /// Bits per second. Screen content is mostly flat and still, so this is
    /// about half of what camera footage would get.
    public static func bitRate(width: Int, height: Int, fps: Int) -> Int {
        let raw = Double(width * height * max(1, fps)) * 0.09
        return Int(min(max(raw, 2_000_000), 45_000_000))
    }

    /// "0:07", "12:30", "1:02:03".
    public static func clock(_ seconds: Double) -> String {
        let t = max(0, Int(seconds))
        let h = t / 3600, m = t / 60 % 60, s = t % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }
}

/// Which video frames go into a GIF, and how long each one shows.
public enum GIFPlan {
    public struct Frame: Equatable {
        /// Index into the video's frames, in display order.
        public var index: Int
        /// Hundredths of a second, the unit GIF uses.
        public var delay: Int
        public init(index: Int, delay: Int) { self.index = index; self.delay = delay }
    }

    /// Screen recordings only hold a frame when something changed, so a still
    /// stretch becomes one long GIF frame. Where several frames share a slot
    /// of 1/fps the last one wins: the GIF never settles on a stale picture.
    /// Delays come from rounded positions, so rounding never adds up to drift.
    public static func frames(times: [Double], duration: Double, fps: Int) -> [Frame] {
        guard let first = times.first else { return [] }
        let rate = Double(min(max(fps, 1), 50))
        var kept: [(slot: Int, index: Int)] = []
        for (i, t) in times.enumerated() {
            let slot = max(0, Int(((t - first) * rate + 1e-6).rounded(.down)))
            if let last = kept.last, last.slot >= slot { kept[kept.count - 1].index = i } else { kept.append((slot, i)) }
        }
        func position(_ slot: Int) -> Int { Int((Double(slot) * 100 / rate).rounded()) }
        let end = Int(((duration - first) * 100).rounded())
        return kept.indices.map { i in
            let next = i + 1 < kept.count ? position(kept[i + 1].slot) : end
            return Frame(index: kept[i].index, delay: min(max(next - position(kept[i].slot), 2), 65_535))
        }
    }
}
