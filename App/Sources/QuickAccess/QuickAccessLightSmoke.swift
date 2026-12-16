// App/Sources/QuickAccess/QuickAccessLightSmoke.swift
import AppKit
import Metal
import QuartzCore
import SharedKit

/// Real-time Metal shisha-smoke dismissal effect played when Quick Access cards vanish.
///
/// Shares the exact two-stage domain-warped fBM curling-smoke shader language as
/// `CardTraySmokeLayer` — with no bright light flash or hard glowing outline —
/// so the ambient tray smoke naturally continues into a rising, swaying shisha
/// veil that thins into silky tendrils and dissipates into thin air.
///
/// Scales intentionally with how many cards are dismissed together:
/// - 1 card: a delicate, compact curl of smoke ("ちょろっと")
/// - 2 cards: a fuller medium plume
/// - 3+ cards: a lush, buoyant shisha plume across the whole dismissed stack
///
/// Rendered on a transient click-through `NSPanel` (`sharingType = .none`, plus
/// `dismissAll()` before every capture) so it never lands in screenshots.
@MainActor
enum QuickAccessLightSmoke {
    struct CardBurst {
        let rect: CGRect
        let delay: CFTimeInterval
    }

    /// Count-scaled visual parameters for shisha-smoke dismissal bursts.
    struct Profile: Equatable {
        let dismissedCount: Int
        /// Snappy card fade duration before the lingering smoke veil dissipates.
        let cardDuration: TimeInterval
        /// Total lifetime of the rising, curling shisha smoke veil.
        let smokeDuration: CFTimeInterval
        /// Outward billow reach (in points) around the vanished card(s).
        let reach: CGFloat
        /// Buoyant upward drift (in points, +Y in AppKit coordinates).
        let rise: CGFloat
        /// Smoke opacity / body richness multiplier.
        let density: Float
        /// Interior smoke fill weight across the vanished card silhouette.
        let fillWeight: Float
        /// Extra domain-warp curl as the smoke unfolds and thins.
        let swirlBoost: Float
        /// Generous margin around the burst union rect so drifting smoke never clips.
        let windowMargin: CGFloat

        /// Returns the tuned shisha-smoke profile for `count` simultaneously dismissed cards.
        static func forDismissedCount(_ count: Int) -> Profile {
            let clamped = max(1, count)
            switch clamped {
            case 1:
                // 1 card: delicate, compact curl of smoke ("ちょろっと").
                return Profile(
                    dismissedCount: 1,
                    cardDuration: 0.16,
                    smokeDuration: 0.78,
                    reach: 28,
                    rise: 30,
                    density: 0.68,
                    fillWeight: 0.54,
                    swirlBoost: 1.05,
                    windowMargin: 96
                )

            case 2:
                // 2 cards: noticeably fuller than 1 card.
                return Profile(
                    dismissedCount: 2,
                    cardDuration: 0.15,
                    smokeDuration: 0.96,
                    reach: 44,
                    rise: 46,
                    density: 0.86,
                    fillWeight: 0.76,
                    swirlBoost: 1.25,
                    windowMargin: 132
                )

            default:
                // 3+ cards: lush batch-clear shisha plume, scaling gently through 5 cards.
                let extra = min(2, clamped - 3)
                let extraCG = CGFloat(extra)
                let extraTime = CFTimeInterval(extra)
                let extraF = Float(extra)
                return Profile(
                    dismissedCount: clamped,
                    cardDuration: 0.14,
                    smokeDuration: 1.18 + 0.08 * extraTime,
                    reach: 66 + 8 * extraCG,
                    rise: 66 + 8 * extraCG,
                    density: 1.08 + 0.06 * extraF,
                    fillWeight: 0.96,
                    swirlBoost: 1.45 + 0.10 * extraF,
                    windowMargin: 176 + 16 * extraCG
                )
            }
        }
    }

    // MARK: - Shared Metal Pipeline

    private final class SharedPipeline: @unchecked Sendable {
        let device: MTLDevice
        let commandQueue: MTLCommandQueue
        let pipelineState: MTLRenderPipelineState

