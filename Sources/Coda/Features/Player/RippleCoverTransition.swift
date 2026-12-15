// SPDX-License-Identifier: GPL-3.0-only
// Ripple cover transition for automatic song changes.
//
// Effect ported from eujinco/ripple-image-transition
// (https://github.com/eujinco/ripple-image-transition, MIT License,
// Copyright Eujin Nam). The original is a SwiftUI + Metal sample built on
// iOS 17-only SwiftUI shader APIs (ShaderLibrary, layerEffect,
// keyframeAnimator); Heartbeat targets iOS 16, so the same two shaders
// (Ripple.metal, TransitionReveal.metal) run here through a direct
// MetalKit pipeline instead — same math, same default parameters, same
// transition semantics. No sample media from that repository is used:
// both covers are Heartbeat's own artwork images. See also
// ThirdPartyNotices/RippleImageTransition.md.
//
// Original semantics, kept:
// - One origin per transition. Automatic song changes have no tap point,
//   so the origin is the cover centre; the ripple and the reveal both
//   start from that same point.
// - A new trigger while a transition runs is ignored: the in-flight
//   transition is never restarted or cut short. The player page remembers
//   the newest cover and transitions to it after the running one ends.
// - The new cover is committed only after the reveal duration has
//   elapsed (see the .task(id:) in IMusicPlayerPage).

import MetalKit
import QuartzCore
import SwiftUI
import os

/// Parameters for one ripple transition. The defaults are taken
/// verbatim from the original sample: RippleDefaults.standard
/// (duration 2.0, amplitude 25, frequency 20, decay 3.5, speed 1200)
/// and TransitionRevealTuning.standard (duration 0.45, feather 100).
/// 水波纹 uses these fixed values; 水波纹2.0 overrides strength
/// (amplitude), density (frequency), duration and softness
/// (feather) from the settings sliders.
struct RippleCoverTransitionTuning: Equatable {
    /// Full ripple length; the overlay is removed when this elapses.
    var rippleDuration: TimeInterval = 2.0
    var rippleAmplitude: Double = 25
    var rippleFrequency: Double = 20
    var rippleDecay: Double = 3.5
    var rippleSpeed: Double = 1200
    /// The new cover is fully revealed (and committed) after this
    /// long; never longer than the ripple itself.
    var revealDuration: TimeInterval { min(0.45, rippleDuration) }
    var revealFeather: CGFloat = 100

    /// Fixed-parameter 水波纹.
    static let standard = RippleCoverTransitionTuning()
}

/// One automatic song-change cover transition: from the cover currently
/// on screen to the new song's cover.
struct RippleCoverTransition {
    let id = UUID()
    let fromImage: PlatformImage
    let toImage: PlatformImage
    let sourceKey: String?
    let toTrackID: Int
    var tuning: RippleCoverTransitionTuning = .standard
}

#if os(iOS)
/// Direct Metal pipeline for the ripple transition, following the
/// ArtworkFlowRenderer pattern in this same folder: the shader is
/// compiled from a source string at runtime, so no bundled .metal file
/// or metallib lookup is needed, and it works on iOS 16 without
/// SwiftUI's iOS 17+ layerEffect.
final class RippleCoverTransitionRenderer: @unchecked Sendable {
    private static let logger = Logger(subsystem: "wow.caicai.coda", category: "RippleCoverTransition")

    // Creating the first device/library/pipeline can take hundreds of
    // milliseconds; even the first caller only creates a task, so
    // compilation never runs on the UI thread.
    private static let preparation = Task.detached(priority: .userInitiated) { RippleCoverTransitionRenderer() }
    static func prepared() async -> RippleCoverTransitionRenderer { await preparation.value }

    let device: MTLDevice?
    private let queue: MTLCommandQueue?
    private let pipeline: MTLRenderPipelineState?

    var isAvailable: Bool { pipeline != nil && queue != nil }

