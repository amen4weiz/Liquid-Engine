import Foundation
import Metal
import QuartzCore

// Leave the large, still backdrop on the ordinary scene layer. Render signs
// once, and update just the upper-right 30% of the canvas during playback.
@MainActor
final class CoastRenderer {
    private let worker: CoastWorker
    let hasClock: Bool

    init?(_ scene: SceneMotion, on layer: CALayer) {
        guard let device = MTLCreateSystemDefaultDevice(), !layer.bounds.isEmpty else { return nil }
        func surface(_ x: Int, _ w: Int, _ h: Int) -> CAMetalLayer {
            let surface = CAMetalLayer()
            GraphicsSettings.smooth(surface)
            surface.name = x == 0 ? "CoastSigns" : "CoastMotion"
            surface.device = device
            surface.pixelFormat = .bgra8Unorm
            surface.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
            surface.isOpaque = false
            surface.maximumDrawableCount = 2
            let scale = CGSize(width: layer.bounds.width / 3840, height: layer.bounds.height / 2160)
            surface.frame = CGRect(x: CGFloat(x) * scale.width, y: CGFloat(2160 - h) * scale.height,
                                   width: CGFloat(w) * scale.width, height: CGFloat(h) * scale.height)
            surface.drawableSize = CGSize(width: w, height: h)
            layer.addSublayer(surface)
            return surface
        }
        hasClock = scene.settings.clock
        worker = CoastWorker(scene, signs: surface(0, 1920, 900), motion: surface(1920, 1920, 1296))
        worker.start()
    }

    func setRunning(_ value: Bool) { worker.set(running: value) }
    func setSpeed(_ value: Double) { worker.set(speed: value) }
    func synchronizeClock() { if hasClock { worker.synchronizeClock() } }
    deinit { worker.stop() }
}

// Texture uploads, pipeline setup and drawables never block the UI. All mutable
// state belongs to this serial queue. A pause removes the timer entirely.
final class CoastWorker: @unchecked Sendable {
    private let queue = DispatchQueue(label: "LiquidEngine.Coast", qos: .utility, autoreleaseFrequency: .workItem)
    private let scene: SceneMotion
    private let signs: CAMetalLayer
    private let motion: CAMetalLayer
    private var gpu: CoastPipeline?
    private var timer: DispatchSourceTimer?
    private var running = false
    private var speed = 1.0
    private var elapsed = 0.0
    private var anchor = 0.0
    private var minute = -1
    private var dial = SIMD4<Float>.zero

    init(_ scene: SceneMotion, signs: CAMetalLayer, motion: CAMetalLayer) {
        self.scene = scene
        self.signs = signs
        self.motion = motion
    }

    func start() {
        queue.async { [weak self] in
            guard let self, let device = self.motion.device,
                  let pipeline = try? CoastPipeline(self.scene, device: device) else { return }
            self.gpu = pipeline
            if let d = self.signs.nextDrawable() {
                pipeline.draw(d.texture, elapsed: 0, dial: .zero, signs: true, drawable: d)?.waitUntilCompleted()
            }
            self.draw()
        }
    }

    func set(running: Bool? = nil, speed: Double? = nil) {
        queue.async { [weak self] in
            guard let self, self.gpu != nil else { return }
            let now = CACurrentMediaTime()
            if self.running { self.elapsed += (now - self.anchor) * self.speed }
            self.anchor = now
            if let speed, speed.isFinite { self.speed = min(2, max(0.25, speed)) }
            guard let running, self.running != running else { return }
            self.running = running
            self.timer?.cancel()
            self.timer = nil
            if running {
                self.minute = -1
                self.schedule()
            }
        }
    }

    func synchronizeClock() {
        queue.async { [weak self] in
            guard let self, self.running, self.scene.settings.clock else { return }
            self.minute = -1
            if self.gpu?.effects.animates == true {
                self.draw()
            } else {
                // Re-arm the next minute after a manual date or time change.
                self.timer?.cancel()
                self.schedule()
            }
        }
    }

