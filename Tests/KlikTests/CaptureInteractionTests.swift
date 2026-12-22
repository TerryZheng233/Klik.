import AppKit
import Carbon
import XCTest
@testable import Klik

final class CaptureInteractionTests: XCTestCase {
    @MainActor
    func testNarrowDisplayKeepsEveryToolAndPixelCountAccessible() throws {
        for width in [390, 480, 520, 640, 1512] {
            let session = try Session(width: width)
            defer { session.close() }
            let canvas = session.canvas
            let toolbar = try XCTUnwrap(canvas.subviews.first { $0 is NSVisualEffectView })
            let badge = try XCTUnwrap(canvas.subviews.first { $0.identifier?.rawValue == "capturePixelSize" })
            XCTAssertFalse(badge.isHidden)
            XCTAssertTrue(canvas.bounds.contains(toolbar.frame), "width \(width)")
            XCTAssertTrue(canvas.bounds.contains(badge.frame))
            XCTAssertFalse(badge.frame.intersects(toolbar.frame), "width \(width)")
            for button in toolbar.subviews.compactMap({ $0 as? NSButton }) {
                XCTAssertTrue(toolbar.bounds.contains(button.frame))
                XCTAssertGreaterThanOrEqual(button.bounds.width, 24)
            }
        }
    }

    @MainActor
    func testEscapeDismissesRefreshPromptWithoutLosingEditedText() async throws {
        let session = try Session()
        defer { session.close() }
        let editor = try await session.openRecognition()
        editor.string = "Corrected text"
        editor.didChangeText()
        try session.button("ocrRefresh").performClick(nil)
        let prompt = try session.view("ocrRefreshConfirmation")
        XCTAssertFalse(prompt.isHidden)
        try session.key(kVK_Return, modifiers: .command)
        XCTAssertFalse(session.canvas.isExporting)
        XCTAssertFalse(prompt.isHidden)
        try session.key(kVK_Escape)
        XCTAssertTrue(prompt.isHidden)
        XCTAssertTrue(session.canvas.isRecognizingText)
        XCTAssertTrue(session.outcomes.isEmpty)
        XCTAssertEqual(editor.string, "Corrected text")
        XCTAssertNil(session.board.data(forType: .png))
    }

