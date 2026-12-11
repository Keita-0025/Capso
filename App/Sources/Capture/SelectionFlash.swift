// App/Sources/Capture/SelectionFlash.swift
import AppKit
import QuartzCore
import SharedKit

/// Prism Blade light that marks a capture on its way: two opposing razor-sharp
/// light blades race from opposite corners to meet, triggering a crisp optical
/// shutter flash and edge bloom, plus a themed comet tail behind the card as it
/// flies to the corner. Shown only once the image is taken and comes down before
/// the next capture, so it never lands in one.
@MainActor
enum SelectionFlash {
    /// Windows still animating; each removes itself when done.
    private static var live: [NSWindow] = []

    /// Duration of the dual opposing Prism Blades racing to meet.
    private static let bladeDuration: CFTimeInterval = 0.24
    /// Duration of the crisp optical shutter flash & edge fade.
    private static let fadeDuration: CFTimeInterval = 0.24
    /// Room around the light for its glow.
    private static let margin: CGFloat = 24

    /// Takes any light still showing off the screen at once, before the
    /// next capture.
    static func dismissAll() {
        guard !live.isEmpty else { return }
        for window in live { remove(window) }
        live.removeAll()
        CATransaction.flush()
    }

    /// Runs the Prism Blade light once around `rect` (screen coordinates),
    /// then flashes the edge and fades it, starting `delay` seconds from now.
    /// Timing is set on the layers up front, so a busy main thread cannot
    /// make the light late.
    static func show(
        around rect: CGRect,
        cornerRadius: CGFloat = 0,
        delay: CFTimeInterval = 0,
        theme: CaptureGlowTheme? = nil
    ) {
        guard let (window, root, local) = makeWindow(around: rect) else { return }
        let total = animate(
            around: local,
            cornerRadius: cornerRadius,
            in: root,
            scale: window.backingScaleFactor,
            delay: delay,
            theme: theme
        )
        finish(window, after: delay + total)
    }

    /// Takes one light off the screen now, as when its card goes early.
    static func cancel(_ window: NSWindow?) {
        guard let window, live.contains(where: { $0 === window }) else { return }
        remove(window)
        live.removeAll { $0 === window }
    }

    /// A comet tail from `start` to `end` (screen coordinates) that keeps
    /// pace with a card flying the same way over `duration` with `timing`.
    /// It sits just under `card`, so the card hides the head and the tail
    /// streams out behind it, shrinking into the card as it lands.
    @discardableResult
    static func trail(
        from start: CGPoint,
        to end: CGPoint,
        duration: CFTimeInterval,
        timing: CAMediaTimingFunction,
        under card: NSWindow,
        theme: CaptureGlowTheme? = nil
    ) -> NSWindow? {
        guard hypot(end.x - start.x, end.y - start.y) > 20 else { return nil }
        let bounds = CGRect(
            x: min(start.x, end.x), y: min(start.y, end.y),
            width: abs(end.x - start.x), height: abs(end.y - start.y)
        )
        guard let (window, root, local) = makeWindow(around: bounds, level: card.level) else { return nil }
        window.order(.below, relativeTo: card.windowNumber)
        let startLocal = CGPoint(x: start.x - bounds.minX + local.minX, y: start.y - bounds.minY + local.minY)
        let endLocal = CGPoint(x: end.x - bounds.minX + local.minX, y: end.y - bounds.minY + local.minY)
        let path = CGMutablePath()
        path.move(to: startLocal)
        path.addLine(to: endLocal)

        let palette = theme.map(CaptureGlowPalette.init(theme:)) ?? .currentScreenshot
        let strands: [(width: CGFloat, lag: CFTimeInterval)] = [(7.5, 0.07), (4.0, 0.12), (1.8, 0.18)]
        let scale = window.backingScaleFactor
        let begin = CACurrentMediaTime()

        let shade = strokeLayer(path, scale: scale, width: 9.5)
        styleShade(shade, palette: palette)
        root.addSublayer(shade)
        shade.add(comet(begin: begin, duration: duration, lag: strands[1].lag, timing: timing), forKey: "comet")

        if palette.isRainbow {
            for strand in strands {
                let mask = strokeLayer(path, scale: scale, width: strand.width)
                mask.strokeColor = NSColor.black.cgColor
                let grad = makeLinearSpectrumLayer(
                    bounds: root.bounds,
                    from: startLocal,
                    to: endLocal,
                    colors: palette.ringCGColors,
                    scale: scale
                )
                grad.mask = mask
                root.addSublayer(grad)
                mask.add(comet(begin: begin, duration: duration, lag: strand.lag, timing: timing), forKey: "comet")
            }
        } else {
            for (index, strand) in strands.enumerated() {
                let light = strokeLayer(path, scale: scale, width: strand.width)
                if index == 0 {
                    styleAura(light, palette: palette, radius: 7)
                } else {
                    styleCore(light, palette: palette, radius: 5)
                }
                root.addSublayer(light)
                light.add(comet(begin: begin, duration: duration, lag: strand.lag, timing: timing), forKey: "comet")
            }
        }

        finish(window, after: duration + (strands.map(\.lag).max() ?? 0))
        return window
    }

