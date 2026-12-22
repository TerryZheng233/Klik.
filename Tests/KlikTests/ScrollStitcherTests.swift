import AppKit
import CoreGraphics
import CoreText
import XCTest
@testable import Klik

final class ScrollStitcherTests: XCTestCase {
    private let width = 180
    private let viewportHeight = 240

    func testBottomCompletionRequiresMatchingFrontierAndAppendsOnlySelectedRows() throws {
        let document = try page(height: 900)
        let expanded = try crop(document, y: 71, height: viewportHeight + 110)
        var stitcher = ScrollStitcher()
        XCTAssertEqual(stitcher.append(try crop(document, y: 0, height: viewportHeight)), .waiting)
        XCTAssertEqual(stitcher.append(try crop(document, y: 71, height: viewportHeight)), .extended)
        XCTAssertEqual(stitcher.availableRows(at: .bottom, from: expanded), 110)
        XCTAssertEqual(stitcher.extendEdge(.bottom, from: try crop(document, y: 83, height: viewportHeight + 110), extraRows: 85), .unaligned)
        XCTAssertEqual(stitcher.append(try crop(document, y: 20, height: viewportHeight)), .waiting)
        XCTAssertEqual(stitcher.extendEdge(.bottom, from: expanded, extraRows: 85), .unaligned)
        XCTAssertEqual(stitcher.append(try crop(document, y: 71, height: viewportHeight)), .waiting)
        XCTAssertEqual(stitcher.extendEdge(.bottom, from: expanded, extraRows: 85), .extended)
        let expected = try crop(document, y: 0, height: viewportHeight + 71 + 85)
        XCTAssertEqual(CaptureImage.png(try XCTUnwrap(stitcher.render())), CaptureImage.png(expected))
    }

    func testTopCompletionPrependsOnlySelectedRowsInOrder() throws {
        let document = try page(height: 900)
        let expanded = try crop(document, y: 0, height: viewportHeight + 100)
        var stitcher = ScrollStitcher()
        XCTAssertEqual(stitcher.append(try crop(document, y: 171, height: viewportHeight)), .waiting)
        XCTAssertEqual(stitcher.append(try crop(document, y: 100, height: viewportHeight)), .extended)
        XCTAssertEqual(stitcher.availableRows(at: .top, from: expanded), 100)
        let misaligned = try crop(document, y: 8, height: viewportHeight + 100)
        XCTAssertEqual(stitcher.extendEdge(.top, from: misaligned, extraRows: 65), .unaligned)
        XCTAssertEqual(stitcher.extendEdge(.top, from: expanded, extraRows: 65), .extended)
        let expected = try crop(document, y: 35, height: viewportHeight + 71 + 65)
        XCTAssertEqual(CaptureImage.png(try XCTUnwrap(stitcher.render())), CaptureImage.png(expected))
    }

    func testExtensionFromAReboundedFrameSkipsAlreadyStitchedRows() throws {
        let document = try page(height: 900)
        let extraRows = 100
        let reboundRows = 40
        for edge in ScrollVerticalEdge.allCases {
            let top = edge == .top
            let peak = top ? 100 : 171
            let settled = peak + (top ? reboundRows : -reboundRows)
            var stitcher = ScrollStitcher()
            XCTAssertEqual(stitcher.append(try crop(document, y: top ? 171 : 100, height: viewportHeight)), .waiting)
            XCTAssertEqual(stitcher.append(try crop(document, y: peak, height: viewportHeight)), .extended)
            XCTAssertEqual(stitcher.append(try crop(document, y: settled, height: viewportHeight)), .waiting)
            let expanded = try crop(document, y: top ? settled - extraRows : settled, height: viewportHeight + extraRows)
            XCTAssertEqual(stitcher.availableRows(at: edge, from: expanded), extraRows - reboundRows)
            XCTAssertEqual(stitcher.extendEdge(edge, from: expanded, extraRows: extraRows - reboundRows + 1), .unaligned)
            let selectedRows = 55
            XCTAssertEqual(stitcher.extendEdge(edge, from: expanded, extraRows: selectedRows), .extended)
            let expected = try crop(document, y: top ? peak - selectedRows : 100, height: viewportHeight + 71 + selectedRows)
            XCTAssertEqual(CaptureImage.png(try XCTUnwrap(stitcher.render())), CaptureImage.png(expected))
        }
    }

    func testStitchesAtOriginalResolutionWithAnExactFinalOffset() throws {
        let document = try page(height: 900)
        var stitcher = ScrollStitcher()
        for (offset, expected): (Int, ScrollStitcher.Update) in [
            (0, .waiting), (0, .waiting), (71, .extended), (211, .extended),
            (260, .extended), (266, .waiting)
        ] {
            XCTAssertEqual(stitcher.append(try crop(document, y: offset, height: viewportHeight)), expected,
                           "offset \(offset)")
        }
        XCTAssertEqual(stitcher.append(try crop(document, y: 266, height: viewportHeight), final: true), .extended)
        let image = try XCTUnwrap(stitcher.render())
        XCTAssertEqual(image.width, width)
        XCTAssertEqual(image.height, 506)
        XCTAssertEqual(CaptureImage.png(image), CaptureImage.png(try crop(document, y: 0, height: 506)))
    }

    func testLiveThumbnailFitsItsBudgetAndLeavesFullResolutionIntact() throws {
        let document = try page(height: 900)
        var stitcher = ScrollStitcher()
        XCTAssertEqual(stitcher.append(try crop(document, y: 0, height: viewportHeight)), .waiting)
        let firstThumbnail = try XCTUnwrap(stitcher.render(maxPixelSize: 128))
        XCTAssertEqual(firstThumbnail.height, 128)
        XCTAssertEqual(stitcher.append(try crop(document, y: 71, height: viewportHeight)), .extended)
        let thumbnail = try XCTUnwrap(stitcher.render(maxPixelSize: 128))
        XCTAssertEqual(thumbnail.height, 128)
        XCTAssertLessThan(thumbnail.width, firstThumbnail.width)
        XCTAssertEqual(stitcher.imageSize, CGSize(width: width, height: viewportHeight + 71))
        XCTAssertEqual(CaptureImage.png(try XCTUnwrap(stitcher.render())),
                       CaptureImage.png(try crop(document, y: 0, height: viewportHeight + 71)))
    }