    private init() {
        let device = MTLCreateSystemDefaultDevice()
        self.device = device
        queue = device?.makeCommandQueue()
        do {
            let library = try device?.makeLibrary(source: Self.shader, options: nil)
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = library?.makeFunction(name: "rippleCoverVertex")
            descriptor.fragmentFunction = library?.makeFunction(name: "rippleCoverFragment")
            descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
            pipeline = try device?.makeRenderPipelineState(descriptor: descriptor)
        } catch {
            pipeline = nil
            Self.logger.error("Ripple cover pipeline failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Creates the Metal texture for one cover. The bytes must be BGRA
    /// to match the .bgra8Unorm pipeline, so the CGImage is first drawn
    /// into an explicit BGRA bitmap instead of being handed to
    /// MTKTextureLoader: the thumbnails ImageCache hands us do not
    /// always arrive in the byte layout the loader assumes (their first
    /// byte is the ignored alpha, so the loader reads it as blue and
    /// the whole cover turns purple while the ripple runs — skin and
    /// red hair go blue, and the colour only comes back once the ripple
    /// overlay is removed and the plain SwiftUI image shows again).
    /// Drawing into a known BGRA context makes the bytes match the
    /// texture format exactly, whatever the source layout or colour
    /// space was. Falls back to the loader if the context can't be made.
    func texture(from image: CGImage) throws -> MTLTexture? {
        guard let device else { return nil }
        let width = image.width
        let height = image.height
        if width > 0, height > 0,
           let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                   bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                   bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) {
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            if let data = context.data {
                let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                    pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
                descriptor.usage = .shaderRead
                if let texture = device.makeTexture(descriptor: descriptor) {
                    texture.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0,
                                    withBytes: data, bytesPerRow: width * 4)
                    return texture
                }
            }
        }
        return try MTKTextureLoader(device: device).newTexture(cgImage: image, options: [
            .SRGB: false, .textureUsage: NSNumber(value: MTLTextureUsage.shaderRead.rawValue),
        ])
    }

    func render(
        drawable: CAMetalDrawable,
        pass: MTLRenderPassDescriptor,
        from: MTLTexture,
        to: MTLTexture,
        uniforms: Uniforms
    ) {
        guard let pipeline, let queue else { return }
        guard let command = queue.makeCommandBuffer(),
              let encoder = command.makeRenderCommandEncoder(descriptor: pass) else { return }
        var uniforms = uniforms
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 0)
        encoder.setFragmentTexture(from, index: 0)
        encoder.setFragmentTexture(to, index: 1)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        command.present(drawable)
        command.commit()
    }

    /// Mirror of the MSL RippleCoverUniforms below; field order and
    /// types must stay in sync.
    struct Uniforms {
        var size: SIMD2<Float>
        var origin: SIMD2<Float>
        var time: Float
        var amplitude: Float
        var frequency: Float
        var decay: Float
        var speed: Float
        var revealDuration: Float
        var maxRadius: Float
        var feather: Float
        var oldAspect: Float
        var newAspect: Float
    }

    /// The largest radius the reveal must reach to cover the whole
    /// cover from the origin — the farthest corner, plus the feather,
    /// exactly like TransitionRevealModifier.maxRadius in the original.
    static func maxRadius(for size: CGSize, origin: CGPoint, feather: CGFloat) -> CGFloat {
        let safeFeather = max(feather, 0.0001)
        let corners = [
            CGPoint(x: 0, y: 0),
            CGPoint(x: size.width, y: 0),
            CGPoint(x: 0, y: size.height),
            CGPoint(x: size.width, y: size.height),
        ]
        let farthest = corners.map { hypot($0.x - origin.x, $0.y - origin.y) }.max() ?? 0
        return farthest + safeFeather
    }

    /// The original's soft amplitude ceiling (RippleModifier): keep the
    /// UI range expressive but compress the expensive upper tail before
    /// it reaches sampling. At the standard amplitude 25 this is a
    /// no-op (25 < 48).
    static func effectiveAmplitude(_ amplitude: Double) -> Double {
        let safeAmplitude = max(amplitude, 0)
        let softCap = 48.0
        guard safeAmplitude > softCap else { return safeAmplitude }
        return softCap + (safeAmplitude - softCap) * 0.35
    }