        init?() {
            guard let device = MTLCreateSystemDefaultDevice(),
                  let commandQueue = device.makeCommandQueue() else {
                return nil
            }
            let library: MTLLibrary
            do {
                library = try device.makeLibrary(source: QuickAccessLightSmoke.metalShaderSource, options: nil)
            } catch {
                assertionFailure("QuickAccessLightSmoke shader compilation failed: \(error)")
                return nil
            }
            guard let vertexFn = library.makeFunction(name: "dismissSmokeVertex"),
                  let fragmentFn = library.makeFunction(name: "dismissSmokeFragment") else {
                return nil
            }
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = vertexFn
            descriptor.fragmentFunction = fragmentFn
            descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
            do {
                self.pipelineState = try device.makeRenderPipelineState(descriptor: descriptor)
            } catch {
                assertionFailure("QuickAccessLightSmoke pipeline creation failed: \(error)")
                return nil
            }
            self.device = device
            self.commandQueue = commandQueue
        }
    }

    private static let sharedPipeline: SharedPipeline? = SharedPipeline()

    /// Layout must match `DismissSmokeUniforms` in `metalShaderSource` byte-for-byte.
    private struct DismissSmokeUniforms {
        var resolution: SIMD2<Float>
        var boxCenter: SIMD2<Float>
        var boxHalfSize: SIMD2<Float>
        var coreColor: SIMD4<Float>
        var glowColor: SIMD4<Float>
        var boxRadius: Float
        var time: Float
        var age: Float
        var duration: Float
        var reach: Float
        var rise: Float
        var density: Float
        var fillWeight: Float
        var swirlBoost: Float
        var darkCore: Float
        var rainbow: Float
        var seed: Float
    }

    // MARK: - Live Burst Session

    @MainActor
    private final class BurstSession {
        let window: NSWindow
        private var displayLink: CADisplayLink?
        private let metalLayer: CAMetalLayer?
        private let pipeline: SharedPipeline?
        private let boxCenter: SIMD2<Float>
        private let boxHalfSize: SIMD2<Float>
        private let boxRadius: Float
        private let resolution: SIMD2<Float>
        private let coreRGB: SIMD3<Float>
        private let glowRGB: SIMD3<Float>
        private let isDarkCore: Bool
        private let isRainbow: Bool
        private let profile: Profile
        private let startTime: CFTimeInterval
        private let timeSeed: Float
        private let totalDuration: CFTimeInterval
        private var isFinished = false
        private let onFinish: () -> Void
        private let inFlightSemaphore = DispatchSemaphore(value: 1)

        @MainActor
        private final class DisplayLinkProxy: NSObject {
            weak var owner: BurstSession?
            init(owner: BurstSession) { self.owner = owner }
            @objc func step(_ link: CADisplayLink) {
                owner?.renderTick()
            }
        }