    /// Adds the dual Prism Blade streaks and optical shutter flash around `rect`
    /// (in `root`'s space) and returns how long they take after `delay`.
    @discardableResult
    static func animate(
        around rect: CGRect,
        cornerRadius: CGFloat = 0,
        in root: CALayer,
        scale: CGFloat,
        delay: CFTimeInterval = 0,
        theme: CaptureGlowTheme? = nil
    ) -> CFTimeInterval {
        let palette = theme.map(CaptureGlowPalette.init(theme:)) ?? .currentScreenshot
        let primaryEdge = edgePath(rect, cornerRadius: cornerRadius)
        let oppositeEdge = oppositeEdgePath(rect, cornerRadius: cornerRadius)
        let start = CACurrentMediaTime() + delay
        var addedLayers: [CALayer] = []

        // 1. Dual opposing Prism Blades racing clockwise from top-left and bottom-right.
        for path in [primaryEdge, oppositeEdge] {
            let shade = strokeLayer(path, scale: scale, width: 3.4)
            styleShade(shade, palette: palette)
            root.addSublayer(shade)
            shade.add(bladeRun(start: start), forKey: "blade")
            addedLayers.append(shade)

            if palette.isRainbow {
                let auraMask = strokeLayer(path, scale: scale, width: 3.4)
                auraMask.strokeColor = NSColor.black.cgColor
                let auraLayer = makeConicSpectrumLayer(around: rect, in: root.bounds, colors: palette.ringCGColors, scale: scale)
                auraLayer.opacity = 0.85
                auraLayer.shadowColor = palette.glowNSColor.cgColor
                auraLayer.shadowOpacity = 0.8
                auraLayer.shadowRadius = 10
                auraLayer.shadowOffset = .zero
                auraLayer.mask = auraMask
                root.addSublayer(auraLayer)
                auraMask.add(bladeRun(start: start), forKey: "blade")
                addedLayers.append(auraLayer)

                let core = strokeLayer(path, scale: scale, width: 1.5)
                core.strokeColor = NSColor.white.withAlphaComponent(0.95).cgColor
                core.shadowColor = NSColor.white.cgColor
                core.shadowOpacity = 0.9
                core.shadowRadius = 4
                root.addSublayer(core)
                core.add(bladeRun(start: start), forKey: "blade")
                addedLayers.append(core)
            } else {
                let aura = strokeLayer(path, scale: scale, width: 3.2)
                styleAura(aura, palette: palette, radius: 11)
                root.addSublayer(aura)
                aura.add(bladeRun(start: start), forKey: "blade")
                addedLayers.append(aura)

                let core = strokeLayer(path, scale: scale, width: 1.6)
                styleCore(core, palette: palette, radius: 5)
                root.addSublayer(core)
                core.add(bladeRun(start: start), forKey: "blade")
                addedLayers.append(core)
            }
        }

        // 2. Crisp optical shutter flash & edge bloom as the two blades meet.
        let flashBegin = start + bladeDuration * 0.62

        let surfaceFlash = CAShapeLayer()
        surfaceFlash.path = primaryEdge
        surfaceFlash.fillColor = (palette.isDarkCore ? palette.glowNSColor : palette.coreNSColor)
            .withAlphaComponent(0.14).cgColor
        surfaceFlash.strokeColor = nil
        surfaceFlash.opacity = 0
        surfaceFlash.contentsScale = scale
        root.addSublayer(surfaceFlash)
        surfaceFlash.add(flashFadeAnimation(begin: flashBegin, peak: 1), forKey: "surfaceFlash")
        addedLayers.append(surfaceFlash)

        let flashEdges = flashEdgeLayers(
            primaryEdge,
            rect: rect,
            containerBounds: root.bounds,
            scale: scale,
            palette: palette
        )
        let edgeFade = flashFadeAnimation(begin: flashBegin, peak: 1)
        for layer in flashEdges {
            root.addSublayer(layer)
            layer.add(edgeFade, forKey: "edgeFade")
            addedLayers.append(layer)
        }

        let total = bladeDuration * 0.62 + fadeDuration
        DispatchQueue.main.asyncAfter(deadline: .now() + delay + total + 0.02) {
            for layer in addedLayers { layer.removeFromSuperlayer() }
        }
        return total
    }

