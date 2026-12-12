// App/Sources/QuickAccess/QuickAccessLightSmoke.swift
import AppKit
import QuartzCore
import SharedKit

/// Luminous "Light Smoke" dismissal effect played when Quick Access cards vanish.
///
/// The effect scales intentionally with how many cards are dismissed together:
/// - 1 card: a delicate, compact wisp ("ちょろっと")
/// - 2 cards: a fuller dual-ring bloom with a subtle shared mist veil
/// - 3+ cards: a dramatic expanding light-smoke plume across the whole stack
///
/// Rendered on a transient click-through `NSPanel` using GPU-composited
/// Core Animation layers and pre-rendered Gaussian radial mist sprites, so it
/// stays silky smooth and never lands in screenshots (`sharingType = .none`,
/// plus `dismissAll()` before every capture).
@MainActor
enum QuickAccessLightSmoke {
    struct CardBurst {
        let rect: CGRect
        let delay: CFTimeInterval
    }

    /// Count-scaled visual parameters for Light Smoke bursts.
    struct Profile: Equatable {
        let dismissedCount: Int
        /// Snappy card fade/shrink duration before the light-smoke trail lingers.
        let cardDuration: TimeInterval

        // Primary per-card luminous bloom ring
        let innerDuration: CFTimeInterval
        let innerExpandX: CGFloat
        let innerExpandY: CGFloat
        let innerStrokeAlpha: CGFloat
        let innerFillAlpha: CGFloat
        let innerShadowRadius: CGFloat

        // Secondary softer outer aura ring (0 duration disables for single-card subtlety)
        let outerDuration: CFTimeInterval
        let outerDelay: CFTimeInterval
        let outerExpandX: CGFloat
        let outerExpandY: CGFloat
        let outerStrokeAlpha: CGFloat
        let outerFillAlpha: CGFloat
        let outerShadowRadius: CGFloat

        // Soft radial mist wisps drifting outward from each card
        let wispCountPerCard: Int
        let wispMinRadius: CGFloat
        let wispMaxRadius: CGFloat
        let wispEndScale: CGFloat
        let wispTravel: CGFloat
        let wispLift: CGFloat
        let wispAlpha: Float
        let wispDuration: CFTimeInterval

        // Stack-wide unified vapor plume for multi-card dismissals (2+ / 3+ cards)
        let hasStackPlume: Bool
        let stackPlumeExpandX: CGFloat
        let stackPlumeExpandY: CGFloat
        let stackPlumeDuration: CFTimeInterval
        let stackPlumeWispCount: Int
        let stackPlumeAlpha: Float
        let stackPlumeFillAlpha: CGFloat

        /// Generous margin around the burst union rect so bloom and wisps never clip.
        let windowMargin: CGFloat

