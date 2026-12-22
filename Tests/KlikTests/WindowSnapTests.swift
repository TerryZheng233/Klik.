import CoreGraphics
import XCTest
@testable import Klik

final class WindowSnapTests: XCTestCase {
    func testFullScreenUsesTheDisplayBelowTheMenuBarWithoutResizing() throws {
        let display = CGRect(x: -1512, y: -120, width: 1512, height: 982)
        let menu = WindowSnap.Surface(id: 1, frame: CGRect(x: -1512, y: -120, width: 1512, height: 33), layer: 24)
        let video = WindowSnap.Surface(id: 2, frame: CGRect(x: -1512, y: -87, width: 1512, height: 949))
        let targets = WindowSnap.targets(from: [menu, video], available: [1, 2], on: display, canvasSize: display.size, topInset: 33)
        XCTAssertEqual(targets.count, 1)
        let target = try XCTUnwrap(targets.first)
        XCTAssertEqual(target.source, .display)
        XCTAssertEqual(target.frame, CGRect(x: 0, y: 33, width: 1512, height: 949))
        XCTAssertEqual(target.previewFrame(in: CGRect(origin: .zero, size: display.size)), target.frame)
    }

    func testSnapshotSourcesDependOnVisibilityAndNotAppFocus() {
        let display = CGRect(x: 0, y: 0, width: 1000, height: 700)
        let first = WindowSnap.Surface(id: 1, frame: CGRect(x: 0, y: 0, width: 100, height: 100))
        let video = WindowSnap.Surface(id: 2, frame: CGRect(x: 200, y: 0, width: 500, height: 300))
        let behind = WindowSnap.Surface(id: 3, frame: CGRect(x: 20, y: 50, width: 300, height: 300))
        let offscreen = WindowSnap.Surface(id: 4, frame: CGRect(x: 800, y: 0, width: 500, height: 300))
        let targets = WindowSnap.targets(from: [first, video, behind, offscreen], available: [1, 2, 3, 4],
                                         on: display, canvasSize: display.size)
        XCTAssertEqual(targets.map(\.id), [1, 2, 3, 4])
        XCTAssertEqual(targets.map(\.source), [.visibleWindow, .visibleWindow, .isolatedWindow, .isolatedWindow])
        XCTAssertEqual(targets.last?.frame, offscreen.frame)
    }

    func testMaximisedWindowOverAnotherAppPreservesItsOwnTransparency() {
        let screen = CGRect(x: 0, y: 0, width: 1000, height: 700)
        let front = WindowSnap.Surface(id: 1, frame: screen)
        let behind = WindowSnap.Surface(id: 2, frame: screen.insetBy(dx: 100, dy: 100))
        let targets = WindowSnap.targets(from: [front, behind], available: [1, 2],
                                         on: screen, canvasSize: screen.size)
        XCTAssertEqual(targets, [WindowSnap(id: 1, frame: screen, source: .visibleWindow)])
        let translucent = WindowSnap.Surface(id: 3, frame: screen, alpha: 0.8)
        XCTAssertEqual(WindowSnap.targets(from: [translucent], available: [3], on: screen, canvasSize: screen.size),
                       [WindowSnap(id: 3, frame: screen, source: .isolatedWindow)])
    }

    func testFloatingPanelsAndUnavailableWindowsBlockDesktopCrops() {
        let display = CGRect(x: 0, y: 0, width: 1000, height: 700)
        let blocker = CGRect(x: 120, y: 70, width: 140, height: 100)
        let target = WindowSnap.Surface(id: 2, frame: display)
        for layer in [0, 3] {
            let above = WindowSnap.Surface(id: 1, frame: blocker, layer: layer)
            let targets = WindowSnap.targets(from: [above, target], available: layer == 0 ? [2] : [1, 2],
                                             on: display, canvasSize: display.size)
            XCTAssertEqual(targets, [WindowSnap(id: 2, frame: display)])
        }
        let popover = WindowSnap.targets(from: [target], available: [2], on: display,
                                         canvasSize: display.size, popover: blocker)
        XCTAssertEqual(popover, [WindowSnap(id: 0, frame: blocker, source: .display),
                                 WindowSnap(id: 2, frame: display)])
    }

    func testWindowsFullyCoveredByMultipleTargetsAreNeverRequested() {
        let display = CGRect(x: 0, y: 0, width: 1000, height: 700)
        let left = WindowSnap.Surface(id: 1, frame: CGRect(x: 0, y: 0, width: 550, height: 700))
        let right = WindowSnap.Surface(id: 2, frame: CGRect(x: 500, y: 0, width: 500, height: 700))
        let hidden = WindowSnap.Surface(id: 3, frame: display.insetBy(dx: -50, dy: 0))
        let targets = WindowSnap.targets(from: [left, right, hidden], available: [1, 2, 3],
                                         on: display, canvasSize: display.size)
        XCTAssertEqual(targets.map(\.id), [1, 2])
    }

    func testTopmostWindowWinsWhereFramesOverlap() {
        let front = WindowSnap(id: 1, frame: CGRect(x: 130, y: 80, width: 220, height: 160))
        let back = WindowSnap(id: 2, frame: CGRect(x: 30, y: 30, width: 260, height: 280))
        let frames = [front, back]
        XCTAssertEqual(WindowSnap.target(at: CGPoint(x: 200, y: 180), in: frames), front)
        XCTAssertEqual(WindowSnap.target(at: CGPoint(x: 100, y: 180), in: frames), back)
        XCTAssertNil(WindowSnap.target(at: CGPoint(x: 500, y: 200), in: frames))
    }

    func testProjectsFullWindowAndFitsItIntoTheCurrentDisplayForPreview() throws {
        let display = CGRect(x: -1920, y: -320, width: 1920, height: 1080)
        let spanningWindow = CGRect(x: -600, y: -400, width: 800, height: 480)
        let canvas = CGSize(width: 960, height: 540)
        let fullFrame = try XCTUnwrap(WindowSnap.localFrame(spanningWindow, display: display, canvasSize: canvas))
        XCTAssertEqual(fullFrame, CGRect(x: 660, y: -40, width: 400, height: 240))
        let target = WindowSnap(id: 1, frame: fullFrame)
        XCTAssertEqual(target.previewFrame(in: CGRect(origin: .zero, size: canvas)),
                       CGRect(x: 560, y: 0, width: 400, height: 240))
        XCTAssertNil(WindowSnap.localFrame(CGRect(x: 20, y: 0, width: 500, height: 400),
                                           display: display, canvasSize: canvas))
    }
}
