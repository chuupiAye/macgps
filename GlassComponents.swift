import AppKit
import MapKit
import QuartzCore

/// Pass-through layout wrapper so clicks on empty transparent gaps go directly to the map underneath.
final class PassThroughView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === self ? nil : hit
    }
}

/// Top-left-origin container for NSScrollView documentViews so short content stays pinned to the top.
final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

/// Content container that optionally allows dragging the window from non-interactive areas.
final class DraggableContentView: NSView {
    var allowsWindowDrag = false

    override func mouseDown(with event: NSEvent) {
        if allowsWindowDrag {
            window?.performDrag(with: event)
        } else {
            super.mouseDown(with: event)
        }
    }
}

/// Apple Maps-style hover-reveal top titlebar drag strip over a full-bleed map.
final class TitlebarDragView: NSView {
    private let hoverContainer = NSView()
    private let hoverVisualEffect = NSVisualEffectView()
    private let tintView = NSView()
    private let tintLayer = CAGradientLayer()
    private var isHovering = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true

        hoverContainer.translatesAutoresizingMaskIntoConstraints = false
        hoverContainer.alphaValue = 0
        addSubview(hoverContainer)

        hoverVisualEffect.translatesAutoresizingMaskIntoConstraints = false
        hoverVisualEffect.material = .headerView
        hoverVisualEffect.blendingMode = .withinWindow
        hoverVisualEffect.state = .active
        hoverVisualEffect.maskImage = Self.makeFeatheredMask(height: 44)
        hoverContainer.addSubview(hoverVisualEffect)

        tintView.translatesAutoresizingMaskIntoConstraints = false
        tintView.wantsLayer = true
        tintLayer.startPoint = CGPoint(x: 0.5, y: 1.0)
        tintLayer.endPoint = CGPoint(x: 0.5, y: 0.0)
        tintView.layer?.addSublayer(tintLayer)
        hoverContainer.addSubview(tintView)

        NSLayoutConstraint.activate([
            hoverContainer.leadingAnchor.constraint(equalTo: leadingAnchor),
            hoverContainer.trailingAnchor.constraint(equalTo: trailingAnchor),
            hoverContainer.topAnchor.constraint(equalTo: topAnchor),
            hoverContainer.bottomAnchor.constraint(equalTo: bottomAnchor),

            hoverVisualEffect.leadingAnchor.constraint(equalTo: hoverContainer.leadingAnchor),
            hoverVisualEffect.trailingAnchor.constraint(equalTo: hoverContainer.trailingAnchor),
            hoverVisualEffect.topAnchor.constraint(equalTo: hoverContainer.topAnchor),
            hoverVisualEffect.bottomAnchor.constraint(equalTo: hoverContainer.bottomAnchor),

            tintView.leadingAnchor.constraint(equalTo: hoverContainer.leadingAnchor),
            tintView.trailingAnchor.constraint(equalTo: hoverContainer.trailingAnchor),
            tintView.topAnchor.constraint(equalTo: hoverContainer.topAnchor),
            tintView.bottomAnchor.constraint(equalTo: hoverContainer.bottomAnchor),
        ])
        updateTintColors()
    }

    required init?(coder: NSCoder) { fatalError() }

    override var mouseDownCanMoveWindow: Bool { true }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        tintLayer.frame = tintView.bounds
        CATransaction.commit()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateTintColors()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        ))
    }

    override func mouseEntered(with event: NSEvent) { setHoverVisible(true) }
    override func mouseExited(with event: NSEvent) { setHoverVisible(false) }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            let action = UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") ?? "Maximize"
            if action == "Minimize" {
                window?.miniaturize(nil)
            } else if action != "None" {
                window?.zoom(nil)
            }
            return
        }
        setHoverVisible(true)
        window?.performDrag(with: event)
        refreshHoverState()
    }

    private func refreshHoverState() {
        guard let window else { setHoverVisible(false); return }
        let mouseWindow = window.convertPoint(fromScreen: NSEvent.mouseLocation)
        setHoverVisible(bounds.contains(convert(mouseWindow, from: nil)))
    }

    private func setHoverVisible(_ visible: Bool) {
        guard isHovering != visible else { return }
        isHovering = visible
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = visible ? 0.16 : 0.24
            hoverContainer.animator().alphaValue = visible ? 1.0 : 0.0
        }
    }

    private func updateTintColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let top = (isDark ? NSColor(white: 0.14, alpha: 0.34) : NSColor(white: 1.0, alpha: 0.36)).cgColor
            let mid = (isDark ? NSColor(white: 0.14, alpha: 0.18) : NSColor(white: 1.0, alpha: 0.18)).cgColor
            tintLayer.colors = [top, mid, NSColor.clear.cgColor]
            tintLayer.locations = [0.0, 0.72, 1.0]
        }
    }

    private static func makeFeatheredMask(height: CGFloat) -> NSImage {
        let size = NSSize(width: 8, height: height)
        let image = NSImage(size: size, flipped: true) { rect in
            let gradient = NSGradient(
                colorsAndLocations:
                    (NSColor.black, 0.0),
                    (NSColor.black, 0.72),
                    (NSColor.black.withAlphaComponent(0.0), 1.0)
            )
            gradient?.draw(from: NSPoint(x: 0, y: 0), to: NSPoint(x: 0, y: rect.height), options: [])
            return true
        }
        image.capInsets = NSEdgeInsets(top: 0, left: 2, bottom: 0, right: 2)
        image.resizingMode = .stretch
        return image
    }
}

/// Native macOS 26+ Liquid Glass surface with a crisp NSVisualEffectView fallback for macOS 13–15.
final class GlassSurfaceView: NSView {
    enum SurfaceStyle {
        case regular
        case clear
    }

    let contentContainer = DraggableContentView()
    private let radius: CGFloat
    private let interactive: Bool
    private let surfaceStyle: SurfaceStyle
    private let fallbackMaterial: NSVisualEffectView.Material
    private var fallbackVisualEffect: NSVisualEffectView?

