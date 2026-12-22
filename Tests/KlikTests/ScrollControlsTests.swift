import AppKit
import Carbon
import XCTest
@testable import Klik

final class ScrollControlsTests: XCTestCase {
    @MainActor
    func testControlsAndLivePreviewDoNotOverlapBesideFullHeightSelections() throws {
        _ = NSApplication.shared
        let screen = CGRect(x: -3000, y: -3000, width: 1200, height: 800)
        for language in InterfaceLanguage.allCases {
            for (x, width): (CGFloat, CGFloat) in [(0, 700), (500, 700), (0, 1072), (128, 1072)] {
                let existing = Set(NSApp.windows.map(\.windowNumber))
                let selection = CGRect(x: x, y: 0, width: width, height: screen.height)
                let session = ScrollCaptureSession(selection: selection, screenFrame: screen, visibleFrame: screen,
                                                   strings: AppStrings(language: language), record: { _ in }, finish: {})
                defer { session.close() }
                let windows = NSApp.windows.filter { !existing.contains($0.windowNumber) }
                let preview = try XCTUnwrap(windows.compactMap { $0 as? ScrollLivePreview }.first)
                let controls = try XCTUnwrap(windows.first { window in
                    window.contentView?.subviews.contains { $0.identifier?.rawValue == "scrollControlSurface" } == true
                })
                let region = selection.offsetBy(dx: screen.minX, dy: screen.minY)
                XCTAssertTrue(screen.contains(controls.frame))
                XCTAssertTrue(screen.contains(preview.frame))
                if width == 700 { XCTAssertFalse(controls.frame.intersects(region)) }
                XCTAssertFalse(preview.frame.intersects(region))
                XCTAssertFalse(controls.frame.intersects(preview.frame), "\(controls.frame) over \(preview.frame)")
                let status = try XCTUnwrap(controls.contentView?.subviews.flatMap(\.subviews)
                    .compactMap { $0 as? NSTextField }.first)
                XCTAssertEqual(status.bounds.height, status.intrinsicContentSize.height, accuracy: 1)
            }
        }
    }

    @MainActor
    func testWideStatusFitsWithThumbnailOnNarrowAndPortraitDisplays() throws {
        let shadow = KlikTheme.panelShadowInset
        for (width, height) in [(480, 800), (640, 480), (720, 1280), (768, 1024), (800, 600)] {
            let visible = CGRect(x: -1400, y: 200, width: width, height: height)
            let vertical = CGRect(x: visible.minX, y: visible.minY, width: visible.width / 2, height: visible.height)
            for selection in [vertical, vertical.offsetBy(dx: vertical.width, dy: 0),
                              CGRect(x: visible.minX, y: visible.minY, width: visible.width, height: visible.height - 165)] {
                let preview = try XCTUnwrap(ScrollLivePreview.previewFrame(nextTo: selection, inside: visible))
                let surface = ScrollCaptureSession.controlsFrame(size: CGSize(width: 400, height: 42),
                    selection: selection, visible: visible, avoiding: preview)
                let controls = surface.insetBy(dx: -shadow, dy: -shadow)
                XCTAssertTrue(visible.contains(controls))
                XCTAssertFalse(controls.intersects(preview), "\(controls) over \(preview)")
            }
        }
    }

    @MainActor
    func testNarrowLivePreviewShowsBothDimensions() throws {
        _ = NSApplication.shared
        let screen = CGRect(x: -3000, y: -3000, width: 1000, height: 800)
        let selection = CGRect(x: screen.minX, y: screen.minY, width: 872, height: 800)
        let image = try XCTUnwrap(CaptureImage.bitmap(width: 21, height: 480)?.makeImage())
        for language in InterfaceLanguage.allCases {
            let preview = try XCTUnwrap(ScrollLivePreview(selection: selection, visibleFrame: screen,
                                                           strings: AppStrings(language: language)))
            defer { preview.orderOut(nil) }
            preview.update(image: image, fullSize: CGSize(width: 1333, height: 30000))
            let label = try XCTUnwrap(preview.contentView?.subviews.flatMap(\.subviews)
                .compactMap { $0 as? NSTextField }.first)
            XCTAssertTrue(label.stringValue.contains("1333") && label.stringValue.contains("30000"))
            XCTAssertGreaterThanOrEqual(label.bounds.width, label.intrinsicContentSize.width)
        }
    }

    @MainActor
    func testLivePreviewFitsAboveOrBelowWideSelections() throws {
        let visible = CGRect(x: -1100, y: 200, width: 1000, height: 780)
        for selection in [CGRect(x: -1070, y: 200, width: 940, height: 580),
                          CGRect(x: -1070, y: 400, width: 940, height: 580)] {
            let frame = try XCTUnwrap(ScrollLivePreview.previewFrame(nextTo: selection, inside: visible))
            XCTAssertTrue(visible.contains(frame))
            XCTAssertFalse(frame.intersects(selection))
        }
    }

