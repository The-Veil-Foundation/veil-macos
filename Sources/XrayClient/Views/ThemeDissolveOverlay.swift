import AppKit
import Metal
import MetalKit

/// Telegram-style GPU particle dissolve for theme transitions.
///
/// Captures the pre-change window at 1× point resolution into a Metal texture.
/// Because AppKit's `NSVisualEffectView` / Liquid Glass sidebar clears its own
/// rect to `alpha = 0` during `cacheDisplay`, the shader composites the texture
/// over the old appearance's resolved background color (`fallbackBG`) inside
/// the window's rounded rect — so open sidebars dissolve seamlessly with zero
/// transparent holes or titlebar seams.
enum ThemeDissolve {
    static let overlayID = NSUserInterfaceItemIdentifier("veil.crossfade.overlay")

    /// Compiles the Metal shader library and pipelines off the main thread so
    /// the first theme switch has zero shader-compilation hitch.
    static func warmUp() {
        Task.detached(priority: .utility) {
            _ = MetalContext.shared
        }
    }

    @MainActor
    static func isFreshOverlayActive(on host: NSView) -> Bool {
        guard let existing = host.subviews.first(where: { $0.identifier == overlayID }) as? DissolveMTKView else {
            return false
        }
        return existing.elapsedProgress < 0.35
    }

    /// Captures `host` at 1× point resolution into a packed 32-bit RGBA bitmap,
    /// returning both the bitmap and the old theme's resolved sRGB background.
    @MainActor
    static func capture1x(of host: NSView,
                          window: NSWindow) -> (rep: NSBitmapImageRep, fallbackBG: SIMD4<Float>)? {
        let bounds = host.bounds
        let pw = Int(ceil(bounds.width))
        let ph = Int(ceil(bounds.height))
        guard pw > 1, ph > 1 else { return nil }

        let fallbackBG = resolvedBackgroundRGBA(for: window)

        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pw,
            pixelsHigh: ph,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: pw * 4,
            bitsPerPixel: 32
        ) else {
            guard let fallback = host.bitmapImageRepForCachingDisplay(in: bounds) else { return nil }
            host.cacheDisplay(in: bounds, to: fallback)
            return (fallback, fallbackBG)
        }
        rep.size = bounds.size
        host.cacheDisplay(in: bounds, to: rep)
        return (rep, fallbackBG)
    }

    @MainActor
    private static func resolvedBackgroundRGBA(for window: NSWindow) -> SIMD4<Float> {
        if window.backgroundColor == .black {
            return SIMD4<Float>(0, 0, 0, 1)
        }
        var rgba = SIMD4<Float>(0.12, 0.12, 0.12, 1)
        window.effectiveAppearance.performAsCurrentDrawingAppearance {
            if let rgb = NSColor.windowBackgroundColor.usingColorSpace(.sRGB) {
                rgba = SIMD4<Float>(Float(rgb.redComponent),
                                    Float(rgb.greenComponent),
                                    Float(rgb.blueComponent),
                                    1)
            }
        }
        return rgba
    }

    @MainActor
    static func install(on container: NSView,
                        above referenceView: NSView?,
                        frame: NSRect,
                        rep: NSBitmapImageRep,
                        fallbackBG: SIMD4<Float>,
                        originUV: SIMD2<Float>,
                        duration: TimeInterval = 0.50) -> DissolveHandle? {
        guard let ctx = MetalContext.shared else { return nil }
        let scale = container.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        guard frame.width > 1, frame.height > 1 else { return nil }
        guard let texture = makeTexture(from: rep, device: ctx.device) else { return nil }

        let clampedUV = SIMD2<Float>(min(max(originUV.x, 0), 1), min(max(originUV.y, 0), 1))
        let view = DissolveMTKView(
            frame: frame,
            context: ctx,
            texture: texture,
            fallbackBG: fallbackBG,
            originUV: clampedUV,
            backingScale: Float(scale),
            duration: duration
        )
        view.identifier = overlayID
        view.autoresizingMask = [.width, .height]
        container.addSubview(view, positioned: .above, relativeTo: referenceView)
        view.draw()
        return DissolveHandle(view: view)
    }

    @MainActor
    final class DissolveHandle {
        private weak var view: DissolveMTKView?
        fileprivate init(view: DissolveMTKView) { self.view = view }
        func begin() { view?.beginAnimation() }
    }

    /// Uploads `rep` directly into a Metal texture without an intermediate
    /// `CGContext.draw` copy.
    private static func makeTexture(from rep: NSBitmapImageRep, device: MTLDevice) -> MTLTexture? {
        let width = rep.pixelsWide
        let height = rep.pixelsHigh
        guard width > 0, height > 0 else { return nil }

        let fmt = rep.bitmapFormat
        let isSimple32 = rep.bitsPerPixel == 32
            && rep.samplesPerPixel == 4
            && !rep.isPlanar
            && !fmt.contains(.floatingPointSamples)
            && !fmt.contains(.sixteenBitBigEndian)
            && !fmt.contains(.sixteenBitLittleEndian)

        if isSimple32, let base = rep.bitmapData {
            let isBGRA = fmt.contains(.alphaFirst) && fmt.contains(.thirtyTwoBitLittleEndian)
            let isRGBA = !fmt.contains(.alphaFirst) && !fmt.contains(.thirtyTwoBitLittleEndian)
            if isBGRA || isRGBA {
                let desc = MTLTextureDescriptor.texture2DDescriptor(
                    pixelFormat: isBGRA ? .bgra8Unorm : .rgba8Unorm,
                    width: width,
                    height: height,
                    mipmapped: false
                )
                desc.usage = [.shaderRead]
                guard let tex = device.makeTexture(descriptor: desc) else { return nil }
                tex.replace(
                    region: MTLRegionMake2D(0, 0, width, height),
                    mipmapLevel: 0,
                    withBytes: base,
                    bytesPerRow: rep.bytesPerRow
                )
                return tex
            }
        }

        guard let cgImage = rep.cgImage else { return nil }
        let bytesPerRow = width * 4
        var pixels = [UInt8](repeating: 0, count: bytesPerRow * height)
        let colorSpace = cgImage.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard let cgCtx = CGContext(
            data: &pixels,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else { return nil }
        cgCtx.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))

        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm,
            width: width,
            height: height,
            mipmapped: false
        )
        desc.usage = [.shaderRead]
        guard let tex = device.makeTexture(descriptor: desc) else { return nil }
        pixels.withUnsafeBytes { raw in
            guard let ptr = raw.baseAddress else { return }
            tex.replace(
                region: MTLRegionMake2D(0, 0, width, height),
                mipmapLevel: 0,
                withBytes: ptr,
                bytesPerRow: bytesPerRow
            )
        }
        return tex
    }
}