    init(
        cornerRadius: CGFloat,
        style: SurfaceStyle = .regular,
        interactive: Bool = false,
        allowsWindowDrag: Bool = false,
        fallbackMaterial: NSVisualEffectView.Material = .hudWindow
    ) {
        self.radius = cornerRadius
        self.surfaceStyle = style
        self.interactive = interactive
        self.fallbackMaterial = fallbackMaterial
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        contentContainer.translatesAutoresizingMaskIntoConstraints = false
        contentContainer.allowsWindowDrag = allowsWindowDrag
        setupSurface()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func setupSurface() {
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView()
            glass.translatesAutoresizingMaskIntoConstraints = false
            glass.cornerRadius = radius
            glass.style = (surfaceStyle == .clear) ? .clear : .regular
            if #available(macOS 27.0, *) {
                glass.effectIsInteractive = interactive
            }
            glass.contentView = contentContainer
            addSubview(glass)
            NSLayoutConstraint.activate([
                glass.leadingAnchor.constraint(equalTo: leadingAnchor),
                glass.trailingAnchor.constraint(equalTo: trailingAnchor),
                glass.topAnchor.constraint(equalTo: topAnchor),
                glass.bottomAnchor.constraint(equalTo: bottomAnchor),
            ])
        } else {
            wantsLayer = true
            layer?.cornerRadius = radius
            layer?.cornerCurve = .continuous
            shadow = Self.fallbackShadow()

            let effect = NSVisualEffectView()
            effect.translatesAutoresizingMaskIntoConstraints = false
            effect.material = fallbackMaterial
            effect.blendingMode = .withinWindow
            effect.state = .active
            effect.wantsLayer = true
            effect.layer?.cornerRadius = radius
            effect.layer?.cornerCurve = .continuous
            effect.layer?.masksToBounds = true
            effect.layer?.borderWidth = 0.75
            fallbackVisualEffect = effect

            addSubview(effect)
            effect.addSubview(contentContainer)
            NSLayoutConstraint.activate([
                effect.leadingAnchor.constraint(equalTo: leadingAnchor),
                effect.trailingAnchor.constraint(equalTo: trailingAnchor),
                effect.topAnchor.constraint(equalTo: topAnchor),
                effect.bottomAnchor.constraint(equalTo: bottomAnchor),
                contentContainer.leadingAnchor.constraint(equalTo: effect.leadingAnchor),
                contentContainer.trailingAnchor.constraint(equalTo: effect.trailingAnchor),
                contentContainer.topAnchor.constraint(equalTo: effect.topAnchor),
                contentContainer.bottomAnchor.constraint(equalTo: effect.bottomAnchor),
            ])
            updateFallbackBorder()
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateFallbackBorder()
    }

    private func updateFallbackBorder() {
        guard let effect = fallbackVisualEffect else { return }
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            effect.layer?.borderColor = (isDark ? NSColor.white.withAlphaComponent(0.18) : NSColor.white.withAlphaComponent(0.72)).cgColor
        }
    }

    private static func fallbackShadow() -> NSShadow {
        let s = NSShadow()
        s.shadowBlurRadius = 18
        s.shadowOffset = NSSize(width: 0, height: -4)
        s.shadowColor = NSColor.black.withAlphaComponent(0.16)
        return s
    }
}

/// Groups nearby floating glass controls into a single NSGlassEffectContainerView batch on macOS 26+.
final class GlassClusterView: NSView {
    let contentContainer = PassThroughView()

    init(spacing: CGFloat = 10) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        contentContainer.translatesAutoresizingMaskIntoConstraints = false
        if #available(macOS 26.0, *) {
            let container = NSGlassEffectContainerView()
            container.translatesAutoresizingMaskIntoConstraints = false
            container.spacing = spacing
            container.contentView = contentContainer
            addSubview(container)
            NSLayoutConstraint.activate([
                container.leadingAnchor.constraint(equalTo: leadingAnchor),
                container.trailingAnchor.constraint(equalTo: trailingAnchor),
                container.topAnchor.constraint(equalTo: topAnchor),
                container.bottomAnchor.constraint(equalTo: bottomAnchor),
            ])
        } else {
            addSubview(contentContainer)
            NSLayoutConstraint.activate([
                contentContainer.leadingAnchor.constraint(equalTo: leadingAnchor),
                contentContainer.trailingAnchor.constraint(equalTo: trailingAnchor),
                contentContainer.topAnchor.constraint(equalTo: topAnchor),
                contentContainer.bottomAnchor.constraint(equalTo: bottomAnchor),
            ])
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        if hit === self || hit === contentContainer { return nil }
        if #available(macOS 26.0, *), hit is NSGlassEffectContainerView { return nil }
        return hit
    }
}

/// Subtle translucent inset well designed to sit cleanly inside Liquid Glass without opaque clutter.
final class TranslucentWellView: NSView {
    private let tintAlphaLight: CGFloat
    private let tintAlphaDark: CGFloat
    var isFocused: Bool = false { didSet { updateColors() } }

    init(cornerRadius: CGFloat, lightAlpha: CGFloat = 0.06, darkAlpha: CGFloat = 0.11) {
        self.tintAlphaLight = lightAlpha
        self.tintAlphaDark = darkAlpha
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = cornerRadius
        layer?.cornerCurve = .continuous
        updateColors()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    private func updateColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let base = isDark
                ? NSColor.white.withAlphaComponent(isFocused ? tintAlphaDark + 0.05 : tintAlphaDark)
                : NSColor.black.withAlphaComponent(isFocused ? tintAlphaLight + 0.025 : tintAlphaLight)
            layer?.backgroundColor = base.cgColor
            if isFocused {
                layer?.borderWidth = 1.5
                layer?.borderColor = NSColor.controlAccentColor.withAlphaComponent(0.6).cgColor
            } else {
                layer?.borderWidth = 0.5
                layer?.borderColor = (isDark ? NSColor.white.withAlphaComponent(0.1) : NSColor.black.withAlphaComponent(0.06)).cgColor
            }
        }
    }
}