    @MainActor
    func testTextShortcutsStayInTheFocusedEditorAndRefreshDiscardsOldUndo() async throws {
        let session = try Session()
        defer { session.close() }
        let editor = try await session.openRecognition()
        let overlay = try XCTUnwrap(session.canvas.subviews.compactMap { $0 as? TextRecognitionView }.first)
        let annotation = InlineMarkupTextView(origin: .zero, maximumWidth: 200, ink: .red, size: 18, text: "")
        session.canvas.addSubview(annotation)
        func command(_ key: Int, _ character: String, shift: Bool = false) throws {
            let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero,
                modifierFlags: shift ? [.command, .shift] : .command, timestamp: 0,
                windowNumber: session.panel.windowNumber, context: nil, characters: character,
                charactersIgnoringModifiers: character, isARepeat: false, keyCode: UInt16(key)))
            XCTAssertTrue(session.panel.performKeyEquivalent(with: event))
        }
        for field in [annotation, editor] {
            XCTAssertTrue(session.panel.makeFirstResponder(field))
            let original = field.string
            field.insertText("编辑", replacementRange: NSRange(location: 0, length: 0))
            try command(kVK_ANSI_A, "a")
            XCTAssertEqual(field.selectedRange(), NSRange(location: 0, length: field.string.utf16.count))
            try command(kVK_ANSI_Z, "z")
            XCTAssertEqual(field.string, original)
            try command(kVK_ANSI_Z, "Z", shift: true)
            XCTAssertEqual(field.string, "编辑" + original)
        }
        XCTAssertTrue(editor.undoManager !== annotation.undoManager)
        overlay.showResult("Replacement", emptyMessage: "")
        XCTAssertFalse(try XCTUnwrap(editor.undoManager).canUndo)
        XCTAssertEqual(editor.string, "Replacement")
    }

    @MainActor
    func testNewerCopyWinsWhileExportingAPictureAndRetryStillWorks() async throws {
        for ocr in [false, true] {
            let session = try Session()
            defer { session.close() }
            if ocr { _ = try await session.openRecognition() }
            session.canvas.export(.clipboard)
            XCTAssertTrue(session.canvas.isExporting)
            if ocr {
                XCTAssertFalse(try session.button("ocrConfirm").isEnabled)
                XCTAssertFalse(try session.button("ocrSaveImage").isEnabled)
                XCTAssertTrue(try session.button("ocrCancel").isEnabled)
            }
            session.board.clearContents()
            session.board.setString("newer text", forType: .string)
            try await waitForCaptureExport(session.canvas)
            XCTAssertEqual(session.board.string(forType: .string), "newer text")
            XCTAssertNil(session.board.data(forType: .png))
            XCTAssertTrue(session.outcomes.isEmpty)
            XCTAssertTrue(session.recorded.isEmpty)
            let label = try XCTUnwrap(session.views.compactMap { $0 as? NSTextField }.first {
                $0.stringValue == session.strings(.clipboardChanged)
            })
            if ocr {
                XCTAssertTrue(try session.button("ocrConfirm").isEnabled)
                let scroll = try XCTUnwrap(try session.view("ocrText").enclosingScrollView)
                XCTAssertFalse(label.frame.intersects(scroll.frame))
                XCTAssertGreaterThan(label.frame.height, 20)
                XCTAssertGreaterThan(scroll.frame.height, 32)
            } else {
                let toolbar = try XCTUnwrap(session.canvas.subviews.first { $0 is NSVisualEffectView })
                let status = try XCTUnwrap(label.superview)
                XCTAssertTrue(session.canvas.bounds.contains(status.frame))
                XCTAssertFalse(status.frame.intersects(toolbar.frame))
                XCTAssertFalse(try session.view("capturePixelSize").frame.intersects(status.frame))
            }
            session.canvas.export(.clipboard)
            try await waitForCaptureExport(session.canvas)
            XCTAssertEqual(session.outcomes, [.exported])
            XCTAssertEqual(session.recorded, [try XCTUnwrap(session.board.data(forType: .png))])
        }
    }

    @MainActor
    func testChangingShiftMidResizeUpdatesShapeAndUndoWaitsForMouseUp() throws {
        let session = try Session()
        defer { session.close() }
        let canvas = session.canvas
        func send(_ type: NSEvent.EventType, _ x: Int, _ y: Int) throws {
            let event = try XCTUnwrap(NSEvent.mouseEvent(with: type,
                location: canvas.convert(CGPoint(x: x, y: y), to: nil), modifierFlags: [], timestamp: 0,
                windowNumber: session.panel.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
            switch type {
            case .leftMouseDown: canvas.mouseDown(with: event)
            case .leftMouseDragged: canvas.mouseDragged(with: event)
            default: canvas.mouseUp(with: event)
            }
        }
        try session.button(session.strings(.toolRectangle)).performClick(nil)
        try send(.leftMouseDown, 80, 100)
        try send(.leftMouseDragged, 180, 180)
        try send(.leftMouseUp, 180, 180)
        let original = canvas.marks
        try send(.leftMouseDown, 130, 100)
        try send(.leftMouseUp, 130, 100)
        try send(.leftMouseDown, 180, 180)
        try send(.leftMouseDragged, 240, 200)
        let resized = canvas.marks
        XCTAssertNotEqual(original, resized)
        canvas.selectionModifiersChanged(.shift)
        let square = try XCTUnwrap(canvas.marks.last?.resizableBounds)
        XCTAssertEqual(square.width, square.height)
        canvas.selectionModifiersChanged([])
        XCTAssertEqual(canvas.marks, resized)
        canvas.undo()
        XCTAssertEqual(canvas.marks, resized)
        try send(.leftMouseUp, 240, 200)
        canvas.undo()
        XCTAssertEqual(canvas.marks, original)
    }

    @MainActor
    func testEscapeClosesColourPickerBeforeCancellingScreenshot() throws {
        let session = try Session()
        defer { session.close() }
        let paletteButton = try XCTUnwrap(session.views.compactMap { $0 as? NSButton }.first {
            $0.action == NSSelectorFromString("togglePalette")
        })
        paletteButton.performClick(nil)
        let sample = try session.button(session.strings(.inkSample))
        XCTAssertFalse(sample.isHiddenOrHasHiddenAncestor)
        try session.key(kVK_Escape)
        XCTAssertTrue(sample.isHiddenOrHasHiddenAncestor)
        XCTAssertTrue(session.outcomes.isEmpty)
        paletteButton.performClick(nil)
        sample.performClick(nil)
        try session.key(kVK_Escape)
        XCTAssertTrue(session.outcomes.isEmpty)
        try session.key(kVK_Escape)
        XCTAssertEqual(session.outcomes, [.cancelled])
    }

    @MainActor
    private final class Session {
        let panel: CapturePanel
        let canvas: CaptureView
        let board = NSPasteboard.withUniqueName()
        let strings = AppStrings(language: .english)
        private(set) var outcomes: [CapturePanel.Outcome] = []
        private(set) var recorded: [Data] = []

        init(width: Int = 640) throws {
            _ = NSApplication.shared
            let frame = CGRect(x: -4000, y: -4000, width: width, height: 480)
            let image = try XCTUnwrap(CaptureImage.bitmap(width: width, height: 480)?.makeImage())
            var finish: ((CapturePanel.Outcome) -> Void)?
            var record: ((Data) -> Void)?
            panel = CapturePanel(frame: frame, image: image, strings: strings, startScrollCapture: { _ in },
                                 recognizeText: { _ in "Original text" }, pasteboard: board,
                                 recordCapture: { record?($0) }, finish: { finish?($0) })
            canvas = try XCTUnwrap(panel.contentView as? CaptureView)
            finish = { [weak self] in self?.outcomes.append($0) }
            record = { [weak self] in self?.recorded.append($0) }
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = try XCTUnwrap(NSEvent.mouseEvent(with: type,
                    location: CGPoint(x: frame.width / 2, y: 240), modifierFlags: [], timestamp: 0,
                    windowNumber: panel.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
                if type == .leftMouseDown { canvas.mouseDown(with: event) } else { canvas.mouseUp(with: event) }
            }
        }

        var views: [NSView] {
            func all(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(all) }
            return all(canvas)
        }

        func view(_ id: String) throws -> NSView {
            try XCTUnwrap(views.first { $0.identifier?.rawValue == id })
        }

        func button(_ id: String) throws -> NSButton {
            try XCTUnwrap(views.compactMap { $0 as? NSButton }.first { $0.identifier?.rawValue == id || $0.toolTip == id })
        }

        func openRecognition() async throws -> NSTextView {
            try button(strings(.toolRecognizeText)).performClick(nil)
            let editor = try XCTUnwrap(try view("ocrText") as? NSTextView)
            for _ in 0..<100 where !editor.isEditable { try await Task.sleep(for: .milliseconds(5)) }
            XCTAssertEqual(editor.string, "Original text")
            return editor
        }

        func key(_ keyCode: Int, modifiers: NSEvent.ModifierFlags = []) throws {
            panel.sendEvent(try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
                timestamp: 0, windowNumber: panel.windowNumber, context: nil, characters: "",
                charactersIgnoringModifiers: "", isARepeat: false, keyCode: UInt16(keyCode))))
        }

        func close() {
            panel.orderOut(nil)
            board.releaseGlobally()
        }
    }
}
