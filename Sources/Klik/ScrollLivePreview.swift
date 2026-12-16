import AppKit

@MainActor
final class ScrollLivePreview: NSPanel {
    static let maximumThumbnailSize = 480
    private let thumbnail = NSImageView()
    private let dimensions = NSTextField(labelWithString: "")
    private let strings: AppStrings

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    var hasImage: Bool { thumbnail.image != nil }

    init?(selection: CGRect, visibleFrame: CGRect, strings: AppStrings) {
        guard let frame = Self.previewFrame(nextTo: selection, inside: visibleFrame) else { return nil }
        self.strings = strings
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = .floating
        appearance = NSAppearance(named: .darkAqua)
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .ignoresCycle]
        hidesOnDeactivate = false
        ignoresMouseEvents = true
        isReleasedWhenClosed = false
        animationBehavior = .none

        let surface = KlikTheme.installPanelSurface(in: self, radius: KlikTheme.cornerRadius,
                                                     identifier: "scrollLivePreviewSurface")
        surface.autoresizingMask = [.width, .height]
        contentView?.layer?.shadowPath = nil
        let size = surface.bounds.size
        thumbnail.identifier = NSUserInterfaceItemIdentifier("scrollLivePreviewImage")
        thumbnail.frame = CGRect(x: 8, y: 28, width: max(1, size.width - 16), height: max(1, size.height - 36))
        thumbnail.autoresizingMask = [.width, .height]
        thumbnail.imageScaling = .scaleProportionallyUpOrDown
        KlikTheme.styleCaptureImage(thumbnail)
        surface.addSubview(thumbnail)

        dimensions.identifier = NSUserInterfaceItemIdentifier("scrollLivePreviewDimensions")
        dimensions.frame = CGRect(x: 4, y: 6, width: max(1, size.width - 8), height: 16)
        dimensions.autoresizingMask = .width
        dimensions.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        dimensions.textColor = KlikTheme.overlayMuted
        dimensions.alignment = .center
        dimensions.lineBreakMode = .byTruncatingTail
        surface.addSubview(dimensions)
    }

    func update(image: CGImage, fullSize: CGSize) {
        thumbnail.image = NSImage(cgImage: image, size: CGSize(width: image.width, height: image.height))
        let width = Int(fullSize.width), height = Int(fullSize.height)
        let label = strings(.scrollDimensions, width, height)
        dimensions.stringValue = label
        dimensions.setAccessibilityLabel(label)
        if dimensions.intrinsicContentSize.width > dimensions.bounds.width {
            dimensions.stringValue = "\(width)×\(height)"
        }
        if !isVisible { orderFrontRegardless() }
    }

    func expand(to destination: CGRect, completion: @escaping () -> Void) -> Bool {
        guard isVisible, hasImage, KlikTheme.transitionDuration > 0 else { return false }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.24
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            animator().setFrame(destination, display: true)
        } completionHandler: {
            completion()
        }
        return true
    }

    static func previewFrame(nextTo selection: CGRect, inside visible: CGRect) -> CGRect? {
        let bounds = visible.insetBy(dx: 6, dy: 6)
        let gap: CGFloat = 6
        let minimumWidth: CGFloat = 116
        let minimumHeight: CGFloat = 110
        let width = min(190, bounds.width)
        let height = min(254, bounds.height * 0.46)
        guard width >= minimumWidth, height >= minimumHeight else { return nil }

        let rightSpace = bounds.maxX - selection.maxX - gap
        let leftSpace = selection.minX - bounds.minX - gap
        let sideSpace = max(rightSpace, leftSpace)
        if sideSpace >= minimumWidth {
            let sideWidth = min(width, sideSpace)
            let x = rightSpace >= leftSpace ? max(bounds.minX, selection.maxX + gap)
                                            : min(bounds.maxX, selection.minX - gap) - sideWidth
            let y = max(bounds.minY, min(selection.maxY - height, bounds.maxY - height))
            return CGRect(x: x, y: y, width: sideWidth, height: height)
        }

        let above = bounds.maxY - selection.maxY - gap
        let below = selection.minY - bounds.minY - gap
        let remainingHeight = min(height, max(above, below))
        guard remainingHeight >= minimumHeight else { return nil }
        let y = above >= below ? max(bounds.minY, selection.maxY + gap)
                               : min(bounds.maxY, selection.minY - gap) - remainingHeight
        return CGRect(x: bounds.minX, y: y, width: width, height: remainingHeight)
    }
}