    /// The two original shaders (Ripple.metal, TransitionReveal.metal)
    /// composed into one fragment pass, in the same order the original
    /// composes them: the reveal is a colour effect on the new cover,
    /// the ripple a layer effect on the composite. The reveal alpha is
    /// evaluated at the undisplaced position and the two covers are
    /// sampled at the ripple-displaced position; the reveal feather
    /// (100pt) is much wider than the largest ripple displacement
    /// (25pt), so the two orders are visually identical.
    private static let shader = """
    #include <metal_stdlib>
    using namespace metal;

    struct RippleCoverVertexOut {
        float4 position [[position]];
        float2 uv;
    };

    struct RippleCoverUniforms {
        float2 size;
        float2 origin;
        float time;
        float amplitude;
        float frequency;
        float decay;
        float speed;
        float revealDuration;
        float maxRadius;
        float feather;
        float oldAspect;
        float newAspect;
    };

    vertex RippleCoverVertexOut rippleCoverVertex(uint id [[vertex_id]]) {
        float2 p = float2((id << 1) & 2, id & 2);
        RippleCoverVertexOut out;
        out.position = float4(p * 2.0 - 1.0, 0.0, 1.0);
        out.uv = float2(p.x, 1.0 - p.y);
        return out;
    }

    // Aspect-fill UV, matching SwiftUI's .aspectRatio(contentMode: .fill):
    // the texture is scaled to cover the view and cropped, centred.
    float2 rippleCoverFillUV(float2 uv, float imageAspect, float2 size) {
        float viewAspect = size.x / size.y;
        if (imageAspect > viewAspect) {
            float fraction = viewAspect / imageAspect;
            return float2(0.5 + (uv.x - 0.5) * fraction, uv.y);
        }
        float fraction = imageAspect / viewAspect;
        return float2(uv.x, 0.5 + (uv.y - 0.5) * fraction);
    }

    fragment float4 rippleCoverFragment(
        RippleCoverVertexOut in [[stage_in]],
        texture2d<float> oldTexture [[texture(0)]],
        texture2d<float> newTexture [[texture(1)]],
        constant RippleCoverUniforms &u [[buffer(0)]]
    ) {
        constexpr sampler sampling(coord::normalized, address::clamp_to_edge, filter::linear);
        float2 position = in.uv * u.size;
        float2 delta = position - u.origin;
        float distance = length(delta);
        float safeSpeed = max(fabs(u.speed), 0.0001);
        float delay = distance / safeSpeed;
        float t = max(0.0, u.time - delay);
        float rippleAmount = u.amplitude * sin(u.frequency * t) * exp(-u.decay * t);
        float2 direction = distance > 0.0001 ? (delta / distance) : float2(0.0);
        float2 samplePosition = position + rippleAmount * direction;
        float2 sampleUV = samplePosition / u.size;
        float safeDuration = max(u.revealDuration, 0.0001);
        float progress = clamp(u.time / safeDuration, 0.0, 1.0);
        float radius = progress * u.maxRadius;
        float d = distance;
        float alpha = smoothstep(radius + u.feather, radius - u.feather, d);
        float4 oldColor = oldTexture.sample(sampling, rippleCoverFillUV(sampleUV, u.oldAspect, u.size));
        float4 newColor = newTexture.sample(sampling, rippleCoverFillUV(sampleUV, u.newAspect, u.size));
        float4 color = mix(oldColor, newColor, alpha);
        float safeAmplitude = max(fabs(u.amplitude), 0.0001);
        color.rgb += 0.3 * (rippleAmount / safeAmplitude) * color.a;
        return color;
    }
    """
}
#else
/// macOS stub: the ripple transition is iOS-only; isAvailable is false
/// so the player page always takes the direct-set path.
final class RippleCoverTransitionRenderer {
    var isAvailable: Bool { false }
    static func prepared() async -> RippleCoverTransitionRenderer { RippleCoverTransitionRenderer() }
}
#endif

#if os(iOS)
/// MTKView that plays one ripple transition. The view is transparent
/// until its first frame, so the committed cover underneath shows
/// through while the pipeline or textures are still preparing.
@MainActor
final class RippleCoverTransitionNativeView: MTKView, MTKViewDelegate {
    var transition: RippleCoverTransition? {
        didSet {
            guard transition?.id != oldValue?.id else { return }
            prepareTransition()
        }
    }

    private var renderer: RippleCoverTransitionRenderer?
    private var fromTexture: MTLTexture?
    private var toTexture: MTLTexture?
    private var preparation: Task<Void, Never>?
    private var elapsed: TimeInterval = 0
    private var lastDrawTime: CFTimeInterval?