    // MARK: - Windows

    /// A clear, click-through window over `rect` (screen coordinates) with
    /// room for the glow, and `rect` in its root layer's space.
    private static func makeWindow(
        around rect: CGRect,
        level: NSWindow.Level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
    ) -> (NSWindow, CALayer, CGRect)? {
        guard rect.width >= 4 || rect.height >= 4,
              NSScreen.screens.contains(where: { $0.frame.intersects(rect.insetBy(dx: -1, dy: -1)) }) else { return nil }
        let frame = rect.insetBy(dx: -margin, dy: -margin)
        let window = NSPanel(
            contentRect: frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.sharingType = .none
        window.level = level
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        window.isReleasedWhenClosed = false
        // Off the screen at once when hidden, with no fade that a capture could catch.
        window.animationBehavior = .none

        let view = NSView(frame: CGRect(origin: .zero, size: frame.size))
        view.wantsLayer = true
        window.contentView = view
        guard let root = view.layer else { return nil }

        live.append(window)
        window.orderFrontRegardless()
        return (window, root, CGRect(x: margin, y: margin, width: rect.width, height: rect.height))
    }

    private static func finish(_ window: NSWindow, after seconds: CFTimeInterval) {
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds + 0.05) {
            remove(window)
            live.removeAll { $0 === window }
        }
    }

    private static func remove(_ window: NSWindow) {
        window.parent?.removeChildWindow(window)
        window.orderOut(nil)
    }

    // MARK: - Paths and animations

    /// Clockwise from the top-left corner, with rounded corners when
    /// `cornerRadius` is above zero.
    static func edgePath(_ rect: CGRect, cornerRadius: CGFloat) -> CGPath {
        let radius = max(0, min(cornerRadius, rect.width / 2, rect.height / 2))
        let topLeft = CGPoint(x: rect.minX, y: rect.maxY)
        let topRight = CGPoint(x: rect.maxX, y: rect.maxY)
        let bottomRight = CGPoint(x: rect.maxX, y: rect.minY)
        let bottomLeft = CGPoint(x: rect.minX, y: rect.minY)
        let path = CGMutablePath()
        path.move(to: CGPoint(x: rect.minX + radius, y: rect.maxY))
        path.addArc(tangent1End: topRight, tangent2End: bottomRight, radius: radius)
        path.addArc(tangent1End: bottomRight, tangent2End: bottomLeft, radius: radius)
        path.addArc(tangent1End: bottomLeft, tangent2End: topLeft, radius: radius)
        path.addArc(tangent1End: topLeft, tangent2End: topRight, radius: radius)
        path.closeSubpath()
        return path
    }

