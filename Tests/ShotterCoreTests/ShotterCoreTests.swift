import XCTest
@testable import ShotterCore

final class SelectionGeometryTests: XCTestCase {
    func testDragInAnyDirection() {
        let r = SelectionGeometry.rect(anchor: CGPoint(x: 100, y: 100), current: CGPoint(x: 40, y: 160))
        XCTAssertEqual(r, CGRect(x: 40, y: 100, width: 60, height: 60))
    }

    func testShiftLocksSquare() {
        let r = SelectionGeometry.rect(anchor: .zero, current: CGPoint(x: 30, y: -80), square: true)
        XCTAssertEqual(r.width, 80)
        XCTAssertEqual(r.height, 80)
        XCTAssertEqual(r.minY, -80)
    }

    func testOptionDrawsFromCenter() {
        let r = SelectionGeometry.rect(anchor: CGPoint(x: 50, y: 50), current: CGPoint(x: 60, y: 70), fromCenter: true)
        XCTAssertEqual(r, CGRect(x: 40, y: 30, width: 20, height: 40))
    }

    func testPixelRectAtRetinaClipsToImage() {
        let px = SelectionGeometry.pixelRect(CGRect(x: 10, y: 10, width: 100, height: 100), scale: 2,
                                             imageSize: CGSize(width: 150, height: 400))
        XCTAssertEqual(px, CGRect(x: 20, y: 20, width: 130, height: 200))
    }

    func testClampMoveKeepsSize() {
        let r = SelectionGeometry.clampMove(CGRect(x: 90, y: -5, width: 20, height: 20), into: CGRect(x: 0, y: 0, width: 100, height: 100))
        XCTAssertEqual(r, CGRect(x: 80, y: 0, width: 20, height: 20))
    }

    func testMagnifierFlipsNearEdges() {
        let o = SelectionGeometry.magnifierOrigin(cursor: CGPoint(x: 990, y: 790), size: CGSize(width: 120, height: 140),
                                                  bounds: CGRect(x: 0, y: 0, width: 1000, height: 800))
        XCTAssertLessThan(o.x, 990)
        XCTAssertLessThan(o.y, 790)
    }

    func testFitNeverUpscales() {
        XCTAssertEqual(SelectionGeometry.fitScale(content: CGSize(width: 100, height: 100), container: CGSize(width: 1000, height: 1000)), 1)
        XCTAssertEqual(SelectionGeometry.fitScale(content: CGSize(width: 2000, height: 1000), container: CGSize(width: 1000, height: 1000)), 0.5)
    }
}

final class FileNamingTests: XCTestCase {
    func testName() {
        let date = Date(timeIntervalSince1970: 1_765_816_212) // 2025-12-15 16:30:12 UTC
        let n = FileNaming.fileName(date: date, format: .png, timeZone: TimeZone(identifier: "UTC")!)
        XCTAssertEqual(n, "Shotter 2025-12-15 at 16.30.12.png")
    }

    func testRetinaSuffix() {
        let date = Date(timeIntervalSince1970: 1_765_816_212)
        let utc = TimeZone(identifier: "UTC")!
        XCTAssertEqual(FileNaming.fileName(date: date, format: .png, scale: 2, retinaSuffix: true, timeZone: utc),
                       "Shotter 2025-12-15 at 16.30.12@2x.png")
        XCTAssertEqual(FileNaming.fileName(date: date, format: .jpg, scale: 1, retinaSuffix: true, timeZone: utc),
                       "Shotter 2025-12-15 at 16.30.12.jpg")
    }

    func testPatternTokens() {
        let date = Date(timeIntervalSince1970: 1_765_816_212)
        let utc = TimeZone(identifier: "UTC")!
        XCTAssertEqual(FileNaming.expand(pattern: "%k %y%m%d-%H%M%S 100%%", date: date, kind: "Area", timeZone: utc),
                       "Area 251215-163012 100%")
        XCTAssertEqual(FileNaming.expand(pattern: "a/b:c", date: date, timeZone: utc), "a-b.c")
        XCTAssertEqual(FileNaming.expand(pattern: "  ", date: date, timeZone: utc), "Screenshot")
    }

    func testUniqueKeepsRetinaSuffixLast() {
        let folder = URL(fileURLWithPath: "/tmp/x")
        let taken: Set<String> = ["/tmp/x/a@2x.png"]
        XCTAssertEqual(FileNaming.uniqueURL(in: folder, name: "a@2x.png", exists: { taken.contains($0.path) }).lastPathComponent,
                       "a (2)@2x.png")
    }