/// Subtle hairline divider compatible with Liquid Glass surfaces.
final class HairlineView: NSView {
    init(horizontal: Bool = true) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        if horizontal {
            heightAnchor.constraint(equalToConstant: 0.5).isActive = true
        } else {
            widthAnchor.constraint(equalToConstant: 0.5).isActive = true
        }
        updateColor()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColor()
    }

    private func updateColor() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            layer?.backgroundColor = (isDark ? NSColor.white.withAlphaComponent(0.14) : NSColor.black.withAlphaComponent(0.09)).cgColor
        }
    }
}

/// Compact quick-jump favorite capsule pill displayed permanently inside the inspector panel.
final class FavoriteChipButton: NSView {
    var onClick: (() -> Void)?
    var isEnabled: Bool = true {
        didSet {
            alphaValue = isEnabled ? 1.0 : 0.45
            if !isEnabled {
                isHovered = false
                isPressed = false
            }
        }
    }
    var isActive: Bool = false { didSet { updateBackground() } }
    private var isHovered = false { didSet { updateBackground() } }
    private var isPressed = false { didSet { updateBackground() } }
    private let labelField: NSTextField

    init(title: String, active: Bool) {
        self.isActive = active
        self.labelField = NSTextField(labelWithString: title)
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = 13
        layer?.cornerCurve = .continuous
        toolTip = title

        let starCfg = NSImage.SymbolConfiguration(pointSize: 9.5, weight: .bold)
        let starImg = NSImage(systemSymbolName: "star.fill", accessibilityDescription: nil)?.withSymbolConfiguration(starCfg)
        starImg?.isTemplate = true
        let star = NSImageView(image: starImg ?? NSImage())
        star.translatesAutoresizingMaskIntoConstraints = false
        star.contentTintColor = .systemOrange
        star.setContentHuggingPriority(.required, for: .horizontal)

        labelField.translatesAutoresizingMaskIntoConstraints = false
        labelField.font = .systemFont(ofSize: 11.5, weight: .medium)
        labelField.textColor = .labelColor
        labelField.lineBreakMode = .byTruncatingTail
        labelField.maximumNumberOfLines = 1

        addSubview(star)
        addSubview(labelField)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 26),
            star.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            star.centerYAnchor.constraint(equalTo: centerYAnchor),
            labelField.leadingAnchor.constraint(equalTo: star.trailingAnchor, constant: 4),
            labelField.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -9),
            labelField.centerYAnchor.constraint(equalTo: centerYAnchor),
            labelField.widthAnchor.constraint(lessThanOrEqualToConstant: 96),
        ])
        updateBackground()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        ))
    }

    override func mouseEntered(with event: NSEvent) { if isEnabled { isHovered = true } }
    override func mouseExited(with event: NSEvent) { isHovered = false; isPressed = false }
    override func mouseDown(with event: NSEvent) { if isEnabled { isPressed = true } }
    override func mouseUp(with event: NSEvent) {
        let wasPressed = isPressed
        isPressed = false
        guard isEnabled, wasPressed else { return }
        if bounds.contains(convert(event.locationInWindow, from: nil)) {
            onClick?()
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateBackground()
    }

    private func updateBackground() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            if isActive {
                layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(isPressed ? 0.26 : 0.17).cgColor
                layer?.borderWidth = 1.0
                layer?.borderColor = NSColor.controlAccentColor.withAlphaComponent(0.55).cgColor
            } else {
                let alpha: CGFloat = isPressed ? (isDark ? 0.22 : 0.14) : (isHovered ? (isDark ? 0.16 : 0.10) : (isDark ? 0.10 : 0.06))
                layer?.backgroundColor = (isDark ? NSColor.white : NSColor.black).withAlphaComponent(alpha).cgColor
                layer?.borderWidth = 0.5
                layer?.borderColor = (isDark ? NSColor.white.withAlphaComponent(0.14) : NSColor.black.withAlphaComponent(0.08)).cgColor
            }
        }
    }
}

/// Clickable row with subtle Liquid Glass hover highlight (used in search results & location records).
final class InteractiveRowButton: NSView {
    var onClick: (() -> Void)?
    var isEnabled: Bool = true {
        didSet {
            alphaValue = isEnabled ? 1.0 : 0.45
            if !isEnabled {
                isHovered = false
                isPressed = false
            }
        }
    }
    private var isHovered = false { didSet { updateBackground() } }
    private var isPressed = false { didSet { updateBackground() } }
    private let highlightAccent: Bool

    init(cornerRadius: CGFloat = 10, highlightAccent: Bool = false) {
        self.highlightAccent = highlightAccent
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = cornerRadius
        layer?.cornerCurve = .continuous
    }

    required init?(coder: NSCoder) { fatalError() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        ))
    }

    override func mouseEntered(with event: NSEvent) { if isEnabled { isHovered = true } }
    override func mouseExited(with event: NSEvent) { isHovered = false; isPressed = false }
    override func mouseDown(with event: NSEvent) { if isEnabled { isPressed = true } }
    override func mouseUp(with event: NSEvent) {
        let wasPressed = isPressed
        isPressed = false
        guard isEnabled, wasPressed else { return }
        if bounds.contains(convert(event.locationInWindow, from: nil)) {
            onClick?()
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateBackground()
    }

    private func updateBackground() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            if isPressed {
                layer?.backgroundColor = (highlightAccent
                    ? NSColor.controlAccentColor.withAlphaComponent(0.24)
                    : NSColor.labelColor.withAlphaComponent(0.13)).cgColor
            } else if isHovered {
                layer?.backgroundColor = (highlightAccent
                    ? NSColor.controlAccentColor.withAlphaComponent(0.14)
                    : NSColor.labelColor.withAlphaComponent(0.08)).cgColor
            } else {
                layer?.backgroundColor = NSColor.clear.cgColor
            }
        }
    }
}

