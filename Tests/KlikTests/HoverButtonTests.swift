import AppKit
import XCTest
@testable import Klik

final class HoverButtonTests: XCTestCase {
    @MainActor
    func testRepeatingConfirmationRestoresTheOriginalImageAndTint() async throws {
        _ = NSApplication.shared
        let button = HoverButton()
        let image = try XCTUnwrap(NSImage(systemSymbolName: "doc.on.doc", accessibilityDescription: nil))
        button.image = image
        button.contentTintColor = .blue
        button.showBriefConfirmation(symbol: "checkmark", color: .green, duration: 0.15)
        button.showBriefConfirmation(symbol: "checkmark", color: .green, duration: 0.15)
        XCTAssertFalse(button.image === image)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertTrue(button.image === image)
        XCTAssertEqual(button.contentTintColor, .blue)
    }

    @MainActor
    func testHoverPreservesSelectionAndIgnoresDisabledControls() throws {
        _ = NSApplication.shared
        let button = HoverButton(frame: CGRect(x: 0, y: 0, width: 33, height: 30))
        let event = try XCTUnwrap(NSEvent.mouseEvent(with: .mouseMoved, location: .zero, modifierFlags: [],
                                                     timestamp: 0, windowNumber: 0, context: nil,
                                                     eventNumber: 0, clickCount: 0, pressure: 0))
        button.mouseEntered(with: event)
        XCTAssertGreaterThan(try XCTUnwrap(button.layer?.backgroundColor).alpha, 0)
        XCTAssertEqual(button.layer?.shadowOpacity, 0)
        XCTAssertEqual(button.layer?.borderWidth, 0)
        XCTAssertEqual(button.layer?.cornerCurve, .continuous)
        button.toolSelected = true
        XCTAssertEqual(button.layer?.backgroundColor, KlikTheme.buttonSelected.cgColor)
        button.mouseExited(with: event)
        XCTAssertEqual(button.layer?.shadowOpacity, 0)
        XCTAssertEqual(button.layer?.backgroundColor, KlikTheme.buttonSelected.cgColor)
        button.toolSelected = false
        button.isEnabled = false
        button.mouseEntered(with: event)
        XCTAssertEqual(button.layer?.backgroundColor?.alpha, 0)
    }
}