    func testThumbnailHasNoTransparentSeamsBetweenOpaqueStrips() throws {
        let document = try page(height: 1400)
        var stitcher = ScrollStitcher()
        for y in stride(from: 0, through: 1080, by: 54) {
            let update = stitcher.append(try crop(document, y: y, height: viewportHeight))
            XCTAssertEqual(update, y == 0 ? .waiting : .extended)
        }
        let image = try XCTUnwrap(stitcher.render(maxPixelSize: 128))
        let bitmap = try XCTUnwrap(CaptureImage.bitmap(width: image.width, height: image.height))
        bitmap.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let pixels = try XCTUnwrap(bitmap.data).assumingMemoryBound(to: UInt8.self)
        let translucentRows = (0..<image.height).filter { row in
            (0..<image.width).contains { pixels[row * bitmap.bytesPerRow + $0 * 4 + 3] != 255 }
        }
        XCTAssertEqual(translucentRows, [])
    }

    func testReboundExactlyToPreviousFrameKeepsThePeakAndTracksTheRestingPosition() throws {
        let document = try page(height: 900)
        for delta in [1, -1] {
            func frame(_ step: Int) throws -> CGImage {
                try crop(document, y: 200 + delta * step, height: viewportHeight)
            }
            let edge: ScrollVerticalEdge = delta > 0 ? .bottom : .top
            var stitcher = ScrollStitcher()
            let start = try frame(0), rest = try frame(70)
            XCTAssertEqual(stitcher.append(start), .waiting)
            XCTAssertEqual(stitcher.append(start), .waiting)
            XCTAssertEqual(stitcher.append(rest), .extended)
            XCTAssertEqual(stitcher.append(rest), .waiting)
            XCTAssertEqual(stitcher.append(try frame(75)), .waiting)
            XCTAssertEqual(stitcher.append(rest), .extended)
            XCTAssertEqual(stitcher.scrollOrigin, 70 * delta)
            XCTAssertEqual(stitcher.extensionOverlap(at: edge), 5)
            XCTAssertEqual(stitcher.length, viewportHeight + 75)
            let expanded = try crop(document, y: delta > 0 ? 270 : 100, height: viewportHeight + 30)
            XCTAssertEqual(stitcher.availableRows(at: edge, from: expanded), 25)
            let expected = try crop(document, y: delta > 0 ? 200 : 125, height: viewportHeight + 75)
            XCTAssertEqual(CaptureImage.png(try XCTUnwrap(stitcher.render())), CaptureImage.png(expected))
        }
    }