/// Icon button with hover highlight for floating glass map controls and inspector icons.
final class GlassIconButton: NSButton {
    private var hovered = false { didSet { updateBackground() } }
    override var isEnabled: Bool {
        didSet {
            if !isEnabled { hovered = false }
            updateBackground()
        }
    }

    init(
        symbol: String,
        pointSize: CGFloat,
        weight: NSFont.Weight = .medium,
        tint: NSColor? = nil,
        tooltip: String,
        accessibilityLabel: String,
        hoverRadius: CGFloat = 8,
        target: AnyObject?,
        action: Selector?
    ) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        isBordered = false
        bezelStyle = .regularSquare
        imagePosition = .imageOnly
        setButtonType(.momentaryChange)
        let cfg = NSImage.SymbolConfiguration(pointSize: pointSize, weight: weight)
        let img = NSImage(systemSymbolName: symbol, accessibilityDescription: accessibilityLabel)?.withSymbolConfiguration(cfg)
        img?.isTemplate = true
        image = img
        if let tint { contentTintColor = tint }
        toolTip = tooltip
        setAccessibilityLabel(accessibilityLabel)
        self.target = target
        self.action = action
        wantsLayer = true
        layer?.cornerRadius = hoverRadius
        layer?.cornerCurve = .continuous
    }

    required init?(coder: NSCoder) { fatalError() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        ))
    }

    override func mouseEntered(with event: NSEvent) { if isEnabled { hovered = true } }
    override func mouseExited(with event: NSEvent) { hovered = false }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateBackground()
    }

    private func updateBackground() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = (hovered && isEnabled)
                ? NSColor.labelColor.withAlphaComponent(0.09).cgColor
                : NSColor.clear.cgColor
        }
    }
}

/// Apple Maps-style circular compass dial that rotates live with MKMapView.camera.heading.
final class CompassDialButton: NSControl {
    var headingDegrees: Double = 0 {
        didSet {
            guard headingDegrees.isFinite else {
                headingDegrees = 0
                return
            }
            if abs(oldValue - headingDegrees) > 0.25 {
                needsDisplay = true
            }
        }
    }
    override var isEnabled: Bool {
        didSet {
            if !isEnabled {
                hovered = false
                pressed = false
            }
            needsDisplay = true
        }
    }
    private var hovered = false { didSet { needsDisplay = true } }
    private var pressed = false { didSet { needsDisplay = true } }

    init(tooltip: String, target: AnyObject?, action: Selector?) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        self.target = target
        self.action = action
        toolTip = tooltip
        setAccessibilityRole(.button)
        setAccessibilityLabel("指南针，点击恢复正北")
    }

    required init?(coder: NSCoder) { fatalError() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        ))
    }

    override func mouseEntered(with event: NSEvent) { if isEnabled { hovered = true } }
    override func mouseExited(with event: NSEvent) { hovered = false; pressed = false }
    override func mouseDown(with event: NSEvent) { if isEnabled { pressed = true } }
    override func mouseUp(with event: NSEvent) {
        let wasPressed = pressed
        pressed = false
        guard isEnabled, wasPressed else { return }
        if bounds.contains(convert(event.locationInWindow, from: nil)), let action {
            sendAction(action, to: target)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let center = CGPoint(x: bounds.midX, y: bounds.midY)

        if hovered || pressed {
            ctx.saveGState()
            let overlay = NSColor.labelColor.withAlphaComponent(pressed ? 0.14 : 0.08)
            ctx.setFillColor(overlay.cgColor)
            ctx.fillEllipse(in: bounds.insetBy(dx: 1, dy: 1))
            ctx.restoreGState()
        }

        // Rotate the compass ring & red north marker opposite the map heading
        let safeHeading = headingDegrees.isFinite ? headingDegrees : 0
        let rotationRad = CGFloat(safeHeading * Double.pi / 180.0)
        ctx.saveGState()
        ctx.translateBy(x: center.x, y: center.y)
        ctx.rotate(by: rotationRad)

        let outerR: CGFloat = min(bounds.width, bounds.height) * 0.5 - 3.2
        for i in 1..<16 {
            let angle = CGFloat.pi / 2 - CGFloat(i) * (2 * .pi / 16)
            let isCardinal = (i % 4 == 0)
            let innerR = outerR - (isCardinal ? 3.2 : 2.1)
            ctx.setStrokeColor((isCardinal ? NSColor.secondaryLabelColor : NSColor.tertiaryLabelColor).cgColor)
            ctx.setLineWidth(isCardinal ? 1.25 : 0.9)
            ctx.setLineCap(.round)
            ctx.move(to: CGPoint(x: cos(angle) * innerR, y: sin(angle) * innerR))
            ctx.addLine(to: CGPoint(x: cos(angle) * outerR, y: sin(angle) * outerR))
            ctx.strokePath()
        }

        // Red north pointer at 12 o'clock on the dial
        let tri = CGMutablePath()
        tri.move(to: CGPoint(x: 0, y: outerR + 0.6))
        tri.addLine(to: CGPoint(x: -2.6, y: outerR - 3.8))
        tri.addLine(to: CGPoint(x: 2.6, y: outerR - 3.8))
        tri.closeSubpath()
        ctx.addPath(tri)
        ctx.setFillColor(NSColor.systemRed.cgColor)
        ctx.fillPath()
        ctx.restoreGState()

        // Centered "北" stays crisp and legible
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12.5, weight: .semibold),
            .foregroundColor: isEnabled ? NSColor.labelColor : NSColor.tertiaryLabelColor,
        ]
        let text = NSAttributedString(string: "北", attributes: attrs)
        let size = text.size()
        text.draw(at: CGPoint(x: center.x - size.width / 2, y: center.y - size.height / 2 - 0.5))
    }
}

