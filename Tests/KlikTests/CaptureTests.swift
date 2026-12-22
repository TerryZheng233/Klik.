import AppKit
import ImageIO
import XCTest
@testable import Klik

final class CaptureTests: XCTestCase {
    func testShapeAndCurvedArrowKeepLineWidthWhenEdited() {
        let rectangle = Mark.rectangle(CGRect(x: 20, y: 20, width: 80, height: 50), .red, width: 12)
        XCTAssertEqual(rectangle.resized(to: CGRect(x: 10, y: 10, width: 50, height: 40)).lineWidth, 12)
        XCTAssertEqual(rectangle.translated(by: CGPoint(x: 5, y: 5)).lineWidth, 12)
        XCTAssertTrue(rectangle.hitTest(CGPoint(x: 15, y: 40), tolerance: 1))
        let arrow = Mark.curvedArrow(CGPoint(x: 10, y: 20), CGPoint(x: 50, y: 70),
                                     CGPoint(x: 90, y: 20), .blue, width: 10)
        let moved = arrow.translated(by: CGPoint(x: 5, y: 7))
        XCTAssertEqual(moved.lineWidth, 10)
        XCTAssertEqual(moved.arrowGeometry?.middle, CGPoint(x: 55, y: 77))
        XCTAssertEqual(moved.withLineWidth(4).lineWidth, 4)
    }

    func testRecolorKeepsGeometryAndSize() {
        let points = [CGPoint(x: 10, y: 20), CGPoint(x: 30, y: 40)]
        let rect = CGRect(x: 10, y: 20, width: 50, height: 60)
        let marks: [Mark] = [.pen(points, .red, width: 7), .rectangle(rect, .red, width: 5),
                             .ellipse(rect, .red, width: 4), .arrow(points[0], points[1], .red, width: 3),
                             .curvedArrow(points[0], CGPoint(x: 20, y: 10), points[1], .red, width: 9),
                             .text("A", points[0], .red, size: 34)]
        for mark in marks {
            let recolored = mark.withInk(.blue)
            XCTAssertEqual(recolored?.editableInk, .blue)
            XCTAssertEqual(recolored?.lineWidth, mark.lineWidth)
            XCTAssertEqual(recolored?.movableBounds, mark.movableBounds)
        }
        let mosaic = Mark.mosaic(points, diameter: 20, style: .pixel)
        XCTAssertNil(mosaic.withInk(.blue))
        let cover = Mark.mosaic(points, diameter: 20, style: .manual, color: .fallback)
        XCTAssertEqual(cover.withInk(.blue)?.editableInk, .custom(CoverColor(red: 0.18, green: 0.57, blue: 1)))
    }

    func testArrowHeadCanBeSelected() {
        let start = CGPoint(x: 20, y: 100), end = CGPoint(x: 200, y: 100)
        let straight = Mark.arrow(start, end, .red, width: 10)
        let point = CGPoint(x: end.x - 30 * cos(0.5), y: end.y - 30 * sin(0.5))
        XCTAssertTrue(straight.hitTest(point, tolerance: 1))
        XCTAssertFalse(straight.hitTest(CGPoint(x: 150, y: 40), tolerance: 1))
        let curved = Mark.curvedArrow(start, CGPoint(x: 110, y: 160), end, .red, width: 10)
        let control = Mark.arrowControl(start: start, middle: CGPoint(x: 110, y: 160), end: end)
        let angle = atan2(end.y - control.y, end.x - control.x)
        let wing = CGPoint(x: end.x - 30 * cos(angle - 0.5), y: end.y - 30 * sin(angle - 0.5))
        XCTAssertTrue(curved.hitTest(wing, tolerance: 1))
    }

    func testMosaicHitTestingAndTranslation() {
        let stroke = Mark.mosaic([CGPoint(x: 20, y: 20), CGPoint(x: 80, y: 20)], diameter: 20)
        XCTAssertTrue(stroke.hitTest(CGPoint(x: 50, y: 27), tolerance: 0))
        XCTAssertFalse(stroke.hitTest(CGPoint(x: 50, y: 35), tolerance: 0))
        XCTAssertEqual(stroke.translated(by: CGPoint(x: 10, y: 10)),
                       .mosaic([CGPoint(x: 30, y: 30), CGPoint(x: 90, y: 30)], diameter: 20))
        XCTAssertNotNil(stroke.selectionBounds)
    }