    init(transition: RippleCoverTransition) {
        super.init(frame: .zero, device: MTLCreateSystemDefaultDevice())
        colorPixelFormat = .bgra8Unorm
        preferredFramesPerSecond = 60
        enableSetNeedsDisplay = false
        isPaused = true
        isUserInteractionEnabled = false
        isOpaque = false
        backgroundColor = .clear
        delegate = self
        self.transition = transition
        prepareTransition()
    }

    required init(coder: NSCoder) { fatalError("init(coder:) is not used") }

    deinit { preparation?.cancel() }

    private func prepareTransition() {
        preparation?.cancel()
        fromTexture = nil
        toTexture = nil
        renderer = nil
        elapsed = 0
        lastDrawTime = nil
        isPaused = true
        guard let transition else { return }
        preparation = Task { [weak self] in
            let renderer = await RippleCoverTransitionRenderer.prepared()
            guard !Task.isCancelled, let self, self.transition?.id == transition.id,
                  renderer.isAvailable else { return }
            guard let fromCG = transition.fromImage.cgImageRef,
                  let toCG = transition.toImage.cgImageRef else { return }
            let fromTexture = try? renderer.texture(from: fromCG)
            let toTexture = try? renderer.texture(from: toCG)
            guard !Task.isCancelled, self.transition?.id == transition.id,
                  let fromTexture, let toTexture else { return }
            self.renderer = renderer
            self.fromTexture = fromTexture
            self.toTexture = toTexture
            self.elapsed = 0
            self.lastDrawTime = nil
            self.isPaused = false
        }
    }

    // MARK: - MTKViewDelegate

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        guard let renderer, let fromTexture, let toTexture else { return }
        let now = CACurrentMediaTime()
        if let lastDrawTime {
            // Clamp the step so backgrounding pauses the wave instead of
            // jumping it forward (same clamp as the fluid background).
            elapsed += min(max(now - lastDrawTime, 0), 0.1)
        }
        lastDrawTime = now
        guard elapsed < (transition?.tuning.rippleDuration ?? RippleCoverTransitionTuning.standard.rippleDuration) else {
            isPaused = true
            return
        }
        guard let drawable = view.currentDrawable,
              let pass = view.currentRenderPassDescriptor else { return }
        pass.colorAttachments[0].loadAction = .dontCare
        let size = bounds.size
        guard size.width > 0, size.height > 0 else { return }
        // Automatic song changes have no tap point: the origin is the
        // cover centre, and the ripple and the reveal start from it.
        let origin = CGPoint(x: size.width / 2, y: size.height / 2)
        let tuning = transition?.tuning ?? .standard
        let uniforms = RippleCoverTransitionRenderer.Uniforms(
            size: SIMD2(Float(size.width), Float(size.height)),
            origin: SIMD2(Float(origin.x), Float(origin.y)),
            time: Float(elapsed),
            amplitude: Float(RippleCoverTransitionRenderer.effectiveAmplitude(tuning.rippleAmplitude)),
            frequency: Float(tuning.rippleFrequency),
            decay: Float(tuning.rippleDecay),
            speed: Float(tuning.rippleSpeed),
            revealDuration: Float(tuning.revealDuration),
            maxRadius: Float(RippleCoverTransitionRenderer.maxRadius(for: size, origin: origin, feather: tuning.revealFeather)),
            feather: Float(tuning.revealFeather),
            oldAspect: Float(fromTexture.width) / Float(max(fromTexture.height, 1)),
            newAspect: Float(toTexture.width) / Float(max(toTexture.height, 1)))
        renderer.render(drawable: drawable, pass: pass, from: fromTexture, to: toTexture, uniforms: uniforms)
    }
}
#endif

/// SwiftUI wrapper for one ripple transition. On macOS this renders
/// nothing: the transition is iOS-only, and the player page falls back
/// to the standard crossfade there (the renderer reports unavailable).
struct RippleCoverTransitionView: PlatformViewRepresentable {
    let transition: RippleCoverTransition

    #if os(iOS)
    func makeUIView(context: Context) -> RippleCoverTransitionNativeView {
        RippleCoverTransitionNativeView(transition: transition)
    }

    func updateUIView(_ view: RippleCoverTransitionNativeView, context: Context) {
        view.transition = transition
    }
    #else
    func makeNSView(context: Context) -> PlatformView {
        PlatformView()
    }

    func updateNSView(_ view: PlatformView, context: Context) {}
    #endif
}