// MARK: - Uniforms & Shaders

private struct DissolveUniforms {
    var fallbackBG: SIMD4<Float>
    var resolution: SIMD2<Float>
    var originUV: SIMD2<Float>
    var progress: Float
    var cellSizePx: Float
    var particleStepPx: Float
    var gridCols: UInt32
    var gridRows: UInt32
    var scale: Float
}

private final class MetalContext: @unchecked Sendable {
    static let shared: MetalContext? = MetalContext()

    let device: MTLDevice
    let queue: MTLCommandQueue
    let quadPipeline: MTLRenderPipelineState
    let particlePipeline: MTLRenderPipelineState

    private init?() {
        guard let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue() else { return nil }

        guard let library = try? device.makeLibrary(source: Self.shaderSource, options: nil),
              let quadVert = library.makeFunction(name: "quadVertex"),
              let quadFrag = library.makeFunction(name: "quadFragment"),
              let partVert = library.makeFunction(name: "particleVertex"),
              let partFrag = library.makeFunction(name: "particleFragment") else {
            return nil
        }

        let quadDesc = MTLRenderPipelineDescriptor()
        quadDesc.vertexFunction = quadVert
        quadDesc.fragmentFunction = quadFrag
        quadDesc.colorAttachments[0].pixelFormat = .bgra8Unorm
        Self.configurePremultipliedBlend(quadDesc.colorAttachments[0])

        let partDesc = MTLRenderPipelineDescriptor()
        partDesc.vertexFunction = partVert
        partDesc.fragmentFunction = partFrag
        partDesc.colorAttachments[0].pixelFormat = .bgra8Unorm
        Self.configurePremultipliedBlend(partDesc.colorAttachments[0])

        guard let quadPipeline = try? device.makeRenderPipelineState(descriptor: quadDesc),
              let particlePipeline = try? device.makeRenderPipelineState(descriptor: partDesc) else {
            return nil
        }

        self.device = device
        self.queue = queue
        self.quadPipeline = quadPipeline
        self.particlePipeline = particlePipeline
    }