    private func schedule() {
        guard let gpu, gpu.effects.animates || scene.settings.clock else { return }
        let source = DispatchSource.makeTimerSource(queue: queue)
        if gpu.effects.animates {
            // Only the sampling cadence changes. The motion phase is based
            // on elapsed media time, so reducing the rate never slows it down.
            let fps = Int(GraphicsSettings.animationRate(automatic: 24))
            let interval = Int((1_000_000_000 / Double(fps)).rounded())
            source.schedule(deadline: .now(), repeating: .nanoseconds(interval),
                            leeway: .nanoseconds(min(3_000_000, interval / 10)))
        } else {
            draw()
            let next = 60 - Date().timeIntervalSince1970.truncatingRemainder(dividingBy: 60)
            source.schedule(wallDeadline: .now() + next + 0.03, repeating: .seconds(60), leeway: .milliseconds(100))
        }
        source.setEventHandler { [weak self] in
            guard let self, self.running else { return }
            self.draw()
        }
        timer = source
        source.resume()
    }

    private func draw() {
        guard let gpu, gpu.ready, let d = motion.nextDrawable() else { return }
        let now = Date()
        let key = Int(now.timeIntervalSince1970 / 60)
        if minute != key {
            minute = key
            dial = SceneMotion.dial(now, zone: NSTimeZone.default)
        }
        let time = elapsed + (running ? (CACurrentMediaTime() - anchor) * speed : 0)
        let frame = gpu.draw(d.texture, elapsed: time, dial: dial, drawable: d)
        // A clock-only scene has no next animation frame to retry a skipped
        // draw. Complete it on this worker before accepting another time jump.
        if !gpu.effects.animates { frame?.waitUntilCompleted() }
    }

    func stop() {
        queue.async { [self] in
            running = false
            timer?.cancel()
            timer = nil
            gpu = nil
        }
    }
}

final class CoastPipeline {
    // Both the scheduler and the GPU must see the same effective settings.
    // If the sea was the only animation, turning it off leaves at most a
    // minute timer for the clock. Fabric, lights and clock stay independent.
    struct Effects {
        let shore: SIMD4<Float>
        let animates: Bool
        let needsTide: Bool

        init(_ settings: SceneMotion.Settings, quality: Int) {
            var shore = settings.shore
            if quality < 2 { shore.y = 0 } // foam
            if quality == 0 { shore.x = 0 } // refraction
            self.shore = shore
            let water = shore.x > 0 || shore.y > 0
            animates = settings.fabric != .zero || water || shore.z > 0
            needsTide = quality == 2 && water
        }
    }

    let effects: Effects
    private let scene: SceneMotion
    private let bytes: NSData
    private let queue: MTLCommandQueue
    private let pipeline: MTLRenderPipelineState
    private let textures: [MTLTexture]
    private let curve: [Double]
    private var last: MTLCommandBuffer?
    private var loaded = [-1, -1, -1]
    var ready: Bool { last == nil || last?.status == .completed || last?.status == .error }

    static func compile(_ device: MTLDevice) throws -> MTLRenderPipelineState {
        // Only this built-in Metal source is compiled. No text from the project
        // is interpolated into the program or interpreted at runtime.
        let library = try device.makeLibrary(source: source, options: nil)
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = library.makeFunction(name: "triangle")
        descriptor.fragmentFunction = library.makeFunction(name: "coast")
        descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
        return try device.makeRenderPipelineState(descriptor: descriptor)
    }