        /// Returns the tuned Light Smoke profile for `count` simultaneously dismissed cards.
        static func forDismissedCount(_ count: Int) -> Profile {
            let clamped = max(1, count)
            switch clamped {
            case 1:
                // 1 card: delicate, compact whisper of light smoke.
                return Profile(
                    dismissedCount: 1,
                    cardDuration: 0.16,
                    innerDuration: 0.36,
                    innerExpandX: 16,
                    innerExpandY: 12,
                    innerStrokeAlpha: 0.64,
                    innerFillAlpha: 0.14,
                    innerShadowRadius: 14,
                    outerDuration: 0,
                    outerDelay: 0,
                    outerExpandX: 0,
                    outerExpandY: 0,
                    outerStrokeAlpha: 0,
                    outerFillAlpha: 0,
                    outerShadowRadius: 0,
                    wispCountPerCard: 5,
                    wispMinRadius: 12,
                    wispMaxRadius: 22,
                    wispEndScale: 1.75,
                    wispTravel: 18,
                    wispLift: 8,
                    wispAlpha: 0.22,
                    wispDuration: 0.42,
                    hasStackPlume: false,
                    stackPlumeExpandX: 0,
                    stackPlumeExpandY: 0,
                    stackPlumeDuration: 0,
                    stackPlumeWispCount: 0,
                    stackPlumeAlpha: 0,
                    stackPlumeFillAlpha: 0,
                    windowMargin: 64
                )

            case 2:
                // 2 cards: noticeably fuller than 1 card, with a soft outer aura and light stack veil.
                return Profile(
                    dismissedCount: 2,
                    cardDuration: 0.15,
                    innerDuration: 0.44,
                    innerExpandX: 28,
                    innerExpandY: 20,
                    innerStrokeAlpha: 0.78,
                    innerFillAlpha: 0.20,
                    innerShadowRadius: 20,
                    outerDuration: 0.56,
                    outerDelay: 0.045,
                    outerExpandX: 46,
                    outerExpandY: 32,
                    outerStrokeAlpha: 0.38,
                    outerFillAlpha: 0.10,
                    outerShadowRadius: 28,
                    wispCountPerCard: 8,
                    wispMinRadius: 18,
                    wispMaxRadius: 30,
                    wispEndScale: 2.05,
                    wispTravel: 28,
                    wispLift: 13,
                    wispAlpha: 0.28,
                    wispDuration: 0.54,
                    hasStackPlume: true,
                    stackPlumeExpandX: 38,
                    stackPlumeExpandY: 28,
                    stackPlumeDuration: 0.62,
                    stackPlumeWispCount: 6,
                    stackPlumeAlpha: 0.24,
                    stackPlumeFillAlpha: 0.14,
                    windowMargin: 98
                )

            default:
                // 3+ cards: grand batch-clear Light Smoke plume, gently scaling up through 5 cards.
                let extra = min(2, clamped - 3)
                let extraCG = CGFloat(extra)
                let extraTime = CFTimeInterval(extra)
                return Profile(
                    dismissedCount: clamped,
                    cardDuration: 0.14,
                    innerDuration: 0.50 + 0.03 * extraTime,
                    innerExpandX: 40 + 5 * extraCG,
                    innerExpandY: 28 + 4 * extraCG,
                    innerStrokeAlpha: 0.92,
                    innerFillAlpha: 0.26,
                    innerShadowRadius: 26 + 2 * extraCG,
                    outerDuration: 0.68 + 0.04 * extraTime,
                    outerDelay: 0.055,
                    outerExpandX: 66 + 8 * extraCG,
                    outerExpandY: 48 + 6 * extraCG,
                    outerStrokeAlpha: 0.54,
                    outerFillAlpha: 0.15,
                    outerShadowRadius: 36 + 3 * extraCG,
                    wispCountPerCard: 10 + extra,
                    wispMinRadius: 24 + 2 * extraCG,
                    wispMaxRadius: 40 + 4 * extraCG,
                    wispEndScale: 2.35 + 0.12 * extraCG,
                    wispTravel: 42 + 6 * extraCG,
                    wispLift: 19 + 3 * extraCG,
                    wispAlpha: 0.34,
                    wispDuration: 0.68 + 0.05 * extraTime,
                    hasStackPlume: true,
                    stackPlumeExpandX: 64 + 10 * extraCG,
                    stackPlumeExpandY: 48 + 8 * extraCG,
                    stackPlumeDuration: 0.80 + 0.06 * extraTime,
                    stackPlumeWispCount: 12 + 2 * extra,
                    stackPlumeAlpha: 0.34,
                    stackPlumeFillAlpha: 0.22,
                    windowMargin: 140 + 12 * extraCG
                )
            }
        }
    }

    /// Live smoke overlay panels currently animating; removed automatically on completion.
    private static var live: [NSWindow] = []
    /// Cached Gaussian radial mist sprites keyed by theme + rainbow slice index.
    private static var mistSpriteCache: [String: CGImage] = [:]

    // MARK: - Testing Hooks

    static var activeWindowCountForTesting: Int { live.count }
    static private(set) var lastTriggeredProfileForTesting: Profile?
    static private(set) var lastTriggeredCardCountForTesting: Int = 0

    static func resetTestingState() {
        dismissAll()
        lastTriggeredProfileForTesting = nil
        lastTriggeredCardCountForTesting = 0
    }

    // MARK: - Public API