    func testFixedHeaderAndFooterAppearOnlyOnce() throws {
        let document = try page(height: 520)
        let top = 29
        let bottom = 34
        let bodyHeight = viewportHeight - top - bottom
        func framed(_ body: CGImage) throws -> CGImage {
            let context = try XCTUnwrap(CaptureImage.bitmap(width: width, height: top + body.height + bottom))
            context.setFillColor(red: 0.04, green: 0.32, blue: 0.68, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: width, height: context.height))
            context.setFillColor(red: 0.94, green: 0.23, blue: 0.08, alpha: 1)
            context.fill(CGRect(x: 0, y: bottom + body.height, width: width, height: top))
            context.draw(body, in: CGRect(x: 0, y: bottom, width: width, height: body.height))
            return try XCTUnwrap(context.makeImage())
        }
        var stitcher = ScrollStitcher()
        XCTAssertEqual(stitcher.append(try framed(crop(document, y: 0, height: bodyHeight))), .waiting)
        for offset in [83, 159, 201] {
            XCTAssertEqual(stitcher.append(try framed(crop(document, y: offset, height: bodyHeight))), .extended)
        }
        let expected = try framed(crop(document, y: 0, height: bodyHeight + 201))
        XCTAssertEqual(CaptureImage.png(try XCTUnwrap(stitcher.render())), CaptureImage.png(expected))
    }

    func testJumpAndReverseDoNotChangeTheImageAndScrollingCanRecover() throws {
        let document = try page(height: 900)
        var stitcher = ScrollStitcher()
        func frame(_ offset: Int) throws -> CGImage { try crop(document, y: offset, height: viewportHeight) }
        XCTAssertEqual(stitcher.append(try frame(0)), .waiting)
        XCTAssertEqual(stitcher.append(try frame(65)), .extended)
        XCTAssertEqual(stitcher.append(try frame(12)), .waiting)
        XCTAssertEqual(stitcher.append(try frame(390)), .unaligned)
        XCTAssertEqual(stitcher.length, viewportHeight + 65)
        XCTAssertEqual(stitcher.append(try frame(65)), .waiting)
        XCTAssertEqual(stitcher.append(try frame(128)), .extended)
        XCTAssertEqual(CaptureImage.png(try XCTUnwrap(stitcher.render())),
                       CaptureImage.png(try crop(document, y: 0, height: viewportHeight + 128)))
    }

    func testRepeatedFramesPreserveLostAlignmentAndFlushSmallStepsOnDone() throws {
        let document = try page(height: 900)
        func frame(_ offset: Int) throws -> CGImage { try crop(document, y: offset, height: viewportHeight) }
        var stitcher = ScrollStitcher()
        let first = try frame(0), moved = try frame(65), jump = try frame(390), last = try frame(69)
        XCTAssertEqual(stitcher.append(first), .waiting)
        XCTAssertEqual(stitcher.append(first), .waiting)
        XCTAssertEqual(stitcher.append(moved), .extended)
        XCTAssertEqual(stitcher.append(moved), .waiting)
        XCTAssertEqual(stitcher.append(jump), .unaligned)
        XCTAssertEqual(stitcher.append(jump), .unaligned)
        XCTAssertEqual(stitcher.append(last), .waiting)
        XCTAssertEqual(stitcher.append(last), .waiting)
        XCTAssertEqual(stitcher.commitLatest(), .extended)
        XCTAssertEqual(stitcher.commitLatest(), .waiting)
        XCTAssertEqual(stitcher.length, viewportHeight + 69)
        let expected = try crop(document, y: 0, height: viewportHeight + 69)
        XCTAssertEqual(CaptureImage.png(try XCTUnwrap(stitcher.render())), CaptureImage.png(expected))
    }

    func testPeriodicContentWithSeveralPossibleOffsetsIsRejected() throws {
        let document = try page(height: 500, repeatingEvery: 40)
        var stitcher = ScrollStitcher()
        XCTAssertEqual(stitcher.append(try crop(document, y: 0, height: viewportHeight)), .waiting)
        XCTAssertEqual(stitcher.append(try crop(document, y: 53, height: viewportHeight)), .unaligned)
        XCTAssertEqual(stitcher.length, viewportHeight)
    }

    func testTextInOneColumnMatchesAcrossBlankMargins() throws {
        let height = 850
        let context = try XCTUnwrap(CaptureImage.bitmap(width: width, height: height))
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let font = CTFontCreateWithName("Helvetica" as CFString, 12, nil)
        for (index, name) in ["Almond", "Bamboo", "Chestnut", "Dogwood", "Elm", "Fir", "Ginkgo", "Holly",
                              "Ivy", "Juniper", "Kauri", "Larch", "Maple", "Nutmeg", "Oak", "Pine",
                              "Quince", "Redwood", "Spruce", "Tamarind", "Umbrella", "Willow", "Yew"].enumerated() {
            let attributed = NSAttributedString(string: "\(index + 1). \(name)",
                                                 attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font])
            let line = CTLineCreateWithAttributedString(attributed)
            context.textPosition = CGPoint(x: 17, y: height - 23 - index * 33)
            CTLineDraw(line, context)
        }
        let document = try XCTUnwrap(context.makeImage())
        var stitcher = ScrollStitcher()
        XCTAssertEqual(stitcher.append(try crop(document, y: 0, height: viewportHeight)), .waiting)
        for offset in [64, 171, 322, 455] {
            XCTAssertEqual(stitcher.append(try crop(document, y: offset, height: viewportHeight)), .extended,
                           "offset \(offset)")
        }
        XCTAssertEqual(CaptureImage.png(try XCTUnwrap(stitcher.render())),
                       CaptureImage.png(try crop(document, y: 0, height: viewportHeight + 455)))
    }

    func testBrightnessChangeAndAnimatedPatchStillAlign() throws {
        let document = try page(height: 600)
        let original = try crop(document, y: 0, height: viewportHeight)
        let shifted = try crop(document, y: 86, height: viewportHeight)
        let context = try XCTUnwrap(CaptureImage.bitmap(width: width, height: viewportHeight))
        let bounds = CGRect(x: 0, y: 0, width: width, height: viewportHeight)
        context.draw(shifted, in: bounds)
        context.setFillColor(gray: 1, alpha: 0.025)
        context.fill(bounds)
        context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        context.fill(CGRect(x: 100, y: 82, width: 52, height: 72))
        var stitcher = ScrollStitcher()
        XCTAssertEqual(stitcher.append(original), .waiting)
        XCTAssertEqual(stitcher.append(try XCTUnwrap(context.makeImage())), .extended)
        XCTAssertEqual(stitcher.length, viewportHeight + 86)
    }

    func testExtendsBothEndsOfOneVerticalImage() throws {
        let document = try page(height: 900)
        var stitcher = ScrollStitcher()
        let positions: [(Int, ScrollStitcher.Update)] = [
            (240, .waiting), (340, .extended), (428, .extended), (350, .waiting), (230, .extended),
            (188, .extended), (80, .extended), (219, .waiting), (344, .waiting), (460, .extended)
        ]
        for (position, expected) in positions {
            XCTAssertEqual(stitcher.append(try crop(document, y: position, height: viewportHeight)), expected,
                           "position \(position)")
        }
        XCTAssertEqual(stitcher.axis, .vertical)
        XCTAssertEqual(CaptureImage.png(try XCTUnwrap(stitcher.render())),
                       CaptureImage.png(try crop(document, y: 80, height: viewportHeight + 380)))
    }

    func testReversingKeepsSmallExtensionsAtBothEnds() throws {
        let document = try page(height: 700)
        var stitcher = ScrollStitcher()
        let positions: [(Int, ScrollStitcher.Update)] = [
            (120, .waiting), (180, .extended), (185, .waiting), (171, .extended),
            (110, .extended), (105, .waiting), (128, .extended)
        ]
        for (position, expected) in positions {
            XCTAssertEqual(stitcher.append(try crop(document, y: position, height: viewportHeight)), expected,
                           "position \(position)")
        }
        XCTAssertEqual(CaptureImage.png(try XCTUnwrap(stitcher.render())),
                       CaptureImage.png(try crop(document, y: 105, height: viewportHeight + 80)))
    }

    func testLocksHorizontalAxisAndExtendsInBothDirections() throws {
        let portrait = try page(height: 900)
        let context = try XCTUnwrap(CaptureImage.bitmap(width: portrait.height, height: portrait.width))
        context.translateBy(x: CGFloat(context.width), y: 0)
        context.rotate(by: .pi / 2)
        context.draw(portrait, in: CGRect(x: 0, y: 0, width: portrait.width, height: portrait.height))
        let document = try XCTUnwrap(context.makeImage())
        func frame(_ offset: Int, width: Int = 240) throws -> CGImage {
            try XCTUnwrap(document.cropping(to: CGRect(x: offset, y: 0, width: width, height: document.height)))
        }

        var stitcher = ScrollStitcher()
        let positions: [(Int, ScrollStitcher.Update)] = [
            (300, .waiting), (245, .extended), (111, .extended), (230, .waiting), (350, .extended),
            (477, .extended), (370, .waiting), (257, .waiting)
        ]
        for (position, expected) in positions {
            XCTAssertEqual(stitcher.append(try frame(position)), expected, "position \(position)")
        }
        XCTAssertEqual(stitcher.axis, .horizontal)
        XCTAssertEqual(CaptureImage.png(try XCTUnwrap(stitcher.render())),
                       CaptureImage.png(try frame(111, width: 477 - 111 + 240)))
    }

    @MainActor
    func testScrollSessionEnablesDoneAndCopiesFullSizePreview() async throws {
        try await checkScrollSessionPreview(extending: nil, copyPreview: true)
    }

    @MainActor
    func testFullScreenSelectionSkipsLiveThumbnailAndStillOpensPreview() async throws {
        _ = NSApplication.shared
        let document = try page(height: 900)
        let source = FixtureScrollSource([try crop(document, y: 0, height: viewportHeight),
                                          try crop(document, y: 71, height: viewportHeight)])
        let screen = CGRect(x: -3000, y: -3000, width: 1000, height: 800)
        let strings = AppStrings(language: .english)
        let existing = Set(NSApp.windows.map(\.windowNumber))
        let session = ScrollCaptureSession(selection: CGRect(origin: .zero, size: screen.size), screenFrame: screen,
                                           visibleFrame: screen, strings: strings, record: { _ in }, finish: {})
        defer { session.close() }
        func newWindows() -> [NSWindow] { NSApp.windows.filter { !existing.contains($0.windowNumber) } }

        session.start { _ in source }
        let buttons = newWindows().compactMap(\.contentView).flatMap(\.subviews).flatMap(\.subviews)
        let done = try XCTUnwrap(buttons.compactMap { $0 as? NSButton }
            .first { $0.accessibilityIdentifier() == "scrollDone" })
        for _ in 0..<200 where !done.isEnabled { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(done.isEnabled)
        XCTAssertFalse(newWindows().contains { $0 is ScrollLivePreview })
        done.performClick(nil)
        for _ in 0..<200 where !newWindows().contains(where: { $0 is ScrollCapturePreview && $0.isVisible }) {
            try await Task.sleep(for: .milliseconds(10))
        }
        let preview = try XCTUnwrap(newWindows().first { $0 is ScrollCapturePreview && $0.isVisible })
        let labels = try XCTUnwrap(preview.contentView?.subviews.first).subviews.compactMap { $0 as? NSTextField }
        XCTAssertTrue(labels.contains { $0.stringValue == strings(.scrollDimensions, width, viewportHeight + 71) })
    }

    @MainActor
    func testScrollSessionCanMoveBottomSelectionAndConfirmWithEnter() async throws {
        try await checkScrollSessionPreview(extending: .bottom, confirmWithEnter: true)
    }

    @MainActor
    func testScrollSessionCanConfirmWithCheckOnMovingSelectionEdge() async throws {
        try await checkScrollSessionPreview(extending: .bottom)
    }

    @MainActor
    func testScrollSessionCanExtendUpAndConfirmOnTopEdge() async throws {
        try await checkScrollSessionPreview(extending: .top)
    }

    @MainActor
    func testCancellingExtendRestoresTheLastStitchedPreview() async throws {
        try await checkScrollSessionPreview(extending: .bottom, cancelExtension: true)
    }

    @MainActor
    func testTrackpadExtendAppearsWhenTheLastFrameArrivesAfterMomentum() async throws {
        try await checkTrackpadExtend(reboundsBeforeHint: false)
    }

    @MainActor
    func testTrackpadExtendOpensAndCopiesAfterAReboundBeforeTheHint() async throws {
        try await checkTrackpadExtend(reboundsBeforeHint: true)
    }

    @MainActor
    func testExtendHintClearsWhenThePageMovesBackWithoutWheelInput() async throws {
        _ = NSApplication.shared
        let document = try page(height: 900)
        let initial = try crop(document, y: 0, height: viewportHeight)
        let frontier = try crop(document, y: 100, height: viewportHeight)
        let movedBack = try crop(document, y: 40, height: viewportHeight)
        let screen = CGRect(x: -3000, y: -3000, width: 1000, height: 800)
        let strings = AppStrings(language: .english)
        let point = CGPoint(x: screen.minX + 140, y: screen.maxY - 150)
        let progress = strings(.scrollProgress, viewportHeight + 100)
        let jump = try crop(document, y: 600, height: viewportHeight)

        for (precise, destination, status) in [(false, movedBack, progress), (true, movedBack, progress),
                                                (false, jump, strings(.scrollUnaligned))] {
            let source = FixtureScrollSource([initial, frontier])
            let existing = Set(NSApp.windows.map(\.windowNumber))
            let session = ScrollCaptureSession(
                selection: CGRect(x: 100, y: 100, width: width, height: viewportHeight),
                screenFrame: screen, visibleFrame: screen, strings: strings, record: { _ in }, finish: {})
            defer { session.close() }
            func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
            func visibleViews() -> [NSView] {
                NSApp.windows.filter { $0.isVisible && !existing.contains($0.windowNumber) }
                    .compactMap(\.contentView).flatMap(descendants)
            }
            func button(_ identifier: String) -> NSButton? {
                visibleViews().compactMap { $0 as? NSButton }.first { $0.accessibilityIdentifier() == identifier }
            }
            func showsStatus(_ message: String) -> Bool {
                visibleViews().compactMap { $0 as? NSTextField }.contains { $0.stringValue == message }
            }

            session.start { _ in source }
            for _ in 0..<200 where button("scrollDone")?.isEnabled != true { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertEqual(button("scrollDone")?.isEnabled, true)
            session.observeVerticalScroll(-12, at: point, precise: precise, phase: precise ? .began : [])
            if precise { session.observeVerticalScroll(0, at: point, precise: true, phase: .ended) }
            for _ in 0..<200 where button("scrollExtend") == nil { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertNotNil(button("scrollExtend"))
            XCTAssertTrue(showsStatus(strings(.scrollBottomReached)))

            source.send(destination)
            for _ in 0..<125 where button("scrollExtend") != nil { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertNil(button("scrollExtend"), "A sustained retreat should clear Extend even without another wheel event")
            XCTAssertTrue(showsStatus(status))
        }
    }

    @MainActor
    private func checkTrackpadExtend(reboundsBeforeHint: Bool) async throws {
        _ = NSApplication.shared
        let document = try page(height: 900)
        let first = try crop(document, y: 0, height: viewportHeight)
        let second = try crop(document, y: 71, height: viewportHeight)
        let middle = try crop(document, y: 111, height: viewportHeight)
        let edge = try crop(document, y: 139, height: viewportHeight)
        let reboundRows = 40
        let reboundOrigin = 139 - reboundRows
        let rebound = try crop(document, y: reboundOrigin, height: viewportHeight)
        let expanded = try crop(document, y: reboundOrigin, height: viewportHeight + 100)
        let source = FixtureScrollSource([first, second], extensionFrame: expanded)
        let strings = AppStrings(language: .english)
        let screen = CGRect(x: -3000, y: -3000, width: 1000, height: 800)
        let pixelScale: CGFloat = reboundsBeforeHint ? 2 : 1
        let selection = CGRect(x: 100, y: 100, width: CGFloat(width) / pixelScale,
                               height: CGFloat(viewportHeight) / pixelScale)
        let existing = Set(NSApp.windows.map(\.windowNumber))
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let session = ScrollCaptureSession(
            selection: selection, screenFrame: screen, visibleFrame: screen, strings: strings, pasteboard: pasteboard,
            record: { _ in XCTAssertTrue(reboundsBeforeHint) }, finish: {})
        defer { session.close() }
        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
        func visibleViews() -> [NSView] {
            NSApp.windows.filter { $0.isVisible && !existing.contains($0.windowNumber) }
                .compactMap(\.contentView).flatMap(descendants)
        }
        func button(_ identifier: String) -> NSButton? {
            visibleViews().compactMap { $0 as? NSButton }
                .first { $0.accessibilityIdentifier() == identifier }
        }
        let point = CGPoint(x: screen.minX + 140, y: screen.maxY - 160)
        let outside = CGPoint(x: screen.minX + 20, y: point.y)
        session.start { _ in source }
        for _ in 0..<100 where button("scrollDone")?.isEnabled != true { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(button("scrollDone")?.isEnabled, true)

        session.observeVerticalScroll(-12, at: point, precise: true, momentum: .changed)
        try await Task.sleep(for: .milliseconds(275))
        XCTAssertNil(button("scrollExtend"))

        session.observeVerticalScroll(-40 / pixelScale, at: point, precise: true, phase: .began)
        source.send(middle)
        session.observeVerticalScroll(0, at: point, precise: true, phase: .ended)
        try await Task.sleep(for: .milliseconds(290))
        XCTAssertNil(button("scrollExtend"), "A gesture that moved the page should not show Extend just because it ended")

        session.observeVerticalScroll(-12, at: point, precise: true, phase: .began)
        session.observeVerticalScroll(0.5, at: point, precise: true, phase: .changed)
        session.observeVerticalScroll(0, at: point, precise: true, phase: .ended)
        try await Task.sleep(for: .milliseconds(130))
        session.observeVerticalScroll(-16, at: point, precise: true, momentum: .began)
        session.observeVerticalScroll(-8, at: outside, precise: true, momentum: .changed)
        try await Task.sleep(for: .milliseconds(135))
        XCTAssertNil(button("scrollExtend"), "Momentum must delay the hint")
        session.observeVerticalScroll(0, at: outside, precise: true, momentum: .ended)
        if reboundsBeforeHint {
            // The device trace reached its furthest point in a small step that was still pending.
            source.send(try crop(document, y: 131, height: viewportHeight))
        }
        source.send(edge)
        if reboundsBeforeHint {
            source.send(rebound)
        }
        for _ in 0..<100 where button("scrollExtend") == nil { try await Task.sleep(for: .milliseconds(10)) }
        let extend = try XCTUnwrap(button("scrollExtend"))

        if reboundsBeforeHint {
            extend.performClick(nil)
            func surface(_ id: String) -> NSView? { visibleViews().first { $0.identifier?.rawValue == id } }
            for _ in 0..<100 where surface("scrollExtensionSelection") == nil { try await Task.sleep(for: .milliseconds(10)) }
            let canvas = try XCTUnwrap(surface("scrollExtensionSelection"))
            let screenBottom = screen.maxY - selection.maxY
            XCTAssertEqual(try XCTUnwrap(extend.window?.frame.midY), screenBottom - CGFloat(reboundRows) / pixelScale,
                           accuracy: 0.5)
            let wheel = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                                              wheel1: -25, wheel2: 0, wheel3: 0))
            canvas.scrollWheel(with: try XCTUnwrap(NSEvent(cgEvent: wheel)))
            let expectedHeight = viewportHeight + 139 + 50
            let label = try XCTUnwrap(surface("scrollLivePreviewDimensions") as? NSTextField)
            for _ in 0..<100 where label.stringValue != strings(.scrollDimensions, width, expectedHeight) {
                try await Task.sleep(for: .milliseconds(10))
            }
            XCTAssertEqual(label.stringValue, strings(.scrollDimensions, width, expectedHeight))
            extend.performClick(nil)
            for _ in 0..<100 where surface("scrollPreviewSurface") == nil { try await Task.sleep(for: .milliseconds(10)) }
            let preview = try XCTUnwrap(surface("scrollPreviewSurface")?.window)
            let enter = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: 0, windowNumber: preview.windowNumber, context: nil, characters: "\r",
                charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
            preview.sendEvent(enter)
            for _ in 0..<100 where pasteboard.data(forType: .png) == nil { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertEqual(try XCTUnwrap(pasteboard.data(forType: .png)),
                           CaptureImage.png(try crop(document, y: 0, height: expectedHeight)))
            return
        }

        source.send(rebound)
        try await Task.sleep(for: .milliseconds(290))
        XCTAssertTrue(button("scrollExtend") === extend, "A passive rebound must not hide the hint")
        source.send(edge)
        try await Task.sleep(for: .milliseconds(60))

        session.observeVerticalScroll(16, at: point, precise: true, phase: .began)
        source.send(rebound)
        for _ in 0..<100 where button("scrollExtend") != nil { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertNil(button("scrollExtend"), "An intentional retreat should hide the hint")
    }

    @MainActor
    func testJumpThenIdleShowsLostAlignmentAndLastMatchedPreviewUntilRecovery() async throws {
        _ = NSApplication.shared
        let document = try page(height: 900)
        func frame(_ offset: Int) throws -> CGImage { try crop(document, y: offset, height: viewportHeight) }
        let source = FixtureScrollSource([try frame(0), try frame(71)])
        let screen = CGRect(x: -3000, y: -3000, width: 1000, height: 800)
        let strings = AppStrings(language: .english)
        let existing = Set(NSApp.windows.map(\.windowNumber))
        let session = ScrollCaptureSession(
            selection: CGRect(x: 100, y: 100, width: width, height: viewportHeight),
            screenFrame: screen, visibleFrame: screen, strings: strings, record: { _ in }, finish: {})
        defer { session.close() }
        session.start { _ in source }
        let labels = NSApp.windows.filter { !existing.contains($0.windowNumber) }
            .compactMap(\.contentView).flatMap(\.subviews).flatMap(\.subviews).compactMap { $0 as? NSTextField }
        let size = try XCTUnwrap(labels.first { $0.identifier?.rawValue == "scrollLivePreviewDimensions" })
        let status = try XCTUnwrap(labels.first { $0.stringValue == strings(.scrollStarting) })
        func check(_ label: NSTextField, _ expected: String) async throws {
            for _ in 0..<150 where label.stringValue != expected { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertEqual(label.stringValue, expected)
        }

        try await check(size, strings(.scrollDimensions, width, viewportHeight + 71))
        source.send(try frame(77))
        let jump = try frame(600)
        source.send(jump)
        // An idle screen need not send another complete frame after a scrollbar jump.
        try await check(status, strings(.scrollUnaligned))
        XCTAssertEqual(size.stringValue, strings(.scrollDimensions, width, viewportHeight + 77))
        source.send(try frame(110))
        try await check(status, strings(.scrollProgress, viewportHeight + 110))
        try await check(size, strings(.scrollDimensions, width, viewportHeight + 110))

        // A transient mismatch must not replace the recovered progress with a stale warning.
        source.send(jump)
        source.send(try frame(145))
        let recovered = strings(.scrollProgress, viewportHeight + 145)
        try await check(status, recovered)
        try await Task.sleep(for: .milliseconds(420))
        XCTAssertEqual(status.stringValue, recovered)
    }

    @MainActor
    func testInterruptedScrollKeepsAlreadyMatchedPendingRows() async throws {
        _ = NSApplication.shared
        let document = try page(height: 900)
        let first = try crop(document, y: 0, height: viewportHeight)
        let second = try crop(document, y: 71, height: viewportHeight)
        let pending = try crop(document, y: 77, height: viewportHeight)
        var stitcher = ScrollStitcher()
        XCTAssertEqual(stitcher.append(first), .waiting)
        XCTAssertEqual(stitcher.append(second), .extended)
        XCTAssertEqual(stitcher.append(pending), .waiting)
        XCTAssertEqual(stitcher.append(pending, final: true), .extended)
        let expected = try XCTUnwrap(stitcher.render()).height
        XCTAssertEqual(expected, viewportHeight + 77)

        let source = FixtureScrollSource([first, second])
        let strings = AppStrings(language: .english)
        let screen = CGRect(x: -3000, y: -3000, width: 1000, height: 800)
        let existing = Set(NSApp.windows.map(\.windowNumber))
        let session = ScrollCaptureSession(
            selection: CGRect(x: 100, y: 100, width: width, height: viewportHeight),
            screenFrame: screen, visibleFrame: screen, strings: strings,
            record: { _ in XCTFail("Preview should not write history") }, finish: {})
        defer { session.close() }
        func views(in view: NSView) -> [NSView] { [view] + view.subviews.flatMap { views(in: $0) } }
        func visibleViews() -> [NSView] {
            NSApp.windows.filter { $0.isVisible && !existing.contains($0.windowNumber) }
                .compactMap(\.contentView).flatMap { views(in: $0) }
        }

        session.start { _ in source }
        let done = try XCTUnwrap(visibleViews().compactMap { $0 as? NSButton }
            .first { $0.accessibilityIdentifier() == "scrollDone" })
        for _ in 0..<200 where !done.isEnabled { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(done.isEnabled)
        source.send(pending)
        source.fail()
        for _ in 0..<200 where !visibleViews().compactMap({ $0 as? NSTextField })
            .contains(where: { $0.stringValue == strings(.scrollSourceFailed) }) {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(visibleViews().compactMap { $0 as? NSTextField }
            .contains { $0.stringValue == strings(.scrollSourceFailed) })
        done.performClick(nil)
        for _ in 0..<200 where !visibleViews().contains(where: { $0.identifier?.rawValue == "scrollPreviewSurface" }) {
            try await Task.sleep(for: .milliseconds(10))
        }
        let preview = try XCTUnwrap(visibleViews().first { $0.identifier?.rawValue == "scrollPreviewSurface" })
        let window = try XCTUnwrap(preview.window as? ScrollCapturePreview)
        var exported: CGImage?
        window.onExport = { _, image in exported = image }
        let save = try XCTUnwrap(views(in: preview).compactMap { $0 as? NSButton }
            .first { $0.toolTip == strings(.toolDownload) })
        save.performClick(nil)
        let image = try XCTUnwrap(exported)
        XCTAssertEqual(image.height, expected)
        XCTAssertEqual(CaptureImage.png(image), CaptureImage.png(try crop(document, y: 0, height: expected)))
    }

    @MainActor
    private func checkScrollSessionPreview(extending edge: ScrollVerticalEdge?, confirmWithEnter: Bool = false,
                                           copyPreview: Bool = false, cancelExtension: Bool = false) async throws {
        _ = NSApplication.shared
        let document = try page(height: 900)
        let upward = edge == .top
        let direction = upward ? 1 : -1
        let selectionTop: CGFloat = upward ? 140 : 100
        let edgeOrigin = upward ? 100 : 71
        let first = try crop(document, y: edgeOrigin + direction * 71, height: viewportHeight)
        let second = try crop(document, y: edgeOrigin, height: viewportHeight)
        let expanded = try crop(document, y: upward ? 0 : edgeOrigin, height: viewportHeight + 100)
        let source = FixtureScrollSource([first, second], extensionFrame: expanded)
        let strings = AppStrings(language: .english)
        let screen = CGRect(x: -3000, y: -3000, width: 1000, height: 800)
        let existing = Set(NSApp.windows.map(\.windowNumber))
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        var recordedPNG: Data?
        var finished = false
        let session = ScrollCaptureSession(
            selection: CGRect(x: 100, y: selectionTop, width: CGFloat(width), height: CGFloat(viewportHeight)),
            screenFrame: screen, visibleFrame: screen, strings: strings, pasteboard: pasteboard,
            record: { png in
                XCTAssertTrue(copyPreview, "Opening the preview should not write history")
                recordedPNG = png
            }, finish: {
                XCTAssertTrue(copyPreview, "Completing capture should open a preview")
                finished = true
            }
        )
        defer { session.close() }

        func views(in view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }
        func visibleSurface(_ identifier: String) -> NSView? {
            NSApp.windows.lazy.filter { $0.isVisible && !existing.contains($0.windowNumber) }
                .compactMap(\.contentView).flatMap { views(in: $0) }
                .first { $0.identifier?.rawValue == identifier }
        }
        func wait<T>(for value: () -> T?) async throws -> T {
            let deadline = ContinuousClock.now + .seconds(3)
            while ContinuousClock.now < deadline {
                if let result = value() { return result }
                try await Task.sleep(for: .milliseconds(20))
            }
            return try XCTUnwrap(value(), "Timed out waiting for scroll capture state")
        }

        var excludedWindows: Set<CGWindowID> = []
        session.start { ids in
            excludedWindows = ids
            return source
        }
        let controls = try XCTUnwrap(visibleSurface("scrollControlSurface"))
        let done = try XCTUnwrap(views(in: controls).compactMap { $0 as? NSButton }
            .first { $0.accessibilityIdentifier() == "scrollDone" })
        let status = try XCTUnwrap(views(in: controls).compactMap { $0 as? NSTextField }.first)
        XCTAssertFalse(done.isEnabled)
        _ = try await wait { done.isEnabled ? true : nil }
        let live = try await wait { visibleSurface("scrollLivePreviewSurface") }
        let livePanel = try XCTUnwrap(live.window)
        XCTAssertTrue(livePanel.ignoresMouseEvents)
        XCTAssertTrue(excludedWindows.contains(try XCTUnwrap(CGWindowID(exactly: livePanel.windowNumber))))
        let thumbnail = try XCTUnwrap(views(in: live).first { $0.identifier?.rawValue == "scrollLivePreviewImage" } as? NSImageView)
        XCTAssertNotNil(thumbnail.image)
        let liveSize = try XCTUnwrap(views(in: live).first { $0.identifier?.rawValue == "scrollLivePreviewDimensions" } as? NSTextField)
        let stitchedHeight = viewportHeight + 71
        _ = try await wait { liveSize.stringValue == strings(.scrollDimensions, width, stitchedHeight) ? true : nil }
        if let edge {
            func extendButton() -> NSButton? {
                NSApp.windows.lazy.filter { $0.isVisible && !existing.contains($0.windowNumber) }
                    .compactMap(\.contentView).flatMap { views(in: $0) }
                    .compactMap { $0 as? NSButton }
                    .first { $0.accessibilityIdentifier() == "scrollExtend" }
            }
            let insideSelection = CGPoint(x: screen.minX + 150, y: screen.maxY - selectionTop - 50)
            try await Task.sleep(for: .milliseconds(200))
            XCTAssertNil(extendButton(), "A pause alone must not show completion")
            let progressFrame = try XCTUnwrap(controls.window?.frame)
            let doneFrame = done.frame
            session.observeVerticalScroll(CGFloat(direction * 20), at: insideSelection)
            let bottom = try await wait(for: extendButton)
            let pulseKey = "klik.extendAttention"
            let pulseStart = bottom.layer?.animation(forKey: pulseKey)?.beginTime
            if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                XCTAssertNil(pulseStart)
            } else {
                XCTAssertNotNil(pulseStart)
            }
            XCTAssertEqual(bottom.title, "Extend")
            let reached = edge == .top ? UIKey.scrollTopReached : .scrollBottomReached
            XCTAssertEqual(bottom.accessibilityLabel(), strings(edge == .top ? .scrollTopStart : .scrollBottomStart))
            XCTAssertEqual(status.stringValue, strings(reached))
            XCTAssertEqual(controls.window?.frame, progressFrame)
            XCTAssertEqual(done.frame, doneFrame)
            XCTAssertEqual(done.toolTip, strings(.done))
            let doneIcon = try XCTUnwrap(done.image)
            let extendFrame = try XCTUnwrap(bottom.window?.frame)
            XCTAssertEqual(extendFrame.midX, screen.minX + 100 + CGFloat(width) / 2, accuracy: 0.5)
            XCTAssertEqual(extendFrame.midY, screen.maxY - selectionTop - (upward ? 0 : CGFloat(viewportHeight)))
            let bitmap = try XCTUnwrap(bottom.bitmapImageRepForCachingDisplay(in: bottom.bounds))
            bottom.cacheDisplay(in: bottom.bounds, to: bitmap)
            XCTAssertLessThan(try XCTUnwrap(bitmap.colorAt(x: 1, y: 1)).alphaComponent, 0.1)
            XCTAssertGreaterThan(try XCTUnwrap(bitmap.colorAt(x: bitmap.pixelsWide / 2, y: 4)).alphaComponent, 0.9)
            session.observeVerticalScroll(CGFloat(-direction * 2), at: insideSelection)
            source.send(try crop(document, y: edgeOrigin + direction * 10, height: viewportHeight))
            try await Task.sleep(for: .milliseconds(220))
            XCTAssertTrue(extendButton() === bottom, "A small bounce at the end keeps Extend visible")
            let awayFromEdge = try crop(document, y: edgeOrigin + direction * 26, height: viewportHeight)
            source.send(awayFromEdge)
            try await Task.sleep(for: .milliseconds(80))
            XCTAssertTrue(extendButton() === bottom, "A brief excursion does not hide Extend")
            source.send(second)
            try await Task.sleep(for: .milliseconds(220))
            XCTAssertTrue(extendButton() === bottom, "Returning to the edge cancels hiding")
            try await Task.sleep(for: .milliseconds(150))
            XCTAssertEqual(status.stringValue, strings(reached))
            XCTAssertEqual(bottom.window?.frame, extendFrame)
            if let activePulse = bottom.layer?.animation(forKey: pulseKey) {
                XCTAssertEqual(activePulse.beginTime, pulseStart, "Further scrolling must not restart the pulse")
            }
            source.send(awayFromEdge)
            _ = try await wait { extendButton() == nil ? true : nil }
            XCTAssertEqual(status.stringValue, strings(.scrollProgress, viewportHeight + 71))
            source.send(second)
            try await Task.sleep(for: .milliseconds(150))
            session.observeVerticalScroll(CGFloat(direction * 20), at: insideSelection)
            _ = try await wait(for: extendButton)
            bottom.performClick(nil)
            let selection = try await wait { visibleSurface("scrollExtensionSelection") }
            XCTAssertTrue(extendButton() === bottom)
            XCTAssertNil(bottom.layer?.animation(forKey: pulseKey))
            XCTAssertTrue(bottom.title.isEmpty)
            XCTAssertEqual(bottom.accessibilityLabel(), strings(.scrollBottomApply))
            XCTAssertEqual(status.stringValue, strings(.scrollBottomInstructions))
            XCTAssertEqual(controls.window?.frame, progressFrame)
            XCTAssertEqual(done.frame, doneFrame)
            XCTAssertEqual(done.toolTip, strings(.scrollBottomApply))
            XCTAssertTrue(done.image === doneIcon)
            XCTAssertEqual(source.capturedEdge, edge)
            func scrollSelection(by rows: Int) throws {
                let wheel = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                                                  wheel1: Int32(direction * rows), wheel2: 0, wheel3: 0))
                selection.scrollWheel(with: try XCTUnwrap(NSEvent(cgEvent: wheel)))
            }
            func checkLiveSelection(_ extraRows: Int) async throws {
                let height = stitchedHeight + extraRows
                _ = try await wait { liveSize.stringValue == strings(.scrollDimensions, width, height) ? true : nil }
                let actual = try XCTUnwrap(thumbnail.image?.cgImage(forProposedRect: nil, context: nil, hints: nil))
                let expected = try crop(document, y: upward ? edgeOrigin - extraRows : 0, height: height)
                XCTAssertEqual(CaptureImage.png(actual), CaptureImage.png(expected))
            }
            try scrollSelection(by: 50)
            try await checkLiveSelection(50)
            try scrollSelection(by: -30)
            try await checkLiveSelection(20)
            if cancelExtension {
                let escape = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                    timestamp: 0, windowNumber: selection.window?.windowNumber ?? 0, context: nil,
                    characters: "\u{1B}", charactersIgnoringModifiers: "\u{1B}", isARepeat: false, keyCode: 53))
                selection.window?.sendEvent(escape)
                try await checkLiveSelection(0)
                done.performClick(nil)
            } else {
                try scrollSelection(by: 80)
                XCTAssertEqual(controls.window?.frame, progressFrame)
                XCTAssertEqual(try XCTUnwrap(bottom.window?.frame.midY), extendFrame.midY + CGFloat(direction * 100),
                               accuracy: 0.5)
                if confirmWithEnter {
                    let enter = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                        timestamp: 0, windowNumber: selection.window?.windowNumber ?? 0, context: nil,
                        characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
                    selection.window?.sendEvent(enter)
                } else {
                    bottom.performClick(nil)
                }
            }
        } else {
            done.performClick(nil)
        }
        let preview = try await wait { visibleSurface("scrollPreviewSurface") }
        XCTAssertNil(visibleSurface("scrollControlSurface"))
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            XCTAssertEqual(livePanel.frame, try XCTUnwrap(preview.window?.frame))
        }
        _ = try await wait { livePanel.isVisible ? nil : true }
        let expectedHeight = stitchedHeight + (edge == nil || cancelExtension ? 0 : 100)
        if edge != nil {
            XCTAssertEqual(liveSize.stringValue, strings(.scrollDimensions, width, expectedHeight))
        }
        XCTAssertTrue(views(in: preview).compactMap { $0 as? NSTextField }
            .contains { $0.stringValue == strings(.scrollDimensions, width, expectedHeight) })
        if copyPreview {
            let window = try XCTUnwrap(preview.window)
            let enter = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: 0, windowNumber: window.windowNumber, context: nil,
                characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
            if edge == nil {
                let panel = try XCTUnwrap(window as? ScrollCapturePreview)
                window.sendEvent(enter)
                XCTAssertTrue(panel.isExporting)
                pasteboard.clearContents()
                pasteboard.setString("more recent copy", forType: .string)
                _ = try await wait { panel.isExporting ? nil : true }
                XCTAssertFalse(finished)
                XCTAssertNil(recordedPNG)
                XCTAssertEqual(pasteboard.string(forType: .string), "more recent copy")
            }
            window.sendEvent(enter)
            _ = try await wait { finished ? true : nil }
            session.close()
            let png = try XCTUnwrap(pasteboard.data(forType: .png))
            XCTAssertEqual(png, recordedPNG)
            let pasteTarget = NSTextView(frame: CGRect(x: 0, y: 0, width: 600, height: 400))
            pasteTarget.isRichText = true
            pasteTarget.importsGraphics = true
            XCTAssertTrue(pasteTarget.readSelection(from: pasteboard, type: .tiff))
            XCTAssertGreaterThan(pasteTarget.string.count, 0)
            XCTAssertNotNil(pasteTarget.textStorage?.attribute(.attachment, at: 0, effectiveRange: nil) as? NSTextAttachment)
            let tiff = try XCTUnwrap(pasteboard.data(forType: .tiff))
            for data in [png, tiff] {
                let result = try XCTUnwrap(NSBitmapImageRep(data: data))
                XCTAssertEqual(result.pixelsWide, width)
                XCTAssertEqual(result.pixelsHigh, expectedHeight)
            }
        }
    }

    private func crop(_ document: CGImage, y: Int, height: Int) throws -> CGImage {
        try XCTUnwrap(document.cropping(to: CGRect(x: 0, y: y, width: width, height: height)))
    }

    private func page(height: Int, repeatingEvery period: Int? = nil) throws -> CGImage {
        let context = try XCTUnwrap(CaptureImage.bitmap(width: width, height: height))
        for y in 0..<height {
            let row = y % (period ?? height)
            for column in 0..<9 {
                var hash = UInt64(row * 9 + column) &+ 0x9e3779b97f4a7c15
                hash = (hash ^ (hash >> 30)) &* 0xbf58476d1ce4e5b9
                hash = (hash ^ (hash >> 27)) &* 0x94d049bb133111eb
                let red = CGFloat(hash & 255) / 255
                let green = CGFloat((hash >> 8) & 255) / 255
                let blue = CGFloat((hash >> 16) & 255) / 255
                context.setFillColor(red: red, green: green, blue: blue, alpha: 1)
                context.fill(CGRect(x: column * 20, y: height - y - 1, width: 20, height: 1))
            }
        }
        return try XCTUnwrap(context.makeImage())
    }
}


@MainActor
private final class FixtureScrollSource: ScrollCaptureFrameSource {
    let frames: AsyncThrowingStream<CGImage, Error>
    private let continuation: AsyncThrowingStream<CGImage, Error>.Continuation
    private let images: [CGImage]
    private let extensionFrame: CGImage?
    private(set) var capturedEdge: ScrollVerticalEdge?

    init(_ images: [CGImage], extensionFrame: CGImage? = nil) {
        (frames, continuation) = AsyncThrowingStream<CGImage, Error>.makeStream()
        self.images = images
        self.extensionFrame = extensionFrame
    }

    func captureEdge(_ edge: ScrollVerticalEdge, through displayY: CGFloat) async throws -> CGImage? {
        capturedEdge = edge
        return extensionFrame
    }

    func start() async throws {
        for image in images { continuation.yield(image) }
    }

    func send(_ image: CGImage) { continuation.yield(image) }
    func fail() { continuation.finish(throwing: CocoaError(.fileReadUnknown)) }

    func finishFrames() { continuation.finish() }
    func stop() async { finishFrames() }
}