    init?(_ scene: SceneMotion, device: MTLDevice) throws {
        guard let queue = device.makeCommandQueue() else { return nil }
        self.queue = queue
        self.scene = scene
        effects = Effects(scene.settings, quality: GraphicsSettings.waterQuality)
        pipeline = try Self.compile(device)
        // These two uncompressed atlases alone are 369 MiB. Keep a file-backed
        // mapping and upload only the current two keys to reusable textures.
        let data = try NSData(contentsOf: scene.package, options: .alwaysMapped)
        guard data.length <= SceneMotion.maxPackage else { return nil }
        bytes = data
        var sources = [MTLTexture]()
        let fabric = scene.settings.fabric != .zero
        let water = effects.shore.x > 0 || effects.shore.y > 0
        let calm = fabric && effects.shore.x == 0
        for sheet in SceneMotion.Sheet.allCases {
            guard let offset = scene.offsets[sheet], offset >= 75, offset <= data.length - sheet.byteCount,
                  sheet.valid(data.subdata(with: NSRange(location: offset - 75, length: 75))) else { return nil }
            let moving = sheet == .wind || sheet == .drift
            let needed: Bool
            switch sheet {
            case .wind, .drift: needed = fabric
            case .tide: needed = effects.needsTide
            case .zones: needed = fabric || water
            case .quay: needed = scene.settings.clock
            default: needed = true
            }
            // The lower backdrop and unused rows of the type sheet are never
            // sampled. Keep those pages out of the texture working set.
            let (w, h): (Int, Int)
            switch sheet {
            case .coast: (w, h) = (3840, 1296)
            case .quay: (w, h) = (2048, 512)
            case .wind, .drift: (w, h) = (492, 630)
            default: (w, h) = sheet.size
            }
            let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm,
                                                                width: needed ? w : 1, height: needed ? h : 1,
                                                                mipmapped: false)
            if moving {
                desc.textureType = .type2DArray
                desc.arrayLength = calm ? 3 : 2
            }
            desc.storageMode = .shared
            desc.usage = .shaderRead
            guard let texture = device.makeTexture(descriptor: desc) else { return nil }
            if !moving && needed {
                texture.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0,
                                withBytes: data.bytes + offset, bytesPerRow: w * 4)
            }
            sources.append(texture)
        }
        self.textures = sources
        guard let base = scene.offsets[.drift] else { return nil }
        let samples = data.bytes.advanced(by: base + 4 * (6396 * (630 * 11 + 1) + 492 * 12)).assumingMemoryBound(to: UInt8.self)
        curve = (0...256).map { Double(samples[$0 * 4]) + Double(samples[$0 * 4 + 1]) / 255 }
        // When waves are disabled the garment tiles still contain moving blue
        // water. One fixed key supplies a matching patch behind the silhouette.
        if calm { load(36, slot: 2) }
    }

    private func load(_ key: Int, slot: Int) {
        guard loaded[slot] != key else { return }
        loaded[slot] = key
        let start = 4 * ((key / 13) * 630 * 6396 + (key % 13) * 492)
        for (index, sheet) in [(1, SceneMotion.Sheet.wind), (2, .drift)] {
            guard let offset = scene.offsets[sheet] else { continue }
            textures[index].replace(region: MTLRegionMake2D(0, 0, 492, 630), mipmapLevel: 0, slice: slot,
                                    withBytes: bytes.bytes + offset + start, bytesPerRow: 6396 * 4, bytesPerImage: 0)
        }
    }

    @discardableResult
    func draw(_ target: MTLTexture, elapsed: Double, dial: SIMD4<Float>,
              signs: Bool = false, drawable: CAMetalDrawable? = nil) -> MTLCommandBuffer? {
        guard ready, let buffer = queue.makeCommandBuffer() else { return nil }
        let descriptor = MTLRenderPassDescriptor()
        descriptor.colorAttachments[0].texture = target
        descriptor.colorAttachments[0].loadAction = .dontCare
        descriptor.colorAttachments[0].storeAction = .store
        guard let encoder = buffer.makeRenderCommandEncoder(descriptor: descriptor) else { return nil }
        let loop = elapsed * scene.settings.rate / 9.6
        let phase = loop.isFinite ? loop - floor(loop) : 0
        let pair = SceneMotion.keys(phase: phase, curve: curve)
        if !signs && scene.settings.fabric != .zero {
            load(pair.a, slot: pair.a % 2)
            load(pair.b, slot: pair.b % 2)
        }
        let movement = SIMD4(Float(phase), pair.ratio, pair.span / 7, Float(pair.a % 2))
        let origin = SIMD4<Float>(signs ? 0 : 1920, 0, 0, 0)
        let params = [movement, scene.settings.fabric, effects.shore, dial, origin]
        encoder.setRenderPipelineState(pipeline)
        params.withUnsafeBytes { encoder.setFragmentBytes($0.baseAddress!, length: $0.count, index: 0) }
        encoder.setFragmentTextures(textures, range: 0..<textures.count)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        if let drawable { buffer.present(drawable) }
        last = buffer
        buffer.commit()
        return buffer
    }

    private static let source = #"""
    #include <metal_stdlib>
    using namespace metal;
    using Image = texture2d<float>;
    using Keys = texture2d_array<float>;
    constexpr sampler px(coord::pixel, filter::linear, address::clamp_to_edge);
    struct Settings {
        float4 motion, fabric, shore, date, origin;
    };
    vertex float4 triangle(uint id [[vertex_id]]) {
        return float4(id == 1 ? 3.0f : -1.0f, id == 2 ? 3.0f : -1.0f, 0, 1);
    }
    float ramp(float lo, float hi, float x) { return smoothstep(lo, hi, x); }

    // Each texel stores a 2x2 block of luma in reading order. Chroma and
    // motion vectors are sampled on the original half-resolution grid.
    float luma(Keys y, int2 p, uint key) {
        return y.read(uint2(p >> 1), key)[(p.x & 1) + 2 * (p.y & 1)];
    }
    float3 frameColor(Keys y, Keys uv, uint key, float2 point, float offset) {
        float2 motion = uv.sample(px, point * .5f, key).ba * 255 - 128;
        float2 s = clamp(point + motion * offset - .5f, float2(0), float2(982.999f, 1258.999f));
        int2 t = int2(s);
        float2 f = fract(s);
        float a = mix(luma(y, t, key), luma(y, t + int2(1,0), key), f.x);
        float b = mix(luma(y, t + int2(0,1), key), luma(y, t + 1, key), f.x);
        float light = mix(a,b,f.y);
        float avg = dot(y.read(uint2((s + .5f) * .5f), key), float4(.25f));
        light += clamp((light - avg) * .18f, -.026f, .026f);
        float2 c = (uv.sample(px, (s + .5f) * .5f, key).rg * 255 - 128) / 224;
        float3 rgb = (light * 255 - 16) / 219 + float3(1.5748f*c.y, -.187324f*c.x - .468124f*c.y, 1.8556f*c.x);
        return .97f * rgb + float3(.014f,.016f,.017f);
    }
    float fabricAlpha(float2 p, float3 mask, float4 settings) {
        float fringe = ramp(328,351,p.x) * (1-ramp(54,68,p.y - .55f*(p.x-354)));
        float hair = mask.r * mix(settings.x, settings.y, fringe);
        float cloth = max(mask.g * settings.z, mask.b * settings.w) * (1-mask.r*(1-settings.x));
        if (settings.x < .5f && p.y < 310)
            cloth *= saturate(1-ramp(97,137,p.x)+ramp(265,301,p.y));
        return max(hair, cloth);
    }

    // Four successive wave samples are packed in each tile of a 5x5 sheet.
    float tide(Image sheet, float2 local, int frame) {
        int cell = frame >> 2;
        float2 tile = float2(cell % 5, cell / 5);
        return sheet.sample(px, (local + tile) * float2(864,432))[frame & 3];
    }
    float3 surf(Image base, Image sheet, float2 p, float3 paint, float mask, float time, float2 controls) {
        if (p.x < 646) mask *= ramp(.124f,.170f,paint.b-paint.r) * ramp(.168f,.24f,paint.g);
        float2 flow;
        flow.x = 1.35f*sin(.143f*p.y + 4*time) + .59f*sin(.084f*p.x + .093f*p.y - 6*time);
        flow.y = 1.28f*sin(.036f*p.x + .164f*p.y - 3*time) + .98f*sin(.081f*p.x + .21f*p.y + 4*time);
        float3 moved = base.sample(px, (p + float2(1280,0) + mask*flow)*1.5f).rgb;
        float3 color = mix(paint, moved, mask * controls.x);
        // Reduced quality uses refraction only. Skip the 4320 x 2160 tide
        // atlas and all three lookups when it has a one-pixel placeholder.
        if (sheet.get_width() == 1u) return color;
        float shallow = mask * ramp(678,780,p.x) * ramp(175,203,p.y);
        if (shallow > 0) {
            float2 bounds = float2(.001f,.002f);
            float2 samplePoint = clamp((p - float2(704,160)) / float2(576,288), bounds, 1 - bounds);
            float s = time * (93.0f / (2*M_PI_F));
            int k = min(int(s),92);
            float value = mix(tide(sheet,samplePoint,k), tide(sheet,samplePoint,min(92,k+1)), fract(s));
            value = mix(value, tide(sheet,samplePoint,0), ramp(87,93,s));
            float delta = min(value + .014f,.308f) - dot(paint,float3(.2126f,.7152f,.0722f));
            color = mix(color, paint + float3(.8f,1,1.13f)*delta, .9f*shallow*controls.x);
            float foam = shallow * ramp(.29f,.43f,value) * ramp(275,322,p.y);
            color = mix(color, value*float3(.83f,.96f,1.07f)+float3(-.042f,.006f,.064f), foam*controls.y);
        }
        return color;
    }

    // The font sheet has independent ink, inner glow and outer glow channels.
    float glyph(Image font, float2 delta, float2 origin, float2 extent, float3 ink) {
        if (any(abs(delta * 2) > extent)) return 0;
        return dot(font.sample(px, origin + 2 * delta).rgb, ink);
    }
    float numeral(Image font, float2 p, float x, int digit, bool small) {
        float2 point = p - float2(x, small ? 23 : 0);
        float2 cell = float2(96 + 192 * digit, small ? 304 : 128);
        return glyph(font, point, cell, small ? float2(28,44) : float2(87,123),
                     small ? float3(.715f,.080f,.085f) : float3(.722f,.066f,.064f));
    }
    float3 dial(Image font, float2 xy, float4 date) {
        float dx = xy.x - 3203;
        float dy = xy.y - 674 - .15f*dx;
        float2 p = float2(dx + .104f*dy,dy) / (1 + dx * float2(.000063f,.000145f));
        if (abs(p.y) >= 67 || p.x < -12 || p.x > 530) return 0;
        int4 parts = int4(date);
        float digits = numeral(font,p,35,parts.x/10,false) + numeral(font,p,111,parts.x%10,false)
                     + numeral(font,p,224,parts.y/10,false) + numeral(font,p,300,parts.y%10,false);
        float label = glyph(font, p-float2(453,-20),float2(134+270*parts.z,432),float2(132,68),float3(.682f,.071f,.061f));
        float md = numeral(font,p,411,parts.w/1000,true) + numeral(font,p,434,(parts.w/100)%10,true)
                 + numeral(font,p,472,(parts.w/10)%10,true) + numeral(font,p,495,parts.w%10,true);
        float colon = length(float2(p.x-167.5f,abs(p.y)-20));
        float dots = .86f*(1-ramp(4.35f,6.05f,colon)) + .25f*exp(-.111f*colon);
        dots += .88f*(1-ramp(1.7f,3.0f,length(p-float2(453,33.5f))));
        float line = (1-ramp(.6f,1.8f,abs(p.x-369.5f))) * (1-ramp(36,38,abs(p.y)));
        return float3(1,.944f,.84f)*(digits+label) + float3(1,.615f,.423f)*dots
             + float3(.678f,.832f,.884f)*(md + .45f*line);
    }

    fragment float4 coast(float4 pos [[position]], constant Settings& s [[buffer(0)]],
                          Image base [[texture(0)]], Keys lumaFrames [[texture(1)]], Keys flow [[texture(2)]],
                          Image waves [[texture(3)]], Image zones [[texture(4)]],
                          Image signs [[texture(5)]], Image font [[texture(6)]]) {
        float2 pixel = pos.xy + s.origin.xy;
        float3 color = base.sample(px, pixel).rgb;
        float2 xy = pixel / 1.5f;
        if (pixel.x < 2040 && pixel.y < 900) {
            float4 print = signs.sample(px,pixel);
            float lamp = ramp(.93f,.997f,min(color.r,min(color.g,color.b))) * (1-ramp(37,47,xy.y));
            float shine = .01f*sin(dot(xy,float2(.015f,.025f))) + .007f*sin(dot(xy,float2(.051f,.010f)));
            color = mix(color,print.rgb + shine, print.a*(.968f-.88f*lamp));
        }
        if (pixel.x < 1920) return float4(color,1);
        float2 p = xy - float2(1280,0);
        float4 zone = zones.sample(px,pos.xy);
        float time = s.motion.x * (2*M_PI_F);
        if (zone.a > .001f && any(s.shore.xy > 0))
            color = surf(base, waves, p, color, zone.a, time, s.shore.xy);
        if (p.y < 189 && s.shore.z > 0) {
            float lights = ramp(137,148,p.y)*(1-ramp(176,187,p.y))*ramp(496,550,p.x)*ramp(.314f,.56f,color.r);
            float flicker = .12f*sin(time*4+p.x*.131f)+.06f*sin(time*7+p.x*.09f);
            color += float3(1,.79f,.56f)*lights*flicker;
        }
        if (p.x < 656 && p.y < 840) {
            float weight = fabricAlpha(p,zone.rgb,s.fabric);
            if (weight > .001f) {
                uint a = uint(s.motion.w);
                float blend = s.motion.y;
                float scale = 1.5f * s.motion.z;
                float3 from = frameColor(lumaFrames,flow,a,pos.xy,-blend*scale);
                float3 to = frameColor(lumaFrames,flow,1u-a,pos.xy,(1-blend)*scale);
                float3 moving = saturate(mix(from,to,mix(blend,ramp(0,1,blend),.28f)));
                if (s.shore.x < .5f && zone.a > .01f) {
                    float blue = ramp(.098f,.152f,moving.b-moving.r) * ramp(.119f,.194f,moving.g);
                    float3 hold = (frameColor(lumaFrames,flow,2,pos.xy,0) - float3(.014f,.016f,.017f)) / .97f;
                    float2 patch = float2(576 + (p.x-540)*.65f, 199 + 26*sin((p.y-210)*.027f));
                    float3 sea = (frameColor(lumaFrames,flow,2,1.5f*patch,0) - float3(.014f,.016f,.017f)) / .97f;
                    float clean = ramp(.122f,.166f,hold.b-hold.r) * ramp(.14f,.205f,hold.g);
                    moving = mix(moving,mix(sea,hold,clean),blue*zone.a);
                }
                color = mix(color,moving,weight);
            }
        }
        if (s.shore.w > 0 && pixel.x > 3165 && pixel.y > 582 && pixel.y < 933) {
            float tint = clamp(.94f + 1.6f*(color.g-.12f), .86f, 1.02f);
            color += tint * s.shore.w * dial(font,pixel,s.date);
        }
        return float4(saturate(color),1);
    }
    """#
}