    /// Immediately clears all active Light Smoke overlays (e.g. right before a capture).
    static func dismissAll() {
        guard !live.isEmpty else { return }
        for window in live {
            window.orderOut(nil)
        }
        live.removeAll()
        CATransaction.flush()
    }

    /// Triggers a count-scaled Light Smoke dismissal burst across `cards` (in screen coordinates).
    /// All cards should belong to the same display; multi-display batches call this once per screen.
    static func show(
        cards: [CardBurst],
        dismissedCount: Int? = nil,
        theme: CaptureGlowTheme? = nil,
        settings: AppSettings = AppSettings()
    ) {
        guard settings.quickAccessDismissEffectEnabled,
              !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        let validCards = cards.filter { $0.rect.width >= 4 && $0.rect.height >= 4 }
        guard let first = validCards.first else { return }

        let count = max(1, dismissedCount ?? validCards.count)
        let profile = Profile.forDismissedCount(count)
        lastTriggeredProfileForTesting = profile
        lastTriggeredCardCountForTesting = validCards.count

        let unionRect = validCards.dropFirst().reduce(first.rect) { $0.union($1.rect) }
        guard let (window, root) = makeWindow(around: unionRect, margin: profile.windowMargin) else {
            return
        }

        let origin = window.frame.origin
        let scale = window.backingScaleFactor
        let palette = theme.map(CaptureGlowPalette.init(theme:)) ?? .currentScreenshot
        let now = CACurrentMediaTime()

        var maxEndOffset: CFTimeInterval = 0

        // 1. Unified stack-wide Light Smoke plume for multi-card dismissals (2+ / 3+ cards).
        if profile.hasStackPlume {
            let localUnion = unionRect.offsetBy(dx: -origin.x, dy: -origin.y)
            let plumeDelay: CFTimeInterval = 0.02
            addBloomRing(
                in: root,
                rect: localUnion,
                cornerRadius: CardTray.cornerRadius,
                expandX: profile.stackPlumeExpandX,
                expandY: profile.stackPlumeExpandY,
                strokeAlpha: profile.innerStrokeAlpha * 0.65,
                fillAlpha: profile.stackPlumeFillAlpha,
                startShadowRadius: 12,
                endShadowRadius: profile.outerShadowRadius + 10,
                startLineWidth: 2.6,
                endLineWidth: 0.9,
                beginTime: now + plumeDelay,
                duration: profile.stackPlumeDuration,
                scale: scale,
                palette: palette
            )
            addMistWisps(
                in: root,
                rect: localUnion,
                count: profile.stackPlumeWispCount,
                minRadius: profile.wispMinRadius * 1.25,
                maxRadius: profile.wispMaxRadius * 1.35,
                endScale: profile.wispEndScale * 1.15,
                travel: profile.wispTravel * 1.25,
                lift: profile.wispLift * 1.25,
                peakAlpha: profile.stackPlumeAlpha,
                beginTime: now + plumeDelay + 0.02,
                duration: profile.stackPlumeDuration * 1.04,
                seedOffset: 73,
                scale: scale,
                palette: palette
            )
            maxEndOffset = max(maxEndOffset, plumeDelay + profile.stackPlumeDuration * 1.06)
        }

        // 2. Per-card inner bloom, optional outer aura, and perimeter mist wisps.
        for (cardIndex, burst) in validCards.enumerated() {
            let localRect = burst.rect.offsetBy(dx: -origin.x, dy: -origin.y)
            let cardBegin = now + max(0, burst.delay) + 0.01

            addBloomRing(
                in: root,
                rect: localRect,
                cornerRadius: CaptureCardStack.photoCornerRadius,
                expandX: profile.innerExpandX,
                expandY: profile.innerExpandY,
                strokeAlpha: profile.innerStrokeAlpha,
                fillAlpha: profile.innerFillAlpha,
                startShadowRadius: 6,
                endShadowRadius: profile.innerShadowRadius,
                startLineWidth: 2.4,
                endLineWidth: 0.8,
                beginTime: cardBegin,
                duration: profile.innerDuration,
                scale: scale,
                palette: palette
            )
            maxEndOffset = max(maxEndOffset, burst.delay + 0.01 + profile.innerDuration)

            if profile.outerDuration > 0 {
                let outerBegin = cardBegin + profile.outerDelay
                addBloomRing(
                    in: root,
                    rect: localRect,
                    cornerRadius: CaptureCardStack.photoCornerRadius + 4,
                    expandX: profile.outerExpandX,
                    expandY: profile.outerExpandY,
                    strokeAlpha: profile.outerStrokeAlpha,
                    fillAlpha: profile.outerFillAlpha,
                    startShadowRadius: 12,
                    endShadowRadius: profile.outerShadowRadius,
                    startLineWidth: 2.0,
                    endLineWidth: 0.6,
                    beginTime: outerBegin,
                    duration: profile.outerDuration,
                    scale: scale,
                    palette: palette
                )
                maxEndOffset = max(maxEndOffset, burst.delay + 0.01 + profile.outerDelay + profile.outerDuration)
            }

            addMistWisps(
                in: root,
                rect: localRect,
                count: profile.wispCountPerCard,
                minRadius: profile.wispMinRadius,
                maxRadius: profile.wispMaxRadius,
                endScale: profile.wispEndScale,
                travel: profile.wispTravel,
                lift: profile.wispLift,
                peakAlpha: profile.wispAlpha,
                beginTime: cardBegin + 0.02,
                duration: profile.wispDuration,
                seedOffset: cardIndex * 19 + 7,
                scale: scale,
                palette: palette
            )
            maxEndOffset = max(maxEndOffset, burst.delay + 0.03 + profile.wispDuration)
        }

        finish(window, after: maxEndOffset)
    }

