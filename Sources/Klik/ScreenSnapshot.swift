import AppKit
import ScreenCaptureKit

struct CaptureDisplay {
    let id: CGDirectDisplayID
    let frame: CGRect
    let scale: CGFloat
    let topInset: CGFloat

    var pixelWidth: Int { Int((frame.width * scale).rounded()) }
    var pixelHeight: Int { Int((frame.height * scale).rounded()) }

    @MainActor
    init?(_ screen: NSScreen) {
        guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return nil }
        id = number.uint32Value
        frame = screen.frame
        scale = screen.backingScaleFactor
        topInset = screen.captureTopInset
    }

    @MainActor
    func matches(_ screen: NSScreen) -> Bool {
        frame == screen.frame && scale == screen.backingScaleFactor
            && (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == id
    }

    func canvasRect(for popover: CGRect) -> CGRect? {
        let visible = popover.intersection(frame)
        guard !visible.isEmpty else { return nil }
        return CGRect(x: visible.minX - frame.minX, y: frame.maxY - visible.maxY,
                      width: visible.width, height: visible.height)
    }
}

/// The panel only receives immutable pixels and hit targets. Neither choosing
/// a window nor confirming a selection can request a later frame.
struct ScreenSnapshot {
    let display: CaptureDisplay
    let image: CGImage
    let targets: [WindowSnap]
    let windows: [CGWindowID: CGImage]

    @MainActor
    static func capture(_ displays: [CaptureDisplay], startingOn initial: CaptureDisplay,
                        excluding guideID: CGWindowID?, popover: CGRect?, isPractice: Bool) async throws -> [Self] {
        // Start the first frame before waiting for the list of shareable windows.
        // Practice must go through the filtered path to exclude the guide.
        let firstFrame = Task { isPractice ? nil : await immediateFrame(on: initial) }
        defer { firstFrame.cancel() }
        let surfaces = WindowSnap.onScreenWindows(excluding: guideID)
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let excluded = content.windows.filter { $0.windowID == guideID }
        let windows = Dictionary(content.windows.filter { $0.windowID != guideID }.map { ($0.windowID, $0) },
                                 uniquingKeysWith: { first, _ in first })
        let available = Set(windows.keys)
        let plans = displays.map { display in
            let targets = WindowSnap.targets(from: surfaces, available: available, on: CGDisplayBounds(display.id),
                                             canvasSize: display.frame.size, topInset: display.topInset,
                                             popover: popover.flatMap(display.canvasRect))
            return (display: display, targets: targets)
        }
        // A visible window supplies its silhouette, a covered window its whole image.
        let windowIDs = plans.flatMap(\.targets).filter { $0.source != .display }.map(\.id)
        let snapshots = try await CaptureSnapshots.prepare(displayIDs: displays.map(\.id), windowIDs: windowIDs) { source in
            switch source {
            case .display(let id):
                if id == initial.id, let image = await firstFrame.value { return image }
                guard let display = content.displays.first(where: { $0.displayID == id }),
                      let settings = displays.first(where: { $0.id == id }) else { throw CaptureError.displayChanged }
                return try await snapshot(display: display, settings: settings, excluding: excluded)
            case .window(let id):
                guard let window = windows[id] else { throw CaptureError.displayChanged }
                return try await snapshot(window: window)
            }
        }
        return try plans.map { display, targets in
            guard let image = snapshots.displays[display.id] else { throw CaptureError.displayChanged }
            return Self(display: display, image: image, targets: targets, windows: snapshots.windows)
        }
    }

    private static func immediateFrame(on display: CaptureDisplay) async -> CGImage? {
        // Older SDKs and mismatched backing sizes use the configured display filter.
        #if compiler(>=6.1)
        if #available(macOS 15.2, *),
           let image = try? await SCScreenshotManager.captureImage(in: CGDisplayBounds(display.id)),
           image.width == display.pixelWidth, image.height == display.pixelHeight {
            return image
        }
        #endif
        return nil
    }

    private static func snapshot(display: SCDisplay, settings: CaptureDisplay,
                                 excluding excluded: [SCWindow]) async throws -> CGImage {
        let filter = SCContentFilter(display: display, excludingWindows: excluded)
        let config = SCStreamConfiguration()
        config.width = settings.pixelWidth
        config.height = settings.pixelHeight
        config.showsCursor = false
        return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
    }

    private static func snapshot(window: SCWindow) async throws -> CGImage {
        let filter = SCContentFilter(desktopIndependentWindow: window)
        #if compiler(>=6.2)
        if #available(macOS 26, *) {
            // Let the compositor choose the native bounds. The backing size can
            // change after enumeration during a full-screen transition.
            let config = SCScreenshotConfiguration()
            config.showsCursor = false
            config.ignoreShadows = true
            config.dynamicRange = .sdr
            let output = try await SCScreenshotManager.captureScreenshot(contentFilter: filter, configuration: config)
            guard let image = output.sdrImage else { throw CaptureError.displayChanged }
            return image
        }
        #endif
        let size = filter.contentRect.size
        let scale = CGFloat(filter.pointPixelScale)
        let config = SCStreamConfiguration()
        config.width = max(1, Int((size.width * scale).rounded()))
        config.height = max(1, Int((size.height * scale).rounded()))
        config.showsCursor = false
        config.ignoreShadowsSingleWindow = true
        config.scalesToFit = true
        return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
    }
}
