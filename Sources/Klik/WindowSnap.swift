import CoreGraphics
import Foundation

struct WindowSnap: Equatable {
    enum Source {
        case display
        case visibleWindow
        case isolatedWindow
    }

    let id: CGWindowID
    let frame: CGRect
    var source: Source = .isolatedWindow

    struct Surface {
        let id: CGWindowID
        let frame: CGRect
        var layer: Int = 0
        var alpha: Double = 1
    }

    static func onScreenWindows(excluding excludedID: CGWindowID?) -> [Surface] {
        guard let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                      kCGNullWindowID) as? [[String: Any]]
        else { return [] }
        return windows.compactMap { window in
            guard let layer = window[kCGWindowLayer as String] as? Int, layer >= 0,
                  let id = window[kCGWindowNumber as String] as? CGWindowID, id != excludedID,
                  let alpha = window[kCGWindowAlpha as String] as? Double, alpha > 0,
                  let bounds = window[kCGWindowBounds as String] as? [String: Any],
                  let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary)
            else { return nil }
            return Surface(id: id, frame: frame, layer: layer, alpha: alpha)
        }
    }

    static func targets(from frontToBack: [Surface], available: Set<CGWindowID>, on display: CGRect,
                        canvasSize: CGSize, topInset: CGFloat = 0, popover: CGRect? = nil) -> [WindowSnap] {
        var targets: [WindowSnap] = []
        let hitArea = CGMutablePath()
        let canvas = CGRect(origin: .zero, size: canvasSize)
        if let popover {
            targets.append(WindowSnap(id: 0, frame: popover, source: .display))
            hitArea.addRect(popover)
        }

        // Floating panels can obscure a window without being selectable themselves.
        let surfaces = frontToBack.filter { $0.frame.intersects(display) }
        for (index, surface) in surfaces.enumerated() {
            guard surface.layer == 0, available.contains(surface.id),
                  let frame = localFrame(surface.frame, display: display, canvasSize: canvasSize) else { continue }
            let visible = frame.intersection(canvas)
            let obscured = surfaces[..<index].contains { $0.frame.intersects(surface.frame) }
                || popover?.intersects(frame) == true
            if obscured, CGPath(rect: visible, transform: nil).subtracting(hitArea, using: .winding).isEmpty {
                continue // No point on this display can select this window.
            }
            let source: Source
            if obscured || surface.alpha < 1 || !canvas.contains(frame) {
                source = .isolatedWindow
            } else if frame.width == canvas.width, frame.maxY == canvas.maxY, frame.minY <= topInset,
                      !surfaces.dropFirst(index + 1).contains(where: { $0.layer == 0 && $0.frame.intersects(surface.frame) }) {
                // A maximised window on a shared desktop may reveal another app
                // through its corners. Only use the bare crop in an empty Space.
                source = .display
            } else {
                source = .visibleWindow
            }
            targets.append(WindowSnap(id: surface.id, frame: frame, source: source))
            hitArea.addRect(visible)
        }
        return targets
    }

    static func localFrame(_ frame: CGRect, display: CGRect, canvasSize: CGSize) -> CGRect? {
        guard !display.isEmpty else { return nil }
        // Quartz bounds and the flipped canvas both run from top to bottom.
        let xScale = canvasSize.width / display.width
        let yScale = canvasSize.height / display.height
        let local = CGRect(x: (frame.minX - display.minX) * xScale,
                           y: (frame.minY - display.minY) * yScale,
                           width: frame.width * xScale, height: frame.height * yScale)
        let visible = local.intersection(CGRect(origin: .zero, size: canvasSize))
        guard !visible.isEmpty, visible.width >= Selection.minimum, visible.height >= Selection.minimum else { return nil }
        return local
    }

    static func target(at point: CGPoint, in frontToBack: [WindowSnap]) -> WindowSnap? {
        frontToBack.first { $0.frame.contains(point) }
    }

    func previewFrame(in bounds: CGRect) -> CGRect {
        let scale = min(1, bounds.width / frame.width, bounds.height / frame.height)
        let width = frame.width * scale
        let height = frame.height * scale
        let x = max(bounds.minX, min(frame.minX, bounds.maxX - width))
        let y = max(bounds.minY, min(frame.minY, bounds.maxY - height))
        return CGRect(x: x, y: y, width: width, height: height)
    }
}