        init(
            window: NSWindow,
            screen: NSScreen,
            unionLocalRect: CGRect,
            cornerRadius: CGFloat,
            profile: Profile,
            palette: CaptureGlowPalette,
            seed: Float,
            maxCardDelay: CFTimeInterval,
            onFinish: @escaping () -> Void
        ) {
            self.window = window
            self.profile = profile
            self.onFinish = onFinish
            self.startTime = CACurrentMediaTime()
            self.timeSeed = seed
            self.totalDuration = profile.smokeDuration + maxCardDelay * 0.5
            self.isDarkCore = palette.isDarkCore
            self.isRainbow = palette.isRainbow

            let (core, glow) = Self.resolvedColors(for: palette)
            self.coreRGB = core
            self.glowRGB = glow

            let frameSize = window.frame.size
            self.resolution = SIMD2<Float>(Float(frameSize.width), Float(frameSize.height))
            self.boxCenter = SIMD2<Float>(Float(unionLocalRect.midX), Float(unionLocalRect.midY))
            self.boxHalfSize = SIMD2<Float>(Float(unionLocalRect.width * 0.5), Float(unionLocalRect.height * 0.5))
            self.boxRadius = Float(min(cornerRadius, unionLocalRect.width * 0.5, unionLocalRect.height * 0.5))

            if let pipeline = QuickAccessLightSmoke.sharedPipeline,
               let root = window.contentView?.layer {
                let renderScale = min(max(screen.backingScaleFactor, 1.0), 1.5)
                let layer = CAMetalLayer()
                layer.device = pipeline.device
                layer.pixelFormat = .bgra8Unorm
                layer.framebufferOnly = true
                layer.isOpaque = false
                layer.backgroundColor = NSColor.clear.cgColor
                layer.contentsScale = renderScale
                layer.presentsWithTransaction = false
                layer.maximumDrawableCount = 3
                layer.allowsNextDrawableTimeout = true
                layer.frame = CGRect(origin: .zero, size: frameSize)
                layer.drawableSize = CGSize(
                    width: max(1, Int((frameSize.width * renderScale).rounded())),
                    height: max(1, Int((frameSize.height * renderScale).rounded()))
                )
                root.addSublayer(layer)

                self.pipeline = pipeline
                self.metalLayer = layer

                let proxy = DisplayLinkProxy(owner: self)
                let link = screen.displayLink(target: proxy, selector: #selector(DisplayLinkProxy.step(_:)))
                link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
                link.add(to: .main, forMode: .common)
                self.displayLink = link
                renderFrame(age: 0)
            } else {
                self.pipeline = nil
                self.metalLayer = nil
                // Fallback for non-Metal environments: soft pure-smoke wisps with no light flash.
                if let root = window.contentView?.layer {
                    Self.addFallbackSmokeWisps(
                        in: root,
                        rect: unionLocalRect,
                        profile: profile,
                        palette: palette,
                        scale: screen.backingScaleFactor
                    )
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + totalDuration + 0.08) { [weak self] in
                    self?.complete()
                }
            }
        }

        var usesMetal: Bool { metalLayer != nil }

        func cancel() {
            guard !isFinished else { return }
            isFinished = true
            displayLink?.invalidate()
            displayLink = nil
            window.orderOut(nil)
        }

        private func complete() {
            guard !isFinished else { return }
            isFinished = true
            displayLink?.invalidate()
            displayLink = nil
            window.orderOut(nil)
            onFinish()
        }

        private func renderTick() {
            guard !isFinished else { return }
            let age = CACurrentMediaTime() - startTime
            if age >= totalDuration {
                complete()
                return
            }
            renderFrame(age: age)
        }

        private func renderFrame(age: CFTimeInterval) {
            guard let pipeline,
                  let metalLayer else {
                return
            }
            guard inFlightSemaphore.wait(timeout: .now()) == .success else { return }
            var committed = false
            let semaphore = inFlightSemaphore
            defer {
                if !committed {
                    semaphore.signal()
                }
            }
            guard let drawable = metalLayer.nextDrawable(),
                  let commandBuffer = pipeline.commandQueue.makeCommandBuffer() else {
                return
            }

            let passDescriptor = MTLRenderPassDescriptor()
            passDescriptor.colorAttachments[0].texture = drawable.texture
            passDescriptor.colorAttachments[0].loadAction = .clear
            passDescriptor.colorAttachments[0].storeAction = .store
            passDescriptor.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)

            guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: passDescriptor) else {
                return
            }

            var uniforms = DismissSmokeUniforms(
                resolution: resolution,
                boxCenter: boxCenter,
                boxHalfSize: boxHalfSize,
                coreColor: SIMD4<Float>(coreRGB.x, coreRGB.y, coreRGB.z, 1),
                glowColor: SIMD4<Float>(glowRGB.x, glowRGB.y, glowRGB.z, 1),
                boxRadius: boxRadius,
                time: timeSeed + Float(age) * 1.18,
                age: Float(age),
                duration: Float(totalDuration),
                reach: Float(profile.reach),
                rise: Float(profile.rise),
                density: profile.density,
                fillWeight: profile.fillWeight,
                swirlBoost: profile.swirlBoost,
                darkCore: isDarkCore ? 1.0 : 0.0,
                rainbow: isRainbow ? 1.0 : 0.0,
                seed: timeSeed
            )