/// Refined translucent pill action button tailored to sit cleanly inside Liquid Glass panels
/// (matches Apple Maps macOS Tahoe sidebar pills without heavy blue-on-glass clutter).
final class GlassPillButton: NSControl {
    enum Style {
        case primaryAccent
        case primarySuccess
        case secondary
        case subtle
    }

    var pillStyle: Style {
        didSet { updateAppearance() }
    }
    var title: String {
        didSet {
            titleField.stringValue = title
            setAccessibilityLabel(title)
        }
    }
    override var isEnabled: Bool {
        didSet {
            alphaValue = isEnabled ? 1.0 : 0.42
            updateAppearance()
        }
    }

    private var hovered = false { didSet { updateAppearance() } }
    private var pressed = false { didSet { updateAppearance() } }
    private let contentStack = NSStackView()
    private let iconView = NSImageView()
    private let titleField: NSTextField
    private let pillHeight: CGFloat

    init(
        title: String,
        symbol: String? = nil,
        style: Style,
        height: CGFloat = 34,
        fontSize: CGFloat = 13,
        target: AnyObject?,
        action: Selector?
    ) {
        self.title = title
        self.pillStyle = style
        self.pillHeight = height
        self.titleField = NSTextField(labelWithString: title)
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        self.target = target
        self.action = action
        setAccessibilityRole(.button)
        setAccessibilityLabel(title)

        wantsLayer = true
        layer?.cornerRadius = height / 2
        layer?.cornerCurve = .continuous

        contentStack.translatesAutoresizingMaskIntoConstraints = false
        contentStack.orientation = .horizontal
        contentStack.alignment = .centerY
        contentStack.spacing = 6

        if let symbol {
            let cfg = NSImage.SymbolConfiguration(pointSize: fontSize - 1, weight: .semibold)
            let img = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(cfg)
            img?.isTemplate = true
            iconView.image = img
            iconView.translatesAutoresizingMaskIntoConstraints = false
            contentStack.addArrangedSubview(iconView)
        }

        titleField.translatesAutoresizingMaskIntoConstraints = false
        titleField.font = .systemFont(ofSize: fontSize, weight: .medium)
        titleField.lineBreakMode = .byTruncatingTail
        contentStack.addArrangedSubview(titleField)

        addSubview(contentStack)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: height),
            contentStack.centerXAnchor.constraint(equalTo: centerXAnchor),
            contentStack.centerYAnchor.constraint(equalTo: centerYAnchor),
            contentStack.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 12),
            contentStack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -12),
        ])
        setContentHuggingPriority(.defaultLow, for: .horizontal)
        updateAppearance()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        ))
    }

    override func mouseEntered(with event: NSEvent) { if isEnabled { hovered = true } }
    override func mouseExited(with event: NSEvent) { hovered = false; pressed = false }
    override func mouseDown(with event: NSEvent) { if isEnabled { pressed = true } }
    override func mouseUp(with event: NSEvent) {
        let wasPressed = pressed
        pressed = false
        guard isEnabled, wasPressed else { return }
        if bounds.contains(convert(event.locationInWindow, from: nil)), let action {
            sendAction(action, to: target)
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateAppearance()
    }

    private func updateAppearance() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            switch pillStyle {
            case .primaryAccent:
                let base = NSColor.controlAccentColor
                let bg = pressed
                    ? base.blended(withFraction: 0.22, of: .black) ?? base
                    : (hovered ? base.blended(withFraction: 0.12, of: .white) ?? base : base)
                layer?.backgroundColor = bg.withAlphaComponent(0.92).cgColor
                layer?.borderWidth = 0.5
                layer?.borderColor = NSColor.white.withAlphaComponent(isDark ? 0.26 : 0.35).cgColor
                titleField.textColor = .white
                iconView.contentTintColor = .white

            case .primarySuccess:
                let base = NSColor.systemGreen
                let bg = pressed
                    ? base.blended(withFraction: 0.22, of: .black) ?? base
                    : (hovered ? base.blended(withFraction: 0.12, of: .white) ?? base : base)
                layer?.backgroundColor = bg.withAlphaComponent(0.90).cgColor
                layer?.borderWidth = 0.5
                layer?.borderColor = NSColor.white.withAlphaComponent(isDark ? 0.26 : 0.35).cgColor
                titleField.textColor = .white
                iconView.contentTintColor = .white

            case .secondary:
                let alpha: CGFloat = pressed
                    ? (isDark ? 0.24 : 0.15)
                    : (hovered ? (isDark ? 0.19 : 0.11) : (isDark ? 0.13 : 0.075))
                layer?.backgroundColor = (isDark ? NSColor.white : NSColor.black).withAlphaComponent(alpha).cgColor
                layer?.borderWidth = 0.5
                layer?.borderColor = (isDark ? NSColor.white.withAlphaComponent(0.18) : NSColor.black.withAlphaComponent(0.09)).cgColor
                titleField.textColor = .labelColor
                iconView.contentTintColor = .labelColor

            case .subtle:
                let alpha: CGFloat = pressed
                    ? (isDark ? 0.20 : 0.12)
                    : (hovered ? (isDark ? 0.14 : 0.085) : (isDark ? 0.08 : 0.045))
                layer?.backgroundColor = (isDark ? NSColor.white : NSColor.black).withAlphaComponent(alpha).cgColor
                layer?.borderWidth = 0.5
                layer?.borderColor = (isDark ? NSColor.white.withAlphaComponent(0.12) : NSColor.black.withAlphaComponent(0.07)).cgColor
                let fg: NSColor = hovered ? .labelColor : .secondaryLabelColor
                titleField.textColor = fg
                iconView.contentTintColor = fg
            }
        }
    }
}