    private static func configurePremultipliedBlend(_ att: MTLRenderPipelineColorAttachmentDescriptor) {
        att.isBlendingEnabled = true
        att.rgbBlendOperation = .add
        att.alphaBlendOperation = .add
        att.sourceRGBBlendFactor = .one
        att.destinationRGBBlendFactor = .oneMinusSourceAlpha
        att.sourceAlphaBlendFactor = .one
        att.destinationAlphaBlendFactor = .oneMinusSourceAlpha
    }

    private static let shaderSource = """
    #include <metal_stdlib>
    using namespace metal;

    struct Uniforms {
        float4 fallbackBG;
        float2 resolution;
        float2 originUV;
        float progress;
        float cellSizePx;
        float particleStepPx;
        uint gridCols;
        uint gridRows;
        float scale;
    };

    struct QuadOut {
        float4 position [[position]];
        float2 uv;
    };

    struct ParticleOut {
        float4 position [[position]];
        float pointSize [[point_size]];
        float4 color;
    };

    static inline float hash21(float2 p) {
        p = fract(p * float2(123.34, 456.21));
        p += dot(p, p + 45.32);
        return fract(p.x * p.y);
    }

    static inline float smoothNoise(float2 p) {
        float2 i = floor(p);
        float2 f = fract(p);
        float2 u = f * f * (3.0 - 2.0 * f);
        float a = hash21(i);
        float b = hash21(i + float2(1.0, 0.0));
        float c = hash21(i + float2(0.0, 1.0));
        float d = hash21(i + float2(1.0, 1.0));
        return mix(mix(a, b, u.x), mix(c, d, u.x), u.y);
    }

    // Signed distance to the window's rounded rectangle so compositing
    // `fallbackBG` behind transparent NSVisualEffectView sidebars never spills
    // outside the rounded window corners.
    static inline float windowMask(float2 px, float2 res, float scale) {
        float radius = 16.0 * scale;
        float2 halfSize = res * 0.5;
        float2 q = abs(px - halfSize) - (halfSize - radius);
        float sdf = length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - radius;
        return 1.0 - smoothstep(-0.75, 0.75, sdf);
    }

    // Composites premultiplied `sampled` over the old theme's solid background
    // so cleared NSVisualEffectView regions stay opaque in the old theme.
    static inline float4 compositeSnapshot(float4 sampled, float4 bg, float mask) {
        float3 rgb = sampled.rgb + bg.rgb * (1.0 - sampled.a);
        return float4(rgb * mask, mask);
    }

    static inline float radialDistanceNorm(float2 uv, float2 originUV, float2 res) {
        float2 p = uv * res;
        float2 o = originUV * res;
        float d0 = length(float2(0.0, 0.0) - o);
        float d1 = length(float2(res.x, 0.0) - o);
        float d2 = length(float2(0.0, res.y) - o);
        float d3 = length(res - o);
        float maxD = max(max(d0, d1), max(d2, d3));
        return length(p - o) / max(maxD, 1.0);
    }

    static inline float cellThreshold(float2 cell, float2 cellUV, float2 originUV, float2 res) {
        float distN = radialDistanceNorm(cellUV, originUV, res);
        float grain = hash21(cell);
        float cloud = smoothNoise(cellUV * float2(6.0, 6.0));
        return distN * 0.56 + grain * 0.30 + cloud * 0.14;
    }

    vertex QuadOut quadVertex(uint vid [[vertex_id]]) {
        const float2 pos[4] = {
            float2(-1.0,  1.0),
            float2( 1.0,  1.0),
            float2(-1.0, -1.0),
            float2( 1.0, -1.0)
        };
        const float2 uvs[4] = {
            float2(0.0, 0.0),
            float2(1.0, 0.0),
            float2(0.0, 1.0),
            float2(1.0, 1.0)
        };
        QuadOut out;
        out.position = float4(pos[vid], 0.0, 1.0);
        out.uv = uvs[vid];
        return out;
    }

    fragment float4 quadFragment(QuadOut in [[stage_in]],
                                 constant Uniforms& u [[buffer(0)]],
                                 texture2d<float> tex [[texture(0)]]) {
        constexpr sampler s(mag_filter::linear, min_filter::linear);
        float2 px = in.uv * u.resolution;
        float mask = windowMask(px, u.resolution, u.scale);
        if (mask <= 0.001) {
            discard_fragment();
        }
        if (u.progress <= 0.0) {
            return compositeSnapshot(tex.sample(s, in.uv), u.fallbackBG, mask);
        }
        float2 cell = floor(px / u.cellSizePx);
        float2 cellUV = (cell + 0.5) * u.cellSizePx / u.resolution;

        float t0 = cellThreshold(cell, cellUV, u.originUV, u.resolution);
        float wave = u.progress * 1.28;

        if (wave >= t0) {
            discard_fragment();
        }
        return compositeSnapshot(tex.sample(s, in.uv), u.fallbackBG, mask);
    }

    vertex ParticleOut particleVertex(uint vid [[vertex_id]],
                                      constant Uniforms& u [[buffer(0)]],
                                      texture2d<float> tex [[texture(0)]]) {
        ParticleOut out;
        uint col = vid % u.gridCols;
        uint row = vid / u.gridCols;
        float2 pCell = float2(float(col), float(row));
        float2 centerPx = (pCell + 0.5) * u.particleStepPx;
        float2 cellUV = centerPx / u.resolution;

        float2 fineCell = floor(centerPx / u.cellSizePx);
        float t0 = cellThreshold(fineCell, cellUV, u.originUV, u.resolution);
        float wave = u.progress * 1.28;
        float life = 0.28;
        float age = (wave - t0) / life;

        if (age <= 0.0 || age >= 1.0) {
            out.position = float4(2.0, 2.0, 0.0, 1.0);
            out.pointSize = 0.0;
            out.color = float4(0.0);
            return out;
        }

        float mask = windowMask(centerPx, u.resolution, u.scale);
        if (mask <= 0.01) {
            out.position = float4(2.0, 2.0, 0.0, 1.0);
            out.pointSize = 0.0;
            out.color = float4(0.0);
            return out;
        }

        constexpr sampler s(mag_filter::linear, min_filter::linear);
        float4 colSample = compositeSnapshot(tex.sample(s, cellUV), u.fallbackBG, mask);

        float2 fromOrigin = centerPx - (u.originUV * u.resolution);
        float len = max(length(fromOrigin), 1.0);
        float2 dir = fromOrigin / len;

        float hAngle = (hash21(pCell + 19.7) - 0.5) * 1.6;
        float ca = cos(hAngle);
        float sa = sin(hAngle);
        float2 swirlDir = float2(dir.x * ca - dir.y * sa, dir.x * sa + dir.y * ca);

        float speed = mix(16.0, 48.0, hash21(pCell + 73.1)) * u.scale;
        float easeAge = 1.0 - pow(1.0 - age, 2.0);
        float2 driftedPx = centerPx + swirlDir * (speed * easeAge);
        driftedPx.y -= 8.0 * u.scale * age * age;

        float2 driftedUV = driftedPx / u.resolution;
        float2 ndc = float2(driftedUV.x * 2.0 - 1.0, 1.0 - driftedUV.y * 2.0);

        float fade = pow(1.0 - age, 1.5);
        out.position = float4(ndc, 0.0, 1.0);
        out.pointSize = mix(2.2 * u.scale, 0.75 * u.scale, age);
        out.color = colSample * fade;
        return out;
    }

    fragment float4 particleFragment(ParticleOut in [[stage_in]],
                                     float2 ptCoord [[point_coord]]) {
        float d = length(ptCoord - float2(0.5));
        if (d > 0.5) {
            discard_fragment();
        }
        float soft = smoothstep(0.5, 0.18, d);
        return in.color * soft;
    }
    """
}