    @MainActor
    func testCommandScrollZoomsAtPointerWithoutChangingExportPixels() throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.screens.first)
        for axis in ScrollAxis.allCases {
            let width = axis == .vertical ? 900 : 1600
            let height = axis == .vertical ? 1600 : 600
            let image = try XCTUnwrap(CaptureImage.bitmap(width: width, height: height)?.makeImage())
            let preview = ScrollCapturePreview(image: image, axis: axis,
                screenFrame: CGRect(x: -3000, y: -3000, width: 900, height: 720),
                strings: AppStrings(language: .english), message: nil)
            defer { preview.orderOut(nil) }
            func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
            let root = try XCTUnwrap(preview.contentView)
            let scroll = try XCTUnwrap(descendants(root).compactMap { $0 as? NSScrollView }.first)
            let clip = scroll.contentView
            let canvas = try XCTUnwrap(scroll.documentView as? CaptureView)
            let anchor = CGPoint(x: clip.bounds.midX, y: clip.bounds.midY)
            let windowPoint = clip.convert(anchor, to: nil)
            func wheel(_ steps: Int32, flags: CGEventFlags = .maskCommand) throws {
                let event = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1,
                    wheel1: steps, wheel2: 0, wheel3: 0))
                let global = preview.convertPoint(toScreen: windowPoint)
                event.location = CGPoint(x: global.x, y: screen.frame.maxY - global.y)
                event.flags = flags
                preview.sendEvent(try XCTUnwrap(NSEvent(cgEvent: event)))
            }

            try wheel(2, flags: [])
            XCTAssertEqual(scroll.magnification, 1)
            try wheel(2, flags: .maskAlternate)
            XCTAssertEqual(scroll.magnification, 1)
            let before = canvas.convert(windowPoint, from: nil)
            try wheel(2)
            XCTAssertGreaterThan(scroll.magnification, 1)
            let after = canvas.convert(windowPoint, from: nil)
            XCTAssertEqual(after.x, before.x, accuracy: 1)
            XCTAssertEqual(after.y, before.y, accuracy: 1)

            var exported: CGImage?
            preview.onExport = { _, image in exported = image }
            canvas.export(.clipboard)
            let output = try XCTUnwrap(exported)
            XCTAssertEqual(output.width, width)
            XCTAssertEqual(output.height, height)

            try wheel(-2)
            XCTAssertEqual(scroll.magnification, 1, accuracy: 0.01)
            try wheel(-20)
            XCTAssertEqual(scroll.magnification, scroll.minMagnification)
            for _ in 0..<3 { try wheel(20) }
            XCTAssertEqual(scroll.magnification, scroll.maxMagnification)
        }
    }

    @MainActor
    func testPreviewShowsSizeGestureHint() throws {
        _ = NSApplication.shared
        let context = try XCTUnwrap(CGContext(data: nil, width: 300, height: 600, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let image = try XCTUnwrap(context.makeImage())
        for language in InterfaceLanguage.allCases {
            let strings = AppStrings(language: language)
            for size in [CGSize(width: 1440, height: 900), CGSize(width: 640, height: 480)] {
                let preview = ScrollCapturePreview(image: image, axis: .vertical,
                    screenFrame: CGRect(origin: CGPoint(x: -3000, y: -3000), size: size), strings: strings, message: nil)
                defer { preview.orderOut(nil) }
                func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
                let views = descendants(try XCTUnwrap(preview.contentView))
                let hint = try XCTUnwrap(views.first { $0.identifier?.rawValue == "scrollPreviewSizeHint" } as? NSTextField)
                let dimensions = try XCTUnwrap(views.compactMap { $0 as? NSTextField }.first {
                    $0.stringValue == strings(.scrollDimensions, image.width, image.height)
                })
                let toolbar = try XCTUnwrap(views.first { $0.identifier?.rawValue == "scrollPreviewToolbar" })
                for label in [hint, dimensions] {
                    XCTAssertFalse(label.isHidden)
                    XCTAssertGreaterThanOrEqual(label.frame.width, label.intrinsicContentSize.width, "\(size) \(language)")
                    XCTAssertFalse(label.frame.intersects(toolbar.frame))
                }
            }
        }
    }
    @MainActor
    func testLongPreviewMessagesFitInBothLanguagesWithoutHidingAnyControls() throws {
        _ = NSApplication.shared
        let image = try XCTUnwrap(CaptureImage.bitmap(width: 650, height: 1500)?.makeImage())
        for language in InterfaceLanguage.allCases {
            let strings = AppStrings(language: language)
            for width in [480, 640, 1440] {
                let screen = CGRect(x: -4000, y: -4000, width: width, height: 640)
                let preview = ScrollCapturePreview(image: image, axis: .vertical, screenFrame: screen,
                                                   strings: strings, message: .scrollPartial)
                defer { preview.orderOut(nil) }
                let surface = try XCTUnwrap(preview.contentView?.subviews.first)
                let toolbar = try XCTUnwrap(surface.subviews.first { $0.identifier?.rawValue == "scrollPreviewToolbar" })
                let labels = surface.subviews.compactMap { $0 as? NSTextField }
                let message = try XCTUnwrap(labels.first { $0.stringValue == strings(.scrollPartial) })
                let viewport = try XCTUnwrap(surface.subviews.first { $0.subviews.contains { $0 is NSScrollView } })
                let initialFrame = viewport.frame
                for key in [UIKey.scrollPartial, .clipboardChanged, .downloadError, .scrollPartial] {
                    preview.showStatus(strings(key))
                    let required = try XCTUnwrap(message.cell).cellSize(forBounds:
                        CGRect(x: 0, y: 0, width: message.bounds.width, height: 500))
                    XCTAssertGreaterThanOrEqual(message.bounds.height, ceil(required.height))
                    XCTAssertTrue(surface.bounds.contains(message.frame))
                    XCTAssertFalse(message.frame.intersects(toolbar.frame))
                    XCTAssertFalse(message.frame.intersects(viewport.frame))
                    for label in labels where label !== message && !label.isHidden {
                        XCTAssertFalse(message.frame.intersects(label.frame))
                    }
                }
                XCTAssertEqual(viewport.frame, initialFrame)
            }
        }
    }

    @MainActor
    func testEscapeHotKeyIsReleasedWhenScrollingEnds() throws {
        _ = NSApplication.shared
        let screen = CGRect(x: -3000, y: -3000, width: 1000, height: 800)
        let session = ScrollCaptureSession(selection: CGRect(x: 200, y: 200, width: 550, height: 365),
                                           screenFrame: screen, visibleFrame: screen,
                                           strings: AppStrings(language: .english),
                                           record: { _ in }, finish: {})
        session.start { _ in throw CocoaError(.userCancelled) }
        let escape = CaptureShortcut(keyCode: UInt32(kVK_Escape), modifiers: 0, keyLabel: "Esc")
        let other = try GlobalHotKey(action: {})
        XCTAssertThrowsError(try other.register(escape))
        session.close()
        XCTAssertNoThrow(try other.register(escape))
    }

    @MainActor
    func testScrollControlsAppearInsideVisibleScreenAndCancel() async throws {
        _ = NSApplication.shared
        let existing = Set(NSApp.windows.map(\.windowNumber))
        let screen = CGRect(x: -3000, y: -3000, width: 1000, height: 800)
        let visible = screen.insetBy(dx: 0, dy: 20)
        var finished = false
        let session = ScrollCaptureSession(selection: CGRect(x: 200, y: 200, width: 550, height: 365),
                                           screenFrame: screen, visibleFrame: visible, strings: AppStrings(language: .english),
                                           record: { _ in }, finish: { finished = true })
        defer { session.close() }
        session.start { _ in throw CocoaError(.userCancelled) }
        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
        let panel = try XCTUnwrap(NSApp.windows.first { window in
            !existing.contains(window.windowNumber) && window.contentView.map { root in
                descendants(root).contains { $0.identifier?.rawValue == "scrollControlSurface" }
            } == true
        })
        XCTAssertTrue(panel.isVisible)
        XCTAssertTrue(visible.contains(panel.frame))
        let views = descendants(try XCTUnwrap(panel.contentView))
        let surface = try XCTUnwrap(views.first { $0.identifier?.rawValue == "scrollControlSurface" })
        let status = try XCTUnwrap(surface.subviews.compactMap { $0 as? NSTextField }.first)
        XCTAssertEqual(status.alignment, .center)
        XCTAssertEqual(status.frame.midY, surface.bounds.midY, accuracy: 0.5)
        XCTAssertLessThanOrEqual(surface.frame.height, 48)
        let buttons = views.compactMap { $0 as? NSButton }
        let done = try XCTUnwrap(buttons.first { $0.accessibilityIdentifier() == "scrollDone" })
        XCTAssertNotNil(done.image)
        XCTAssertFalse(done.isEnabled, "Done must stay disabled until a scroll is stitched")
        let cancel = try XCTUnwrap(buttons.first { $0.accessibilityIdentifier() == "scrollCancel" })
        XCTAssertNotNil(cancel.image)
        XCTAssertTrue(cancel.isEnabled)
        cancel.performClick(nil)
        XCTAssertTrue(finished)
    }
}