/// Primary/Secondary/Restart pill button factory for inside Liquid Glass cards.
enum GlassButtonFactory {
    static func makeActionButton(title: String, primary: Bool, target: AnyObject?, action: Selector?) -> GlassPillButton {
        GlassPillButton(
            title: title,
            style: primary ? .primaryAccent : .secondary,
            height: 34,
            fontSize: 13,
            target: target,
            action: action
        )
    }

    static func makeRestartButton(target: AnyObject?, action: Selector?) -> GlassPillButton {
        GlassPillButton(
            title: "重启 Mac",
            symbol: "arrow.clockwise",
            style: .subtle,
            height: 32,
            fontSize: 12.5,
            target: target,
            action: action
        )
    }

    static func styleRestartButton(_ button: GlassPillButton, applyButton: GlassPillButton, emphasized: Bool) {
        button.title = emphasized ? "立即重启 Mac" : "重启 Mac"
        button.pillStyle = emphasized ? .primarySuccess : .subtle
        applyButton.pillStyle = emphasized ? .secondary : .primaryAccent
    }
}

// MARK: - Native MapKit Annotations (Active Red Teardrop + Saved/Favorite Map Pins)

final class ActiveLocationAnnotation: NSObject, MKAnnotation {
    @objc dynamic var coordinate: CLLocationCoordinate2D
    var title: String?

    init(coordinate: CLLocationCoordinate2D, title: String) {
        self.coordinate = coordinate
        self.title = title
        super.init()
    }
}

final class SavedPlaceAnnotation: NSObject, MKAnnotation {
    let placeID: String
    @objc dynamic var coordinate: CLLocationCoordinate2D
    var title: String?
    var isFavorite: Bool
    var overlapsActivePin: Bool

    init(place: SavedPlace, displayCoordinate: CLLocationCoordinate2D, overlapsActivePin: Bool) {
        self.placeID = place.id
        self.coordinate = displayCoordinate
        self.title = place.name
        self.isFavorite = place.isFavorite
        self.overlapsActivePin = overlapsActivePin
        super.init()
    }
}

/// Root container view that forwards system Light/Dark appearance changes to its owner.
final class AppearanceObservingView: NSView {
    var onAppearanceChange: (() -> Void)?

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        onAppearanceChange?()
    }
}

/// Floating Liquid Glass map-provider switcher capsule button (top-right, Apple Maps style).
final class GlassProviderPickerButton: NSControl {
    var onClick: (() -> Void)?
    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let chevronView = NSImageView()
    private var hovered = false { didSet { updateBackground() } }
    private var pressed = false { didSet { updateBackground() } }

    override var isEnabled: Bool {
        didSet {
            alphaValue = isEnabled ? 1.0 : 0.48
            if !isEnabled {
                hovered = false
                pressed = false
            }
            updateBackground()
        }
    }

    init(title: String, symbol: String) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = 19
        layer?.cornerCurve = .continuous
        setAccessibilityRole(.popUpButton)

        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.contentTintColor = .labelColor
        iconView.setContentHuggingPriority(.required, for: .horizontal)

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = .systemFont(ofSize: 12, weight: .medium)
        titleLabel.textColor = .labelColor
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.maximumNumberOfLines = 1

        let chevCfg = NSImage.SymbolConfiguration(pointSize: 9.5, weight: .semibold)
        let chevImg = NSImage(systemSymbolName: "chevron.up.chevron.down", accessibilityDescription: nil)?.withSymbolConfiguration(chevCfg)
        chevImg?.isTemplate = true
        chevronView.translatesAutoresizingMaskIntoConstraints = false
        chevronView.image = chevImg
        chevronView.contentTintColor = .secondaryLabelColor
        chevronView.setContentHuggingPriority(.required, for: .horizontal)

        addSubview(iconView)
        addSubview(titleLabel)
        addSubview(chevronView)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 38),
            iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            titleLabel.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 6),
            titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            titleLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 120),
            chevronView.leadingAnchor.constraint(equalTo: titleLabel.trailingAnchor, constant: 6),
            chevronView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -11),
            chevronView.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        update(title: title, symbol: symbol)
    }

    required init?(coder: NSCoder) { fatalError() }

    func update(title: String, symbol: String) {
        titleLabel.stringValue = title
        let cfg = NSImage.SymbolConfiguration(pointSize: 13, weight: .medium)
        let img = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(cfg)
        img?.isTemplate = true
        iconView.image = img
        toolTip = "切换地图提供商（当前：\(title)）"
        setAccessibilityLabel("切换地图提供商，当前为 \(title)")
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        ))
    }

    override func mouseEntered(with event: NSEvent) { if isEnabled { hovered = true } }
    override func mouseExited(with event: NSEvent) { hovered = false; pressed = false }
    override func mouseDown(with event: NSEvent) { if isEnabled { pressed = true } }
    override func mouseUp(with event: NSEvent) {
        let wasPressed = pressed
        pressed = false
        guard isEnabled, wasPressed else { return }
        if bounds.contains(convert(event.locationInWindow, from: nil)) {
            onClick?()
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateBackground()
    }

    private func updateBackground() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            if pressed && isEnabled {
                layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.13).cgColor
            } else if hovered && isEnabled {
                layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.08).cgColor
            } else {
                layer?.backgroundColor = NSColor.clear.cgColor
            }
        }
    }
}

/// Custom MKTileOverlay supporting {z}/{x}/{y}/{-y}/{s}, dark-mode URL variants, custom User-Agent, and load health reporting.
final class ProviderTileOverlay: MKTileOverlay {
    let spec: TileOverlaySpec
    let isDark: Bool
    private let session: URLSession
    private let userAgent: String
    private let onHealthChange: (Bool) -> Void
    private let lock = NSLock()
    private var consecutiveFailures = 0
    private var reportedUnhealthy = false
    private var isInvalidated = false
    private var activeTasks: [UUID: URLSessionDataTask] = [:]