    /// Clockwise from the bottom-right corner (180° opposite `edgePath`), so two
    /// blades launched simultaneously meet cleanly at the opposite corners.
    private static func oppositeEdgePath(_ rect: CGRect, cornerRadius: CGFloat) -> CGPath {
        let radius = max(0, min(cornerRadius, rect.width / 2, rect.height / 2))
        let topLeft = CGPoint(x: rect.minX, y: rect.maxY)
        let topRight = CGPoint(x: rect.maxX, y: rect.maxY)
        let bottomRight = CGPoint(x: rect.maxX, y: rect.minY)
        let bottomLeft = CGPoint(x: rect.minX, y: rect.minY)
        let path = CGMutablePath()
        path.move(to: CGPoint(x: rect.maxX - radius, y: rect.minY))
        path.addArc(tangent1End: bottomLeft, tangent2End: topLeft, radius: radius)
        path.addArc(tangent1End: topLeft, tangent2End: topRight, radius: radius)
        path.addArc(tangent1End: topRight, tangent2End: bottomRight, radius: radius)
        path.addArc(tangent1End: bottomRight, tangent2End: bottomLeft, radius: radius)
        path.closeSubpath()
        return path
    }

    /// A razor-sharp blade racing halfway around the perimeter (0 -> 0.52) with
    /// crisp exponential deceleration so the two opposing blades slice cleanly together.
    private static func bladeRun(start: CFTimeInterval) -> CAAnimationGroup {
        let easeOutSharp = CAMediaTimingFunction(controlPoints: 0.16, 1.0, 0.30, 1.0)
        let head = CABasicAnimation(keyPath: "strokeEnd")
        head.fromValue = 0
        head.toValue = 0.52
        head.duration = bladeDuration * 0.78
        head.timingFunction = easeOutSharp
        head.fillMode = .forwards

        let tail = CABasicAnimation(keyPath: "strokeStart")
        tail.fromValue = 0
        tail.toValue = 0.52
        tail.beginTime = bladeDuration * 0.18
        tail.duration = bladeDuration * 0.82
        tail.timingFunction = easeOutSharp
        tail.fillMode = .backwards

        let group = CAAnimationGroup()
        group.animations = [head, tail]
        group.beginTime = start
        group.duration = bladeDuration
        group.fillMode = .forwards
        group.isRemovedOnCompletion = false
        return group
    }

    /// The line drawing on along its path while its tail follows `lag`
    /// seconds behind, both on `timing`.
    private static func comet(
        begin: CFTimeInterval,
        duration: CFTimeInterval,
        lag: CFTimeInterval,
        timing: CAMediaTimingFunction
    ) -> CAAnimationGroup {
        let head = CABasicAnimation(keyPath: "strokeEnd")
        head.fromValue = 0
        head.toValue = 1
        head.duration = duration
        head.timingFunction = timing
        // Hold the head at the card while the tail catches up.
        head.fillMode = .forwards
        head.isRemovedOnCompletion = false
        let tail = CABasicAnimation(keyPath: "strokeStart")
        tail.fromValue = 0
        tail.toValue = 1
        tail.beginTime = lag
        tail.duration = duration
        tail.timingFunction = timing
        tail.fillMode = .both
        let group = CAAnimationGroup()
        group.animations = [head, tail]
        group.beginTime = begin
        group.duration = duration + lag
        group.fillMode = .forwards
        group.isRemovedOnCompletion = false
        return group
    }

