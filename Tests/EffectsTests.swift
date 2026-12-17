import AppKit
import AVFoundation

@main
@MainActor
struct EffectsTests {
    private static func checkWeatherSettings() throws {
        let legacy = Data(#"""
        {"brightness":0,"saturation":1,"contrast":1,"speed":1,"parallax":0,"ambience":"snow",
         "intensity":0.65,"vignette":0,"weather":{"wind":-0.4,"tempo":1.5,"size":0.75}}
        """#.utf8)
        var old = try JSONDecoder().decode(WallpaperEffects.self, from: legacy)
        precondition(old.weather == WeatherSettings(wind: -0.4, tempo: 1.5, size: 0.75))
        precondition(old.weather?.detail == WeatherDetail() && old.weather?.custom == nil)
        let custom = WeatherDetail(style: .blizzard, opacity: 0.7, depth: 0.5, swirl: 1.7,
                                   dropLength: 2, flicker: 0.1, flight: 0.3)
        old.weather?.detail = custom
        old.weather?.tint = StudioColor(0x08b5ca)
        old.weather?.seed = UInt32.max
        let data = try JSONEncoder().encode(old)
        let restored = try JSONDecoder().decode(WallpaperEffects.self, from: data)
        precondition(restored == old && restored.weather?.detail == custom)
        old.weather?.detail = WeatherDetail()
        precondition(old.weather?.custom == nil)

        let invalid = WeatherDetail(opacity: .nan, depth: -.infinity, swirl: .infinity,
                                    dropLength: .nan, flicker: .infinity, flight: .nan)
        let weather = WeatherSettings(wind: .nan, tempo: .infinity, size: -.infinity, custom: invalid,
                                      tint: StudioColor(red: 2, green: .nan, blue: -1), seed: 0)
        let normalized = WallpaperEffects(weather: weather).normalized.weather!
        precondition(normalized.wind == 0 && normalized.tempo == 1 && normalized.size == 1)
        precondition(normalized.detail == WeatherDetail())
        precondition(normalized.tint == StudioColor(0xff0000) && normalized.seed == 0)
        let extreme = WeatherDetail(style: .calm, opacity: -1, depth: 4, swirl: -2,
                                    dropLength: 7, flicker: -3, flight: 5)
        let clipped = WeatherSettings(wind: -2, tempo: 0, size: 4, custom: extreme).normalized
        precondition(clipped.wind == -1 && clipped.tempo == 0.25 && clipped.size == 2)
        precondition(clipped.detail == WeatherDetail(style: .calm, opacity: 0, depth: 1.5, swirl: 0,
                                                     dropLength: 2.5, flicker: 0, flight: 2))
        let other = WeatherDetail(opacity: 3, depth: -1, swirl: 3, dropLength: 0, flicker: 5, flight: -3)
        precondition(other.normalized == WeatherDetail(opacity: 1, depth: 0, swirl: 2,
                                                       dropLength: 0.25, flicker: 1, flight: 0))
    }

    private static func powder(_ layer: CALayer) -> [CAEmitterLayer] {
        (layer.sublayers ?? []).compactMap { $0 as? CAEmitterLayer }
    }

    private static func sprites(_ layer: CALayer) -> [CALayer] {
        (layer.sublayers ?? []).filter { !($0 is CAEmitterLayer) }
    }

    private static func flight(_ layer: CALayer) -> CAAnimationGroup {
        guard let group = layer.animation(forKey: "flight") as? CAAnimationGroup else {
            preconditionFailure("Missing particle animation")
        }
        return group
    }

    private static func path(_ layer: CALayer) -> [CGPoint] {
        let animations = flight(layer).animations?.compactMap { $0 as? CAKeyframeAnimation }
        let motion = animations?.first { $0.keyPath == "position" }
        return (motion?.values as? [NSValue] ?? []).map(\.pointValue)
    }

    private static func checkWeatherDetail() {
        let size = CGSize(width: 1600, height: 960)
        func field(_ mode: Ambience, _ detail: WeatherDetail, wind: Double = 0) -> CALayer {
            let settings = WeatherSettings(wind: wind, tempo: 1.25, custom: detail)
            let field = WeatherField(mode: mode, size: size, options: settings)
            field.setDensity(0.5)
            return field.root
        }
        var previousCount = 0, previousSpeed: Float = 0, previousDensity: Float = 0
        var previousDuration = Double.infinity
        for style in [SnowStyle.calm, .flakes, .blizzard] {
            let root = field(.snow, WeatherDetail(style: style, opacity: 0.75), wind: 0.45)
            let planes = powder(root), flakes = sprites(root)
            precondition(root.opacity == 0.75 && planes.count == 3)
            precondition(Set(planes.map(\.seed)).count == planes.count)
            var density: Float = 0, scale: CGFloat = 0
            for plane in planes {
                precondition(plane.emitterShape == .line && plane.emitterSize.width > size.width)
                precondition(plane.emitterPosition.y > size.height && plane.emitterPosition.x < size.width / 2)
                precondition(plane.birthRate == 0.5 && plane.animation(forKey: "gust") != nil)
                precondition(plane.emitterCells?.count == 1)
                let cell = plane.emitterCells![0]
                precondition(cell.contents != nil && cell.scale > scale && cell.birthRate > 0)
                precondition(cell.velocity > 0 && sin(cell.emissionLongitude) < 0 && cos(cell.emissionLongitude) > 0)
                precondition(plane.timeOffset >= Double(cell.lifetime))
                density += cell.birthRate * cell.lifetime
                scale = cell.scale
            }
            // The styles differ both in steady-state powder and in the
            // number and transit time of foreground flakes.
            let group = flight(flakes[0])
            precondition(flakes.count > previousCount && planes[0].speed > previousSpeed)
            precondition(density > previousDensity && group.duration < previousDuration && group.speed == 1.25)
            previousCount = flakes.count
            previousSpeed = planes[0].speed
            previousDensity = density
            previousDuration = group.duration
        }
        let still = field(.snow, WeatherDetail(depth: 0, swirl: 0))
        precondition(powder(still).allSatisfy { $0.animation(forKey: "gust") == nil })
        precondition(Set(powder(still).map { $0.emitterCells![0].scale }).count == 1)
        precondition(sprites(still).allSatisfy { Set(path($0).map(\.x)).count == 1 })

        let short = sprites(field(.rain, WeatherDetail(dropLength: 0.5)))
        let long = sprites(field(.rain, WeatherDetail(dropLength: 2)))
        precondition(!short.isEmpty && short.count == long.count)
        for (a, b) in zip(short, long) {
            precondition(a.bounds.width == b.bounds.width && abs(b.bounds.height - 4 * a.bounds.height) < 0.001)
            precondition(flight(a).duration == flight(b).duration)
        }
        for mode in [Ambience.stars, .fireflies] {
            let light = sprites(field(mode, WeatherDetail(flicker: 0, flight: 0)))[0]
            let alpha = flight(light).animations!.first as! CAKeyframeAnimation
            precondition(Set(alpha.values as! [NSNumber]).count == 1)
            if mode == .fireflies { precondition(Set(path(light).map(\.x)).count == 1) }
        }
    }

    private static func rgba(_ image: CGImage) -> [UInt8] {
        let buffer = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                               bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                               bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        buffer.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return Array(UnsafeBufferPointer(start: buffer.data!.assumingMemoryBound(to: UInt8.self),
                                         count: image.width * image.height * 4))
    }

    private static func checkParticleColors() {
        let size = CGSize(width: 1600, height: 960)
        let tint = StudioColor(0xff0000)
        for mode in Ambience.allCases where mode != .none {
            func make(_ seed: UInt32? = nil, tint: StudioColor? = nil) -> WeatherField {
                let field = WeatherField(mode: mode, size: size, options: WeatherSettings(tint: tint, seed: seed))
                field.setDensity(0.9)
                return field
            }
            let field = make()
            let layers = sprites(field.root)
            let originals = layers.map { $0.contents as! CGImage }
            let phase = flight(layers[0]).timeOffset
            let points = path(layers[0])
            let cells = powder(field.root).map { $0.emitterCells![0] }
            let colors = cells.map { $0.color! }
            if mode == .snow {
                precondition(powder(field.root).map(\.seed) == [1817, 2388, 2959])
                for crystal in SnowEmitter.crystals { precondition(originals.contains { $0 === crystal }) }
            }
            field.root.speed = 0
            field.root.timeOffset = 7
            field.setTint(tint)
            precondition(field.root.timeOffset == 7 && field.root.speed == 0)
            precondition(sprites(field.root)[0] === layers[0] && flight(layers[0]).timeOffset == phase)
            precondition(path(layers[0]) == points)
            var seen = [ObjectIdentifier: CGImage]()
            for (layer, original) in zip(layers, originals) {
                let red = layer.contents as! CGImage
                let key = ObjectIdentifier(original)
                if let cached = seen[key] {
                    precondition(cached === red)
                    continue
                }
                seen[key] = red
                let before = rgba(original), after = rgba(red)
                var colored = false
                for i in stride(from: 0, to: before.count, by: 4) {
                    precondition(before[i + 3] == after[i + 3])
                    colored = colored || after[i] > after[i + 1]
                }
                precondition(colored)
            }
            for (i, plane) in powder(field.root).enumerated() {
                let cell = plane.emitterCells![0]
                precondition(cell === cells[i] && cell.color!.alpha == colors[i].alpha)
                precondition(cell.color!.components![0] == 1 && cell.color!.components![1] == 0)
            }
            field.setDensity(1)
            let added = rgba(sprites(field.root).last!.contents as! CGImage)
            precondition(stride(from: 0, to: added.count, by: 4).contains { added[$0] > added[$0 + 1] })
            field.setTint(nil)
            for (layer, original) in zip(layers, originals) {
                precondition((layer.contents as! CGImage) === original)
            }
            for (i, plane) in powder(field.root).enumerated() {
                precondition(plane.emitterCells![0].color! == colors[i])
            }
            let duplicate = make(37, tint: tint)
            let replay = make(37)
            let other = sprites(duplicate.root)[0], same = sprites(replay.root)[0]
            precondition(other.position != layers[0].position && other.position == same.position)
            precondition(path(other) == path(same) && flight(other).timeOffset == flight(same).timeOffset)
            if mode == .snow {
                precondition(powder(duplicate.root).map(\.seed) != powder(field.root).map(\.seed))
                precondition(powder(duplicate.root).map(\.seed) == powder(replay.root).map(\.seed))
            }
        }
        print("Particle colours and trajectories passed, snow crystal textures:", SnowEmitter.crystals.count)
    }

    private static func checkParallaxEdges() {
        // Use the real NSView backing layer. Bare CALayers default to a
        // centered anchor, while AppKit normally puts it at the bottom left.
        let frame = CGRect(x: 0, y: 0, width: 1512, height: 982)
        let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let host = window.contentView!
        host.wantsLayer = true
        let canvas = NSView(frame: host.bounds)
        canvas.autoresizingMask = [.width, .height]
        canvas.wantsLayer = true
        host.addSubview(canvas)
        let parent = host.layer!, content = canvas.layer!
        content.masksToBounds = true
        let video = AVPlayerLayer()
        video.frame = canvas.bounds
        video.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        video.videoGravity = .resizeAspectFill
        content.addSublayer(video)
        let renderer = EffectRenderer(host: parent, content: content)
        let initial = content.transform
        let sizes = [frame.size, CGSize(width: 737.5, height: 479), CGSize(width: 650, height: 1080)]
        for size in sizes {
            window.setContentSize(size)
            host.layoutSubtreeIfNeeded()
            CATransaction.flush()
            let box = parent.bounds
            for strength in [0.26, 0.01, 1] {
                renderer.update(WallpaperEffects(parallax: strength))
                for x in [-1.0, 0, 1] {
                    for y in [-1.0, 0, 1] {
                        renderer.setPointer(x: x, y: y)
                        let actual = parent.convert(video.bounds, from: video)
                        let pixel = 1 / max(1, parent.contentsScale)
                        // Reserve one physical pixel on all sides for rounding.
                        guard actual.contains(box.insetBy(dx: -pixel + 0.0001, dy: -pixel + 0.0001)) else {
                            print("Uncovered edge", size, strength, x, y, "video", actual, "host", box)
                            exit(1)
                        }
                        let margin = 0.04 * strength
                        precondition(abs(actual.midX - box.midX + x * box.width * margin) < 0.0001)
                        precondition(abs(actual.midY - box.midY + y * box.height * margin) < 0.0001)
                    }
                }
            }
        }
        renderer.update(.init())
        precondition(CATransform3DEqualToTransform(initial, content.transform))
        precondition(parent.convert(video.bounds, from: video) == parent.bounds)
        print("Parallax on NSView + AVPlayerLayer passed. 81 positions, resize, center and reset.")
    }

    static func main() throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        checkParallaxEdges()
        try checkWeatherSettings()
        checkWeatherDetail()
        checkParticleColors()
        var options = WallpaperEffects()
        let saved = try JSONEncoder().encode(options)
        let loaded = try JSONDecoder().decode(WallpaperEffects.self, from: saved)
        precondition(loaded == options)
        let clamped = WallpaperEffects(brightness: 9, saturation: -1, contrast: 0, speed: .infinity,
                                       parallax: 2, intensity: -.infinity, vignette: -1).normalized
        precondition(clamped.brightness == 0.5 && clamped.saturation == 0 && clamped.contrast == 0.5)
        precondition(clamped.speed == 1 && clamped.parallax == 1 && clamped.intensity == 0.5 && clamped.vignette == 0)

        let frame = CGRect(x: 0, y: 0, width: 640, height: 360)
        let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let container = window.contentView!
        container.wantsLayer = true
        let host = container.layer!
        let content = CALayer()
        content.frame = host.bounds
        host.addSublayer(content)
        let video = AVPlayerLayer()
        video.frame = content.bounds
        content.addSublayer(video)

        let renderer = EffectRenderer(host: host, content: content)
        renderer.update(options)
        precondition(host.sublayers?.count == 1 && content.filters == nil)
        options.brightness = 0.12
        options.saturation = 0.72
        options.contrast = 1.15
        options.vignette = 0.8
        options.parallax = 1
        renderer.update(options)
        window.displayIfNeeded()
        CATransaction.flush()
        let filter = (content.filters?.first as? CIFilter)!
        precondition(filter.name == "CIColorControls" && container.layerUsesCoreImageFilters)
        precondition(abs((filter.value(forKey: kCIInputBrightnessKey) as! NSNumber).doubleValue - 0.12) < 0.0001)
        precondition(host.sublayers?.last?.opacity == 0.8)
        renderer.setPointer(x: 3, y: -3)
        precondition(abs(content.transform.m41 + 25.6) < 0.0001 && abs(content.transform.m42 - 14.4) < 0.0001)
        precondition(content.transform.m11 > 1)
        for mode in Ambience.allCases where mode != .none {
            options.ambience = mode
            options.intensity = 0.65
            renderer.update(options)
            guard let emitter = host.sublayers?.first(where: { $0.name == "Weather." + mode.rawValue }) else { fatalError("Missing weather") }
            let count = sprites(emitter).count
            precondition(sprites(emitter).first?.contents != nil && count > 10 && count <= 400)
            precondition(powder(emitter).count == (mode == .snow ? 3 : 0))
            precondition(powder(emitter).allSatisfy { $0.birthRate == 0.65 })
            if mode == .rain || mode == .snow {
                for sprite in sprites(emitter) {
                    let points = path(sprite)
                    precondition(points.first!.y > frame.height && points.last!.y < 0)
                    if mode == .snow { precondition(points.count > 30 && Set(points.map(\.x)).count > 5) }
                    else { precondition(points.count == 2 && sprite.bounds.height > sprite.bounds.width * 4) }
                }
            }
            precondition(host.sublayers?.count == 3 && emitter.speed == 1)
            // Use a nonzero phase to expose an accidental restart on edit.
            emitter.beginTime -= 7
            let before = emitter.convertTime(CACurrentMediaTime(), from: nil)
            renderer.setRunning(false)
            let pausePosition = content.transform
            renderer.setPointer(x: -1, y: 1)
            precondition(CATransform3DEqualToTransform(content.transform, pausePosition))
            let paused = emitter.convertTime(CACurrentMediaTime(), from: nil)
            precondition(abs(paused - before) < 0.1 && emitter.speed == 0)
            precondition(emitter.convertTime(CACurrentMediaTime() + 60, from: nil) == paused)
            for plane in powder(emitter) {
                let now = CACurrentMediaTime()
                precondition(plane.convertTime(now, from: nil) == plane.convertTime(now + 60, from: nil))
            }
            options.intensity = 0.35
            renderer.update(options)
            precondition(sprites(emitter).count < count && emitter.speed == 0)
            precondition(powder(emitter).allSatisfy { $0.birthRate == 0.35 })
            options.intensity = 0.65
            renderer.update(options)
            precondition(sprites(emitter).count == count)
            let firstSprite = sprites(emitter)[0]
            options.weather = WeatherSettings(custom: WeatherDetail(opacity: 0.7))
            renderer.update(options)
            precondition(emitter.superlayer === host && emitter.opacity == 0.7)
            precondition(sprites(emitter).first === firstSprite)
            options.weather?.wind = 0.5
            renderer.update(options)
            renderer.update(options)
            let roots = host.sublayers!.filter { $0.name == "Weather." + mode.rawValue }
            precondition(host.sublayers?.count == 3 && roots.count == 1)
            let updated = roots[0]
            precondition(sprites(updated).count == count && powder(updated).count == (mode == .snow ? 3 : 0))
            precondition(updated.opacity == 0.7 && updated.speed == 0)
            precondition(abs(updated.convertTime(CACurrentMediaTime() + 60, from: nil) - paused) < 0.001)
            // Changing tempo adjusts the local clock but must preserve both
            // foreground animation phase and the clock of the powder planes.
            let oldGroup = flight(sprites(updated)[0])
            let oldPhase = paused * Double(oldGroup.speed) + oldGroup.timeOffset
            let powderTimes = powder(updated).map { $0.convertTime(CACurrentMediaTime(), from: nil) }
            options.weather?.tempo = 1.75
            renderer.update(options)
            let faster = host.sublayers!.first { $0.name == "Weather." + mode.rawValue }!
            let newGroup = flight(sprites(faster)[0])
            let adjusted = faster.convertTime(CACurrentMediaTime(), from: nil)
            precondition(faster.speed == 0 && newGroup.speed == 1.75 && sprites(faster).count == count)
            precondition(abs(adjusted * Double(newGroup.speed) + newGroup.timeOffset - oldPhase) < 0.001)
            precondition(powder(faster).count == powderTimes.count)
            for (plane, instant) in zip(powder(faster), powderTimes) {
                precondition(abs(plane.convertTime(CACurrentMediaTime(), from: nil) - instant) < 0.001)
            }
            renderer.setRunning(true)
            precondition(abs(faster.convertTime(CACurrentMediaTime(), from: nil) - adjusted) < 0.1 && faster.speed == 1)
            options.weather = nil
            renderer.update(options)
            let resumed = host.sublayers!.first { $0.name == "Weather." + mode.rawValue }!
            precondition(sprites(resumed).count == count && resumed.speed == 1)
            precondition(abs(resumed.convertTime(CACurrentMediaTime(), from: nil) - paused) < 0.1)
        }
        renderer.setRunning(false)
        options.ambience = .snow
        renderer.update(options)
        precondition(host.sublayers?.last?.speed == 0)
        options.weather = WeatherSettings(custom: WeatherDetail(opacity: 0))
        renderer.update(options)
        precondition(host.sublayers?.count == 2)
        options.weather = nil
        renderer.update(options)
        precondition(host.sublayers?.count == 3 && host.sublayers?.last?.speed == 0)
        options.intensity = 0
        renderer.update(options)
        precondition(host.sublayers?.count == 2)
        renderer.stop()
        precondition(host.sublayers?.count == 1 && content.filters == nil && !container.layerUsesCoreImageFilters)
        precondition(CATransform3DIsIdentity(content.transform))
        content.removeFromSuperlayer()
        let child = NSView(frame: frame)
        child.wantsLayer = true
        container.addSubview(child)
        let other = EffectRenderer(host: host, content: child.layer!)
        other.update(options)
        CATransaction.flush()
        precondition(child.contentFilters.first?.name == "CIColorControls")
        other.stop()
        precondition(child.contentFilters.isEmpty)
        print("Effects tests passed. Filters, parallax, legacy settings, weather controls, three snow styles, continuity and cleanup.")
    }
}