    init(
        spec: TileOverlaySpec,
        isDark: Bool,
        session: URLSession,
        userAgent: String,
        onHealthChange: @escaping (Bool) -> Void
    ) {
        self.spec = spec
        self.isDark = isDark
        self.session = session
        self.userAgent = userAgent
        self.onHealthChange = onHealthChange
        super.init(urlTemplate: nil)
        self.tileSize = CGSize(width: 256, height: 256)
        self.minimumZ = spec.minZoom
        self.maximumZ = spec.maxZoom
        self.canReplaceMapContent = true
    }

    deinit {
        invalidate()
    }

    func invalidate() {
        lock.lock()
        isInvalidated = true
        let tasks = Array(activeTasks.values)
        activeTasks.removeAll()
        lock.unlock()
        for task in tasks {
            task.cancel()
        }
    }

    override func url(forTilePath path: MKTileOverlayPath) -> URL {
        spec.resolvedURL(x: path.x, y: path.y, z: path.z, isDark: isDark)
            ?? URL(string: "about:blank")!
    }

    override func loadTile(at path: MKTileOverlayPath, result: @escaping (Data?, Error?) -> Void) {
        lock.lock()
        let cancelledEarly = isInvalidated
        lock.unlock()
        if cancelledEarly {
            result(nil, NSError(domain: NSURLErrorDomain, code: NSURLErrorCancelled, userInfo: nil))
            return
        }

        let tileURL = url(forTilePath: path)
        guard let scheme = tileURL.scheme?.lowercased(), scheme == "https",
              let host = tileURL.host, !host.isEmpty,
              tileURL.user == nil, tileURL.password == nil else {
            recordResult(success: false)
            result(nil, NSError(domain: "ProviderTileOverlay", code: -1, userInfo: [NSLocalizedDescriptionKey: "Invalid or non-HTTPS tile URL"]))
            return
        }
        var request = URLRequest(url: tileURL, cachePolicy: .returnCacheDataElseLoad, timeoutInterval: 12)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("image/png,image/jpeg,image/webp,image/*;q=0.8", forHTTPHeaderField: "Accept")

        let token = UUID()
        let task = session.dataTask(with: request) { [weak self] data, response, error in
            if let self {
                self.lock.lock()
                self.activeTasks.removeValue(forKey: token)
                let stopped = self.isInvalidated
                self.lock.unlock()
                if stopped {
                    result(nil, NSError(domain: NSURLErrorDomain, code: NSURLErrorCancelled, userInfo: nil))
                    return
                }
            }
            if let error {
                let nsErr = error as NSError
                if nsErr.code != NSURLErrorCancelled {
                    self?.recordResult(success: false)
                }
                result(nil, error)
                return
            }
            guard let http = response as? HTTPURLResponse,
                  (200...299).contains(http.statusCode),
                  let data, !data.isEmpty else {
                let code = (response as? HTTPURLResponse)?.statusCode ?? -2
                if code != 404 {
                    self?.recordResult(success: false)
                }
                result(nil, NSError(domain: "ProviderTileOverlay", code: code, userInfo: [NSLocalizedDescriptionKey: "HTTP \(code)"]))
                return
            }
            if let mime = http.mimeType?.lowercased(), !mime.isEmpty, !mime.hasPrefix("image/") && mime != "application/octet-stream" {
                self?.recordResult(success: false)
                result(nil, NSError(domain: "ProviderTileOverlay", code: -3, userInfo: [NSLocalizedDescriptionKey: "Non-image tile response"]))
                return
            }
            self?.recordResult(success: true)
            result(data, nil)
        }

        lock.lock()
        if isInvalidated {
            lock.unlock()
            task.cancel()
            result(nil, NSError(domain: NSURLErrorDomain, code: NSURLErrorCancelled, userInfo: nil))
            return
        }
        activeTasks[token] = task
        lock.unlock()

        task.resume()
    }

    private func recordResult(success: Bool) {
        var shouldNotify: Bool?
        lock.lock()
        if isInvalidated {
            lock.unlock()
            return
        }
        if success {
            consecutiveFailures = 0
            if reportedUnhealthy {
                reportedUnhealthy = false
                shouldNotify = true
            }
        } else {
            consecutiveFailures += 1
            if consecutiveFailures >= 4 && !reportedUnhealthy {
                reportedUnhealthy = true
                shouldNotify = false
            }
        }
        lock.unlock()
        if let healthy = shouldNotify {
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.lock.lock()
                let stopped = self.isInvalidated
                self.lock.unlock()
                if !stopped {
                    self.onHealthChange(healthy)
                }
            }
        }
    }
}

final class ActivePinAnnotationView: MKAnnotationView {
    static let reuseID = "ActivePinAnnotationView"

