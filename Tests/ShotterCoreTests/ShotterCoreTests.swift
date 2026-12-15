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
