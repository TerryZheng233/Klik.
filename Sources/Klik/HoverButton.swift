import AppKit

/// A restrained hover surface for the capture controls, preserving selected tool state.
class HoverButton: NSButton {
    private struct Confirmation {
        let originalImage: NSImage?
        let originalTint: NSColor?
        let temporaryImage: NSImage
        let id = UUID()
    }

    private var hoverTracking: NSTrackingArea?
    private var activeConfirmation: Confirmation?
    private(set) var hovered = false
    var tracksHover: Bool { true }
    var coachHighlighted = false { didSet { updateSurface(animated: true) } }
    var toolSelected = false {
        didSet {
            contentTintColor = toolSelected ? KlikTheme.accent : KlikTheme.overlayInk
            updateSurface(animated: true)
        }
    }

    override var isEnabled: Bool { didSet { updateSurface(animated: true) } }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard tracksHover else { return }
        if let hoverTracking { removeTrackingArea(hoverTracking) }
        let area = NSTrackingArea(rect: .zero,
                                  options: [.inVisibleRect, .activeAlways, .mouseEnteredAndExited],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        hoverTracking = area
    }

    override func mouseEntered(with event: NSEvent) {
        setHovered(true)
    }

    override func mouseExited(with event: NSEvent) {
        setHovered(false)
    }

    func setHovered(_ hovered: Bool) {
        guard self.hovered != hovered else { return }
        self.hovered = hovered
        updateSurface(animated: true)
    }

    override func highlight(_ flag: Bool) {
        super.highlight(flag)
        updateSurface(animated: true)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        hovered = false
        updateSurface(animated: false)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateSurface(animated: false)
    }

    func updateSurface(animated: Bool) {
        wantsLayer = true
        guard let layer else { return }
        KlikTheme.round(layer, radius: KlikTheme.controlRadius, clips: false)
        let showHover = hovered && isEnabled
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let base = toolSelected || coachHighlighted ? KlikTheme.buttonSelected : KlikTheme.hover
            let pressed = isHighlighted && isEnabled
            let color = pressed ? (base.blended(withFraction: 0.18, of: KlikTheme.action) ?? base) : base
            let fill = (toolSelected || coachHighlighted || showHover || pressed) ? color : NSColor.clear
            KlikTheme.setBackground(fill.cgColor, on: layer, animated: animated && window?.isVisible == true)
        }
    }
    func showBriefConfirmation(symbol: String, color: NSColor, duration: TimeInterval = 0.7) {
        guard let temporary = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) else { return }
        let previous = activeConfirmation.flatMap { image === $0.temporaryImage ? $0 : nil }
        let original: (image: NSImage?, tint: NSColor?) = previous.map { ($0.originalImage, $0.originalTint) }
            ?? (image, contentTintColor)
        let confirmation = Confirmation(originalImage: original.image, originalTint: original.tint, temporaryImage: temporary)
        activeConfirmation = confirmation
        temporary.size = NSSize(width: 18, height: 18)
        wantsLayer = true
        fadeConfirmation()
        image = temporary
        contentTintColor = color
        let id = confirmation.id
        DispatchQueue.main.asyncAfter(deadline: .now() + duration) { [weak self] in
            guard let self, let confirmation = self.activeConfirmation, confirmation.id == id else { return }
            self.activeConfirmation = nil
            guard self.image === confirmation.temporaryImage else { return }
            self.fadeConfirmation()
            self.image = confirmation.originalImage
            self.contentTintColor = confirmation.originalTint
        }
    }

    private func fadeConfirmation() {
        let duration = KlikTheme.transitionDuration
        guard duration > 0 else { return }
        let transition = CATransition()
        transition.type = .fade
        transition.duration = duration
        layer?.add(transition, forKey: "confirmationTransition")
    }
}