    override init(annotation: MKAnnotation?, reuseIdentifier: String?) {
        super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
        frame = NSRect(x: 0, y: 0, width: 42, height: 48)
        centerOffset = CGPoint(x: 0, y: -21)
        canShowCallout = false
        isDraggable = true
        displayPriority = .required
        zPriority = .max
        wantsLayer = true
        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowOpacity = 0.30
        layer?.shadowRadius = 5
        layer?.shadowOffset = CGSize(width: 0, height: -2)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        // MKAnnotationView is flipped on macOS (origin at top-left, +y downward).
        // Draw crisp Apple-style red teardrop with rounded head at top and tip pointing down to (21, 45),
        // matching centerOffset = (0, -21) for the 42x48 frame.
        let cx: CGFloat = 21
        let circleY: CGFloat = 19
        let tipY: CGFloat = 45
        let r: CGFloat = 15

        let path = CGMutablePath()
        path.move(to: CGPoint(x: cx, y: tipY))
        path.addCurve(
            to: CGPoint(x: cx - r, y: circleY),
            control1: CGPoint(x: cx - 5, y: 36),
            control2: CGPoint(x: cx - r, y: 28)
        )
        // Increasing angle (.pi -> 3*.pi/2 -> 0) sweeps over the top (y = circleY - r) in flipped coordinates.
        path.addArc(center: CGPoint(x: cx, y: circleY), radius: r, startAngle: .pi, endAngle: 0, clockwise: false)
        path.addCurve(
            to: CGPoint(x: cx, y: tipY),
            control1: CGPoint(x: cx + r, y: 28),
            control2: CGPoint(x: cx + 5, y: 36)
        )
        path.closeSubpath()

        ctx.saveGState()
        if !isFlipped {
            ctx.translateBy(x: 0, y: bounds.height)
            ctx.scaleBy(x: 1, y: -1)
        }
        ctx.addPath(path)
        ctx.setFillColor(NSColor.systemRed.cgColor)
        ctx.fillPath()
        ctx.addPath(path)
        ctx.setStrokeColor(NSColor.white.cgColor)
        ctx.setLineWidth(2.4)
        ctx.setLineJoin(.round)
        ctx.strokePath()

        ctx.setFillColor(NSColor.white.cgColor)
        ctx.fillEllipse(in: CGRect(x: cx - 5.2, y: circleY - 5.2, width: 10.4, height: 10.4))
        ctx.restoreGState()
    }
}

final class SavedPinAnnotationView: MKAnnotationView {
    static let reuseID = "SavedPinAnnotationView"
    private let dotView = NSView()
    private let iconView = NSImageView()
    private let labelPill = NSVisualEffectView()
    private let labelField = NSTextField(labelWithString: "")

    override init(annotation: MKAnnotation?, reuseIdentifier: String?) {
        super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
        canShowCallout = false
        displayPriority = .defaultHigh
        wantsLayer = true

        dotView.translatesAutoresizingMaskIntoConstraints = false
        dotView.wantsLayer = true
        dotView.layer?.cornerRadius = 13
        dotView.layer?.borderWidth = 2.0
        dotView.layer?.borderColor = NSColor.white.cgColor
        dotView.layer?.shadowColor = NSColor.black.cgColor
        dotView.layer?.shadowOpacity = 0.28
        dotView.layer?.shadowRadius = 4
        dotView.layer?.shadowOffset = CGSize(width: 0, height: -2)

        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.contentTintColor = .white
        dotView.addSubview(iconView)

        labelPill.translatesAutoresizingMaskIntoConstraints = false
        labelPill.material = .hudWindow
        labelPill.blendingMode = .withinWindow
        labelPill.state = .active
        labelPill.wantsLayer = true
        labelPill.layer?.cornerRadius = 9
        labelPill.layer?.cornerCurve = .continuous
        labelPill.layer?.masksToBounds = true

        labelField.translatesAutoresizingMaskIntoConstraints = false
        labelField.font = .systemFont(ofSize: 11, weight: .semibold)
        labelField.textColor = .labelColor
        labelField.lineBreakMode = .byTruncatingTail
        labelField.alignment = .center
        labelPill.addSubview(labelField)

        addSubview(dotView)
        addSubview(labelPill)

        NSLayoutConstraint.activate([
            dotView.widthAnchor.constraint(equalToConstant: 26),
            dotView.heightAnchor.constraint(equalToConstant: 26),
            dotView.centerXAnchor.constraint(equalTo: centerXAnchor),
            dotView.topAnchor.constraint(equalTo: topAnchor, constant: 2),

            iconView.centerXAnchor.constraint(equalTo: dotView.centerXAnchor),
            iconView.centerYAnchor.constraint(equalTo: dotView.centerYAnchor),

            labelPill.topAnchor.constraint(equalTo: dotView.bottomAnchor, constant: 3),
            labelPill.centerXAnchor.constraint(equalTo: centerXAnchor),
            labelField.leadingAnchor.constraint(equalTo: labelPill.leadingAnchor, constant: 7),
            labelField.trailingAnchor.constraint(equalTo: labelPill.trailingAnchor, constant: -7),
            labelField.topAnchor.constraint(equalTo: labelPill.topAnchor, constant: 2),
            labelField.bottomAnchor.constraint(equalTo: labelPill.bottomAnchor, constant: -2),
            labelField.widthAnchor.constraint(lessThanOrEqualToConstant: 116),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    func configure(with ann: SavedPlaceAnnotation) {
        let name = ann.title ?? "已标记位置"
        labelField.stringValue = name
        toolTip = name

        dotView.isHidden = ann.overlapsActivePin
        dotView.layer?.backgroundColor = (ann.isFavorite ? NSColor.systemOrange : NSColor.systemBlue).cgColor
        let sym = ann.isFavorite ? "star.fill" : "mappin"
        let cfg = NSImage.SymbolConfiguration(pointSize: 11.5, weight: .bold)
        let img = NSImage(systemSymbolName: sym, accessibilityDescription: nil)?.withSymbolConfiguration(cfg)
        img?.isTemplate = true
        iconView.image = img
        zPriority = ann.isFavorite ? .defaultSelected : .defaultUnselected

        let textW = min(ceil(labelField.attributedStringValue.size().width) + 18, 134)
        let totalW = max(36, textW)
        let totalH: CGFloat = 52
        frame = NSRect(x: 0, y: 0, width: totalW, height: totalH)
        // Pin dot center sits at (totalW/2, 15) in flipped coordinates (11pt above midY=26); centerOffset y=+11 aligns it on coordinate.
        centerOffset = CGPoint(x: 0, y: 11)
        layoutSubtreeIfNeeded()
    }
}

/// Modal sheet window that dismisses cleanly when the user presses Escape.
final class ClosableSheetWindow: NSWindow {
    var onCancel: (() -> Void)?

    override func cancelOperation(_ sender: Any?) {
        onCancel?()
    }
}
