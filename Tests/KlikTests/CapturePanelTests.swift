import AppKit
import Carbon
import ImageIO
import XCTest
@testable import Klik

final class CapturePanelTests: XCTestCase {
    @MainActor
    func testFullScreenWindowControlsStayBelowMenuBarAndExportTheFrozenPixels() async throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main)
        let frame = screen.frame
        let top = max(screen.safeAreaInsets.top, frame.maxY - screen.visibleFrame.maxY, NSStatusBar.system.thickness)
        let window = CGRect(x: 0, y: top, width: frame.width, height: frame.height - top)
        let target = WindowSnap(id: 42, frame: window, source: .display)
        let bitmap = try XCTUnwrap(CaptureImage.bitmap(width: Int(frame.width) * 2, height: Int(frame.height) * 2))
        bitmap.setFillColor(NSColor.systemBlue.cgColor)
        bitmap.fill(CGRect(x: 0, y: 0, width: bitmap.width, height: bitmap.height))
        bitmap.setFillColor(NSColor.orange.cgColor)
        bitmap.fill(CGRect(x: bitmap.width - 20, y: 0, width: 20, height: bitmap.height))
        let frozen = try XCTUnwrap(bitmap.makeImage())
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        var outcomes: [CapturePanel.Outcome] = []
        let panel = CapturePanel(frame: frame, image: frozen, windowTargets: [target],
                                 pasteboard: board) { outcomes.append($0) }
        defer { panel.orderOut(nil) }
        XCTAssertTrue(panel.styleMask.contains(.nonactivatingPanel))
        let canvas = try XCTUnwrap(panel.contentView as? CaptureView)
        let point = CGPoint(x: frame.width / 2, y: frame.height / 2)
        panel.sendEvent(try space(.keyDown))
        canvas.mouseDown(with: try mouse(.leftMouseDown, at: point, in: panel))
        canvas.mouseUp(with: try mouse(.leftMouseUp, at: point, in: panel))
        panel.sendEvent(try space(.keyUp))
        let toolbar = try XCTUnwrap(canvas.subviews.first { $0 is NSVisualEffectView })
        let tick = try XCTUnwrap(toolbar.subviews.compactMap { $0 as? HoverButton }.first {
            $0.action == NSSelectorFromString("confirm")
        })
        XCTAssertFalse(toolbar.isHidden)
        XCTAssertGreaterThanOrEqual(toolbar.frame.minY, top + 5)
        let hover = tick.convert(CGPoint(x: tick.bounds.midX, y: tick.bounds.midY), to: nil)
        canvas.updatePointer(at: hover)
        tick.setHovered(true)
        XCTAssertTrue(outcomes.isEmpty)
        XCTAssertNil(board.data(forType: .png))
        tick.performClick(nil)
        try await waitForCaptureExport(canvas)
        XCTAssertEqual(outcomes, [.exported])
        let expected = try XCTUnwrap(frozen.cropping(to: window.applying(.init(scaleX: 2, y: 2))))
        XCTAssertEqual(board.data(forType: .png), CaptureImage.png(expected))
    }

    @MainActor
    func testNormalCaptureHasNoCropButton() throws {
        _ = NSApplication.shared
        let panel = CapturePanel(frame: CGRect(x: -2000, y: -2000, width: 640, height: 480),
                                 image: try testImage()) { _ in }
        defer { panel.orderOut(nil) }
        let canvas = try XCTUnwrap(panel.contentView as? CaptureView)
        let toolbar = try XCTUnwrap(canvas.subviews.first { $0 is NSVisualEffectView })
        XCTAssertFalse(toolbar.subviews.contains { $0.identifier?.rawValue == "cropButton" })
    }

    @MainActor
    func testUndoAndRedoMarksKeepLatestCaptureBounds() async throws {
        _ = NSApplication.shared
        let strings = AppStrings(language: .english)
        var saved: Data?
        let panel = CapturePanel(frame: CGRect(x: -2000, y: -2000, width: 640, height: 480),
                                 image: try testImage(), strings: strings, saveDownload: { saved = $0 }) { _ in }
        defer { panel.orderOut(nil) }
        let canvas = try XCTUnwrap(panel.contentView as? CaptureView)
        func drag(_ start: CGPoint, _ end: CGPoint) throws {
            canvas.mouseDown(with: try mouse(.leftMouseDown, at: start, in: panel))
            canvas.mouseDragged(with: try mouse(.leftMouseDragged, at: end, in: panel))
            canvas.mouseUp(with: try mouse(.leftMouseUp, at: end, in: panel))
        }
        func pressZ(_ flags: NSEvent.ModifierFlags) throws {
            panel.sendEvent(try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                timestamp: 0, windowNumber: panel.windowNumber, context: nil, characters: "z",
                charactersIgnoringModifiers: "z", isARepeat: false, keyCode: UInt16(kVK_ANSI_Z))))
        }
        try drag(CGPoint(x: 100, y: 80), CGPoint(x: 500, y: 400))
        let toolbar = try XCTUnwrap(canvas.subviews.first { $0 is NSVisualEffectView })
        try XCTUnwrap(toolbar.subviews.compactMap { $0 as? NSButton }
            .first { $0.toolTip == strings(.toolRectangle) }).performClick(nil)
        try drag(CGPoint(x: 162, y: 118), CGPoint(x: 190, y: 162))
        XCTAssertEqual(canvas.marks.count, 1)
        try drag(CGPoint(x: 500, y: 400), CGPoint(x: 340, y: 300))
        var changes: [CGSize] = []
        canvas.onDocumentSizeChange = { changes.append($0) }
        try pressZ(.command)
        XCTAssertTrue(canvas.marks.isEmpty)
        XCTAssertTrue(changes.isEmpty)
        try drag(CGPoint(x: 340, y: 300), CGPoint(x: 310, y: 260))
        try pressZ([.command, .shift])
        XCTAssertEqual(canvas.marks.count, 1)
        XCTAssertEqual(changes, [CGSize(width: 210, height: 180)])
        try pressZ(.command)
        canvas.export(.downloads)
        try await waitForCaptureExport(canvas)
        let source = try XCTUnwrap(CGImageSourceCreateWithData(XCTUnwrap(saved) as CFData, nil))
        let output = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        XCTAssertEqual(output.width, 210)
        XCTAssertEqual(output.height, 180)
    }

    @MainActor
    func testLongImageCropExportsAtOriginalResolution() throws {
        _ = NSApplication.shared
        let bitmap = try XCTUnwrap(CGContext(data: nil, width: 1200, height: 2400, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let image = try XCTUnwrap(bitmap.makeImage())
        let document = CaptureImage(image: image, size: CGSize(width: 300, height: 600), origin: CGPoint(x: 20, y: 20))
        let canvas = CaptureView(document: document, size: CGSize(width: 340, height: 640), strings: AppStrings()) {}
        let panel = NSPanel(contentRect: CGRect(x: -2000, y: -2000, width: 340, height: 640),
                            styleMask: .borderless, backing: .buffered, defer: false)
        panel.contentView = canvas
        defer { panel.orderOut(nil) }
        let host = NSView(frame: CGRect(x: 0, y: 0, width: 640, height: 80))
        _ = canvas.pinDocumentToolbar(to: host, inset: 8)
        let toolbar = try XCTUnwrap(host.subviews.first { $0.identifier?.rawValue == "scrollPreviewToolbar" })
        let crop = try XCTUnwrap(toolbar.subviews.compactMap { $0 as? NSButton }
            .first { $0.identifier?.rawValue == "cropButton" })
        crop.performClick(nil)
        let start = CGPoint(x: 70, y: 500), end = CGPoint(x: 270, y: 300)
        canvas.mouseDown(with: try mouse(.leftMouseDown, at: start, in: panel))
        canvas.mouseDragged(with: try mouse(.leftMouseDragged, at: end, in: panel))
        canvas.mouseUp(with: try mouse(.leftMouseUp, at: end, in: panel))
        XCTAssertEqual(try XCTUnwrap(canvas.cropRect).size, CGSize(width: 200, height: 200))
        canvas.applyCrop()
        canvas.undo()
        crop.performClick(nil)
        XCTAssertEqual(try XCTUnwrap(canvas.cropRect).size, CGSize(width: 300, height: 600))
        canvas.cancelCrop()
        canvas.redo()
        crop.performClick(nil)
        XCTAssertEqual(try XCTUnwrap(canvas.cropRect).size, CGSize(width: 200, height: 200))
        canvas.cancelCrop()
        var output: CGImage?
        canvas.onDocumentExport = { _, image in output = image }
        canvas.export(.clipboard)
        let cropped = try XCTUnwrap(output)
        XCTAssertEqual(cropped.width, 800)
        XCTAssertEqual(cropped.height, 800)
    }

    @MainActor
    func testLongImagePreviewShowsActualExportDimensionsAfterCrop() throws {
        _ = NSApplication.shared
        let image = try XCTUnwrap(CaptureImage.bitmap(width: 360, height: 1600)?.makeImage())
        let strings = AppStrings(language: .english)
        let preview = ScrollCapturePreview(image: image, axis: .vertical,
            screenFrame: CGRect(x: -2000, y: -2000, width: 900, height: 720), strings: strings, message: nil)
        defer { preview.orderOut(nil) }
        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
        let children = descendants(try XCTUnwrap(preview.contentView))
        let scroll = try XCTUnwrap(children.compactMap { $0 as? NSScrollView }.first)
        let canvas = try XCTUnwrap(scroll.documentView as? CaptureView)
        let label = try XCTUnwrap(children.compactMap { $0 as? NSTextField }
            .first { $0.stringValue == strings(.scrollDimensions, 360, 1600) })
        let crop = try XCTUnwrap(children.compactMap { $0 as? NSButton }.first { $0.identifier?.rawValue == "cropButton" })
        crop.performClick(nil)
        let start = canvas.convert(CGPoint(x: canvas.bounds.midX - 80, y: 70), to: nil)
        let end = canvas.convert(CGPoint(x: canvas.bounds.midX + 80, y: 270), to: nil)
        canvas.mouseDown(with: try mouse(.leftMouseDown, at: start, in: preview))
        canvas.mouseDragged(with: try mouse(.leftMouseDragged, at: end, in: preview))
        canvas.mouseUp(with: try mouse(.leftMouseUp, at: end, in: preview))
        canvas.applyCrop()
        var exported: CGImage?
        preview.onExport = { _, image in exported = image }
        canvas.export(.clipboard)
        let output = try XCTUnwrap(exported)
        XCTAssertEqual(output.width, 160)
        XCTAssertEqual(output.height, 200)
        XCTAssertEqual(label.stringValue, strings(.scrollDimensions, output.width, output.height))
        canvas.undo()
        XCTAssertEqual(label.stringValue, strings(.scrollDimensions, image.width, image.height))
        canvas.redo()
        XCTAssertEqual(label.stringValue, strings(.scrollDimensions, output.width, output.height))
    }

    @MainActor
    func testHoldingReturnDoesNotExportAfterApplyingLongImageCrop() throws {
        _ = NSApplication.shared
        let image = try XCTUnwrap(CaptureImage.bitmap(width: 360, height: 1600)?.makeImage())
        let preview = ScrollCapturePreview(image: image, axis: .vertical,
            screenFrame: CGRect(x: -2000, y: -2000, width: 900, height: 720), strings: AppStrings(), message: nil)
        defer { preview.orderOut(nil) }
        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
        let children = descendants(try XCTUnwrap(preview.contentView))
        let scroll = try XCTUnwrap(children.compactMap { $0 as? NSScrollView }.first)
        let canvas = try XCTUnwrap(scroll.documentView as? CaptureView)
        let crop = try XCTUnwrap(children.compactMap { $0 as? NSButton }.first { $0.identifier?.rawValue == "cropButton" })
        crop.performClick(nil)
        let start = canvas.convert(CGPoint(x: canvas.bounds.midX - 80, y: 70), to: nil)
        let end = canvas.convert(CGPoint(x: canvas.bounds.midX + 80, y: 270), to: nil)
        canvas.mouseDown(with: try mouse(.leftMouseDown, at: start, in: preview))
        canvas.mouseDragged(with: try mouse(.leftMouseDragged, at: end, in: preview))
        canvas.mouseUp(with: try mouse(.leftMouseUp, at: end, in: preview))
        XCTAssertTrue(canvas.isCropping)
        var exports: [CaptureView.Destination] = []
        preview.onExport = { destination, _ in exports.append(destination) }
        func pressReturn(isRepeat: Bool) throws {
            let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: 0, windowNumber: preview.windowNumber, context: nil, characters: "\r",
                charactersIgnoringModifiers: "\r", isARepeat: isRepeat, keyCode: UInt16(kVK_Return)))
            preview.sendEvent(event)
        }
        try pressReturn(isRepeat: false)
        XCTAssertFalse(canvas.isCropping)
        XCTAssertTrue(exports.isEmpty)
        try pressReturn(isRepeat: true)
        XCTAssertTrue(exports.isEmpty, "Exports after one physical key press: \(exports)")
        try pressReturn(isRepeat: false)
        XCTAssertEqual(exports, [.clipboard])
    }

    @MainActor
    func testWindowSelectionModeDoesNotStickAfterMovingBetweenDisplays() throws {
        _ = NSApplication.shared
        let image = try testImage()
        let target = WindowSnap(id: 1, frame: CGRect(x: 100, y: 100, width: 200, height: 200), source: .display)
        let first = CapturePanel(frame: CGRect(x: -2000, y: -2000, width: 640, height: 480),
                                 image: image, windowTargets: [target]) { _ in }
        let second = CapturePanel(frame: CGRect(x: -1360, y: -2000, width: 640, height: 480),
                                  image: image, windowTargets: [target]) { _ in }
        defer { first.orderOut(nil); second.orderOut(nil) }
        let canvas = try XCTUnwrap(first.contentView as? CaptureView)
        func space(_ type: NSEvent.EventType, in panel: CapturePanel) throws -> NSEvent {
            try XCTUnwrap(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [],
                timestamp: 0, windowNumber: panel.windowNumber, context: nil, characters: " ",
                charactersIgnoringModifiers: " ", isARepeat: false, keyCode: UInt16(kVK_Space)))
        }
        first.sendEvent(try space(.keyDown, in: first))
        XCTAssertTrue(canvas.isWindowSnapHeld)
        let held = first.isWindowSnapHeld
        first.orderOut(nil)
        second.isWindowSnapHeld = held
        XCTAssertTrue(second.isWindowSnapHeld)
        second.sendEvent(try space(.keyUp, in: second))
        XCTAssertFalse(second.isWindowSnapHeld)
        second.orderOut(nil)
        XCTAssertFalse(canvas.isWindowSnapHeld, "The original panel keeps selecting windows after Space is released")
    }

    @MainActor
    func testHoldingSpaceUsesSystemCursorOverAndBetweenWindows() throws {
        _ = NSApplication.shared
        let target = WindowSnap(id: 1, frame: CGRect(x: 100, y: 100, width: 200, height: 200))
        let panel = CapturePanel(frame: CGRect(x: -2000, y: -2000, width: 640, height: 480),
                                 image: try testImage(), windowTargets: [target]) { _ in }
        defer { panel.orderOut(nil) }
        let canvas = try XCTUnwrap(panel.contentView as? CaptureView)
        let pointer = try XCTUnwrap(canvas.subviews.first {
            $0.identifier == NSUserInterfaceItemIdentifier("capturePointer")
        })
        let inside = CGPoint(x: 150, y: 330)
        let outside = CGPoint(x: 30, y: 450)
        canvas.updatePointer(at: inside)
        panel.sendEvent(try space(.keyDown))
        canvas.updatePointer(at: inside)
        XCTAssertTrue(pointer.isHidden)
        XCTAssertEqual(NSCursor.current, .pointingHand)
        NSCursor.arrow.set()
        canvas.updatePointer(at: inside)
        XCTAssertEqual(NSCursor.current, .pointingHand)
        canvas.updatePointer(at: outside)
        XCTAssertTrue(pointer.isHidden)
        XCTAssertEqual(NSCursor.current, .crosshair)
        panel.sendEvent(try space(.keyUp))
        XCTAssertFalse(canvas.isWindowSnapHeld)
    }

    func testMagnifierStaysInsideDisplayAtEachCorner() {
        let bounds = CGRect(x: 0, y: 0, width: 640, height: 480)
        for point in [CGPoint(x: 1, y: 1), CGPoint(x: 639, y: 1),
                      CGPoint(x: 1, y: 479), CGPoint(x: 639, y: 479)] {
            let frame = MagnifierLayout.frame(near: point, in: bounds)
            XCTAssertTrue(bounds.contains(frame))
            XCTAssertFalse(frame.contains(point))
        }
    }

    @MainActor
    func testMagnifierAppearsOnlyDuringSelectionAndResize() throws {
        _ = NSApplication.shared
        let panel = CapturePanel(frame: CGRect(x: -2_000, y: -2_000, width: 640, height: 480),
                                 image: try testImage()) { _ in }
        defer { panel.orderOut(nil) }
        let canvas = try XCTUnwrap(panel.contentView)
        let magnifier = try XCTUnwrap(canvas.subviews.first { $0.identifier?.rawValue == "captureMagnifier" })
        XCTAssertTrue(magnifier.isHidden)
        let start = CGPoint(x: 100, y: 400)
        let end = CGPoint(x: 400, y: 100)
        canvas.mouseDown(with: try mouse(.leftMouseDown, at: start, in: panel))
        XCTAssertFalse(magnifier.isHidden)
        canvas.mouseDragged(with: try mouse(.leftMouseDragged, at: end, in: panel))
        XCTAssertFalse(magnifier.isHidden)
        canvas.mouseUp(with: try mouse(.leftMouseUp, at: end, in: panel))
        XCTAssertTrue(magnifier.isHidden)
        canvas.mouseDown(with: try mouse(.leftMouseDown, at: end, in: panel))
        XCTAssertFalse(magnifier.isHidden)
        canvas.mouseDragged(with: try mouse(.leftMouseDragged, at: CGPoint(x: 420, y: 80), in: panel))
        XCTAssertFalse(magnifier.isHidden)
        canvas.mouseUp(with: try mouse(.leftMouseUp, at: CGPoint(x: 420, y: 80), in: panel))
        XCTAssertTrue(magnifier.isHidden)
    }

    @MainActor
    func testMagnifierCentersImageAtSelectionPoint() throws {
        _ = NSApplication.shared
        let context = try XCTUnwrap(CGContext(data: nil, width: 640, height: 480, bitsPerComponent: 8,
                                             bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(NSColor.red.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: 300, height: 480))
        context.setFillColor(NSColor.blue.cgColor)
        context.fill(CGRect(x: 300, y: 0, width: 340, height: 480))
        let panel = CapturePanel(frame: CGRect(x: -2_000, y: -2_000, width: 640, height: 480),
                                 image: try XCTUnwrap(context.makeImage())) { _ in }
        defer { panel.orderOut(nil) }
        let canvas = try XCTUnwrap(panel.contentView)
        let magnifier = try XCTUnwrap(canvas.subviews.first { $0.identifier?.rawValue == "captureMagnifier" })
        canvas.mouseDown(with: try mouse(.leftMouseDown, at: CGPoint(x: 300, y: 240), in: panel))
        let bitmap = try XCTUnwrap(magnifier.bitmapImageRepForCachingDisplay(in: magnifier.bounds))
        magnifier.cacheDisplay(in: magnifier.bounds, to: bitmap)
        let y = bitmap.pixelsHigh / 2 - 12
        let left = try XCTUnwrap(bitmap.colorAt(x: bitmap.pixelsWide / 2 - 20, y: y)?.usingColorSpace(.deviceRGB))
        let right = try XCTUnwrap(bitmap.colorAt(x: bitmap.pixelsWide / 2 + 20, y: y)?.usingColorSpace(.deviceRGB))
        XCTAssertGreaterThan(left.redComponent, left.blueComponent)
        XCTAssertGreaterThan(right.blueComponent, right.redComponent)
    }

    @MainActor
    func testScrollingRequiresScreenSelectionInsteadOfProjectedWindow() async throws {
        _ = NSApplication.shared
        let image = try testImage()
        let strings = AppStrings(language: .english)
        let target = WindowSnap(id: 123, frame: CGRect(x: -180, y: 40, width: 500, height: 400))
        var scrollRegions: [CGRect] = []
        let panel = CapturePanel(frame: CGRect(x: -2000, y: -2000, width: 640, height: 480),
                                 image: image, windowTargets: [target], windowImages: [target.id: image], strings: strings,
                                 startScrollCapture: { scrollRegions.append($0) }) { _ in }
        defer { panel.orderOut(nil) }
        let canvas = try XCTUnwrap(panel.contentView)
        func scrollButton(in view: NSView) -> NSButton? {
            if let button = view as? NSButton, button.accessibilityLabel() == strings(.toolScrollCapture) { return button }
            return view.subviews.lazy.compactMap(scrollButton(in:)).first
        }
        let button = try XCTUnwrap(scrollButton(in: canvas))
        let windowPoint = CGPoint(x: 100, y: 330)
        panel.sendEvent(try space(.keyDown))
        canvas.mouseDown(with: try mouse(.leftMouseDown, at: windowPoint, in: panel))
        canvas.mouseUp(with: try mouse(.leftMouseUp, at: windowPoint, in: panel))
        panel.sendEvent(try space(.keyUp))
        for _ in 0..<30 where button.isHiddenOrHasHiddenAncestor { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(button.isHiddenOrHasHiddenAncestor)
        XCTAssertFalse(button.isEnabled)
        button.performClick(nil)
        XCTAssertTrue(scrollRegions.isEmpty)

        let start = CGPoint(x: 575, y: 420)
        let end = CGPoint(x: 350, y: 240)
        canvas.mouseDown(with: try mouse(.leftMouseDown, at: start, in: panel))
        canvas.mouseDragged(with: try mouse(.leftMouseDragged, at: end, in: panel))
        canvas.mouseUp(with: try mouse(.leftMouseUp, at: end, in: panel))
        XCTAssertTrue(button.isEnabled)
        button.performClick(nil)
        XCTAssertEqual(scrollRegions, [CGRect(x: 350, y: 60, width: 225, height: 180)])
    }

    @MainActor
    func testScrollCaptureToolbarPassesTheSelectedDisplayRegion() throws {
        _ = NSApplication.shared
        let strings = AppStrings(language: .english)
        var selected: CGRect?
        let panel = CapturePanel(frame: CGRect(x: -2_000, y: -2_000, width: 640, height: 480),
                                 image: try testImage(), strings: strings,
                                 startScrollCapture: { selected = $0 }) { _ in XCTFail("Capture closed") }
        defer { panel.orderOut(nil) }
        let canvas = try XCTUnwrap(panel.contentView)
        let toolbar = try XCTUnwrap(canvas.subviews.first { $0 is NSVisualEffectView })
        let button = try XCTUnwrap(toolbar.subviews.compactMap { $0 as? NSButton }
            .first { $0.toolTip == strings(.toolScrollCapture) })
        let start = CGPoint(x: 40, y: 400)
        func select(to end: CGPoint) throws {
            canvas.mouseDown(with: try mouse(.leftMouseDown, at: start, in: panel))
            canvas.mouseDragged(with: try mouse(.leftMouseDragged, at: end, in: panel))
            canvas.mouseUp(with: try mouse(.leftMouseUp, at: end, in: panel))
        }

        try select(to: CGPoint(x: 80, y: 340))
        button.performClick(nil)
        XCTAssertNil(selected)

        let freshStart = CGPoint(x: 30, y: 420)
        let end = CGPoint(x: 340, y: 150)
        canvas.mouseDown(with: try mouse(.leftMouseDown, at: freshStart, in: panel))
        canvas.mouseDragged(with: try mouse(.leftMouseDragged, at: end, in: panel))
        canvas.mouseUp(with: try mouse(.leftMouseUp, at: end, in: panel))
        button.performClick(nil)
        XCTAssertEqual(selected, CGRect(x: 30, y: 60, width: 310, height: 270))
    }

    @MainActor
    func testStitchedPreviewClipsItsSurfaceInsideTransparentShadowMargins() throws {
        _ = NSApplication.shared
        let preview = ScrollCapturePreview(image: try testImage(), axis: .vertical,
                                           screenFrame: CGRect(x: -2_000, y: -2_000, width: 900, height: 720),
                                           strings: AppStrings(), message: nil)
        defer { preview.orderOut(nil) }
        XCTAssertFalse(preview.isOpaque)
        XCTAssertEqual(preview.backgroundColor, .clear)
        XCTAssertFalse(preview.hasShadow)
        let chrome = try XCTUnwrap(preview.contentView)
        let surface = try XCTUnwrap(chrome.subviews.first { $0.identifier?.rawValue == "scrollPreviewSurface" })
        XCTAssertTrue(chrome.bounds.contains(surface.frame))
        XCTAssertGreaterThan(surface.frame.minX, chrome.bounds.minX)
        XCTAssertLessThan(surface.frame.maxX, chrome.bounds.maxX)
        XCTAssertGreaterThan(surface.frame.minY, chrome.bounds.minY)
        XCTAssertLessThan(surface.frame.maxY, chrome.bounds.maxY)
        XCTAssertEqual(chrome.layer?.isOpaque, false)
        XCTAssertNotNil(chrome.layer?.shadowPath)
        XCTAssertEqual(surface.layer?.cornerCurve, .continuous)
        XCTAssertEqual(surface.layer?.masksToBounds, true)
    }

    @MainActor
    func testScrollingPreviewUsesOptionForSizeAndPreservesNormalScrolling() throws {
        _ = NSApplication.shared
        let strings = AppStrings(language: .english)
        let context = try XCTUnwrap(CaptureImage.bitmap(width: 360, height: 1_600))
        let preview = ScrollCapturePreview(image: try XCTUnwrap(context.makeImage()), axis: .vertical,
                                           screenFrame: CGRect(x: -2_000, y: -2_000, width: 900, height: 720),
                                           strings: strings, message: nil)
        defer { preview.orderOut(nil) }
        func views(_ view: NSView) -> [NSView] { view.subviews + view.subviews.flatMap(views) }
        let children = views(try XCTUnwrap(preview.contentView))
        let scroll = try XCTUnwrap(children.compactMap { $0 as? NSScrollView }.first)
        let canvas = try XCTUnwrap(scroll.documentView as? CaptureView)
        try XCTUnwrap(children.compactMap { $0 as? NSButton }.first { $0.toolTip == strings(.toolPen) }).performClick(nil)
        let y = canvas.visibleRect.midY
        let point = canvas.convert(CGPoint(x: canvas.bounds.midX, y: y), to: nil)
        XCTAssertFalse(canvas.adjustMarkupSize(delta: 4, precise: false, at: point))
        XCTAssertTrue(canvas.adjustMarkupSize(delta: 8, precise: true, at: point, modifiers: .option))
        let start = canvas.convert(CGPoint(x: canvas.bounds.midX - 50, y: y), to: nil)
        let end = canvas.convert(CGPoint(x: canvas.bounds.midX + 50, y: y), to: nil)
        canvas.mouseDown(with: try mouse(.leftMouseDown, at: start, in: preview))
        canvas.mouseDragged(with: try mouse(.leftMouseDragged, at: end, in: preview))
        canvas.mouseUp(with: try mouse(.leftMouseUp, at: end, in: preview))
        XCTAssertEqual(canvas.marks.last?.lineWidth, 4.5)
        canvas.mouseDown(with: try mouse(.leftMouseDown, at: point, in: preview))
        canvas.mouseUp(with: try mouse(.leftMouseUp, at: point, in: preview))
        XCTAssertTrue(canvas.adjustMarkupSize(delta: 1, precise: false, at: point, modifiers: .option))
        XCTAssertEqual(canvas.marks.last?.lineWidth, 5.5)
    }

    @MainActor
    func testDoubleClickEditsTextInScrollingPreview() throws {
        _ = NSApplication.shared
        let strings = AppStrings(language: .english)
        let context = try XCTUnwrap(CaptureImage.bitmap(width: 360, height: 1600))
        let panel = ScrollCapturePreview(image: try XCTUnwrap(context.makeImage()), axis: .vertical,
                                         screenFrame: CGRect(x: -2000, y: -2000, width: 900, height: 720), strings: strings, message: nil)
        defer { panel.orderOut(nil) }
        func views(_ view: NSView) -> [NSView] { view.subviews + view.subviews.flatMap(views) }
        let children = views(try XCTUnwrap(panel.contentView))
        let scroll = try XCTUnwrap(children.compactMap { $0 as? NSScrollView }.first)
        let canvas = try XCTUnwrap(scroll.documentView as? CaptureView)
        try XCTUnwrap(children.compactMap { $0 as? NSButton }.first { $0.toolTip == strings(.toolText) }).performClick(nil)
        let position = CGPoint(x: canvas.bounds.midX, y: canvas.visibleRect.midY)
        let windowPoint = canvas.convert(position, to: nil)
        canvas.mouseDown(with: try mouse(.leftMouseDown, at: windowPoint, in: panel))
        let input = try XCTUnwrap(canvas.subviews.compactMap { $0 as? InlineMarkupTextView }.first)
        input.string = "Long image"
        canvas.finishTextEditing()
        guard case .text(_, let origin, _, _) = try XCTUnwrap(canvas.marks.first) else { return XCTFail("Missing text") }
        let hit = canvas.convert(CGPoint(x: origin.x + 6, y: origin.y + 6), to: nil)
        canvas.mouseDown(with: try mouse(.leftMouseDown, at: hit, in: panel))
        canvas.mouseUp(with: try mouse(.leftMouseUp, at: hit, in: panel))
        canvas.mouseDown(with: try mouse(.leftMouseDown, at: hit, in: panel, count: 2))
        let edit = try XCTUnwrap(canvas.subviews.compactMap { $0 as? InlineMarkupTextView }.first)
        XCTAssertEqual(edit.string, "Long image")
        edit.string = "Updated"
        canvas.finishTextEditing()
        XCTAssertEqual(canvas.marks.first, .text("Updated", origin, .red, size: 18))
        canvas.undo()
        XCTAssertEqual(canvas.marks.first, .text("Long image", origin, .red, size: 18))
    }

    @MainActor
    func testBendArrowInScrollingPreview() throws {
        _ = NSApplication.shared
        let strings = AppStrings(language: .english)
        let context = try XCTUnwrap(CaptureImage.bitmap(width: 360, height: 1_600))
        let preview = ScrollCapturePreview(image: try XCTUnwrap(context.makeImage()), axis: .vertical,
                                           screenFrame: CGRect(x: -2_000, y: -2_000, width: 900, height: 720),
                                           strings: strings, message: nil)
        defer { preview.orderOut(nil) }
        func views(_ view: NSView) -> [NSView] { view.subviews + view.subviews.flatMap(views) }
        let children = views(try XCTUnwrap(preview.contentView))
        let scroll = try XCTUnwrap(children.compactMap { $0 as? NSScrollView }.first)
        let canvas = try XCTUnwrap(scroll.documentView as? CaptureView)
        try XCTUnwrap(children.compactMap { $0 as? NSButton }
            .first { $0.toolTip == strings(.toolArrow) }).performClick(nil)
        func event(_ type: NSEvent.EventType, _ point: CGPoint) throws -> NSEvent {
            try mouse(type, at: canvas.convert(point, to: nil), in: preview)
        }
        func drag(_ start: CGPoint, _ end: CGPoint) throws {
            canvas.mouseDown(with: try event(.leftMouseDown, start))
            canvas.mouseDragged(with: try event(.leftMouseDragged, end))
            canvas.mouseUp(with: try event(.leftMouseUp, end))
        }
        let y = canvas.visibleRect.midY
        try drag(CGPoint(x: canvas.bounds.midX - 60, y: y), CGPoint(x: canvas.bounds.midX + 60, y: y))
        let original = try XCTUnwrap(canvas.marks.first?.arrowGeometry)
        let select = CGPoint(x: original.start.x + (original.end.x - original.start.x) / 6,
                             y: original.start.y + (original.end.y - original.start.y) / 6)
        canvas.mouseDown(with: try event(.leftMouseDown, select))
        canvas.mouseUp(with: try event(.leftMouseUp, select))
        try drag(original.middle, CGPoint(x: original.middle.x, y: original.middle.y + 40))
        let arrow = try XCTUnwrap(canvas.marks.first?.arrowGeometry)
        XCTAssertTrue(arrow.curved)
        XCTAssertEqual(arrow.middle.y, original.middle.y + 40, accuracy: 0.1)
    }

    @MainActor
    func testStitchedPreviewExportsMarksFromSeparateViewports() throws {
        _ = NSApplication.shared
        let strings = AppStrings(language: .english)
        let context = try XCTUnwrap(CaptureImage.bitmap(width: 360, height: 1_600))
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 360, height: 1_600))
        let preview = ScrollCapturePreview(image: try XCTUnwrap(context.makeImage()), axis: .vertical,
                                           screenFrame: CGRect(x: -2_000, y: -2_000, width: 900, height: 720),
                                           strings: strings, message: nil)
        defer { preview.orderOut(nil) }
        func views(in view: NSView) -> [NSView] { view.subviews + view.subviews.flatMap { views(in: $0) } }
        let children = views(in: try XCTUnwrap(preview.contentView))
        let scroll = try XCTUnwrap(children.compactMap { $0 as? NSScrollView }.first)
        let canvas = try XCTUnwrap(scroll.documentView as? CaptureView)
        let rectangle = try XCTUnwrap(children.compactMap { $0 as? NSButton }
            .first { $0.toolTip == strings(.toolRectangle) })
        let save = try XCTUnwrap(children.compactMap { $0 as? NSButton }
            .first { $0.toolTip == strings(.toolDownload) })
        rectangle.performClick(nil)
        func mark(y: CGFloat) throws {
            let x = canvas.bounds.midX - 40
            let start = canvas.convert(CGPoint(x: x, y: y), to: nil)
            let end = canvas.convert(CGPoint(x: x + 80, y: y + 60), to: nil)
            canvas.mouseDown(with: try mouse(.leftMouseDown, at: start, in: preview))
            canvas.mouseDragged(with: try mouse(.leftMouseDragged, at: end, in: preview))
            canvas.mouseUp(with: try mouse(.leftMouseUp, at: end, in: preview))
        }
        try mark(y: 90)
        scroll.contentView.scroll(to: CGPoint(x: 0, y: 700))
        scroll.reflectScrolledClipView(scroll.contentView)
        try mark(y: canvas.visibleRect.minY + 100)
        XCTAssertEqual(canvas.marks.count, 2)

        var saved: CGImage?
        preview.onExport = { destination, image in
            XCTAssertEqual(destination, .downloads)
            saved = image
        }
        save.performClick(nil)
        let result = try XCTUnwrap(saved)
        XCTAssertEqual(result.width, 360)
        XCTAssertEqual(result.height, 1_600)
        let pixels = CaptureImage(image: result, size: CGSize(width: 360, height: 1_600))
        for mark in canvas.marks {
            let rect = try XCTUnwrap(mark.movableBounds)
            let color = try XCTUnwrap(pixels.color(at: CGPoint(x: 180, y: rect.minY - 10)))
            XCTAssertGreaterThan(color.red, color.green + 0.2)
        }
    }

    @MainActor
    func testSelectionBadgeShowsExportPixelsAndTracksShiftImmediately() async throws {
        _ = NSApplication.shared
        let strings = AppStrings(language: .english)
        let source = try XCTUnwrap(CaptureImage.bitmap(width: 1_280, height: 960)?.makeImage())
        var exported: Data?
        let panel = CapturePanel(frame: CGRect(x: -2_000, y: -2_000, width: 640, height: 480), image: source,
                                 windowTargets: [WindowSnap(id: 1, frame: CGRect(x: 20, y: 20, width: 240, height: 120))],
                                 strings: strings, saveDownload: { exported = $0 }) { _ in }
        defer { panel.orderOut(nil) }
        let canvas = try XCTUnwrap(panel.contentView)
        func badge(_ id: String) throws -> (NSView, NSTextField) {
            let view = try XCTUnwrap(canvas.subviews.first { $0.identifier?.rawValue == id })
            view.layoutSubtreeIfNeeded()
            return (view, try XCTUnwrap(view.subviews.compactMap { $0 as? NSTextField }.first))
        }
        let (hint, label) = try badge("captureModeHint")
        XCTAssertEqual(label.stringValue, "Hold space to select a window")
        XCTAssertEqual(label.frame.midX, hint.bounds.midX, accuracy: 0.5)
        XCTAssertEqual(label.frame.midY, hint.bounds.midY, accuracy: 0.5)
        let hintWidth = (label.stringValue as NSString).size(withAttributes: [.font: label.font ?? NSFont.systemFont(ofSize: 12)]).width
        XCTAssertGreaterThanOrEqual(label.frame.width, hintWidth + 6)

        let start = CGPoint(x: 100.25, y: 380.25)
        let end = CGPoint(x: 222.75, y: 292.25)
        canvas.mouseDown(with: try mouse(.leftMouseDown, at: start, in: panel))
        canvas.mouseDragged(with: try mouse(.leftMouseDragged, at: end, in: panel))
        let (size, dimensions) = try badge("capturePixelSize")
        XCTAssertFalse(size.isHidden)
        XCTAssertEqual(dimensions.stringValue, "246 x 177")
        func shift(_ modifiers: NSEvent.ModifierFlags) throws {
            let event = try XCTUnwrap(NSEvent.keyEvent(with: .flagsChanged, location: end, modifierFlags: modifiers,
                timestamp: 0, windowNumber: panel.windowNumber, context: nil, characters: "",
                charactersIgnoringModifiers: "", isARepeat: false, keyCode: UInt16(kVK_Shift)))
            panel.sendEvent(event)
        }
        try shift(.shift)
        XCTAssertEqual(dimensions.stringValue, "245 x 245")
        try shift([])
        XCTAssertEqual(dimensions.stringValue, "246 x 177")
        canvas.mouseUp(with: try mouse(.leftMouseUp, at: end, in: panel, modifiers: .shift))
        XCTAssertEqual(dimensions.stringValue, "245 x 245")

        let save = try XCTUnwrap(canvas.subviews.flatMap(\.subviews).compactMap { $0 as? NSButton }
            .first { $0.toolTip == strings(.toolDownload) })
        save.performClick(nil)
        try await waitForCaptureExport(canvas)
        let png = try XCTUnwrap(exported)
        let imageSource = try XCTUnwrap(CGImageSourceCreateWithData(png as CFData, nil))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(imageSource, 0, nil))
        XCTAssertEqual(image.width, 245)
        XCTAssertEqual(image.height, 245)
    }

    @MainActor
    func testEllipseButtonPrecedesRectangleAndShiftDrawsACircle() throws {
        _ = NSApplication.shared
        let strings = AppStrings(language: .english)
        let panel = CapturePanel(frame: CGRect(x: -2_000, y: -2_000, width: 640, height: 480),
                                 image: try testImage(), strings: strings) { _ in }
        defer { panel.orderOut(nil) }
        let canvas = try XCTUnwrap(panel.contentView as? CaptureView)
        let controls = canvas.subviews.flatMap(\.subviews).compactMap { $0 as? NSButton }
        let ellipse = try XCTUnwrap(controls.first { $0.toolTip == strings(.toolEllipse) })
        let rectangle = try XCTUnwrap(controls.first { $0.toolTip == strings(.toolRectangle) })
        XCTAssertEqual(ellipse.frame.maxX, rectangle.frame.minX, accuracy: 0.5)

        func drag(_ start: CGPoint, _ end: CGPoint, modifiers: NSEvent.ModifierFlags = []) throws {
            canvas.mouseDown(with: try mouse(.leftMouseDown, at: start, in: panel, modifiers: modifiers))
            canvas.mouseDragged(with: try mouse(.leftMouseDragged, at: end, in: panel, modifiers: modifiers))
            canvas.mouseUp(with: try mouse(.leftMouseUp, at: end, in: panel, modifiers: modifiers))
        }
        try drag(CGPoint(x: 80, y: 420), CGPoint(x: 550, y: 70))
        ellipse.performClick(nil)
        try drag(CGPoint(x: 130, y: 370), CGPoint(x: 245, y: 330))
        try drag(CGPoint(x: 305, y: 365), CGPoint(x: 410, y: 310), modifiers: .shift)
        XCTAssertEqual(canvas.marks, [
            .ellipse(CGRect(x: 130, y: 110, width: 115, height: 40), .red),
            .ellipse(CGRect(x: 305, y: 115, width: 105, height: 105), .red)
        ])
        XCTAssertTrue(canvas.marks[1].hitTest(CGPoint(x: 357.5, y: 115)))
        XCTAssertFalse(canvas.marks[1].hitTest(CGPoint(x: 357.5, y: 167.5)))
        canvas.undo()
        XCTAssertEqual(canvas.marks.count, 1)
        canvas.redo()
        XCTAssertEqual(canvas.marks.count, 2)
    }

    @MainActor
    func testSelectedRegionCanBeCopiedByDoubleClickOrEnter() async throws {
        _ = NSApplication.shared
        let image = try testImage()
        for useEnter in [false, true] {
            let board = NSPasteboard.withUniqueName()
            defer { board.releaseGlobally() }
            var outcome: CapturePanel.Outcome?
            let panel = CapturePanel(frame: CGRect(x: -2_000, y: -2_000, width: 640, height: 480),
                                     image: image, pasteboard: board) { outcome = $0 }
            defer { panel.orderOut(nil) }
            let canvas = try XCTUnwrap(panel.contentView)
            let start = CGPoint(x: 100, y: 400)
            let end = CGPoint(x: 400, y: 100)
            let middle = CGPoint(x: 250, y: 250)
            canvas.mouseDown(with: try mouse(.leftMouseDown, at: start, in: panel))
            canvas.mouseDragged(with: try mouse(.leftMouseDragged, at: end, in: panel))
            canvas.mouseUp(with: try mouse(.leftMouseUp, at: end, in: panel))
            if useEnter {
                let key = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                                         timestamp: 0, windowNumber: panel.windowNumber,
                                                         context: nil, characters: "\r",
                                                         charactersIgnoringModifiers: "\r", isARepeat: false,
                                                         keyCode: UInt16(kVK_Return)))
                panel.sendEvent(key)
            } else {
                for count in 1...2 {
                    canvas.mouseDown(with: try mouse(.leftMouseDown, at: middle, in: panel, count: count))
                    canvas.mouseUp(with: try mouse(.leftMouseUp, at: middle, in: panel, count: count))
                }
            }
            try await waitForCaptureExport(canvas)
            XCTAssertEqual(outcome, .exported)
            let png = try XCTUnwrap(board.data(forType: .png))
            let source = try XCTUnwrap(CGImageSourceCreateWithData(png as CFData, nil))
            let result = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
            XCTAssertEqual(result.width, 300)
            XCTAssertEqual(result.height, 300)
        }
    }

    @MainActor
    func testDoubleClickOnAMarkOrSelectionHandleDoesNotCopy() async throws {
        _ = NSApplication.shared
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.setString("keep", forType: .string)
        let strings = AppStrings(language: .english)
        let panel = CapturePanel(frame: CGRect(x: -2000, y: -2000, width: 640, height: 480),
                                 image: try testImage(), strings: strings, pasteboard: board) { _ in
            XCTFail("Editing a mark or selection must not finish capture")
        }
        defer { panel.orderOut(nil) }
        let canvas = try XCTUnwrap(panel.contentView as? CaptureView)
        func drag(from start: CGPoint, to end: CGPoint) throws {
            canvas.mouseDown(with: try mouse(.leftMouseDown, at: start, in: panel))
            canvas.mouseDragged(with: try mouse(.leftMouseDragged, at: end, in: panel))
            canvas.mouseUp(with: try mouse(.leftMouseUp, at: end, in: panel))
        }
        try drag(from: CGPoint(x: 50, y: 430), to: CGPoint(x: 590, y: 50))
        let toolbar = try XCTUnwrap(canvas.subviews.first { $0 is NSVisualEffectView })
        let rectangle = try XCTUnwrap(toolbar.subviews.compactMap { $0 as? NSButton }.first {
            $0.toolTip == strings(.toolRectangle)
        })
        rectangle.performClick(nil)
        try drag(from: CGPoint(x: 150, y: 320), to: CGPoint(x: 350, y: 180))
        rectangle.performClick(nil)
        XCTAssertEqual(canvas.marks.count, 1)
        for point in [CGPoint(x: 150, y: 250), CGPoint(x: 51, y: 240)] {
            for count in 1...2 {
                canvas.mouseDown(with: try mouse(.leftMouseDown, at: point, in: panel, count: count))
                canvas.mouseUp(with: try mouse(.leftMouseUp, at: point, in: panel, count: count))
            }
            try await waitForCaptureExport(canvas)
            XCTAssertEqual(board.string(forType: .string), "keep")
        }
    }

    @MainActor
    func testDoubleClickCopiesDisplay() async throws {
        _ = NSApplication.shared
        let image = try testImage()
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("KlikPanelHistory-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let history = CaptureHistory(directory: directory)
        var outcome: CapturePanel.Outcome?
        var recorded: Data?
        let panel = CapturePanel(frame: CGRect(x: -2_000, y: -2_000, width: 640, height: 480),
                                 image: image, pasteboard: board,
                                 recordCapture: { png in
                                     recorded = png
                                     do { try history.record(png) } catch { XCTFail("History write failed: \(error)") }
                                 }) { outcome = $0 }
        defer { panel.orderOut(nil) }
        let canvas = try XCTUnwrap(panel.contentView)
        let point = CGPoint(x: 300, y: 240)
        for count in 1...2 {
            canvas.mouseDown(with: try mouse(.leftMouseDown, at: point, in: panel, count: count))
            canvas.mouseUp(with: try mouse(.leftMouseUp, at: point, in: panel, count: count))
        }
        try await waitForCaptureExport(canvas)
        XCTAssertEqual(outcome, .exported)
        XCTAssertNotNil(board.data(forType: .png))
        XCTAssertEqual(recorded, board.data(forType: .png))
        let saved = try XCTUnwrap(history.entries().first)
        XCTAssertEqual(try Data(contentsOf: saved), board.data(forType: .png))
    }

    @MainActor
    func testDoubleClickCopiesBothVisibleAndObscuredWindows() async throws {
        _ = NSApplication.shared
        let image = try testImage()
        let bitmap = try XCTUnwrap(CaptureImage.bitmap(width: 160, height: 160))
        bitmap.setFillColor(NSColor.orange.cgColor)
        bitmap.fill(CGRect(x: 0, y: 0, width: 160, height: 160))
        let window = try XCTUnwrap(bitmap.makeImage())
        for source in [WindowSnap.Source.display, .visibleWindow, .isolatedWindow] {
            let board = NSPasteboard.withUniqueName()
            defer { board.releaseGlobally() }
            let exported = expectation(description: "Window copied")
            let target = WindowSnap(id: 123, frame: CGRect(x: 400, y: 80, width: 160, height: 160), source: source)
            let panel = CapturePanel(frame: CGRect(x: -2_000, y: -2_000, width: 640, height: 480),
                                     image: image, windowTargets: [target],
                                     windowImages: [target.id: window], pasteboard: board) { outcome in
                XCTAssertEqual(outcome, .exported)
                exported.fulfill()
            }
            defer { panel.orderOut(nil) }
            let canvas = try XCTUnwrap(panel.contentView)
            let point = CGPoint(x: 450, y: 320)
            panel.sendEvent(try space(.keyDown))
            canvas.mouseDown(with: try mouse(.leftMouseDown, at: point, in: panel))
            canvas.mouseUp(with: try mouse(.leftMouseUp, at: point, in: panel))
            canvas.mouseDown(with: try mouse(.leftMouseDown, at: point, in: panel, count: 2))
            canvas.mouseUp(with: try mouse(.leftMouseUp, at: point, in: panel, count: 2))
            XCTAssertTrue(panel.isExporting)
            await fulfillment(of: [exported], timeout: 2)
            let expected = source == .isolatedWindow ? window : try XCTUnwrap(image.cropping(to: target.frame))
            XCTAssertEqual(board.data(forType: .png), CaptureImage.png(expected))
        }
    }

    @MainActor
    func testImmediateReturnCopiesFrozenWindowOnceAndEscapeCanStillCancel() async throws {
        _ = NSApplication.shared
        let target = WindowSnap(id: 123, frame: CGRect(x: 400, y: 80, width: 160, height: 160))
        let windowImage = try XCTUnwrap(CaptureImage.bitmap(width: 320, height: 320)?.makeImage())
        for cancel in [false, true] {
            let board = NSPasteboard.withUniqueName()
            defer { board.releaseGlobally() }
            board.setString("keep", forType: .string)
            var outcomes: [CapturePanel.Outcome] = []
            let panel = CapturePanel(frame: CGRect(x: -2000, y: -2000, width: 640, height: 480),
                                     image: try testImage(), windowTargets: [target],
                                     windowImages: [target.id: windowImage], pasteboard: board) { outcomes.append($0) }
            defer { panel.orderOut(nil) }
            let canvas = try XCTUnwrap(panel.contentView as? CaptureView)
            let point = CGPoint(x: 450, y: 320)
            panel.sendEvent(try space(.keyDown))
            canvas.mouseDown(with: try mouse(.leftMouseDown, at: point, in: panel))
            canvas.mouseUp(with: try mouse(.leftMouseUp, at: point, in: panel))
            panel.sendEvent(try space(.keyUp))
            func key(_ code: Int) throws {
                panel.sendEvent(try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero,
                    modifierFlags: [], timestamp: 0, windowNumber: panel.windowNumber, context: nil,
                    characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: UInt16(code))))
            }
            try key(kVK_Return)
            try key(kVK_ANSI_KeypadEnter)
            XCTAssertTrue(panel.isExporting)
            if cancel { try key(kVK_Escape) }
            await Task.yield()
            try await waitForCaptureExport(canvas)
            if cancel {
                XCTAssertEqual(outcomes, [.cancelled])
                XCTAssertEqual(board.string(forType: .string), "keep")
            } else {
                XCTAssertEqual(outcomes, [.exported])
                XCTAssertEqual(board.data(forType: .png), CaptureImage.png(windowImage))
            }
        }
    }

    @MainActor
    func testUnavailableWindowKeepsCaptureOpenAndNeverCopiesTheDesktop() throws {
        _ = NSApplication.shared
        let target = WindowSnap(id: 1, frame: CGRect(x: 400, y: 80, width: 160, height: 160))
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.setString("keep", forType: .string)
        var outcomes: [CapturePanel.Outcome] = []
        let panel = CapturePanel(frame: CGRect(x: -2000, y: -2000, width: 640, height: 480),
                                 image: try testImage(), windowTargets: [target],
                                 pasteboard: board) { outcomes.append($0) }
        defer { panel.orderOut(nil) }
        let canvas = try XCTUnwrap(panel.contentView as? CaptureView)
        let point = CGPoint(x: 450, y: 320)
        panel.sendEvent(try space(.keyDown))
        canvas.mouseDown(with: try mouse(.leftMouseDown, at: point, in: panel))
        canvas.mouseUp(with: try mouse(.leftMouseUp, at: point, in: panel))
        panel.sendEvent(try space(.keyUp))
        canvas.export(.clipboard)
        XCTAssertTrue(canvas.canSnapToWindow)
        XCTAssertFalse(canvas.isExporting)
        XCTAssertTrue(outcomes.isEmpty)
        XCTAssertEqual(board.string(forType: .string), "keep")
        canvas.cancel()
        XCTAssertEqual(outcomes, [.cancelled])
    }

    @MainActor
    func testHeldSpaceDoesNotReachFirstResponderAfterSelectingWindow() async throws {
        _ = NSApplication.shared
        let image = try testImage()
        let target = WindowSnap(id: 123, frame: CGRect(x: 400, y: 80, width: 160, height: 160))
        let panel = CapturePanel(frame: CGRect(x: -2_000, y: -2_000, width: 640, height: 480),
                                 image: image, windowTargets: [target], windowImages: [target.id: image]) { _ in
            XCTFail("Capture closed")
        }
        defer { panel.orderOut(nil) }
        let canvas = try XCTUnwrap(panel.contentView)
        let responder = SpaceKeyTestResponder(frame: .zero)
        canvas.addSubview(responder)
        let point = CGPoint(x: 450, y: 320)

        panel.sendEvent(try space(.keyDown))
        XCTAssertTrue(panel.isWindowSnapHeld)
        canvas.mouseDown(with: try mouse(.leftMouseDown, at: point, in: panel))
        canvas.mouseUp(with: try mouse(.leftMouseUp, at: point, in: panel))
        XCTAssertTrue(panel.makeFirstResponder(responder))
        let repeatEvent = try space(.keyDown, isRepeat: true)
        panel.sendEvent(repeatEvent)
        XCTAssertEqual(responder.spaceKeyDowns, 0, "Space leaked immediately after selecting a window")

        await Task.yield()
        panel.sendEvent(repeatEvent)
        XCTAssertEqual(responder.spaceKeyDowns, 0, "Space leaked after the selection was ready")

        panel.sendEvent(try space(.keyUp))
        XCTAssertFalse(panel.isWindowSnapHeld)
        let previousCount = responder.spaceKeyDowns
        panel.sendEvent(try space(.keyDown))
        XCTAssertEqual(responder.spaceKeyDowns, previousCount + 1, "A fresh press should reach the responder")
    }

    @MainActor
    func testDoubleClickCopiesMenuFromFrozenScreen() async throws {
        _ = NSApplication.shared
        let image = try testImage()
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        var outcome: CapturePanel.Outcome?
        let menu = WindowSnap(id: 0, frame: CGRect(x: 400, y: 80, width: 160, height: 160), source: .display)
        let panel = CapturePanel(frame: CGRect(x: -2_000, y: -2_000, width: 640, height: 480),
                                 image: image, windowTargets: [menu], pasteboard: board) { outcome = $0 }
        defer { panel.orderOut(nil) }
        let canvas = try XCTUnwrap(panel.contentView)
        let point = CGPoint(x: 450, y: 320)
        panel.sendEvent(try space(.keyDown))
        for count in 1...2 {
            canvas.mouseDown(with: try mouse(.leftMouseDown, at: point, in: panel, count: count))
            canvas.mouseUp(with: try mouse(.leftMouseUp, at: point, in: panel, count: count))
        }
        try await waitForCaptureExport(canvas)
        XCTAssertEqual(outcome, .exported)
        let data = try XCTUnwrap(board.data(forType: .png))
        let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
        let result = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        XCTAssertEqual(result.width, 160)
        XCTAssertEqual(result.height, 160)
    }

    @MainActor
    func testClickOutsideWindowWhileHoldingSpaceKeepsSelecting() throws {
        _ = NSApplication.shared
        let size = CGSize(width: 640, height: 480)
        let context = try XCTUnwrap(CGContext(data: nil, width: Int(size.width), height: Int(size.height),
                                             bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let image = try XCTUnwrap(context.makeImage())
        let target = WindowSnap(id: 1, frame: CGRect(x: 400, y: 80, width: 160, height: 160))
        let panel = CapturePanel(frame: CGRect(origin: CGPoint(x: -2_000, y: -2_000), size: size),
                                 image: image, windowTargets: [target], windowImages: [target.id: image]) { _ in
            XCTFail("The capture should stay open")
        }
        defer { panel.orderOut(nil) }
        let canvas = try XCTUnwrap(panel.contentView)
        let toolbar = try XCTUnwrap(canvas.subviews.first { $0 is NSVisualEffectView })
        let point = CGPoint(x: 80, y: 240)

        panel.sendEvent(try space(.keyDown))
        canvas.mouseDown(with: try mouse(.leftMouseDown, at: point, in: panel))
        // Releasing Space before the mouse button should still finish a window-mode click.
        panel.sendEvent(try space(.keyUp))
        canvas.mouseUp(with: try mouse(.leftMouseUp, at: point, in: panel))
        XCTAssertTrue(toolbar.isHidden)

        canvas.mouseDown(with: try mouse(.leftMouseDown, at: point, in: panel))
        canvas.mouseUp(with: try mouse(.leftMouseUp, at: point, in: panel))
        XCTAssertFalse(toolbar.isHidden)
    }

    @MainActor
    func testCanvasPointUsesInkColor() throws {
        _ = NSApplication.shared
        func center(_ ink: Ink) throws -> NSColor {
            let data = try XCTUnwrap(CaptureView.Pointer.canvasPointCursor(for: ink).image.tiffRepresentation)
            let bitmap = try XCTUnwrap(NSBitmapImageRep(data: data))
            return try XCTUnwrap(bitmap.colorAt(x: bitmap.pixelsWide / 2, y: bitmap.pixelsHigh / 2))
                .usingColorSpace(.sRGB) ?? .clear
        }
        let red = try center(.red), blue = try center(.blue)
        XCTAssertGreaterThan(red.redComponent, red.blueComponent)
        XCTAssertGreaterThan(blue.blueComponent, blue.redComponent)
        let custom = try center(.custom(CoverColor(red: 0.15, green: 0.8, blue: 0.3)))
        XCTAssertGreaterThan(custom.greenComponent, custom.redComponent)
    }

    @MainActor
    func testColorPickerAvailableBeforeChoosingMarkupTool() throws {
        _ = NSApplication.shared
        let strings = AppStrings(language: .english)
        let panel = CapturePanel(frame: CGRect(x: -2000, y: -2000, width: 640, height: 480),
                                 image: try testImage(), strings: strings) { _ in }
        defer { panel.orderOut(nil) }
        let canvas = try XCTUnwrap(panel.contentView)
        canvas.mouseDown(with: try mouse(.leftMouseDown, at: CGPoint(x: 100, y: 400), in: panel))
        canvas.mouseDragged(with: try mouse(.leftMouseDragged, at: CGPoint(x: 500, y: 50), in: panel))
        canvas.mouseUp(with: try mouse(.leftMouseUp, at: CGPoint(x: 500, y: 50), in: panel))
        let trays = canvas.subviews.compactMap { $0 as? NSVisualEffectView }
        let toolbar = try XCTUnwrap(trays.first)
        let color = try XCTUnwrap(toolbar.subviews.compactMap { $0 as? NSButton }
            .first { $0.toolTip == strings(.inkPicker, strings(.inkRed)) })
        XCTAssertFalse(color.isHidden)
        color.performClick(nil)
        let palette = try XCTUnwrap(trays.first { $0 !== toolbar && $0.subviews.count == Ink.allCases.count + 1 })
        XCTAssertFalse(palette.isHidden)
        let blue = try XCTUnwrap(palette.subviews.compactMap { $0 as? NSButton }.first { $0.toolTip == strings(.inkBlue) })
        blue.performClick(nil)
        XCTAssertTrue(palette.isHidden)
        XCTAssertEqual(color.toolTip, strings(.inkPicker, strings(.inkBlue)))
        XCTAssertFalse(color.isHidden)
    }

    @MainActor
    func testShiftConstrainedMarkupInCaptureAndOCR() async throws {
        _ = NSApplication.shared
        let strings = AppStrings(language: .english)
        let panel = CapturePanel(frame: CGRect(x: -2000, y: -2000, width: 640, height: 480),
                                 image: try testImage(), strings: strings,
                                 recognizeText: { _ in "text" }) { _ in }
        defer { panel.orderOut(nil) }
        let canvas = try XCTUnwrap(panel.contentView as? CaptureView)
        func event(_ type: NSEvent.EventType, _ p: CGPoint, shift: Bool = false) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: p, modifierFlags: shift ? .shift : [],
                timestamp: 0, windowNumber: panel.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        }
        canvas.mouseDown(with: try event(.leftMouseDown, CGPoint(x: 100, y: 400)))
        canvas.mouseDragged(with: try event(.leftMouseDragged, CGPoint(x: 500, y: 50)))
        canvas.mouseUp(with: try event(.leftMouseUp, CGPoint(x: 500, y: 50)))
        let toolbar = try XCTUnwrap(canvas.subviews.first { $0 is NSVisualEffectView })
        func button(_ key: UIKey, _ parent: NSView) throws -> NSButton {
            try XCTUnwrap(parent.subviews.compactMap { $0 as? NSButton }.first { $0.toolTip == strings(key) })
        }
        try button(.toolRectangle, toolbar).performClick(nil)
        canvas.mouseDown(with: try event(.leftMouseDown, CGPoint(x: 160, y: 340)))
        canvas.mouseDragged(with: try event(.leftMouseDragged, CGPoint(x: 230, y: 310), shift: true))
        canvas.mouseUp(with: try event(.leftMouseUp, CGPoint(x: 230, y: 310), shift: true))
        guard case .rectangle(let square, _, _) = try XCTUnwrap(canvas.marks.last) else { return XCTFail("missing rectangle") }
        XCTAssertEqual(square.width, square.height, accuracy: 0.001)
        try button(.toolRecognizeText, toolbar).performClick(nil)
        try await Task.sleep(for: .milliseconds(50))
        let overlay = try XCTUnwrap(canvas.subviews.first { $0.identifier?.rawValue == "ocrOverlay" })
        let image = try XCTUnwrap(overlay.subviews.compactMap { $0 as? RecognitionImageView }.first)
        let tools = try XCTUnwrap(overlay.subviews.first { $0.identifier?.rawValue == "ocrMarkupToolbar" })
        try button(.toolPen, tools).performClick(nil)
        let a = image.convert(image.displayPoint(for: CGPoint(x: 300, y: 200)), to: nil)
        let b = image.convert(image.displayPoint(for: CGPoint(x: 320, y: 240)), to: nil)
        let c = image.convert(image.displayPoint(for: CGPoint(x: 400, y: 260)), to: nil)
        image.mouseDown(with: try event(.leftMouseDown, a))
        image.mouseDragged(with: try event(.leftMouseDragged, b, shift: true))
        image.mouseUp(with: try event(.leftMouseUp, c, shift: true))
        guard case .pen(let points, _, _) = try XCTUnwrap(canvas.marks.last) else { return XCTFail("missing line") }
        XCTAssertEqual(points.count, 2)
        XCTAssertEqual(points[0].x, 300, accuracy: 0.01)
        XCTAssertEqual(points[1].x, 400, accuracy: 0.01)
        canvas.recognitionUndo()
        XCTAssertEqual(canvas.marks.count, 1)
        canvas.recognitionRedo()
        XCTAssertEqual(canvas.marks.last, .pen(points, .red))
    }

    func testShiftConstraintsStayInsideSelection() {
        let bounds = CGRect(x: 0, y: 0, width: 100, height: 80)
        let squareEnd = MarkConstraint.squareEnd(from: CGPoint(x: 90, y: 30), toward: CGPoint(x: 40, y: 75), in: bounds)
        XCTAssertEqual(squareEnd, CGPoint(x: 40, y: 80))
        let arrow = MarkConstraint.snappedEnd(from: CGPoint(x: 50, y: 40), toward: CGPoint(x: 90, y: 48), in: bounds)
        XCTAssertEqual(arrow.y, 40, accuracy: 0.001)
        let diagonal = MarkConstraint.snappedEnd(from: CGPoint(x: 90, y: 70), toward: CGPoint(x: 100, y: 80), in: bounds)
        XCTAssertEqual(diagonal.x, 100, accuracy: 0.001)
        XCTAssertEqual(diagonal.y, 80, accuracy: 0.001)
    }

    @MainActor
    func testCoverCanBeRecoloredWithoutRedrawing() throws {
        _ = NSApplication.shared
        let strings = AppStrings(language: .english)
        var outcome: CapturePanel.Outcome?
        let panel = CapturePanel(frame: CGRect(x: -2000, y: -2000, width: 640, height: 480),
                                 image: try testImage(), strings: strings) { outcome = $0 }
        defer { panel.orderOut(nil) }
        let canvas = try XCTUnwrap(panel.contentView as? CaptureView)
        canvas.mouseDown(with: try mouse(.leftMouseDown, at: CGPoint(x: 100, y: 400), in: panel))
        canvas.mouseDragged(with: try mouse(.leftMouseDragged, at: CGPoint(x: 500, y: 50), in: panel))
        canvas.mouseUp(with: try mouse(.leftMouseUp, at: CGPoint(x: 500, y: 50), in: panel))
        let toolbar = try XCTUnwrap(canvas.subviews.first { $0 is NSVisualEffectView })
        try XCTUnwrap(toolbar.subviews.compactMap { $0 as? NSButton }.first { $0.toolTip == strings(.toolMosaic) }).performClick(nil)
        let options = try XCTUnwrap(canvas.subviews.compactMap { $0 as? MosaicOptions }.first)
        try XCTUnwrap(options.subviews.compactMap { $0 as? NSButton }.first { $0.toolTip == strings(.mosaicSolid) }).performClick(nil)
        canvas.mouseDown(with: try mouse(.leftMouseDown, at: CGPoint(x: 250, y: 250), in: panel))
        canvas.mouseDragged(with: try mouse(.leftMouseDragged, at: CGPoint(x: 300, y: 250), in: panel))
        canvas.mouseUp(with: try mouse(.leftMouseUp, at: CGPoint(x: 300, y: 250), in: panel))
        let original = try XCTUnwrap(canvas.marks.last)
        canvas.export(.clipboard)
        XCTAssertNil(outcome, "Pending striped cover must be colored before export")
        XCTAssertTrue(options.isHidden)
        canvas.updatePointer(at: CGPoint(x: 350, y: 200))
        XCTAssertEqual(canvas.pointer, .eyedropper)
        canvas.mouseDown(with: try mouse(.leftMouseDown, at: CGPoint(x: 350, y: 200), in: panel))
        canvas.mouseUp(with: try mouse(.leftMouseUp, at: CGPoint(x: 350, y: 200), in: panel))
        guard case .mosaic(_, _, let style, _) = try XCTUnwrap(canvas.marks.last) else { return XCTFail("missing cover") }
        XCTAssertEqual(style, .manual)
        XCTAssertFalse(options.isHidden)
        let eyedropper = try XCTUnwrap(options.subviews.compactMap { $0 as? NSButton }.first { $0.toolTip == strings(.mosaicPickColor) })
        XCTAssertFalse(eyedropper.isHidden)
        canvas.undo()
        XCTAssertEqual(canvas.marks.last, original)
        canvas.redo()
        guard case .mosaic(_, _, let redoneStyle, _) = try XCTUnwrap(canvas.marks.last) else { return XCTFail("missing cover") }
        XCTAssertEqual(redoneStyle, .manual)
    }

    @MainActor
    func testShiftKeepsBothMosaicBrushesStraight() throws {
        _ = NSApplication.shared
        for mode in [MosaicStyle.pixel, .brush] {
            let strings = AppStrings(language: .english)
            let panel = CapturePanel(frame: CGRect(x: -2000, y: -2000, width: 640, height: 480),
                                     image: try testImage(), strings: strings) { _ in }
            defer { panel.orderOut(nil) }
            let canvas = try XCTUnwrap(panel.contentView as? CaptureView)
            func event(_ type: NSEvent.EventType, _ p: CGPoint, shift: Bool = false) throws -> NSEvent {
                try XCTUnwrap(NSEvent.mouseEvent(with: type, location: p, modifierFlags: shift ? .shift : [],
                    timestamp: 0, windowNumber: panel.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
            }
            canvas.mouseDown(with: try event(.leftMouseDown, CGPoint(x: 100, y: 400)))
            canvas.mouseDragged(with: try event(.leftMouseDragged, CGPoint(x: 500, y: 50)))
            canvas.mouseUp(with: try event(.leftMouseUp, CGPoint(x: 500, y: 50)))
            let toolbar = try XCTUnwrap(canvas.subviews.first { $0 is NSVisualEffectView })
            try XCTUnwrap(toolbar.subviews.compactMap { $0 as? NSButton }.first { $0.toolTip == strings(.toolMosaic) }).performClick(nil)
            let options = try XCTUnwrap(canvas.subviews.compactMap { $0 as? MosaicOptions }.first)
            try XCTUnwrap(options.subviews.compactMap { $0 as? NSButton }.first { $0.toolTip == strings(mode.label) }).performClick(nil)
            canvas.mouseDown(with: try event(.leftMouseDown, CGPoint(x: 180, y: 300)))
            canvas.mouseDragged(with: try event(.leftMouseDragged, CGPoint(x: 220, y: 250), shift: true))
            canvas.mouseUp(with: try event(.leftMouseUp, CGPoint(x: 280, y: 300), shift: true))
            guard case .mosaic(let points, _, let style, _) = try XCTUnwrap(canvas.marks.last) else { return XCTFail("missing stroke") }
            XCTAssertEqual(style, mode)
            XCTAssertEqual(points.count, 2)
            XCTAssertEqual(points[0].y, points[1].y, accuracy: 0.001)
        }
    }

    @MainActor
    func testMosaicScrollChangesSizeOnlyOverSelection() throws {
        _ = NSApplication.shared
        let strings = AppStrings(language: .english)
        let panel = CapturePanel(frame: CGRect(x: -2000, y: -2000, width: 640, height: 480),
                                 image: try testImage(), strings: strings) { _ in }
        defer { panel.orderOut(nil) }
        let canvas = try XCTUnwrap(panel.contentView as? CaptureView)
        canvas.mouseDown(with: try mouse(.leftMouseDown, at: CGPoint(x: 100, y: 400), in: panel))
        canvas.mouseDragged(with: try mouse(.leftMouseDragged, at: CGPoint(x: 500, y: 50), in: panel))
        canvas.mouseUp(with: try mouse(.leftMouseUp, at: CGPoint(x: 500, y: 50), in: panel))
        let toolbar = try XCTUnwrap(canvas.subviews.first { $0 is NSVisualEffectView })
        try XCTUnwrap(toolbar.subviews.compactMap { $0 as? NSButton }
            .first { $0.toolTip == strings(.toolMosaic) }).performClick(nil)
        canvas.updatePointer(at: CGPoint(x: 300, y: 250))
        let hint = try XCTUnwrap(canvas.subviews.first { $0.identifier?.rawValue == "mosaicScrollHint" })
        XCTAssertFalse(hint.isHidden)
        XCTAssertNil(hint.hitTest(CGPoint(x: 1, y: 1)))
        XCTAssertGreaterThan(hint.frame.minX, 300)
        XCTAssertTrue(canvas.adjustMosaicSize(delta: 1, precise: false, at: CGPoint(x: 300, y: 250)))
        XCTAssertTrue(hint.isHidden)
        XCTAssertEqual(canvas.mosaicDiameter, 34)
        XCTAssertFalse(canvas.adjustMosaicSize(delta: 1, precise: false, at: CGPoint(x: 5, y: 5)))
        XCTAssertTrue(canvas.adjustMosaicSize(delta: -1000, precise: true, at: CGPoint(x: 300, y: 250)))
        XCTAssertEqual(canvas.mosaicDiameter, 10)
        XCTAssertTrue(canvas.adjustMosaicSize(delta: 1000, precise: true, at: CGPoint(x: 300, y: 250)))
        XCTAssertEqual(canvas.mosaicDiameter, 100)
        let outline = try XCTUnwrap(canvas.subviews.first { $0.identifier?.rawValue == "mosaicBrushOutline" })
        XCTAssertFalse(outline.isHidden)
        XCTAssertEqual(outline.frame.width, 104, accuracy: 0.01)
        let center = canvas.convert(CGPoint(x: 300, y: 250), from: nil)
        XCTAssertEqual(outline.frame.midX, center.x, accuracy: 0.01)
        XCTAssertEqual(outline.frame.midY, center.y, accuracy: 0.01)
    }

    func testScrollHintStopsAfterPracticeOrThreeDisplays() throws {
        let suite = "KlikScrollHintTests-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let policy = MosaicScrollHintPolicy(defaults: defaults)
        XCTAssertTrue(policy.shouldShow)
        policy.didShow(); policy.didShow(); policy.didShow()
        XCTAssertFalse(MosaicScrollHintPolicy(defaults: defaults).shouldShow)
        defaults.removePersistentDomain(forName: suite)
        let practiced = MosaicScrollHintPolicy(defaults: defaults)
        practiced.didScroll()
        XCTAssertFalse(MosaicScrollHintPolicy(defaults: defaults).shouldShow)
    }

    @MainActor
    func testWheelAdjustsDefaultsAndSelectedMarksWithUndo() throws {
        _ = NSApplication.shared
        let strings = AppStrings(language: .english)
        let panel = CapturePanel(frame: CGRect(x: -2_000, y: -2_000, width: 640, height: 480),
                                 image: try testImage(), strings: strings) { _ in }
        defer { panel.orderOut(nil) }
        let canvas = try XCTUnwrap(panel.contentView as? CaptureView)
        let toolbar = try XCTUnwrap(canvas.subviews.first { $0 is NSVisualEffectView })
        func button(_ key: UIKey) throws -> NSButton {
            try XCTUnwrap(toolbar.subviews.compactMap { $0 as? NSButton }.first { $0.toolTip == strings(key) })
        }
        func drag(_ start: CGPoint, _ end: CGPoint) throws {
            canvas.mouseDown(with: try mouse(.leftMouseDown, at: start, in: panel))
            canvas.mouseDragged(with: try mouse(.leftMouseDragged, at: end, in: panel))
            canvas.mouseUp(with: try mouse(.leftMouseUp, at: end, in: panel))
        }
        try drag(CGPoint(x: 100, y: 420), CGPoint(x: 520, y: 50))
        let wheelPoint = CGPoint(x: 450, y: 100)
        try button(.toolRectangle).performClick(nil)
        XCTAssertTrue(canvas.adjustMarkupSize(delta: 22, precise: true, at: wheelPoint))
        try drag(CGPoint(x: 160, y: 350), CGPoint(x: 220, y: 290))
        XCTAssertEqual(canvas.marks.first?.lineWidth, 8)
        try button(.toolEllipse).performClick(nil)
        try drag(CGPoint(x: 290, y: 350), CGPoint(x: 350, y: 290))
        XCTAssertEqual(canvas.marks.last?.lineWidth, 8)
        let rectangleEdge = CGPoint(x: 160, y: 320)
        canvas.mouseDown(with: try mouse(.leftMouseDown, at: rectangleEdge, in: panel))
        canvas.mouseUp(with: try mouse(.leftMouseUp, at: rectangleEdge, in: panel))
        XCTAssertTrue(canvas.adjustMarkupSize(delta: 12, precise: true, at: wheelPoint))
        XCTAssertTrue(canvas.adjustMarkupSize(delta: 12, precise: true, at: wheelPoint))
        XCTAssertEqual(canvas.marks[0].lineWidth, 14)
        XCTAssertEqual(canvas.marks[1].lineWidth, 8)
        canvas.undo()
        XCTAssertEqual(canvas.marks[0].lineWidth, 8)
        canvas.redo()
        XCTAssertEqual(canvas.marks[0].lineWidth, 14)
        try button(.toolPen).performClick(nil)
        try drag(CGPoint(x: 310, y: 220), CGPoint(x: 400, y: 220))
        XCTAssertEqual(canvas.marks.last?.lineWidth, 2.5)
        // Small precise deltas must accumulate rather than being rounded away.
        XCTAssertTrue(canvas.adjustMarkupSize(delta: 0.2, precise: true, at: wheelPoint))
        try drag(CGPoint(x: 310, y: 170), CGPoint(x: 400, y: 170))
        XCTAssertEqual(try XCTUnwrap(canvas.marks.last?.lineWidth), 2.55, accuracy: 0.001)
    }

    @MainActor
    func testWheelAdjustsTextBeforeAndAfterCreation() throws {
        _ = NSApplication.shared
        let strings = AppStrings(language: .english)
        let panel = CapturePanel(frame: CGRect(x: -2_000, y: -2_000, width: 640, height: 480),
                                 image: try testImage(), strings: strings) { _ in }
        defer { panel.orderOut(nil) }
        let canvas = try XCTUnwrap(panel.contentView as? CaptureView)
        let toolbar = try XCTUnwrap(canvas.subviews.first { $0 is NSVisualEffectView })
        canvas.mouseDown(with: try mouse(.leftMouseDown, at: CGPoint(x: 100, y: 400), in: panel))
        canvas.mouseDragged(with: try mouse(.leftMouseDragged, at: CGPoint(x: 500, y: 50), in: panel))
        canvas.mouseUp(with: try mouse(.leftMouseUp, at: CGPoint(x: 500, y: 50), in: panel))
        try XCTUnwrap(toolbar.subviews.compactMap { $0 as? NSButton }.first { $0.toolTip == strings(.toolText) }).performClick(nil)
        let wheelPoint = CGPoint(x: 450, y: 100)
        XCTAssertTrue(canvas.adjustMarkupSize(delta: 24, precise: true, at: wheelPoint))
        let preview = try XCTUnwrap(canvas.subviews.compactMap { $0 as? TextSizePreview }.first { $0.identifier?.rawValue == "markupSizeFeedback" })
        XCTAssertTrue(preview.isHidden)
        let pointerPoint = canvas.convert(wheelPoint, from: nil)
        let cursor = try XCTUnwrap(canvas.subviews.first { $0.identifier?.rawValue == "capturePointer" })
        let textCursor = CaptureView.Pointer.textCursor(for: .red, size: 30)
        XCTAssertEqual(cursor.frame.size, textCursor.image.size)
        XCTAssertEqual(cursor.frame.minX + textCursor.hotSpot.x, pointerPoint.x, accuracy: 0.01)
        XCTAssertEqual(cursor.frame.minY + textCursor.hotSpot.y, pointerPoint.y, accuracy: 0.01)
        canvas.mouseDown(with: try mouse(.leftMouseDown, at: CGPoint(x: 300, y: 300), in: panel))
        XCTAssertTrue(preview.isHidden)
        let field = try XCTUnwrap(canvas.subviews.compactMap { $0 as? InlineMarkupTextView }.first)
        XCTAssertEqual(field.font?.pointSize, 30)
        field.string = "Hello"
        XCTAssertFalse(canvas.adjustMarkupSize(delta: 1, precise: false, at: wheelPoint))
        canvas.finishTextEditing()
        guard case .text(_, let origin, _, let original) = try XCTUnwrap(canvas.marks.last) else { return XCTFail("Missing text") }
        XCTAssertEqual(original, 30)
        let click = CGPoint(x: origin.x + 6, y: 480 - origin.y - 6)
        canvas.mouseDown(with: try mouse(.leftMouseDown, at: click, in: panel))
        canvas.mouseUp(with: try mouse(.leftMouseUp, at: click, in: panel))
        XCTAssertTrue(canvas.adjustMarkupSize(delta: 20, precise: true, at: wheelPoint))
        guard case .text(_, _, _, let changed) = try XCTUnwrap(canvas.marks.last) else { return XCTFail("Missing text") }
        XCTAssertEqual(changed, 40)
        canvas.undo()
        guard case .text(_, _, _, let undone) = try XCTUnwrap(canvas.marks.last) else { return XCTFail("Missing text") }
        XCTAssertEqual(undone, 30)
    }

    @MainActor
    func testDoubleClickEditsTextAndRecolorsSelectedMarkWithUndo() throws {
        _ = NSApplication.shared
        let strings = AppStrings(language: .english)
        let panel = CapturePanel(frame: CGRect(x: -2000, y: -2000, width: 640, height: 480), image: try testImage(), strings: strings) { _ in }
        defer { panel.orderOut(nil) }
        let canvas = try XCTUnwrap(panel.contentView as? CaptureView)
        func click(_ point: CGPoint, count: Int = 1) throws {
            canvas.mouseDown(with: try mouse(.leftMouseDown, at: point, in: panel, count: count))
            canvas.mouseUp(with: try mouse(.leftMouseUp, at: point, in: panel, count: count))
        }
        canvas.mouseDown(with: try mouse(.leftMouseDown, at: CGPoint(x: 100, y: 400), in: panel))
        canvas.mouseDragged(with: try mouse(.leftMouseDragged, at: CGPoint(x: 500, y: 50), in: panel))
        canvas.mouseUp(with: try mouse(.leftMouseUp, at: CGPoint(x: 500, y: 50), in: panel))
        let toolbar = try XCTUnwrap(canvas.subviews.first { $0 is NSVisualEffectView })
        try XCTUnwrap(toolbar.subviews.compactMap { $0 as? NSButton }.first { $0.toolTip == strings(.toolText) }).performClick(nil)
        try click(CGPoint(x: 260, y: 300))
        let field = try XCTUnwrap(canvas.subviews.compactMap { $0 as? InlineMarkupTextView }.first)
        field.string = "Original"
        canvas.finishTextEditing()
        let original = try XCTUnwrap(canvas.marks.first)
        guard case .text(_, let origin, _, _) = original else { return XCTFail("Missing text") }
        let point = CGPoint(x: origin.x + 6, y: 480 - origin.y - 6)
        try click(point)
        try click(point, count: 2)
        let edit = try XCTUnwrap(canvas.subviews.compactMap { $0 as? InlineMarkupTextView }.first)
        XCTAssertEqual(edit.string, "Original")
        XCTAssertEqual(edit.font?.pointSize, 18)
        edit.string = "Revised"
        canvas.finishTextEditing()
        XCTAssertEqual(canvas.marks.first, .text("Revised", origin, .red, size: 18))
        canvas.undo()
        XCTAssertEqual(canvas.marks.first, original)
        canvas.redo()
        XCTAssertEqual(canvas.marks.first, .text("Revised", origin, .red, size: 18))
        try click(point)
        let color = try XCTUnwrap(toolbar.subviews.compactMap { $0 as? NSButton }.first { $0.toolTip == strings(.inkPicker, strings(.inkRed)) })
        color.performClick(nil)
        let palette = try XCTUnwrap(canvas.subviews.compactMap { $0 as? NSVisualEffectView }.first { $0 !== toolbar && !$0.isHidden && $0.subviews.count == Ink.allCases.count + 1 })
        try XCTUnwrap(palette.subviews.compactMap { $0 as? NSButton }.first { $0.toolTip == strings(.inkBlue) }).performClick(nil)
        XCTAssertEqual(canvas.marks.first, .text("Revised", origin, .blue, size: 18))
        canvas.undo()
        XCTAssertEqual(canvas.marks.first, .text("Revised", origin, .red, size: 18))
        canvas.redo()
        XCTAssertEqual(canvas.marks.first, .text("Revised", origin, .blue, size: 18))
        canvas.undo()
        try click(point)
        try click(point, count: 2)
        let unchanged = try XCTUnwrap(canvas.subviews.compactMap { $0 as? InlineMarkupTextView }.first)
        XCTAssertEqual(unchanged.string, "Revised")
        canvas.finishTextEditing()
        canvas.redo()
        XCTAssertEqual(canvas.marks.first, .text("Revised", origin, .blue, size: 18), "Unchanged edits must preserve redo")
        try click(point)
        try click(point, count: 2)
        let empty = try XCTUnwrap(canvas.subviews.compactMap { $0 as? InlineMarkupTextView }.first)
        empty.string = ""
        canvas.finishTextEditing()
        XCTAssertTrue(canvas.marks.isEmpty)
        canvas.undo()
        XCTAssertEqual(canvas.marks.first, .text("Revised", origin, .blue, size: 18))
        canvas.redo()
        XCTAssertTrue(canvas.marks.isEmpty)
        canvas.undo()
        try click(point)
        try click(point, count: 2)
        let pending = try XCTUnwrap(canvas.subviews.compactMap { $0 as? InlineMarkupTextView }.first)
        pending.string = "Edited again"
        let colorButton = try XCTUnwrap(toolbar.subviews.compactMap { $0 as? NSButton }.first { $0.toolTip == strings(.inkPicker, strings(.inkBlue)) })
        colorButton.performClick(nil)
        XCTAssertNil(pending.superview)
        let secondPalette = try XCTUnwrap(canvas.subviews.compactMap { $0 as? NSVisualEffectView }.first { $0 !== toolbar && !$0.isHidden && $0.subviews.count == Ink.allCases.count + 1 })
        try XCTUnwrap(secondPalette.subviews.compactMap { $0 as? NSButton }.first { $0.toolTip == strings(.inkGreen) }).performClick(nil)
        XCTAssertEqual(canvas.marks.first, .text("Edited again", origin, .green, size: 18))
        canvas.undo()
        XCTAssertEqual(canvas.marks.first, .text("Edited again", origin, .blue, size: 18))
        canvas.undo()
        XCTAssertEqual(canvas.marks.first, .text("Revised", origin, .blue, size: 18))
        canvas.redo()
        canvas.redo()
        XCTAssertEqual(canvas.marks.first, .text("Edited again", origin, .green, size: 18))
    }

    @MainActor
    func testWheelFeedbackAppearsAndFades() async throws {
        _ = NSApplication.shared
        let strings = AppStrings(language: .english)
        let panel = CapturePanel(frame: CGRect(x: -2_000, y: -2_000, width: 640, height: 480),
                                 image: try testImage(), strings: strings) { _ in }
        defer { panel.orderOut(nil) }
        let canvas = try XCTUnwrap(panel.contentView as? CaptureView)
        let toolbar = try XCTUnwrap(canvas.subviews.first { $0 is NSVisualEffectView })
        canvas.mouseDown(with: try mouse(.leftMouseDown, at: CGPoint(x: 100, y: 400), in: panel))
        canvas.mouseDragged(with: try mouse(.leftMouseDragged, at: CGPoint(x: 500, y: 50), in: panel))
        canvas.mouseUp(with: try mouse(.leftMouseUp, at: CGPoint(x: 500, y: 50), in: panel))
        try XCTUnwrap(toolbar.subviews.compactMap { $0 as? NSButton }.first { $0.toolTip == strings(.toolPen) }).performClick(nil)
        let feedback = try XCTUnwrap(canvas.subviews.first { $0.identifier?.rawValue == "markupSizeOutline" })
        let badge = try XCTUnwrap(canvas.subviews.first { $0.identifier?.rawValue == "markupSizeFeedback" })
        let point = CGPoint(x: 250, y: 200)
        XCTAssertTrue(canvas.adjustMarkupSize(delta: 1, precise: false, at: point))
        XCTAssertTrue(feedback.isHidden)
        XCTAssertTrue(badge.isHidden)
        let converted = canvas.convert(point, from: nil)
        let cursor = try XCTUnwrap(canvas.subviews.first { $0.identifier?.rawValue == "capturePointer" })
        XCTAssertEqual(cursor.frame.width, ceil(3.5 + 12), accuracy: 0.01)
        XCTAssertEqual(cursor.frame.midX, converted.x, accuracy: 0.01)
        XCTAssertEqual(cursor.frame.midY, converted.y, accuracy: 0.01)
        XCTAssertEqual(canvas.pointer, .canvasPoint)
        XCTAssertTrue(canvas.adjustMarkupSize(delta: 20, precise: true, at: point))
        XCTAssertEqual(cursor.frame.width, ceil(8.5 + 12), accuracy: 0.01)
        try XCTUnwrap(toolbar.subviews.compactMap { $0 as? NSButton }.first { $0.toolTip == strings(.toolText) }).performClick(nil)
        XCTAssertTrue(canvas.adjustMarkupSize(delta: 1, precise: false, at: point))
        XCTAssertTrue(badge.isHidden)
        let textCursor = CaptureView.Pointer.textCursor(for: .red, size: 20)
        XCTAssertEqual(cursor.frame.size, textCursor.image.size)
        XCTAssertEqual(cursor.frame.minX + textCursor.hotSpot.x, converted.x, accuracy: 0.01)
        XCTAssertEqual(cursor.frame.minY + textCursor.hotSpot.y, converted.y, accuracy: 0.01)
    }

    @MainActor
    func testNearbyPenStrokesDrawUntilClickedThenMove() throws {
        _ = NSApplication.shared
        let strings = AppStrings(language: .english)
        let panel = CapturePanel(frame: CGRect(x: -2_000, y: -2_000, width: 640, height: 480),
                                 image: try testImage(), strings: strings) { _ in }
        defer { panel.orderOut(nil) }
        let canvas = try XCTUnwrap(panel.contentView as? CaptureView)
        let toolbar = try XCTUnwrap(canvas.subviews.first { $0 is NSVisualEffectView })
        let pen = try XCTUnwrap(toolbar.subviews.compactMap { $0 as? NSButton }.first { $0.toolTip == strings(.toolPen) })
        func drag(_ start: CGPoint, _ end: CGPoint) throws {
            canvas.mouseDown(with: try mouse(.leftMouseDown, at: start, in: panel))
            canvas.mouseDragged(with: try mouse(.leftMouseDragged, at: end, in: panel))
            canvas.mouseUp(with: try mouse(.leftMouseUp, at: end, in: panel))
        }
        try drag(CGPoint(x: 100, y: 400), CGPoint(x: 500, y: 50))
        pen.performClick(nil)
        try drag(CGPoint(x: 180, y: 320), CGPoint(x: 240, y: 320))
        let first = try XCTUnwrap(canvas.marks.first)
        try drag(CGPoint(x: 220, y: 318), CGPoint(x: 250, y: 280))
        XCTAssertEqual(canvas.marks.count, 2)
        XCTAssertEqual(canvas.marks.first, first)
        let point = CGPoint(x: 195, y: 320)
        canvas.mouseDown(with: try mouse(.leftMouseDown, at: point, in: panel))
        canvas.mouseUp(with: try mouse(.leftMouseUp, at: point, in: panel))
        XCTAssertEqual(canvas.marks.count, 2)
        try drag(point, CGPoint(x: 195, y: 300))
        XCTAssertNotEqual(canvas.marks.first, first)
        canvas.undo()
        XCTAssertEqual(canvas.marks.first, first)
    }

    @MainActor
    func testSelectMoveAndDeleteMosaicCanBeUndone() throws {
        _ = NSApplication.shared
        let strings = AppStrings(language: .english)
        let panel = CapturePanel(frame: CGRect(x: -2_000, y: -2_000, width: 640, height: 480),
                                 image: try testImage(), strings: strings) { _ in }
        defer { panel.orderOut(nil) }
        let canvas = try XCTUnwrap(panel.contentView as? CaptureView)
        let toolbar = try XCTUnwrap(canvas.subviews.first { $0 is NSVisualEffectView })
        func button(_ key: UIKey) throws -> NSButton {
            try XCTUnwrap(toolbar.subviews.compactMap { $0 as? NSButton }.first { $0.toolTip == strings(key) })
        }
        func drag(_ start: CGPoint, _ end: CGPoint) throws {
            canvas.mouseDown(with: try mouse(.leftMouseDown, at: start, in: panel))
            canvas.mouseDragged(with: try mouse(.leftMouseDragged, at: end, in: panel))
            canvas.mouseUp(with: try mouse(.leftMouseUp, at: end, in: panel))
        }
        try drag(CGPoint(x: 100, y: 400), CGPoint(x: 500, y: 50))
        try button(.toolMosaic).performClick(nil)
        try drag(CGPoint(x: 180, y: 320), CGPoint(x: 260, y: 320))
        XCTAssertEqual(canvas.marks.count, 1)
        let original = try XCTUnwrap(canvas.marks.first)
        let point = CGPoint(x: 220, y: 320)
        canvas.mouseDown(with: try mouse(.leftMouseDown, at: point, in: panel))
        canvas.mouseUp(with: try mouse(.leftMouseUp, at: point, in: panel))
        try drag(point, CGPoint(x: 220, y: 280))
        XCTAssertNotEqual(canvas.marks.first, original)
        let moved = try XCTUnwrap(canvas.marks.first)
        let key = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: 0, windowNumber: panel.windowNumber, context: nil, characters: "\u{7f}",
            charactersIgnoringModifiers: "\u{7f}", isARepeat: false, keyCode: UInt16(kVK_Delete)))
        panel.sendEvent(key)
        XCTAssertTrue(canvas.marks.isEmpty)
        canvas.undo()
        XCTAssertEqual(canvas.marks.first, moved)
        canvas.undo()
        XCTAssertEqual(canvas.marks.first, original)
        canvas.redo()
        XCTAssertEqual(canvas.marks.first, moved)
    }

    @MainActor
    func testUndoRedoAndNewMarkClearRedoHistory() throws {
        _ = NSApplication.shared
        let strings = AppStrings(language: .english)
        let panel = CapturePanel(frame: CGRect(x: -2_000, y: -2_000, width: 640, height: 480),
                                 image: try testImage(), strings: strings) { _ in }
        defer { panel.orderOut(nil) }
        let canvas = try XCTUnwrap(panel.contentView)
        let toolbar = try XCTUnwrap(canvas.subviews.first { $0 is NSVisualEffectView })
        func button(_ key: UIKey) throws -> NSButton {
            try XCTUnwrap(toolbar.subviews.compactMap { $0 as? NSButton }.first { $0.toolTip == strings(key) })
        }
        let undo = try button(.toolUndo)
        let redo = try button(.toolRedo)
        func drag(_ start: CGPoint, _ end: CGPoint) throws {
            canvas.mouseDown(with: try mouse(.leftMouseDown, at: start, in: panel))
            canvas.mouseDragged(with: try mouse(.leftMouseDragged, at: end, in: panel))
            canvas.mouseUp(with: try mouse(.leftMouseUp, at: end, in: panel))
        }
        try drag(CGPoint(x: 100, y: 400), CGPoint(x: 500, y: 50))
        try button(.toolRectangle).performClick(nil)
        try drag(CGPoint(x: 180, y: 320), CGPoint(x: 260, y: 240))
        XCTAssertTrue(undo.isEnabled)
        XCTAssertFalse(redo.isEnabled)
        undo.performClick(nil)
        XCTAssertFalse(undo.isEnabled)
        XCTAssertTrue(redo.isEnabled)
        let key = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero,
            modifierFlags: [.command, .shift], timestamp: 0, windowNumber: panel.windowNumber,
            context: nil, characters: "Z", charactersIgnoringModifiers: "Z", isARepeat: false,
            keyCode: UInt16(kVK_ANSI_Z)))
        panel.sendEvent(key)
        XCTAssertTrue(undo.isEnabled)
        XCTAssertFalse(redo.isEnabled)
        undo.performClick(nil)
        try drag(CGPoint(x: 300, y: 320), CGPoint(x: 380, y: 240))
        XCTAssertFalse(redo.isEnabled)
    }

    @MainActor
    func testMovingAnnotationCanBeUndoneAndRedone() async throws {
        _ = NSApplication.shared
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let strings = AppStrings(language: .english)
        let panel = CapturePanel(frame: CGRect(x: -2_000, y: -2_000, width: 640, height: 480),
                                 image: try testImage(), strings: strings, pasteboard: board) { _ in }
        defer { panel.orderOut(nil) }
        let canvas = try XCTUnwrap(panel.contentView)
        let toolbar = try XCTUnwrap(canvas.subviews.first { $0 is NSVisualEffectView })
        func button(_ key: UIKey) throws -> NSButton {
            try XCTUnwrap(toolbar.subviews.compactMap { $0 as? NSButton }.first { $0.toolTip == strings(key) })
        }
        func drag(_ start: CGPoint, _ end: CGPoint) throws {
            canvas.mouseDown(with: try mouse(.leftMouseDown, at: start, in: panel))
            canvas.mouseDragged(with: try mouse(.leftMouseDragged, at: end, in: panel))
            canvas.mouseUp(with: try mouse(.leftMouseUp, at: end, in: panel))
        }
        func capture() async throws -> Data {
            let key = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: 0, windowNumber: panel.windowNumber, context: nil, characters: "\r",
                charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: UInt16(kVK_Return)))
            panel.sendEvent(key)
            try await waitForCaptureExport(canvas)
            return try XCTUnwrap(board.data(forType: .png))
        }
        try drag(CGPoint(x: 100, y: 400), CGPoint(x: 500, y: 50))
        try button(.toolRectangle).performClick(nil)
        try drag(CGPoint(x: 180, y: 320), CGPoint(x: 260, y: 240))
        let original = try await capture()
        let edge = CGPoint(x: 180, y: 280)
        canvas.mouseDown(with: try mouse(.leftMouseDown, at: edge, in: panel))
        canvas.mouseUp(with: try mouse(.leftMouseUp, at: edge, in: panel))
        try drag(CGPoint(x: 220, y: 280), CGPoint(x: 280, y: 280))
        let moved = try await capture()
        XCTAssertNotEqual(original, moved)
        try drag(CGPoint(x: 320, y: 240), CGPoint(x: 360, y: 210))
        let resized = try await capture()
        XCTAssertNotEqual(moved, resized)
        try button(.toolUndo).performClick(nil)
        let captured1 = try await capture()
        XCTAssertEqual(captured1, moved)
        try button(.toolUndo).performClick(nil)
        let captured2 = try await capture()
        XCTAssertEqual(captured2, original)
        try button(.toolRedo).performClick(nil)
        let captured3 = try await capture()
        XCTAssertEqual(captured3, moved)
        try button(.toolRedo).performClick(nil)
        let captured4 = try await capture()
        XCTAssertEqual(captured4, resized)
    }

    @MainActor
    func testEscapeDuringCompositionGoesToTextInputInsteadOfCancellingCapture() throws {
        _ = NSApplication.shared
        var outcome: CapturePanel.Outcome?
        let panel = CapturePanel(frame: CGRect(x: -2_000, y: -2_000, width: 640, height: 480),
                                 image: try testImage()) { outcome = $0 }
        defer { panel.orderOut(nil) }
        let editor = CompositionTestEditor(frame: .zero)
        panel.contentView?.addSubview(editor)
        XCTAssertTrue(panel.makeFirstResponder(editor))
        let escape = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: 0, windowNumber: panel.windowNumber, context: nil, characters: "\u{1b}",
            charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: UInt16(kVK_Escape)))
        panel.sendEvent(escape)
        XCTAssertNil(outcome)
        XCTAssertTrue(editor.receivedEscape)
        editor.composing = false
        panel.sendEvent(escape)
        XCTAssertEqual(outcome, .cancelled)
    }

    @MainActor
    func testEscapeCancelsOnlyTextEditingAndRestoresExistingMark() throws {
        _ = NSApplication.shared
        var outcome: CapturePanel.Outcome?
        let strings = AppStrings(language: .english)
        let panel = CapturePanel(frame: CGRect(x: -2_000, y: -2_000, width: 640, height: 480),
                                 image: try testImage(), strings: strings) { outcome = $0 }
        defer { panel.orderOut(nil) }
        let canvas = try XCTUnwrap(panel.contentView as? CaptureView)
        canvas.mouseDown(with: try mouse(.leftMouseDown, at: CGPoint(x: 100, y: 400), in: panel))
        canvas.mouseDragged(with: try mouse(.leftMouseDragged, at: CGPoint(x: 500, y: 50), in: panel))
        canvas.mouseUp(with: try mouse(.leftMouseUp, at: CGPoint(x: 500, y: 50), in: panel))
        let toolbar = try XCTUnwrap(canvas.subviews.first { $0 is NSVisualEffectView })
        try XCTUnwrap(toolbar.subviews.compactMap { $0 as? NSButton }.first { $0.toolTip == strings(.toolText) }).performClick(nil)
        let point = CGPoint(x: 220, y: 280)
        canvas.mouseDown(with: try mouse(.leftMouseDown, at: point, in: panel))
        let field = try XCTUnwrap(canvas.subviews.compactMap { $0 as? InlineMarkupTextView }.first)
        field.string = "discard"
        let escape = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: panel.windowNumber, context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
            isARepeat: false, keyCode: UInt16(kVK_Escape)))
        panel.sendEvent(escape)
        XCTAssertNil(outcome)
        XCTAssertTrue(canvas.marks.isEmpty)
        XCTAssertFalse(canvas.isEditingText)
        canvas.mouseDown(with: try mouse(.leftMouseDown, at: point, in: panel))
        let original = try XCTUnwrap(canvas.subviews.compactMap { $0 as? InlineMarkupTextView }.first)
        original.string = "Original"
        canvas.finishTextEditing()
        let mark = try XCTUnwrap(canvas.marks.first)
        let doubleClick = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [],
            timestamp: 0, windowNumber: panel.windowNumber, context: nil, eventNumber: 1, clickCount: 2, pressure: 1))
        canvas.mouseDown(with: doubleClick)
        let editing = try XCTUnwrap(canvas.subviews.compactMap { $0 as? InlineMarkupTextView }.first)
        editing.string = "Changed"
        panel.sendEvent(escape)
        XCTAssertEqual(canvas.marks.first, mark)
        XCTAssertNil(outcome)
        XCTAssertFalse(canvas.isEditingText)
    }

    @MainActor
    func testEnterFinishesTextBeforeCopyingScreenshot() async throws {
        _ = NSApplication.shared
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let strings = AppStrings(language: .english)
        var outcome: CapturePanel.Outcome?
        let panel = CapturePanel(frame: CGRect(x: -2_000, y: -2_000, width: 640, height: 480),
                                 image: try testImage(), strings: strings, pasteboard: board) { outcome = $0 }
        defer { panel.orderOut(nil) }
        let canvas = try XCTUnwrap(panel.contentView as? CaptureView)
        let toolbar = try XCTUnwrap(canvas.subviews.first { $0 is NSVisualEffectView })
        let text = try XCTUnwrap(toolbar.subviews.compactMap { $0 as? NSButton }.first { $0.toolTip == strings(.toolText) })
        func drag(_ start: CGPoint, _ end: CGPoint) throws {
            canvas.mouseDown(with: try mouse(.leftMouseDown, at: start, in: panel))
            canvas.mouseDragged(with: try mouse(.leftMouseDragged, at: end, in: panel))
            canvas.mouseUp(with: try mouse(.leftMouseUp, at: end, in: panel))
        }
        try drag(CGPoint(x: 100, y: 400), CGPoint(x: 500, y: 50))
        text.performClick(nil)
        let point = CGPoint(x: 220, y: 280)
        canvas.mouseDown(with: try mouse(.leftMouseDown, at: point, in: panel))
        canvas.mouseUp(with: try mouse(.leftMouseUp, at: point, in: panel))
        let field = try XCTUnwrap(canvas.subviews.compactMap { $0 as? InlineMarkupTextView }.first)
        field.string = "Hello"
        panel.makeFirstResponder(field)
        field.setSelectedRange(NSRange(location: 5, length: 0))
        for modifier: NSEvent.ModifierFlags in [.shift] {
            let newline = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifier,
                timestamp: 0, windowNumber: panel.windowNumber, context: nil, characters: "\r",
                charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: UInt16(kVK_Return)))
            panel.sendEvent(newline)
        }
        XCTAssertEqual(field.string, "Hello\n")
        let key = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: 0, windowNumber: panel.windowNumber, context: nil, characters: "\r",
            charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: UInt16(kVK_Return)))
        panel.sendEvent(key)
        XCTAssertNil(outcome)
        XCTAssertNil(board.data(forType: .png))
        XCTAssertNil(field.superview)
        let repeatKey = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: 0, windowNumber: panel.windowNumber, context: nil, characters: "\r",
            charactersIgnoringModifiers: "\r", isARepeat: true, keyCode: UInt16(kVK_Return)))
        panel.sendEvent(repeatKey)
        XCTAssertFalse(canvas.isExporting)
        panel.sendEvent(key)
        try await waitForCaptureExport(canvas)
        XCTAssertEqual(outcome, .exported)
        XCTAssertNotNil(board.data(forType: .png))
    }

    @MainActor
    func testArrowMiddleHandleBendsAndSupportsUndoRedoAndEndpoints() throws {
        _ = NSApplication.shared
        let strings = AppStrings(language: .english)
        let panel = CapturePanel(frame: CGRect(x: -2_000, y: -2_000, width: 640, height: 480),
                                 image: try testImage(), strings: strings) { _ in }
        defer { panel.orderOut(nil) }
        let canvas = try XCTUnwrap(panel.contentView as? CaptureView)
        let toolbar = try XCTUnwrap(canvas.subviews.first { $0 is NSVisualEffectView })
        let arrow = try XCTUnwrap(toolbar.subviews.compactMap { $0 as? NSButton }.first { $0.toolTip == strings(.toolArrow) })
        func drag(_ start: CGPoint, _ end: CGPoint) throws {
            canvas.mouseDown(with: try mouse(.leftMouseDown, at: start, in: panel))
            canvas.mouseDragged(with: try mouse(.leftMouseDragged, at: end, in: panel))
            canvas.mouseUp(with: try mouse(.leftMouseUp, at: end, in: panel))
        }
        try drag(CGPoint(x: 100, y: 400), CGPoint(x: 500, y: 50))
        arrow.performClick(nil)
        try drag(CGPoint(x: 180, y: 320), CGPoint(x: 300, y: 320))
        let straight = try XCTUnwrap(canvas.marks.first)
        let select = CGPoint(x: 200, y: 320)
        canvas.mouseDown(with: try mouse(.leftMouseDown, at: select, in: panel))
        canvas.mouseUp(with: try mouse(.leftMouseUp, at: select, in: panel))
        try drag(CGPoint(x: 240, y: 320), CGPoint(x: 240, y: 260))
        let bent = try XCTUnwrap(canvas.marks.first)
        let geometry = try XCTUnwrap(bent.arrowGeometry)
        XCTAssertTrue(geometry.curved)
        XCTAssertEqual(geometry.middle, CGPoint(x: 240, y: 220))
        XCTAssertTrue(bent.hitTest(geometry.middle))
        XCTAssertFalse(bent.hitTest(CGPoint(x: 240, y: 160), tolerance: 2))
        canvas.undo()
        XCTAssertEqual(canvas.marks.first, straight)
        canvas.redo()
        XCTAssertEqual(canvas.marks.first, bent)
        // Undo/redo clears selection; select the curve before adjusting its tip.
        let onCurve = CGPoint(x: geometry.middle.x, y: 480 - geometry.middle.y)
        canvas.mouseDown(with: try mouse(.leftMouseDown, at: onCurve, in: panel))
        canvas.mouseUp(with: try mouse(.leftMouseUp, at: onCurve, in: panel))
        try drag(CGPoint(x: 300, y: 320), CGPoint(x: 340, y: 300))
        let adjusted = try XCTUnwrap(canvas.marks.first?.arrowGeometry)
        XCTAssertEqual(adjusted.end, CGPoint(x: 340, y: 180))
        XCTAssertEqual(adjusted.middle, geometry.middle)
    }

    @MainActor
    func testArrowEndpointCanBeAdjustedAndUndone() async throws {
        _ = NSApplication.shared
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let strings = AppStrings(language: .english)
        let panel = CapturePanel(frame: CGRect(x: -2_000, y: -2_000, width: 640, height: 480),
                                 image: try testImage(), strings: strings, pasteboard: board) { _ in }
        defer { panel.orderOut(nil) }
        let canvas = try XCTUnwrap(panel.contentView)
        let toolbar = try XCTUnwrap(canvas.subviews.first { $0 is NSVisualEffectView })
        func button(_ key: UIKey) throws -> NSButton {
            try XCTUnwrap(toolbar.subviews.compactMap { $0 as? NSButton }.first { $0.toolTip == strings(key) })
        }
        func drag(_ start: CGPoint, _ end: CGPoint) throws {
            canvas.mouseDown(with: try mouse(.leftMouseDown, at: start, in: panel))
            canvas.mouseDragged(with: try mouse(.leftMouseDragged, at: end, in: panel))
            canvas.mouseUp(with: try mouse(.leftMouseUp, at: end, in: panel))
        }
        func capture() async throws -> Data {
            let key = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: 0, windowNumber: panel.windowNumber, context: nil, characters: "\r",
                charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: UInt16(kVK_Return)))
            panel.sendEvent(key)
            try await waitForCaptureExport(canvas)
            return try XCTUnwrap(board.data(forType: .png))
        }
        try drag(CGPoint(x: 100, y: 400), CGPoint(x: 500, y: 50))
        try button(.toolArrow).performClick(nil)
        try drag(CGPoint(x: 180, y: 320), CGPoint(x: 260, y: 240))
        let original = try await capture()
        let selected = CGPoint(x: 200, y: 300)
        canvas.mouseDown(with: try mouse(.leftMouseDown, at: selected, in: panel))
        canvas.mouseUp(with: try mouse(.leftMouseUp, at: selected, in: panel))
        try drag(CGPoint(x: 260, y: 240), CGPoint(x: 350, y: 300))
        let resized = try await capture()
        XCTAssertNotEqual(original, resized)
        try button(.toolUndo).performClick(nil)
        let captured5 = try await capture()
        XCTAssertEqual(captured5, original)
        try button(.toolRedo).performClick(nil)
        let captured6 = try await capture()
        XCTAssertEqual(captured6, resized)
    }

    func testAnnotationHitTestingAndTranslation() {
        let box = Mark.rectangle(CGRect(x: 20, y: 20, width: 80, height: 60), .red)
        XCTAssertTrue(box.hitTest(CGPoint(x: 20, y: 50)))
        XCTAssertFalse(box.hitTest(CGPoint(x: 60, y: 50)))
        XCTAssertEqual(box.translated(by: CGPoint(x: 30, y: 10)).movableBounds,
                       CGRect(x: 50, y: 30, width: 80, height: 60))
        let arrow = Mark.arrow(CGPoint(x: 10, y: 10), CGPoint(x: 110, y: 110), .red)
        XCTAssertTrue(arrow.hitTest(CGPoint(x: 50, y: 53)))
        XCTAssertFalse(arrow.hitTest(CGPoint(x: 90, y: 20)))
        let text = Mark.text("Dinner", CGPoint(x: 40, y: 70), .red)
        XCTAssertTrue(text.hitTest(CGPoint(x: 45, y: 75)))
        XCTAssertEqual(text.translated(by: CGPoint(x: 20, y: 30)).movableBounds?.origin,
                       CGPoint(x: 60, y: 100))
        let pen = Mark.pen([CGPoint(x: 20, y: 20), CGPoint(x: 70, y: 20)], .red)
        XCTAssertTrue(pen.hitTest(CGPoint(x: 40, y: 22)))
        XCTAssertEqual(pen.translated(by: CGPoint(x: 10, y: 10)).movableBounds?.minX, 30)
        XCTAssertTrue(Mark.mosaic([CGPoint(x: 50, y: 50)]).hitTest(CGPoint(x: 50, y: 50)))
    }

    private func space(_ type: NSEvent.EventType, isRepeat: Bool = false) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: 0,
                                      windowNumber: 0, context: nil, characters: " ",
                                      charactersIgnoringModifiers: " ", isARepeat: isRepeat,
                                      keyCode: UInt16(kVK_Space)))
    }

    @MainActor
    private func mouse(_ type: NSEvent.EventType, at point: CGPoint, in panel: NSWindow,
                       count: Int = 1, modifiers: NSEvent.ModifierFlags = []) throws -> NSEvent {
        try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: modifiers, timestamp: 0,
                                        windowNumber: panel.windowNumber, context: nil,
                                        eventNumber: 0, clickCount: count, pressure: 1))
    }

    private func testImage() throws -> CGImage {
        let context = try XCTUnwrap(CGContext(data: nil, width: 640, height: 480,
                                             bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        return try XCTUnwrap(context.makeImage())
    }
}

private final class SpaceKeyTestResponder: NSView {
    var spaceKeyDowns = 0
    override var acceptsFirstResponder: Bool { true }
    override func keyDown(with event: NSEvent) {
        if Int(event.keyCode) == kVK_Space { spaceKeyDowns += 1 }
    }
}

private final class CompositionTestEditor: NSTextView {
    var composing = true
    var receivedEscape = false
    override func hasMarkedText() -> Bool { composing }
    override func keyDown(with event: NSEvent) { receivedEscape = Int(event.keyCode) == kVK_Escape }
}