    func testUniqueAddsSuffix() {
        let folder = URL(fileURLWithPath: "/tmp/x")
        var taken: Set<String> = ["/tmp/x/a.png", "/tmp/x/a (2).png"]
        let u = FileNaming.uniqueURL(in: folder, name: "a.png", exists: { taken.contains($0.path) })
        XCTAssertEqual(u.lastPathComponent, "a (3).png")
        taken.removeAll()
        XCTAssertEqual(FileNaming.uniqueURL(in: folder, name: "a.png", exists: { taken.contains($0.path) }).lastPathComponent, "a.png")
    }
}

final class CommandTests: XCTestCase {
    func testURLScheme() {
        XCTAssertEqual(URLCommand(url: URL(string: "shotter://capture-area")!)?.command, .captureArea)
        let open = URLCommand(url: URL(string: "shotter://open-annotate?path=/tmp/a.png")!)
        XCTAssertEqual(open?.command, .openAnnotate)
        XCTAssertEqual(open?.parameters["path"], "/tmp/a.png")
        XCTAssertNil(URLCommand(url: URL(string: "shotter://nope")!))
        XCTAssertNil(URLCommand(url: URL(string: "https://capture-area")!))
    }

    func testDefaultShortcutsTakeOverSystemKeys() {
        XCTAssertEqual(Shortcut.defaults[.captureArea]?.displayString, "⇧⌘4")
        XCTAssertEqual(Shortcut.defaults[.captureFullscreen]?.displayString, "⇧⌘3")
        XCTAssertEqual(Shortcut.defaults[.captureWindow]?.displayString, "⇧⌘5")
        // Every hotkeyable command has a distinct default.
        let all = CaptureCommand.hotkeyable.compactMap { Shortcut.defaults[$0] }
        XCTAssertEqual(Set(all).count, all.count)
    }
}

final class CounterTests: XCTestCase {
    func testStyles() {
        XCTAssertEqual(CounterStyle.numbers.label(index: 0), "1")
        XCTAssertEqual(CounterStyle.letters.label(index: 0), "A")
        XCTAssertEqual(CounterStyle.letters.label(index: 26), "AA")
        XCTAssertEqual(CounterStyle.roman.label(index: 3), "IV")
        XCTAssertEqual(CounterStyle.roman.label(index: 13), "XIV")
    }
}

final class ScrollStitchTests: XCTestCase {
    /// A long page of distinct rows; frames are windows into it under a
    /// fixed header and footer, like a web page with a sticky nav bar.
    private func page(_ count: Int) -> ScrollStitch.Rows {
        var rng = SystemRandomNumberGenerator()
        return (0..<count).map { _ in (0..<16).map { _ in Float(Int.random(in: 0...255, using: &rng)) } }
    }

    private func frame(_ page: ScrollStitch.Rows, scroll: Int, height: Int, header: Int, footer: Int) -> ScrollStitch.Rows {
        let head = Array(repeating: [Float](repeating: 10, count: 16), count: header)
        let foot = Array(repeating: [Float](repeating: 200, count: 16), count: footer)
        return head + Array(page[scroll..<(scroll + height - header - footer)]) + foot
    }

    func testFindsOffsetPastStickyHeaderAndFooter() {
        let p = page(600)
        let a = frame(p, scroll: 0, height: 120, header: 6, footer: 4)
        let b = frame(p, scroll: 37, height: 120, header: 6, footer: 4)
        let m = ScrollStitch.match(previous: a, current: b)
        XCTAssertEqual(m, ScrollStitch.Match(offset: 37, top: 6, bottom: 4))
    }

    func testNoScrollIsZero() {
        let p = page(300)
        let a = frame(p, scroll: 10, height: 100, header: 0, footer: 0)
        XCTAssertEqual(ScrollStitch.match(previous: a, current: a)?.offset, 0)
    }

    func testUnrelatedContentDoesNotMatch() {
        let a = frame(page(300), scroll: 0, height: 100, header: 0, footer: 0)
        let b = frame(page(300), scroll: 0, height: 100, header: 0, footer: 0)
        XCTAssertNil(ScrollStitch.match(previous: a, current: b))
    }