    // MARK: - Layer Construction

    private static func addBloomRing(
        in root: CALayer,
        rect: CGRect,
        cornerRadius: CGFloat,
        expandX: CGFloat,
        expandY: CGFloat,
        strokeAlpha: CGFloat,
        fillAlpha: CGFloat,
        startShadowRadius: CGFloat,
        endShadowRadius: CGFloat,
        startLineWidth: CGFloat,
        endLineWidth: CGFloat,
        beginTime: CFTimeInterval,
        duration: CFTimeInterval,
        scale: CGFloat,
        palette: CaptureGlowPalette
    ) {
        guard rect.width > 0, rect.height > 0, duration > 0 else { return }

        let rimColor = palette.isDarkCore ? palette.glowNSColor : palette.coreNSColor
        let vaporColor = palette.glowNSColor

        let layer = CAShapeLayer()
        layer.bounds = CGRect(origin: .zero, size: rect.size)
        layer.position = CGPoint(x: rect.midX, y: rect.midY)
        layer.anchorPoint = CGPoint(x: 0.5, y: 0.5)
        layer.contentsScale = scale
        let radius = min(cornerRadius, rect.width / 2, rect.height / 2)
        layer.path = CGPath(roundedRect: layer.bounds, cornerWidth: radius, cornerHeight: radius, transform: nil)
        layer.fillColor = vaporColor.withAlphaComponent(fillAlpha).cgColor
        layer.strokeColor = rimColor.withAlphaComponent(strokeAlpha).cgColor
        layer.lineWidth = startLineWidth
        layer.shadowColor = vaporColor.cgColor
        layer.shadowOpacity = 1
        layer.shadowRadius = startShadowRadius
        layer.shadowOffset = .zero
        layer.opacity = 0

        let easeOutSmoke = CAMediaTimingFunction(controlPoints: 0.12, 0.92, 0.24, 1.0)
        let targetScaleX = (rect.width + expandX * 2) / rect.width
        let targetScaleY = (rect.height + expandY * 2) / rect.height

        let scaleX = CABasicAnimation(keyPath: "transform.scale.x")
        scaleX.fromValue = 1.0
        scaleX.toValue = targetScaleX
        scaleX.timingFunction = easeOutSmoke

        let scaleY = CABasicAnimation(keyPath: "transform.scale.y")
        scaleY.fromValue = 1.0
        scaleY.toValue = targetScaleY
        scaleY.timingFunction = easeOutSmoke

        let shadow = CABasicAnimation(keyPath: "shadowRadius")
        shadow.fromValue = startShadowRadius
        shadow.toValue = endShadowRadius
        shadow.timingFunction = easeOutSmoke

        let widthAnim = CABasicAnimation(keyPath: "lineWidth")
        widthAnim.fromValue = startLineWidth
        widthAnim.toValue = endLineWidth
        widthAnim.timingFunction = easeOutSmoke

        let opacity = CAKeyframeAnimation(keyPath: "opacity")
        opacity.values = [Float(0), Float(1), Float(0.70), Float(0.24), Float(0)]
        opacity.keyTimes = [0, 0.08, 0.34, 0.68, 1.0]
        opacity.timingFunctions = [
            CAMediaTimingFunction(name: .easeOut),
            CAMediaTimingFunction(name: .easeOut),
            CAMediaTimingFunction(name: .easeOut),
            CAMediaTimingFunction(name: .easeInEaseOut)
        ]

        let group = CAAnimationGroup()
        group.animations = [scaleX, scaleY, shadow, widthAnim, opacity]
        group.beginTime = beginTime
        group.duration = duration
        group.fillMode = .both
        group.isRemovedOnCompletion = false

        root.addSublayer(layer)
        layer.add(group, forKey: "lightSmokeBloom")
    }