    func testRetinaCropUsesTopLeftCoordinatesAndNativePixels() throws {
        let source = try makeImage(width: 160, height: 120) { context in
            context.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 160, height: 120))
            context.setFillColor(CGColor(red: 0, green: 1, blue: 0, alpha: 1))
            context.fill(CGRect(x: 0, y: 60, width: 80, height: 60))
        }
        let background = CaptureImage(image: source, size: CGSize(width: 80, height: 60))
        let selection = CGRect(x: 10, y: 5, width: 20, height: 18)
        let result = try XCTUnwrap(background.render(selection: selection, marks: []))
        XCTAssertEqual(result.width, 40)
        XCTAssertEqual(result.height, 36)
        XCTAssertEqual(try rgba(result, x: 10, y: 10), try rgba(source, x: 30, y: 20))
        XCTAssertGreaterThan(try rgba(result, x: 10, y: 10)[1], 230)
        let png = try XCTUnwrap(CaptureImage.png(result))
        let decoded = try XCTUnwrap(CGImageSourceCreateWithData(png as CFData, nil))
        XCTAssertEqual(CGImageSourceGetType(decoded) as String?, "public.png")
        XCTAssertEqual(CGImageSourceCreateImageAtIndex(decoded, 0, nil)?.width, 40)
    }

    func testMarksUseScreenCoordinatesInsideRetinaCrop() throws {
        let source = try makeImage(width: 240, height: 160) { context in
            context.setFillColor(CGColor(gray: 0, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 240, height: 160))
        }
        let background = CaptureImage(image: source, size: CGSize(width: 120, height: 80))
        let result = try XCTUnwrap(background.render(
            selection: CGRect(x: 20, y: 10, width: 80, height: 60),
            marks: [
                .rectangle(CGRect(x: 30, y: 20, width: 22, height: 15), .red),
                .arrow(CGPoint(x: 60, y: 24), CGPoint(x: 85, y: 24), .red),
                .pen([CGPoint(x: 25, y: 60), CGPoint(x: 45, y: 60)], .blue),
                .text("Hi", CGPoint(x: 55, y: 42), .red)
            ]
        ))
        try assertRed(result, x: 30, y: 20)
        try assertRed(result, x: 100, y: 28)
        let pen = try rgba(result, x: 30, y: 100)
        XCTAssertGreaterThan(pen[2], 220)
        XCTAssertLessThan(pen[0], 100)
        var redTextPixels = 0
        for y in 64..<104 {
            for x in 70..<120 {
                let pixel = try rgba(result, x: x, y: y)
                if pixel[0] > 120 && Int(pixel[0]) > Int(pixel[1]) + 50 { redTextPixels += 1 }
            }
        }
        XCTAssertGreaterThan(redTextPixels, 50)
        XCTAssertEqual(try rgba(result, x: 6, y: 20), [0, 0, 0, 255])
    }

    func testUnmarkedCropPreservesSourceColorSpace() throws {
        let colorSpace = try XCTUnwrap(CGColorSpace(name: CGColorSpace.displayP3))
        let context = try XCTUnwrap(CGContext(data: nil, width: 32, height: 24,
                                             bitsPerComponent: 8, bytesPerRow: 0, space: colorSpace,
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(try XCTUnwrap(CGColor(colorSpace: colorSpace, components: [1, 0, 0, 1])))
        context.fill(CGRect(x: 0, y: 0, width: 32, height: 24))
        let source = try XCTUnwrap(context.makeImage())
        let background = CaptureImage(image: source, size: CGSize(width: 16, height: 12))
        let crop = try XCTUnwrap(background.render(
            selection: CGRect(x: 2, y: 3, width: 10, height: 8), marks: []
        ))
        XCTAssertEqual(crop.width, 20)
        XCTAssertEqual(crop.height, 16)
        XCTAssertEqual(crop.colorSpace?.name, colorSpace.name)
        let png = try XCTUnwrap(CaptureImage.png(crop))
        let decoded = try XCTUnwrap(CGImageSourceCreateWithData(png as CFData, nil))
        let exported = try XCTUnwrap(CGImageSourceCreateImageAtIndex(decoded, 0, nil))
        XCTAssertEqual(exported.colorSpace?.name, colorSpace.name)
    }

    func testVisibleWindowKeepsFrozenVideoPixelsWithoutCopyingThroughTransparentAreas() throws {
        let display = try makeImage(width: 160, height: 120) { context in
            context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 160, height: 120))
        }
        let window = try makeImage(width: 82, height: 48) { context in
            context.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 82, height: 48))
            context.clear(CGRect(x: 0, y: 32, width: 24, height: 16))
            context.setFillColor(CGColor(red: 0, green: 1, blue: 0, alpha: 0.5))
            context.fill(CGRect(x: 12, y: 32, width: 12, height: 16))
        }
        let desktop = CaptureImage(image: display, size: CGSize(width: 80, height: 60))
        let rect = CGRect(x: 15, y: 10, width: 41, height: 24)
        let visible = WindowSnap(id: 5, frame: rect, source: .visibleWindow)
        let result = try XCTUnwrap(desktop.windowImage(for: visible, isolated: window))
        XCTAssertEqual(result.width, 82)
        XCTAssertEqual(result.height, 48)
        XCTAssertEqual(try rgba(result, x: 3, y: 4), [0, 0, 0, 0])
        XCTAssertEqual(try rgba(result, x: 16, y: 4), try rgba(window, x: 16, y: 4))
        let expected = try XCTUnwrap(display.cropping(to: rect.applying(.init(scaleX: 2, y: 2))))
        for (x, y) in [(3, 44), (40, 20)] {
            XCTAssertEqual(try rgba(result, x: x, y: y), try rgba(expected, x: x, y: y))
            XCTAssertNotEqual(try rgba(result, x: x, y: y), try rgba(window, x: x, y: y))
        }
        XCTAssertNil(desktop.windowImage(for: visible, isolated: nil))

        let obscured = WindowSnap(id: 5, frame: rect, source: .isolatedWindow)
        XCTAssertTrue(desktop.windowImage(for: obscured, isolated: window) === window)
        XCTAssertNil(desktop.windowImage(for: obscured, isolated: nil))
    }

    func testWindowExportUsesNativePixelsAndMarksAtItsPreviewPosition() throws {
        let source = try makeImage(width: 200, height: 140) { context in
            context.setFillColor(CGColor(red: 0, green: 1, blue: 0, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 200, height: 140))
        }
        let preview = CGRect(x: 280, y: 190, width: 100, height: 70)
        let window = CaptureImage(image: source, size: preview.size, origin: preview.origin)
        let result = try XCTUnwrap(window.render(
            selection: preview,
            marks: [.pen([CGPoint(x: 300, y: 215), CGPoint(x: 320, y: 215)], .red)]
        ))
        XCTAssertEqual(result.width, 200)
        XCTAssertEqual(result.height, 140)
        XCTAssertEqual(try rgba(result, x: 180, y: 115), try rgba(source, x: 180, y: 115))
        try assertRed(result, x: 60, y: 50)
    }

    func testMosaicsNeverResampleCoveredPixelsInEitherOrder() throws {
        let cover = Mark.mosaic([CGPoint(x: 64, y: 90), CGPoint(x: 136, y: 90)], diameter: 26,
                                style: .manual, color: CoverColor(red: 1, green: 1, blue: 1))
        for scale in [1, 2] {
            let (red, blue) = try mosaicSources(scale: scale, difference: CGRect(x: 60, y: 51, width: 40, height: 18))
            let selection = CGRect(x: 51, y: 42, width: 104, height: 96)
            func pixels(_ source: CaptureImage, _ marks: [Mark], preview: Mark? = nil) throws -> Data {
                try pixelData(XCTUnwrap(source.render(selection: selection, marks: marks, preview: preview,
                                                       cacheResult: true)))
            }
            let covered = try pixels(red, [cover])
            XCTAssertEqual(covered, try pixels(blue, [cover]))
            for style in [MosaicStyle.pixel, .brush] {
                let effect = Mark.mosaic([CGPoint(x: 100, y: 54), CGPoint(x: 100, y: 126)], style: style)
                XCTAssertNotEqual(try pixels(red, [effect]), try pixels(blue, [effect]))
                XCTAssertEqual(try pixels(red, [cover], preview: effect), covered)
                XCTAssertEqual(try pixels(red, [cover, effect]), try pixels(blue, [cover, effect]))
                XCTAssertEqual(try pixels(red, [effect, cover]), covered, "No halo outside the cover")
                XCTAssertNotEqual(try pixels(red, [effect]), try pixels(blue, [effect]), "Undo must drop the cover")
            }
        }
    }

    func testMosaicsNeverSampleOutsideSelection() throws {
        for scale in [1, 2] {
            let (red, blue) = try mosaicSources(scale: scale, difference: CGRect(x: 0, y: 0, width: 31, height: 120))
            let selection = CGRect(x: 51, y: 42, width: 104, height: 96)
            let expected = try pixelData(XCTUnwrap(red.render(selection: selection, marks: [])))
            for style in [MosaicStyle.pixel, .brush] {
                let effect = Mark.mosaic([CGPoint(x: 57, y: 60), CGPoint(x: 57, y: 120)], style: style)
                for source in [red, blue] {
                    // Prime the filter with the full window, then move the crop over its coloured edge.
                    _ = try XCTUnwrap(source.render(selection: source.frame, marks: [effect]))
                    let cropped = try XCTUnwrap(source.render(selection: selection, marks: [effect]))
                    XCTAssertEqual(try pixelData(cropped), expected)
                }
            }
        }
    }

    func testFilterDoesNotTintOverlappingSolidCoversOrHideNewerInk() throws {
        let (source, _) = try mosaicSources(scale: 2, difference: .zero)
        let selection = CGRect(x: 51, y: 42, width: 104, height: 96)
        let black = Mark.mosaic([CGPoint(x: 64, y: 90), CGPoint(x: 136, y: 90)], diameter: 26, style: .manual)
        let blue = Mark.mosaic([CGPoint(x: 100, y: 90)], diameter: 14, style: .manual,
                               color: CoverColor(red: 0, green: 0, blue: 1))
        let ink = Mark.pen([CGPoint(x: 100, y: 90)], .red, width: 5)
        for style in [MosaicStyle.pixel, .brush] {
            let effect = Mark.mosaic([CGPoint(x: 100, y: 54), CGPoint(x: 100, y: 126)], style: style)
            let result = try XCTUnwrap(source.render(selection: selection, marks: [black, blue, effect]))
            XCTAssertEqual(try rgba(result, x: 98, y: 96), [0, 0, 255, 255])
            XCTAssertEqual(try rgba(result, x: 98, y: 116), [0, 0, 0, 255])
            let annotated = try XCTUnwrap(source.render(selection: selection, marks: [black, blue, effect, ink]))
            try assertRed(annotated, x: 98, y: 96)
        }
    }

    private func mosaicSources(scale: Int, difference: CGRect) throws -> (CaptureImage, CaptureImage) {
        func source(_ color: CGColor) throws -> CaptureImage {
            let image = try makeImage(width: 160 * scale, height: 120 * scale) { context in
                context.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
                context.setFillColor(CGColor(gray: 1, alpha: 1))
                context.fill(CGRect(x: 0, y: 0, width: 160, height: 120))
                context.setFillColor(color)
                context.fill(difference)
            }
            return CaptureImage(image: image, size: CGSize(width: 160, height: 120), origin: CGPoint(x: 20, y: 30))
        }
        return try (source(CGColor(red: 1, green: 0, blue: 0, alpha: 1)),
                    source(CGColor(red: 0, green: 0, blue: 1, alpha: 1)))
    }

    private func pixelData(_ image: CGImage) throws -> Data {
        let context = try bitmap(width: image.width, height: image.height)
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return Data(bytes: try XCTUnwrap(context.data), count: context.bytesPerRow * image.height)
    }

    func testMosaicFollowsBrushInsteadOfItsBoundingBox() throws {
        let source = try makeImage(width: 224, height: 224) { context in
            context.setFillColor(CGColor(gray: 0, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 224, height: 224))
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            for x in stride(from: 0, to: 224, by: 2) {
                context.fill(CGRect(x: x, y: 0, width: 1, height: 224))
            }
        }
        let background = CaptureImage(image: source, size: CGSize(width: 112, height: 112))
        let result = try XCTUnwrap(background.render(
            selection: CGRect(x: 0, y: 0, width: 112, height: 112),
            marks: [.mosaic([CGPoint(x: 20, y: 20), CGPoint(x: 85, y: 20), CGPoint(x: 85, y: 85)])]
        ))
        XCTAssertEqual(try rgba(result, x: 90, y: 40), try rgba(result, x: 91, y: 40))
        XCTAssertEqual(try rgba(result, x: 170, y: 124), try rgba(result, x: 171, y: 124))
        XCTAssertNotEqual(try rgba(result, x: 90, y: 124), try rgba(result, x: 91, y: 124))
    }

    func testMosaicStrokeRetainsItsOwnDiameter() throws {
        let source = try makeImage(width: 224, height: 224) { context in
            context.setFillColor(CGColor(gray: 0, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 224, height: 224))
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            for x in stride(from: 0, to: 224, by: 2) {
                context.fill(CGRect(x: x, y: 0, width: 1, height: 224))
            }
        }
        let background = CaptureImage(image: source, size: CGSize(width: 112, height: 112))
        let area = CGRect(x: 0, y: 0, width: 112, height: 112)
        let small = Mark.mosaic([CGPoint(x: 56, y: 56)], diameter: 12)
        let large = Mark.mosaic([CGPoint(x: 56, y: 56)], diameter: 50)
        let smallImage = try XCTUnwrap(background.render(selection: area, marks: [small]))
        let largeImage = try XCTUnwrap(background.render(selection: area, marks: [large]))
        XCTAssertNotEqual(try rgba(smallImage, x: 144, y: 112), try rgba(smallImage, x: 145, y: 112))
        XCTAssertEqual(try rgba(largeImage, x: 144, y: 112), try rgba(largeImage, x: 145, y: 112))
        XCTAssertNotEqual(small, large)
    }

    func testSharedMarkupRenderNeverReusesOldCoverOrUncommittedPreview() throws {
        let source = try makeImage(width: 200, height: 200) { context in
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 200, height: 200))
        }
        let capture = CaptureImage(image: source, size: CGSize(width: 100, height: 100))
        let point = CGPoint(x: 50, y: 50)
        let cover = Mark.mosaic([point], diameter: 20, style: .manual, color: .fallback)
        _ = try XCTUnwrap(capture.visibleColor(at: point, selection: capture.frame, marks: [cover]))
        let covered = try XCTUnwrap(capture.render(selection: capture.frame, marks: [cover]))
        let unchanged = try XCTUnwrap(capture.render(selection: capture.frame, marks: [cover]))
        XCTAssertTrue(covered === unchanged)
        XCTAssertEqual(try rgba(covered, x: 100, y: 100), [0, 0, 0, 255])
        let draft = Mark.mosaic([point], diameter: 20, style: .manual, color: CoverColor(red: 1, green: 0, blue: 0))
        let preview = try XCTUnwrap(capture.render(selection: capture.frame, marks: [cover], preview: draft, cacheResult: true))
        XCTAssertEqual(try rgba(preview, x: 100, y: 100), [255, 0, 0, 255])
        let committed = try XCTUnwrap(capture.render(selection: capture.frame, marks: [cover], cacheResult: true))
        XCTAssertEqual(try rgba(committed, x: 100, y: 100), [0, 0, 0, 255])
        let recoloured = try XCTUnwrap(capture.render(selection: capture.frame, marks: [draft], cacheResult: true))
        XCTAssertEqual(try rgba(recoloured, x: 100, y: 100), [255, 0, 0, 255])
        let moved = cover.translated(by: CGPoint(x: 25, y: 0))
        let updated = try XCTUnwrap(capture.render(selection: capture.frame, marks: [moved], cacheResult: true))
        XCTAssertEqual(try rgba(updated, x: 100, y: 100), [255, 255, 255, 255])
        XCTAssertEqual(try rgba(updated, x: 150, y: 100), [0, 0, 0, 255])
        let cropped = try XCTUnwrap(capture.render(selection: capture.frame.insetBy(dx: 10, dy: 10), marks: [moved]))
        XCTAssertEqual(cropped.width, 160)
        XCTAssertEqual(try rgba(cropped, x: 130, y: 80), [0, 0, 0, 255])
    }

    func testSoftAndPickedColorMosaicAreFlattenedIntoOutput() throws {
        let source = try makeImage(width: 200, height: 200) { context in
            context.setFillColor(CGColor(red: 0.8, green: 0.6, blue: 0.4, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 200, height: 200))
            context.setFillColor(CGColor(gray: 0, alpha: 1))
            context.fill(CGRect(x: 90, y: 90, width: 20, height: 20))
        }
        let background = CaptureImage(image: source, size: CGSize(width: 100, height: 100))
        let center = CGPoint(x: 50, y: 50)
        let sampled = try XCTUnwrap(background.color(at: CGPoint(x: 2.5, y: 2.5)))
        let expected = try rgba(source, x: 5, y: 5)
        XCTAssertEqual(sampled.red, CGFloat(expected[0]) / 255, accuracy: 0.01)
        XCTAssertEqual(sampled.green, CGFloat(expected[1]) / 255, accuracy: 0.01)
        XCTAssertEqual(sampled.blue, CGFloat(expected[2]) / 255, accuracy: 0.01)
        let selection = CGRect(x: 0, y: 0, width: 100, height: 100)
        let solid = try XCTUnwrap(background.render(selection: selection,
            marks: [.mosaic([center], diameter: 30, style: .manual, color: sampled)]))
        let pixel = try rgba(solid, x: 100, y: 100)
        XCTAssertGreaterThan(pixel[0], 180)
        XCTAssertGreaterThan(pixel[1], 120)
        let brush = try XCTUnwrap(background.render(selection: selection,
            marks: [.mosaic([center], diameter: 30, style: .brush)]))
        XCTAssertNotEqual(try rgba(brush, x: 100, y: 100), try rgba(source, x: 100, y: 100))
    }

    func testBrushMaskAlignsWithRetinaCropAndEyedropper() throws {
        let source = try makeImage(width: 200, height: 160) { context in
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 200, height: 160))
            context.setFillColor(CGColor(gray: 0, alpha: 1))
            for y in stride(from: 0, to: 160, by: 2) {
                context.fill(CGRect(x: 0, y: y, width: 200, height: 1))
            }
        }
        let background = CaptureImage(image: source, size: CGSize(width: 100, height: 80),
                                      origin: CGPoint(x: 20, y: 30))
        let selection = CGRect(x: 25, y: 35, width: 80, height: 62)
        let stroke = Mark.mosaic([CGPoint(x: 30, y: 40), CGPoint(x: 50, y: 40), CGPoint(x: 95, y: 75)],
                                 diameter: 16, style: .brush)
        let original = try XCTUnwrap(background.render(selection: selection, marks: []))
        let preview = try XCTUnwrap(background.render(selection: selection, marks: [], preview: stroke))
        let committed = try XCTUnwrap(background.render(selection: selection, marks: [stroke]))
        let redrawn = try XCTUnwrap(background.render(selection: selection, marks: [stroke]))

        let inside = try rgba(committed, x: 32, y: 10)
        XCTAssertGreaterThan(abs(Int(inside[0]) - Int(try rgba(original, x: 32, y: 10)[0])), 40)
        XCTAssertEqual(try rgba(committed, x: 32, y: 80), try rgba(original, x: 32, y: 80))
        XCTAssertEqual(try rgba(preview, x: 32, y: 10), inside)
        XCTAssertEqual(try rgba(redrawn, x: 32, y: 10), inside)
        let sampled = try XCTUnwrap(background.visibleColor(at: CGPoint(x: 41.25, y: 40.25),
                                                            selection: selection, marks: [stroke]))
        XCTAssertEqual(sampled.red, CGFloat(inside[0]) / 255, accuracy: 0.01)
    }

    func testPendingCoverUsesOpaqueDiagonalStripes() throws {
        let source = try makeImage(width: 100, height: 100) { context in
            context.setFillColor(CGColor(gray: 0.5, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 100, height: 100))
        }
        let background = CaptureImage(image: source, size: CGSize(width: 100, height: 100))
        let result = try XCTUnwrap(background.render(selection: CGRect(x: 0, y: 0, width: 100, height: 100),
            marks: [.mosaic([CGPoint(x: 50, y: 50)], diameter: 50, style: .solid)]))
        let values = try (40...60).map { try rgba(result, x: $0, y: 50)[0] }
        XCTAssertLessThan(try XCTUnwrap(values.min()), 50)
        XCTAssertGreaterThan(try XCTUnwrap(values.max()), 200)
    }

    func testAllEightHandlesResizeFromTheirEdge() {
        let bounds = CGRect(x: 0, y: 0, width: 100, height: 100)
        let selection = CGRect(x: 30, y: 30, width: 40, height: 40)
        let results = [
            CGRect(x: 40, y: 42, width: 30, height: 28),
            CGRect(x: 30, y: 42, width: 40, height: 28),
            CGRect(x: 30, y: 42, width: 50, height: 28),
            CGRect(x: 40, y: 30, width: 30, height: 40),
            CGRect(x: 30, y: 30, width: 50, height: 40),
            CGRect(x: 40, y: 30, width: 30, height: 52),
            CGRect(x: 30, y: 30, width: 40, height: 52),
            CGRect(x: 30, y: 30, width: 50, height: 52)
        ]
        for (handle, expected) in zip(Selection.Handle.allCases, results) {
            XCTAssertEqual(Selection.Handle.hit(at: handle.center(in: selection), in: selection), handle)
            XCTAssertEqual(handle.resize(selection, delta: CGPoint(x: 10, y: 12), in: bounds), expected)
        }
        XCTAssertEqual(Selection.Handle.hit(at: CGPoint(x: 40, y: 28), in: selection), .top)
        XCTAssertEqual(Selection.Handle.hit(at: CGPoint(x: 69, y: 61), in: selection), .right)
        XCTAssertEqual(Selection.Handle.hit(at: CGPoint(x: 41, y: 71), in: selection), .bottom)
        XCTAssertEqual(Selection.Handle.hit(at: CGPoint(x: 28, y: 40), in: selection), .left)
        XCTAssertNil(Selection.Handle.hit(at: CGPoint(x: 40, y: 40), in: selection))
        XCTAssertEqual(Selection.Handle.topLeft.resize(selection, delta: CGPoint(x: 100, y: -100), in: bounds),
                       CGRect(x: 62, y: 0, width: 8, height: 70))
        XCTAssertEqual(Selection.move(selection, from: .zero, to: CGPoint(x: 120, y: -120), in: bounds),
                       CGRect(x: 60, y: 0, width: 40, height: 40))
    }

    func testMagnifierSamplesTheActualResizeBoundary() {
        let rect = CGRect(x: 30, y: 40, width: 100, height: 80)
        let offsetPointer = CGPoint(x: 126, y: 76)
        XCTAssertEqual(Selection.Handle.right.boundaryPoint(in: rect, near: offsetPointer),
                       CGPoint(x: 130, y: 76))
        XCTAssertEqual(Selection.Handle.topLeft.boundaryPoint(in: rect, near: offsetPointer),
                       CGPoint(x: 30, y: 40))
        XCTAssertEqual(Selection.Handle.bottom.boundaryPoint(in: rect, near: offsetPointer),
                       CGPoint(x: 126, y: 120))
    }

    func testResizeHoverStaysStableNearTheEdgeBoundary() {
        let selection = CGRect(x: 30, y: 30, width: 40, height: 40)
        let justOutside = CGPoint(x: 40, y: 23)
        XCTAssertNil(Selection.Handle.hit(at: justOutside, in: selection))
        XCTAssertEqual(Selection.Handle.hit(at: justOutside, in: selection, retaining: .top), .top)
        XCTAssertNil(Selection.Handle.hit(at: justOutside, in: selection, retaining: .left))
        XCTAssertNil(Selection.Handle.hit(at: CGPoint(x: 40, y: 21), in: selection, retaining: .top))
    }

    func testEyedropperMatchesRenderedPixelsAtRetinaCoordinates() throws {
        let source = try makeImage(width: 160, height: 120) { context in
            context.setFillColor(CGColor(red: 0.8, green: 0.2, blue: 0.1, alpha: 1))
            context.fill(CGRect(x: 0, y: 60, width: 160, height: 60))
            context.setFillColor(CGColor(red: 0.1, green: 0.3, blue: 0.8, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 160, height: 60))
        }
        let background = CaptureImage(image: source, size: CGSize(width: 80, height: 60), origin: CGPoint(x: 20, y: 30))
        let selection = CGRect(x: 25, y: 35, width: 65, height: 50)
        let marks: [Mark] = [.pen([CGPoint(x: 35, y: 45), CGPoint(x: 50, y: 45)], .green)]
        for point in [CGPoint(x: 60, y: 45), CGPoint(x: 60, y: 75), CGPoint(x: 40, y: 45)] {
            let sampled = try XCTUnwrap(background.visibleColor(at: point, selection: selection, marks: marks))
            let result = try XCTUnwrap(background.render(selection: selection, marks: marks))
            let pixel = try rgba(result, x: Int((point.x - selection.minX) * 2), y: Int((point.y - selection.minY) * 2))
            XCTAssertEqual(sampled.red, CGFloat(pixel[0]) / 255, accuracy: 0.01)
            XCTAssertEqual(sampled.green, CGFloat(pixel[1]) / 255, accuracy: 0.01)
            XCTAssertEqual(sampled.blue, CGFloat(pixel[2]) / 255, accuracy: 0.01)
            let cover = Mark.mosaic([CGPoint(x: 75, y: 55)], diameter: 12, style: .manual, color: sampled)
            let painted = try XCTUnwrap(background.render(selection: selection, marks: marks + [cover]))
            let paintedPixel = try rgba(painted, x: 100, y: 40)
            for channel in 0..<3 {
                XCTAssertEqual(Int(paintedPixel[channel]), Int(pixel[channel]), accuracy: 2)
            }
        }
    }

    private func makeImage(width: Int, height: Int, draw: (CGContext) -> Void) throws -> CGImage {
        let context = try bitmap(width: width, height: height)
        draw(context)
        return try XCTUnwrap(context.makeImage())
    }

    private func bitmap(width: Int, height: Int) throws -> CGContext {
        try XCTUnwrap(CGContext(data: nil, width: width, height: height,
                                bitsPerComponent: 8, bytesPerRow: width * 4,
                                space: try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    }

    private func rgba(_ image: CGImage, x: Int, y: Int) throws -> [UInt8] {
        let pixel = try XCTUnwrap(image.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)))
        let context = try bitmap(width: 1, height: 1)
        context.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let data = try XCTUnwrap(context.data)
        return Array(UnsafeBufferPointer(start: data.assumingMemoryBound(to: UInt8.self), count: 4))
    }

    private func assertRed(_ image: CGImage, x: Int, y: Int, line: UInt = #line) throws {
        let pixel = try rgba(image, x: x, y: y)
        XCTAssertGreaterThan(pixel[0], 200, line: line)
        XCTAssertLessThan(pixel[1], 125, line: line)
    }




}
