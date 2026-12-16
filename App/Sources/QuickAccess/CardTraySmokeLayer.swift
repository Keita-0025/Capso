// App/Sources/QuickAccess/CardTraySmokeLayer.swift
import AppKit
import Metal
import QuartzCore
import SharedKit

/// Real-time Metal-backed shisha-smoke veil drawn behind `CardTray`'s glowing
/// frame. Uses 2-stage domain-warped fBM to produce silky, curling ribbons of
/// theme-colored vapor that drift gently past the outer border (~24–34pt) and
/// dissolve cleanly without distracting from surrounding work.
///
/// The underlying `CAMetalLayer` is sized tightly to the animated tray rect
/// plus a generous fade margin (never the whole display), and pauses completely
/// whenever the tray is hidden, closing, or dragged.
@MainActor
final class CardTraySmokeLayer {
    /// Extra room around the tray's outer border so drifting smoke tendrils and
    /// landing puffs dissolve cleanly without ever clipping against layer edges.
    static let bleedMargin: CGFloat = 76

    /// Shared compiled Metal pipeline cached once per process.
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
                library = try device.makeLibrary(source: CardTraySmokeLayer.metalShaderSource, options: nil)
            } catch {
                assertionFailure("CardTraySmokeLayer shader compilation failed: \(error)")
                return nil
            }
            guard let vertexFn = library.makeFunction(name: "smokeVertex"),
                  let fragmentFn = library.makeFunction(name: "smokeFragment") else {
                return nil
            }
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = vertexFn
            descriptor.fragmentFunction = fragmentFn
            descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
            do {
                self.pipelineState = try device.makeRenderPipelineState(descriptor: descriptor)
            } catch {
                assertionFailure("CardTraySmokeLayer pipeline creation failed: \(error)")
                return nil
            }
            self.device = device
            self.commandQueue = commandQueue
        }
    }

    private static let sharedPipeline: SharedPipeline? = SharedPipeline()

    /// Layout must match `SmokeUniforms` in `metalShaderSource` byte-for-byte.
    private struct SmokeUniforms {
        var resolution: SIMD2<Float>
        var trayCenter: SIMD2<Float>
        var trayHalfSize: SIMD2<Float>
        var mouseLocal: SIMD2<Float>
        var coreColor: SIMD4<Float>
        var glowColor: SIMD4<Float>
        var time: Float
        var trayRadius: Float
        var hover: Float
        var puffAge: Float
        var darkCore: Float
        var rainbow: Float
        var locked: Float
        var _pad: Float = 0
    }

    /// Weak proxy so `CADisplayLink` never creates a retain cycle with `CardTraySmokeLayer`.
    @MainActor
    private final class DisplayLinkProxy: NSObject {
        weak var owner: CardTraySmokeLayer?
        init(owner: CardTraySmokeLayer) { self.owner = owner }

        @objc func step(_ link: CADisplayLink) {
            owner?.renderTick(timestamp: link.timestamp)
        }
    }

    let metalLayer: CAMetalLayer

    private let pipeline: SharedPipeline
    private let screen: NSScreen
    private let screenOrigin: CGPoint
    private let renderScale: CGFloat
    private let frameProvider: () -> CGRect?
    /// Prevents `nextDrawable()` from stalling the main run loop when GPU work
    /// for the previous frame is still in flight (for example on tall multi-card stacks).
    private let inFlightSemaphore = DispatchSemaphore(value: 1)

    private var displayLink: CADisplayLink?
    private var startTime: CFTimeInterval = CACurrentMediaTime()
    private var lastFrameTime: CFTimeInterval = CACurrentMediaTime()
    private var elapsedTime: Double = 0
    private var puffStartTime: CFTimeInterval = -100
    private var hoverTarget: Float = 0
    private var hoverValue: Float = 0
    private var lockedTarget: Float = 0
    private var lockedValue: Float = 0
    private var isRunning = false
    private var palette: CaptureGlowPalette = .currentScreenshot

    var isActiveForTesting: Bool { isRunning }
    var isDisplayLinkActiveForTesting: Bool { displayLink != nil }

    init?(screen: NSScreen, frameProvider: @escaping () -> CGRect?) {
        guard let pipeline = Self.sharedPipeline else { return nil }
        self.pipeline = pipeline
        self.screen = screen
        self.screenOrigin = screen.frame.origin
        // Soft vapor renders identically at 1.5x vs 2x Retina while cutting GPU fillrate almost in half.
        self.renderScale = min(max(screen.backingScaleFactor, 1.0), 1.5)
        self.frameProvider = frameProvider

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
        self.metalLayer = layer
    }

    func updatePalette(_ palette: CaptureGlowPalette) {
        self.palette = palette
        if isRunning {
            renderSingleFrame()
        }
    }

    func setHovering(_ hovering: Bool) {
        hoverTarget = hovering ? 1.0 : 0.0
    }

    func setLocked(_ locked: Bool) {
        lockedTarget = locked ? 1.0 : 0.0
    }

    /// Triggers a soft shisha exhale bloom synchronized with a landing card's flash.
    func triggerLandingPuff(after delay: CFTimeInterval) {
        puffStartTime = CACurrentMediaTime() + max(0, delay)
    }

    func start() {
        metalLayer.isHidden = false
        guard !isRunning else { return }
        isRunning = true
        let now = CACurrentMediaTime()
        lastFrameTime = now
        if startTime == 0 { startTime = now }

        let proxy = DisplayLinkProxy(owner: self)
        let link = screen.displayLink(target: proxy, selector: #selector(DisplayLinkProxy.step(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
        link.add(to: .main, forMode: .common)
        displayLink = link
        // Draw one frame immediately so the veil is visible on the very first composite.
        renderSingleFrame()
    }

    func pause(hideLayer: Bool = false) {
        displayLink?.invalidate()
        displayLink = nil
        isRunning = false
        if hideLayer {
            metalLayer.isHidden = true
        }
    }

    func stop() {
        pause(hideLayer: true)
        hoverTarget = 0
        hoverValue = 0
        lockedTarget = 0
        lockedValue = 0
        puffStartTime = -100
    }

    private func renderTick(timestamp: CFTimeInterval) {
        guard isRunning else { return }
        let now = CACurrentMediaTime()
        let dt = min(max(now - lastFrameTime, 0), 0.1)
        lastFrameTime = now
        elapsedTime += dt
        let ease = Float(min(1.0, dt * 8.5))
        hoverValue += (hoverTarget - hoverValue) * ease
        lockedValue += (lockedTarget - lockedValue) * ease
        renderSingleFrame()
    }

    private func renderSingleFrame() {
        guard let localRect = frameProvider(), !localRect.isEmpty else { return }
        guard inFlightSemaphore.wait(timeout: .now()) == .success else { return }
        var committed = false
        let semaphore = inFlightSemaphore
        defer {
            if !committed {
                semaphore.signal()
            }
        }

        let targetFrame = localRect.insetBy(dx: -Self.bleedMargin, dy: -Self.bleedMargin).integral
        let drawableWidth = max(1, Int((targetFrame.width * renderScale).rounded()))
        let drawableHeight = max(1, Int((targetFrame.height * renderScale).rounded()))

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if metalLayer.frame != targetFrame {
            metalLayer.frame = targetFrame
        }
        let targetSize = CGSize(width: drawableWidth, height: drawableHeight)
        if metalLayer.drawableSize != targetSize {
            metalLayer.drawableSize = targetSize
        }
        CATransaction.commit()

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

        let (coreRGB, glowRGB) = resolvedColors(for: palette)
        let mouseScreen = NSEvent.mouseLocation
        let mouseInLayer = SIMD2<Float>(
            Float(mouseScreen.x - screenOrigin.x - targetFrame.minX),
            Float(mouseScreen.y - screenOrigin.y - targetFrame.minY)
        )
        let trayRadius = Float(min(CardTray.cornerRadius, localRect.width / 2, localRect.height / 2))
        let now = CACurrentMediaTime()
        let puffAge = Float(now - puffStartTime)

        var uniforms = SmokeUniforms(
            resolution: SIMD2<Float>(Float(targetFrame.width), Float(targetFrame.height)),
            trayCenter: SIMD2<Float>(
                Float(localRect.midX - targetFrame.minX),
                Float(localRect.midY - targetFrame.minY)
            ),
            trayHalfSize: SIMD2<Float>(Float(localRect.width * 0.5), Float(localRect.height * 0.5)),
            mouseLocal: mouseInLayer,
            coreColor: SIMD4<Float>(coreRGB.x, coreRGB.y, coreRGB.z, 1),
            glowColor: SIMD4<Float>(glowRGB.x, glowRGB.y, glowRGB.z, 1),
            time: Float(elapsedTime),
            trayRadius: trayRadius,
            hover: hoverValue,
            puffAge: puffAge,
            darkCore: palette.isDarkCore ? 1.0 : 0.0,
            rainbow: palette.isRainbow ? 1.0 : 0.0,
            locked: lockedValue
        )

        encoder.setRenderPipelineState(pipeline.pipelineState)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<SmokeUniforms>.stride, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6)
        encoder.endEncoding()

        commandBuffer.addCompletedHandler { _ in
            semaphore.signal()
        }
        commandBuffer.present(drawable)
        commandBuffer.commit()
        committed = true
    }

    private func resolvedColors(for palette: CaptureGlowPalette) -> (core: SIMD3<Float>, glow: SIMD3<Float>) {
        if palette.isDarkCore {
            // Obsidian: deep glossy ink body + liquid-silver silk veins.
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

    private func srgbComponents(_ color: NSColor) -> SIMD3<Float> {
        let converted = color.usingColorSpace(.sRGB) ?? color
        return SIMD3<Float>(
            Float(converted.redComponent),
            Float(converted.greenComponent),
            Float(converted.blueComponent)
        )
    }

    // MARK: - Embedded Metal Shader (Pattern A: Shisha Veil)

    private nonisolated static let metalShaderSource = """
    #include <metal_stdlib>
    using namespace metal;

    struct VertexOut {
        float4 position [[position]];
        float2 uv;
    };

    struct SmokeUniforms {
        float2 resolution;
        float2 trayCenter;
        float2 trayHalfSize;
        float2 mouseLocal;
        float4 coreColor;
        float4 glowColor;
        float time;
        float trayRadius;
        float hover;
        float puffAge;
        float darkCore;
        float rainbow;
        float locked;
        float _pad;
    };

    vertex VertexOut smokeVertex(uint vid [[vertex_id]]) {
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
        // Bottom-left = (0, 0), top-right = (1, 1) matching AppKit's bottom-up coordinates.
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

    fragment float4 smokeFragment(VertexOut in [[stage_in]],
                                  constant SmokeUniforms &u [[buffer(0)]]) {
        float2 px = in.uv * u.resolution;
        float2 p = px - u.trayCenter;

        float d = sdRoundBox(p, u.trayHalfSize, u.trayRadius);

        // Quick reject pixels completely outside max smoke reach or deep inside the card photo.
        if (d > 72.0 || d < -26.0) {
            return float4(0.0);
        }

        // Subtle fluid swirl near the pointer when hovering the tray.
        float2 toMouse = px - u.mouseLocal;
        float mDist = length(toMouse);
        float swirlInfluence = u.hover * exp(-(mDist * mDist) / 4200.0);
        float2 dir = toMouse / max(mDist, 1.0);
        float2 perp = float2(-dir.y, dir.x);
        float2 swirlOffset = (dir * 12.0 + perp * 16.0) * swirlInfluence;

        // Time flows smoothly upward; locking adds a gentle upward energy lift.
        float t = u.time * (1.0 + u.locked * 0.16);
        float2 qCoord = (p + swirlOffset) * 0.012;

        // Two-stage domain warping produces silky, folded shisha smoke ribbons.
        float2 q = float2(
            fbm(qCoord * 1.45 + float2(t * 0.08, -t * 0.24)),
            fbm(qCoord * 1.45 + float2(5.2, 1.3) + float2(-t * 0.06, -t * 0.20))
        );
        float2 r = float2(
            fbm(qCoord * 1.65 + 2.35 * q + float2(1.7, 9.2) + float2(t * 0.05, -t * 0.31)),
            fbm(qCoord * 1.65 + 2.35 * q + float2(8.3, 2.8) + float2(-t * 0.07, -t * 0.25))
        );
        float f = fbm(qCoord * 1.5 + 2.15 * r + float2(0.0, -t * 0.18));

        float ridge = 1.0 - abs(2.0 * f - 1.0);
        float silk = pow(clamp(ridge, 0.0, 1.0), 2.3);
        float body = smoothstep(0.24, 0.82, f);
        float vaporTex = mix(body * 0.72, silk * 1.18, 0.52);

        // Landing puff wave (active for ~2.2s after a card lands).
        float puffEnv = 0.0;
        float puffWave = 0.0;
        if (u.puffAge >= 0.0 && u.puffAge < 3.0) {
            puffEnv = exp(-u.puffAge * 1.45) * smoothstep(0.0, 0.14, u.puffAge);
            float waveDist = (d - u.puffAge * 48.0) / 18.0;
            puffWave = exp(-(waveDist * waveDist)) * exp(-u.puffAge * 1.8) * smoothstep(0.0, 0.08, u.puffAge);
        }

        // Standard "Shisha Veil" reach: drifts ~24-34pt past the tray border and dissolves softly.
        float reach = 30.0 + u.hover * 10.0 + puffEnv * 22.0;
        float upBias = smoothstep(-u.trayHalfSize.y * 0.85, u.trayHalfSize.y * 0.95, p.y);
        float warpDist = (r.x - 0.44) * reach * 1.05 + (q.y - 0.45) * 12.0 * upBias;
        float dWarped = d - warpDist - upBias * 7.0;

        float innerMask = smoothstep(-18.0, -1.0, d);
        float outerMask = 1.0 - smoothstep(-2.0, reach, dWarped);
        float hardCap = 1.0 - smoothstep(reach * 0.85, reach * 1.42, d);
        float band = innerMask * outerMask * hardCap;

        float smoke = band * (0.28 + 1.12 * vaporTex) * (0.85 + 0.34 * u.hover + 0.52 * puffEnv);
        smoke += puffWave * (0.45 + 0.80 * silk) * smoothstep(-6.0, 8.0, d);

        float3 glowCol = u.glowColor.rgb;
        float3 coreCol = u.coreColor.rgb;
        if (u.rainbow > 0.5) {
            float ang = atan2(p.y, p.x) / 6.2831853 + 0.5;
            float shift = ang + t * 0.09 + r.x * 0.28;
            glowCol = spectrumColor(shift);
            coreCol = mix(glowCol, float3(1.0), 0.42);
        }

        float3 smokeCol;
        if (u.darkCore > 0.5) {
            // Obsidian: dark smoky ink body with shimmering liquid-silver silk veins.
            smokeCol = mix(glowCol, coreCol, clamp(silk * 0.82, 0.0, 1.0));
        } else {
            float filamentMix = clamp(silk * 0.72 + exp(-abs(d) * 0.12) * 0.30, 0.0, 1.0);
            smokeCol = mix(glowCol, coreCol, filamentMix);
        }

        float alpha = clamp(smoke * (u.darkCore > 0.5 ? 0.72 : 0.66), 0.0, 0.86);
        // Output strictly premultiplied RGBA for clean Core Animation compositing on any wallpaper.
        return float4(clamp(smokeCol, 0.0, 1.0) * alpha, alpha);
    }
    """
}