    private static func addMistWisps(
        in root: CALayer,
        rect: CGRect,
        count: Int,
        minRadius: CGFloat,
        maxRadius: CGFloat,
        endScale: CGFloat,
        travel: CGFloat,
        lift: CGFloat,
        peakAlpha: Float,
        beginTime: CFTimeInterval,
        duration: CFTimeInterval,
        seedOffset: Int,
        scale: CGFloat,
        palette: CaptureGlowPalette
    ) {
        guard count > 0, duration > 0 else { return }

        let center = CGPoint(x: rect.midX, y: rect.midY)
        let driftTiming = CAMediaTimingFunction(controlPoints: 0.14, 0.88, 0.28, 1.0)

        for index in 0..<count {
            let fraction = Double(index) / Double(count)
            // Deterministic organic variation so wisps feel natural without ugly clumping.
            let h1 = deterministicUnit(seedOffset + index * 31 + 1)
            let h2 = deterministicUnit(seedOffset + index * 31 + 2)
            let h3 = deterministicUnit(seedOffset + index * 31 + 3)

            let angle = fraction * (.pi * 2) + (h1 - 0.5) * (0.45 / max(1, Double(count) / 6.0))
            let cosA = CGFloat(cos(angle))
            let sinA = CGFloat(sin(angle))

            // Start along the soft perimeter of the card/stack.
            let radialJitter = 0.78 + CGFloat(h2) * 0.32
            let startPoint = CGPoint(
                x: center.x + cosA * (rect.width * 0.44 * radialJitter),
                y: center.y + sinA * (rect.height * 0.44 * radialJitter)
            )
            // Drift outward and float gently upward (+Y in AppKit coordinates).
            let travelDist = travel * (0.72 + CGFloat(h3) * 0.56)
            let endPoint = CGPoint(
                x: startPoint.x + cosA * travelDist,
                y: startPoint.y + sinA * travelDist * 0.75 + lift * (0.65 + CGFloat(h1) * 0.7)
            )

            let radius = minRadius + (maxRadius - minRadius) * CGFloat(h2)
            let diameter = radius * 2
            let wispDuration = duration * (0.82 + h3 * 0.32)
            let wispDelay = h1 * 0.045

            let sprite = mistSprite(for: palette, variantIndex: index)
            let layer = CALayer()
            layer.contents = sprite
            layer.contentsScale = scale
            layer.bounds = CGRect(x: 0, y: 0, width: diameter, height: diameter)
            layer.position = startPoint
            layer.opacity = 0

            let move = CABasicAnimation(keyPath: "position")
            move.fromValue = NSValue(point: startPoint)
            move.toValue = NSValue(point: endPoint)
            move.timingFunction = driftTiming

            let grow = CABasicAnimation(keyPath: "transform.scale")
            grow.fromValue = 0.72
            grow.toValue = endScale * (0.88 + CGFloat(h1) * 0.24)
            grow.timingFunction = driftTiming

            let alpha = peakAlpha * Float(0.78 + h2 * 0.35)
            let fade = CAKeyframeAnimation(keyPath: "opacity")
            fade.values = [Float(0), alpha, alpha * 0.64, alpha * 0.20, Float(0)]
            fade.keyTimes = [0, 0.12, 0.40, 0.72, 1.0]
            fade.timingFunctions = [
                CAMediaTimingFunction(name: .easeOut),
                CAMediaTimingFunction(name: .easeOut),
                CAMediaTimingFunction(name: .easeOut),
                CAMediaTimingFunction(name: .easeInEaseOut)
            ]

            let group = CAAnimationGroup()
            group.animations = [move, grow, fade]
            group.beginTime = beginTime + wispDelay
            group.duration = wispDuration
            group.fillMode = .both
            group.isRemovedOnCompletion = false

            root.addSublayer(layer)
            layer.add(group, forKey: "lightSmokeWisp")
        }
    }