    private static func flashFadeAnimation(begin: CFTimeInterval, peak: Float) -> CAKeyframeAnimation {
        let fade = CAKeyframeAnimation(keyPath: "opacity")
        fade.values = [0, peak, 0]
        fade.keyTimes = [0, 0.16, 1]
        fade.timingFunctions = [
            CAMediaTimingFunction(name: .easeOut),
            CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0),
        ]
        fade.beginTime = begin
        fade.duration = fadeDuration
        fade.fillMode = .backwards
        return fade
    }

    // MARK: - Layers

    /// The whole edge drawn in themed light over a contrast pass, hidden until flashed.
    private static func flashEdgeLayers(
        _ path: CGPath,
        rect: CGRect,
        containerBounds: CGRect,
        scale: CGFloat,
        palette: CaptureGlowPalette
    ) -> [CALayer] {
        let shade = strokeLayer(path, scale: scale, width: 3.2)
        styleShade(shade, palette: palette)
        shade.strokeEnd = 1
        shade.opacity = 0

        if palette.isRainbow {
            let mask = strokeLayer(path, scale: scale, width: 2.2)
            mask.strokeColor = NSColor.black.cgColor
            mask.strokeEnd = 1
            let spectrum = makeConicSpectrumLayer(
                around: rect,
                in: containerBounds,
                colors: palette.ringCGColors,
                scale: scale
            )
            spectrum.opacity = 0
            spectrum.shadowColor = palette.glowNSColor.cgColor
            spectrum.shadowOpacity = 0.9
            spectrum.shadowRadius = 10
            spectrum.shadowOffset = .zero
            spectrum.mask = mask
            return [shade, spectrum]
        }

        let aura = strokeLayer(path, scale: scale, width: 2.6)
        styleAura(aura, palette: palette, radius: 11)
        aura.strokeEnd = 1
        aura.opacity = 0

        let core = strokeLayer(path, scale: scale, width: 1.5)
        styleCore(core, palette: palette, radius: 5)
        core.strokeEnd = 1
        core.opacity = 0

        return [shade, aura, core]
    }

    private static func makeConicSpectrumLayer(
        around rect: CGRect,
        in containerBounds: CGRect,
        colors: [CGColor],
        scale: CGFloat
    ) -> CALayer {
        let host = CALayer()
        host.frame = containerBounds
        host.contentsScale = scale

        let side = max(hypot(rect.width, rect.height) + 32, hypot(containerBounds.width, containerBounds.height))
        let grad = CAGradientLayer()
        grad.type = .conic
        grad.colors = colors
        grad.startPoint = CGPoint(x: 0.5, y: 0.5)
        grad.endPoint = CGPoint(x: 0.5, y: 0)
        grad.bounds = CGRect(origin: .zero, size: CGSize(width: side, height: side))
        grad.position = CGPoint(x: rect.midX, y: rect.midY)
        grad.contentsScale = scale
        host.addSublayer(grad)
        return host
    }

    private static func makeLinearSpectrumLayer(
        bounds: CGRect,
        from start: CGPoint,
        to end: CGPoint,
        colors: [CGColor],
        scale: CGFloat
    ) -> CAGradientLayer {
        let grad = CAGradientLayer()
        grad.type = .axial
        grad.frame = bounds
        grad.colors = colors
        let w = max(bounds.width, 1)
        let h = max(bounds.height, 1)
        grad.startPoint = CGPoint(x: start.x / w, y: start.y / h)
        grad.endPoint = CGPoint(x: end.x / w, y: end.y / h)
        grad.contentsScale = scale
        return grad
    }

    /// Outer prism aura behind the razor-sharp core.
    private static func styleAura(_ layer: CAShapeLayer, palette: CaptureGlowPalette, radius: CGFloat) {
        layer.strokeColor = palette.glowNSColor.withAlphaComponent(0.75).cgColor
        layer.shadowColor = palette.glowNSColor.cgColor
        layer.shadowOpacity = 1
        layer.shadowRadius = radius
    }

    /// Razor-sharp bright core (or glossy obsidian core with crisp silver rim).
    private static func styleCore(_ layer: CAShapeLayer, palette: CaptureGlowPalette, radius: CGFloat) {
        layer.strokeColor = palette.coreNSColor.cgColor
        layer.shadowColor = palette.glowNSColor.cgColor
        layer.shadowOpacity = palette.isDarkCore ? 0.85 : 1
        layer.shadowRadius = radius
    }

    /// A contrast pass under the light so it reads cleanly over both light and dark wallpapers.
    private static func styleShade(_ layer: CAShapeLayer, palette: CaptureGlowPalette) {
        layer.strokeColor = palette.shadeNSColor.cgColor
        layer.shadowColor = palette.shadeShadowNSColor.cgColor
        layer.shadowOpacity = palette.isDarkCore ? 0.9 : 0.7
        layer.shadowRadius = palette.isDarkCore ? 5 : 4
    }

    private static func strokeLayer(_ path: CGPath, scale: CGFloat, width: CGFloat) -> CAShapeLayer {
        let layer = CAShapeLayer()
        layer.path = path
        layer.fillColor = nil
        layer.lineWidth = width
        layer.lineCap = .round
        layer.lineJoin = .round
        layer.strokeEnd = 0
        layer.shadowOffset = .zero
        layer.contentsScale = scale
        return layer
    }
}