    func testPlanRebuildsThePage() {
        let p = page(1000)
        let h = 120, header = 6, footer = 4
        let scrolls = [0, 30, 75, 75, 140, 210]
        let frames = scrolls.map { frame(p, scroll: $0, height: h, header: header, footer: footer) }
        var plan = ScrollStitch.Plan(firstFrameHeight: h)
        for i in 1..<frames.count {
            guard let m = ScrollStitch.match(previous: frames[i - 1], current: frames[i]) else { return XCTFail("no match at \(i)") }
            plan.append(frame: i, match: m)
        }
        var out: ScrollStitch.Rows = []
        for piece in plan.pieces { out += frames[piece.frame][piece.start..<piece.end] }
        let expected = frame(p, scroll: 0, height: h + 210, header: header, footer: footer)
        XCTAssertEqual(out.count, expected.count)
        XCTAssertEqual(out, expected)
    }
}

final class RecordingTests: XCTestCase {
    func testTimelineLeavesOutPauses() {
        var t = RecordingTimeline()
        XCTAssertNil(t.offset(forSampleAt: 5))
        t.open(at: 100)
        t.close(at: 110)          // pause
        XCTAssertFalse(t.isOpen)
        XCTAssertEqual(t.duration(at: 125), 10)
        t.open(at: 130)           // resume
        XCTAssertEqual(t.duration(at: 135), 15)
        XCTAssertEqual(t.offset(forSampleAt: 104), 100)
        XCTAssertNil(t.offset(forSampleAt: 120), "recorded during the pause")
        XCTAssertEqual(t.offset(forSampleAt: 132), 120, "132 lands at 12 s in the file")
    }

    func testTimelineDropsAudioThatRunsIntoAPause() {
        var t = RecordingTimeline()
        t.open(at: 0)
        t.close(at: 1)
        XCTAssertEqual(t.offset(forSampleAt: 0.98, lasting: 0.02), 0)
        XCTAssertNil(t.offset(forSampleAt: 0.99, lasting: 0.02))
    }

    func testTimelineIgnoresRepeatedPauseAndResume() {
        var t = RecordingTimeline()
        t.close(at: 1)
        XCTAssertFalse(t.hasStarted)
        t.open(at: 1); t.open(at: 2)
        t.close(at: 3); t.close(at: 9)
        XCTAssertEqual(t.duration(at: 10), 2)
    }

    func testOutputSizeIsEvenAndFitsTheEncoder() {
        let odd = RecordingMath.outputSize(width: 641, height: 401, scale: 1)
        XCTAssertEqual([odd.width, odd.height], [640, 400])
        let retina = RecordingMath.outputSize(width: 641, height: 401, scale: 2)
        XCTAssertEqual([retina.width, retina.height], [1282, 802])
        let fiveK = RecordingMath.outputSize(width: 2560, height: 1440, scale: 2)
        XCTAssertEqual([fiveK.width, fiveK.height], [4096, 2304])
        let tall = RecordingMath.outputSize(width: 1440, height: 2560, scale: 2)
        XCTAssertEqual([tall.width, tall.height], [2304, 4096])
    }

    func testClock() {
        XCTAssertEqual(RecordingMath.clock(7.9), "0:07")
        XCTAssertEqual(RecordingMath.clock(750), "12:30")
        XCTAssertEqual(RecordingMath.clock(3723), "1:02:03")
    }

    func testGIFKeepsTheLastFrameOfEachSlot() {
        // 10 fps slots: two frames in the first, one in the third, then still until 2 s.
        let f = GIFPlan.frames(times: [0, 0.05, 0.21], duration: 2, fps: 10)
        XCTAssertEqual(f, [.init(index: 1, delay: 20), .init(index: 2, delay: 180)])
    }

    func testGIFDelaysAddUpToTheDuration() {
        let times = (0..<90).map { Double($0) / 30 }
        let f = GIFPlan.frames(times: times, duration: 3, fps: 15)
        XCTAssertEqual(f.count, 45)
        XCTAssertEqual(f.reduce(0) { $0 + $1.delay }, 300)
    }

    func testRecordingCommands() {
        XCTAssertEqual(URLCommand(url: URL(string: "shotter://record-area")!)?.command, .recordArea)
        XCTAssertEqual(URLCommand(url: URL(string: "shotter://stop-recording")!)?.command, .stopRecording)
        XCTAssertEqual(Shortcut.defaults[.recordArea]?.displayString, "⇧⌘9")
    }
}