            encoder.setRenderPipelineState(pipeline.pipelineState)
            encoder.setFragmentBytes(&uniforms, length: MemoryLayout<DismissSmokeUniforms>.stride, index: 0)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6)
            encoder.endEncoding()

            commandBuffer.addCompletedHandler { _ in
                semaphore.signal()
            }
            commandBuffer.present(drawable)
            commandBuffer.commit()
            committed = true
        }

        private static func resolvedColors(for palette: CaptureGlowPalette) -> (core: SIMD3<Float>, glow: SIMD3<Float>) {
            if palette.isDarkCore {
                // Obsidian: deep smoky ink body + shimmering liquid-silver silk veins.
                return (
                    core: srgbComponents(palette.glowNSColor),
                    glow: srgbComponents(palette.coreNSColor)
                )
            }
            return (
                core: srgbComponents(palette.coreNSColor),
                glow: srgbComponents(palette.glowNSColor)
            )
        }

        private static func srgbComponents(_ color: NSColor) -> SIMD3<Float> {
            let converted = color.usingColorSpace(.sRGB) ?? color
            return SIMD3<Float>(
                Float(converted.redComponent),
                Float(converted.greenComponent),
                Float(converted.blueComponent)
            )
        }

        private static func addFallbackSmokeWisps(
            in root: CALayer,
            rect: CGRect,
            profile: Profile,
            palette: CaptureGlowPalette,
            scale: CGFloat
        ) {
            guard let sprite = fallbackMistSprite(for: palette) else { return }
            let count = min(14, 5 + profile.dismissedCount * 3)
            let center = CGPoint(x: rect.midX, y: rect.midY)
            let now = CACurrentMediaTime()
            let driftTiming = CAMediaTimingFunction(controlPoints: 0.14, 0.88, 0.28, 1.0)

            for index in 0..<count {
                let angle = (Double(index) / Double(count)) * .pi * 2
                let cosA = CGFloat(cos(angle))
                let sinA = CGFloat(sin(angle))
                let start = CGPoint(
                    x: center.x + cosA * rect.width * 0.36,
                    y: center.y + sinA * rect.height * 0.36
                )
                let end = CGPoint(
                    x: start.x + cosA * profile.reach * 0.55,
                    y: start.y + sinA * profile.reach * 0.4 + profile.rise * 0.8
                )
                let diameter = max(44, profile.reach * 1.45)

                let layer = CALayer()
                layer.contents = sprite
                layer.contentsScale = scale
                layer.bounds = CGRect(x: 0, y: 0, width: diameter, height: diameter)
                layer.position = start
                layer.opacity = 0

                let move = CABasicAnimation(keyPath: "position")
                move.fromValue = NSValue(point: start)
                move.toValue = NSValue(point: end)
                move.timingFunction = driftTiming

                let grow = CABasicAnimation(keyPath: "transform.scale")
                grow.fromValue = 0.78
                grow.toValue = 1.95
                grow.timingFunction = driftTiming

                let peak = min(0.32, 0.18 * profile.density)
                let fade = CAKeyframeAnimation(keyPath: "opacity")
                fade.values = [Float(0), peak, peak * 0.6, Float(0)]
                fade.keyTimes = [0, 0.14, 0.45, 1.0]

                let group = CAAnimationGroup()
                group.animations = [move, grow, fade]
                group.beginTime = now
                group.duration = profile.smokeDuration
                group.fillMode = .both
                group.isRemovedOnCompletion = false

                root.addSublayer(layer)
                layer.add(group, forKey: "fallbackSmoke")
            }
        }

        private static func fallbackMistSprite(for palette: CaptureGlowPalette) -> CGImage? {
            let size = 96
            let colorSpace = CGColorSpaceCreateDeviceRGB()
            guard let context = CGContext(
                data: nil,
                width: size,
                height: size,
                bitsPerComponent: 8,
                bytesPerRow: size * 4,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return nil }
            let tint = palette.isDarkCore ? palette.glowNSColor : palette.glowNSColor
            let colors: [CGColor] = [
                tint.withAlphaComponent(0.62).cgColor,
                tint.withAlphaComponent(0.26).cgColor,
                tint.withAlphaComponent(0.0).cgColor
            ]
            let locations: [CGFloat] = [0.0, 0.46, 1.0]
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
            return context.makeImage()
        }
    }

    /// Live smoke sessions currently animating; removed automatically on completion.
    private static var live: [BurstSession] = []
    private static var burstSequence: Int = 0

    // MARK: - Testing Hooks

    static var activeWindowCountForTesting: Int { live.count }
    static var isMetalActiveForTesting: Bool { live.contains { $0.usesMetal } }
    static private(set) var lastTriggeredProfileForTesting: Profile?
    static private(set) var lastTriggeredCardCountForTesting: Int = 0

    static func resetTestingState() {
        dismissAll()
        lastTriggeredProfileForTesting = nil
        lastTriggeredCardCountForTesting = 0
    }

    // MARK: - Public API

    /// Immediately clears all active dismissal smoke overlays (e.g. right before a capture).
    static func dismissAll() {
        guard !live.isEmpty else { return }
        for session in live {
            session.cancel()
        }
        live.removeAll()
        CATransaction.flush()
    }

    /// Triggers a count-scaled shisha-smoke dismissal veil across `cards` (in screen coordinates).
    /// All cards should belong to the same display; multi-display batches call this once per screen.
    static func show(
        cards: [CardBurst],
        dismissedCount: Int? = nil,
        theme: CaptureGlowTheme? = nil,
        settings: AppSettings = AppSettings()
    ) {
        guard settings.quickAccessDismissEffectEnabled else { return }
        let validCards = cards.filter { $0.rect.width >= 4 && $0.rect.height >= 4 }
        guard let first = validCards.first else { return }

        let count = max(1, dismissedCount ?? validCards.count)
        let profile = Profile.forDismissedCount(count)
        lastTriggeredProfileForTesting = profile
        lastTriggeredCardCountForTesting = validCards.count

        let unionRect = validCards.dropFirst().reduce(first.rect) { $0.union($1.rect) }
        // Match the tray silhouette gently so ambient tray smoke hands off seamlessly into dismissal smoke.
        let smokeSourceRect = count >= 2
            ? unionRect.insetBy(dx: -CardTray.padding * 0.65, dy: -CardTray.padding * 0.65)
            : unionRect.insetBy(dx: -6, dy: -6)

        guard let (window, screen) = makeWindow(around: smokeSourceRect, margin: profile.windowMargin) else {
            return
        }

        let origin = window.frame.origin
        let localRect = smokeSourceRect.offsetBy(dx: -origin.x, dy: -origin.y)
        let cornerRadius = count >= 2 ? CardTray.cornerRadius : CaptureCardStack.photoCornerRadius + 6
        let palette = theme.map(CaptureGlowPalette.init(theme:)) ?? .currentScreenshot
        let maxDelay = validCards.map(\.delay).max() ?? 0

        burstSequence &+= 1
        let seed = Float((burstSequence * 17) % 113) * 0.37 + 1.4

        var sessionRef: BurstSession?
        let session = BurstSession(
            window: window,
            screen: screen,
            unionLocalRect: localRect,
            cornerRadius: cornerRadius,
            profile: profile,
            palette: palette,
            seed: seed,
            maxCardDelay: maxDelay
        ) {
            live.removeAll { $0 === sessionRef }
        }
        sessionRef = session
        live.append(session)
    }

    // MARK: - Overlay Window

    private static func makeWindow(around rect: CGRect, margin: CGFloat) -> (NSWindow, NSScreen)? {
        guard rect.width >= 4 || rect.height >= 4 else { return nil }
        let hitRect = rect.insetBy(dx: -1, dy: -1)
        guard let screen = NSScreen.screens.first(where: { $0.frame.intersects(hitRect) }) else {
            return nil
        }

        // Extra top headroom so buoyant rising shisha smoke never clips at the upper edge.
        let topExtra: CGFloat = 34
        let frame = CGRect(
            x: rect.minX - margin,
            y: rect.minY - margin * 0.72,
            width: rect.width + margin * 2,
            height: rect.height + margin * 1.72 + topExtra
        ).integral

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
        guard view.layer != nil else { return nil }

        window.orderFrontRegardless()
        return (window, screen)
    }

    // MARK: - Embedded Metal Shader (Pattern A: Rising & Swaying Shisha Dissolve)

    private nonisolated static let metalShaderSource = """
    #include <metal_stdlib>
    using namespace metal;

    struct VertexOut {
        float4 position [[position]];
        float2 uv;
    };

    struct DismissSmokeUniforms {
        float2 resolution;
        float2 boxCenter;
        float2 boxHalfSize;
        float4 coreColor;
        float4 glowColor;
        float boxRadius;
        float time;
        float age;
        float duration;
        float reach;
        float rise;
        float density;
        float fillWeight;
        float swirlBoost;
        float darkCore;
        float rainbow;
        float seed;
    };

    vertex VertexOut dismissSmokeVertex(uint vid [[vertex_id]]) {
        constexpr float2 quad[6] = {
            float2(-1.0, -1.0),
            float2( 1.0, -1.0),
            float2(-1.0,  1.0),
            float2(-1.0,  1.0),
            float2( 1.0, -1.0),
            float2( 1.0,  1.0),
        };
        float2 pos = quad[vid];
        VertexOut out;
        out.position = float4(pos, 0.0, 1.0);
        // Bottom-left = (0, 0), top-right = (1, 1) matching AppKit bottom-up coordinates.
        out.uv = pos * 0.5 + 0.5;
        return out;
    }

    static inline float hash21(float2 p) {
        p = fract(p * float2(123.34, 456.21));
        p += dot(p, p + 45.32);
        return fract(p.x * p.y);
    }

    static inline float valueNoise(float2 p) {
        float2 i = floor(p);
        float2 f = fract(p);
        float2 u = f * f * (3.0 - 2.0 * f);
        float a = hash21(i);
        float b = hash21(i + float2(1.0, 0.0));
        float c = hash21(i + float2(0.0, 1.0));
        float d = hash21(i + float2(1.0, 1.0));
        return mix(mix(a, b, u.x), mix(c, d, u.x), u.y);
    }

    static inline float fbm(float2 p) {
        const float2x2 rot = float2x2(0.80, -0.60, 0.60, 0.80);
        float value = 0.0;
        float amp = 0.52;
        for (int i = 0; i < 4; ++i) {
            value += amp * valueNoise(p);
            p = rot * p * 2.03 + float2(11.3, 7.7);
            amp *= 0.5;
        }
        return value;
    }

    static inline float sdRoundBox(float2 p, float2 b, float r) {
        float2 q = abs(p) - b + float2(r);
        return min(max(q.x, q.y), 0.0) + length(max(q, 0.0)) - r;
    }

    static inline float3 spectrumColor(float t) {
        float3 a = float3(0.56, 0.56, 0.60);
        float3 b = float3(0.44, 0.44, 0.40);
        float3 c = float3(1.0, 1.0, 1.0);
        float3 d = float3(0.00, 0.33, 0.67);
        return a + b * cos(6.2831853 * (c * t + d));
    }

    fragment float4 dismissSmokeFragment(VertexOut in [[stage_in]],
                                         constant DismissSmokeUniforms &u [[buffer(0)]]) {
        float n = clamp(u.age / max(u.duration, 0.01), 0.0, 1.0);
        if (n >= 1.0) {
            return float4(0.0);
        }

        float2 px = in.uv * u.resolution;
        float2 p = px - u.boxCenter;

        // Smooth organic rise + gentle shisha sway as the smoke unwinds.
        float easeOut = 1.0 - pow(1.0 - n, 2.6);
        float easeCurl = 1.0 - pow(1.0 - n, 1.8);
        float2 drift = float2(sin(n * 3.2 + u.seed) * 8.0 + n * 6.0, u.rise * easeOut);
        float2 pd = p - drift;

        float2 halfGrow = u.boxHalfSize + float2(u.reach * 0.36 * easeOut, u.reach * 0.28 * easeOut);
        float d = sdRoundBox(pd, halfGrow, u.boxRadius + 14.0 * easeOut);

        float maxReach = u.reach * 1.55 + 36.0;
        if (d > maxReach) {
            return float4(0.0);
        }

        // Two-stage domain-warped fBM curling shisha smoke (identical DNA to CardTraySmokeLayer).
        float t = u.time;
        float swirlAmp = 2.35 + n * u.swirlBoost;
        float2 qc = pd * 0.0115 + float2(u.seed * 0.23, u.seed * 0.17);
        float2 flow = float2(t * 0.07, -t * 0.34);

        float2 q = float2(
            fbm(qc * 1.38 + flow),
            fbm(qc * 1.38 + float2(5.2, 1.3) + float2(-flow.x * 0.6, flow.y * 0.85))
        );
        float2 r = float2(
            fbm(qc * 1.58 + swirlAmp * q + float2(1.7, 9.2) + flow * 1.2),
            fbm(qc * 1.58 + swirlAmp * q + float2(8.3, 2.8) + float2(-flow.x * 0.5, flow.y))
        );
        float f = fbm(qc * 1.45 + (swirlAmp * 0.92) * r + flow * 0.75);

        // Erode from soft shisha body into delicate curling silk tendrils before vanishing.
        float ridge = 1.0 - abs(2.0 * f - 1.0);
        float silk = pow(clamp(ridge, 0.0, 1.0), 2.1 + n * 1.2);
        float erodeLo = mix(0.20, 0.56, pow(n, 1.15));
        float erodeHi = mix(0.76, 0.94, n);
        float cloudBody = smoothstep(erodeLo, erodeHi, f);
        float wispMix = mix(0.45, 0.84, n);
        float smokeTex = mix(cloudBody * 0.88, silk * 1.22, wispMix);

        // Organic heavily-warped boundary — zero sharp glowing box edge.
        float reach = u.reach * (0.45 + 0.85 * easeOut);
        float warpAmt = (r.x - 0.45) * (reach * 1.35 + 24.0) + (q.y - 0.46) * 26.0 * easeCurl;
        float dWarped = d - warpAmt;

        float edgeFade = 1.0 - smoothstep(-18.0, reach, dWarped);
        float outerCap = 1.0 - smoothstep(reach * 0.75, reach * 1.55, d);
        float hollow = mix(0.86, 0.48, smoothstep(-u.boxHalfSize.x * 0.65, -4.0, -abs(d)) * n);
        float mask = edgeFade * outerCap * mix(0.72, 1.0, u.fillWeight) * hollow;

        // Clean bloom-in as the card disappears, then silky shisha fade-out.
        float envIn = smoothstep(0.0, 0.13, n);
        float envOut = pow(1.0 - n, 1.72);
        float puffBoost = 1.0 + 0.30 * exp(-n * 5.0);

        float smoke = mask * (0.16 + 1.25 * smokeTex) * envIn * envOut * puffBoost * u.density;

        float3 glowCol = u.glowColor.rgb;
        float3 coreCol = u.coreColor.rgb;
        if (u.rainbow > 0.5) {
            float ang = atan2(pd.y, pd.x) / 6.2831853 + 0.5;
            float shift = ang + t * 0.09 + r.x * 0.28;
            glowCol = spectrumColor(shift);
            coreCol = mix(glowCol, float3(1.0), 0.38);
        }

        float3 smokeCol;
        if (u.darkCore > 0.5) {
            smokeCol = mix(glowCol, coreCol, clamp(silk * 0.85, 0.0, 1.0));
        } else {
            // Pure matte-silky shisha vapor without neon flash glare.
            smokeCol = mix(glowCol * 0.92, coreCol, clamp(silk * 0.68, 0.0, 1.0));
        }

        float alpha = clamp(smoke * (u.darkCore > 0.5 ? 0.74 : 0.68), 0.0, 0.84);
        return float4(clamp(smokeCol, 0.0, 1.0) * alpha, alpha);
    }
    """
}