    /// Smooth 128×128 Gaussian-like radial mist texture cached per theme.
    private static func mistSprite(for palette: CaptureGlowPalette, variantIndex: Int) -> CGImage? {
        let sliceIndex = palette.isRainbow ? (variantIndex % max(1, palette.ringNSColors.count - 1)) : 0
        let cacheKey = "\(palette.theme.rawValue)-\(sliceIndex)"
        if let cached = mistSpriteCache[cacheKey] {
            return cached
        }

        let size = 128
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
            data: nil,
            width: size,
            height: size,
            bitsPerComponent: 8,
            bytesPerRow: size * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }

        let centerTint: NSColor
        let outerTint: NSColor
        if palette.isRainbow {
            let tint = palette.ringNSColors[sliceIndex]
            centerTint = tint.blended(withFraction: 0.45, of: .white) ?? .white
            outerTint = tint
        } else if palette.isDarkCore {
            // Obsidian emits metallic silver-white smoke rather than dark smog.
            centerTint = NSColor.white
            outerTint = palette.glowNSColor
        } else {
            centerTint = palette.coreNSColor.blended(withFraction: 0.4, of: .white) ?? palette.coreNSColor
            outerTint = palette.glowNSColor
        }

        let colors: [CGColor] = [
            centerTint.withAlphaComponent(0.84).cgColor,
            outerTint.withAlphaComponent(0.50).cgColor,
            outerTint.withAlphaComponent(0.20).cgColor,
            outerTint.withAlphaComponent(0.05).cgColor,
            outerTint.withAlphaComponent(0.0).cgColor
        ]
        let locations: [CGFloat] = [0.0, 0.24, 0.50, 0.78, 1.0]
        guard let gradient = CGGradient(colorsSpace: colorSpace, colors: colors as CFArray, locations: locations) else {
            return nil
        }

        let center = CGPoint(x: CGFloat(size) / 2, y: CGFloat(size) / 2)
        context.drawRadialGradient(
            gradient,
            startCenter: center,
            startRadius: 0,
            endCenter: center,
            endRadius: CGFloat(size) / 2,
            options: [.drawsAfterEndLocation]
        )

        guard let image = context.makeImage() else { return nil }
        mistSpriteCache[cacheKey] = image
        return image
    }

    private static func deterministicUnit(_ seed: Int) -> Double {
        let x = sin(Double(seed) * 12.9898 + 78.233) * 43758.5453
        return x - floor(x)
    }

    // MARK: - Overlay Window

    private static func makeWindow(around rect: CGRect, margin: CGFloat) -> (NSWindow, CALayer)? {
        guard rect.width >= 4 || rect.height >= 4,
              NSScreen.screens.contains(where: { $0.frame.intersects(rect.insetBy(dx: -1, dy: -1)) }) else {
            return nil
        }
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
        window.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none

        let view = NSView(frame: CGRect(origin: .zero, size: frame.size))
        view.wantsLayer = true
        window.contentView = view
        guard let root = view.layer else { return nil }

        live.append(window)
        window.orderFrontRegardless()
        return (window, root)
    }

    private static func finish(_ window: NSWindow, after seconds: CFTimeInterval) {
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds + 0.08) {
            window.orderOut(nil)
            live.removeAll { $0 === window }
        }
    }
}