// MARK: - Overlay MTKView

@MainActor
private final class DissolveMTKView: MTKView, MTKViewDelegate {
    private let ctx: MetalContext
    private let texture: MTLTexture
    private let fallbackBG: SIMD4<Float>
    private let originUV: SIMD2<Float>
    private let backingScale: Float
    private let duration: TimeInterval
    private var armed = false
    private var lastFrameTime: CFTimeInterval?
    private var accumulatedTime: TimeInterval = 0
    private var finished = false

    var elapsedProgress: Float {
        Float(min(max(accumulatedTime / duration, 0), 1))
    }

    init(frame: NSRect,
         context: MetalContext,
         texture: MTLTexture,
         fallbackBG: SIMD4<Float>,
         originUV: SIMD2<Float>,
         backingScale: Float,
         duration: TimeInterval) {
        self.ctx = context
        self.texture = texture
        self.fallbackBG = fallbackBG
        self.originUV = originUV
        self.backingScale = backingScale
        self.duration = duration
        super.init(frame: frame, device: context.device)

        self.delegate = self
        self.colorPixelFormat = .bgra8Unorm
        self.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        self.framebufferOnly = true
        self.preferredFramesPerSecond = 120
        self.isPaused = true
        self.enableSetNeedsDisplay = false

        self.wantsLayer = true
        self.layer?.isOpaque = false
        self.layer?.backgroundColor = NSColor.clear.cgColor
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func beginAnimation() {
        guard !finished, !armed else { return }
        armed = true
        lastFrameTime = nil
        isPaused = false
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        guard !finished else { return }

        let raw: Float
        if !armed {
            raw = 0
        } else {
            let now = CACurrentMediaTime()
            if let last = lastFrameTime {
                let dt = min(max(now - last, 0), 1.0 / 45.0)
                accumulatedTime += dt
            }
            lastFrameTime = now
            raw = min(max(Float(accumulatedTime / duration), 0), 1)
        }

        let progress = 1.0 - pow(1.0 - raw, 1.3)

        guard let drawable = currentDrawable,
              let rpd = currentRenderPassDescriptor,
              let cmd = ctx.queue.makeCommandBuffer(),
              let enc = cmd.makeRenderCommandEncoder(descriptor: rpd) else {
            return
        }

        let res = SIMD2<Float>(Float(drawableSize.width), Float(drawableSize.height))
        let cellSizePx = max(1.0, round(1.0 * backingScale))
        let particleStepPx = max(3.0, round(3.2 * backingScale))
        let cols = UInt32(ceil(res.x / particleStepPx))
        let rows = UInt32(ceil(res.y / particleStepPx))

        var uniforms = DissolveUniforms(
            fallbackBG: fallbackBG,
            resolution: res,
            originUV: originUV,
            progress: progress,
            cellSizePx: cellSizePx,
            particleStepPx: particleStepPx,
            gridCols: cols,
            gridRows: rows,
            scale: backingScale
        )

        enc.setRenderPipelineState(ctx.quadPipeline)
        enc.setFragmentBytes(&uniforms, length: MemoryLayout<DissolveUniforms>.stride, index: 0)
        enc.setFragmentTexture(texture, index: 0)
        enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)

        let particleCount = Int(cols) * Int(rows)
        if progress > 0.001 && particleCount > 0 {
            enc.setRenderPipelineState(ctx.particlePipeline)
            enc.setVertexBytes(&uniforms, length: MemoryLayout<DissolveUniforms>.stride, index: 0)
            enc.setVertexTexture(texture, index: 0)
            enc.drawPrimitives(type: .point, vertexStart: 0, vertexCount: particleCount)
        }

        enc.endEncoding()
        cmd.present(drawable)
        cmd.commit()

        if raw >= 1.0 {
            finished = true
            isPaused = true
            DispatchQueue.main.async { [weak self] in
                self?.removeFromSuperview()
            }
        }
    }
}
