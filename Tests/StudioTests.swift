import AppKit
import CoreImage
import Metal

// Use a real AppKit backing layer, but no window, saved presets or desktop.
@main @MainActor
struct StudioTests {
    private static let viewport = CGSize(width: 720, height: 450)

    static func main() throws {
        setbuf(stdout, nil)
        NSApplication.shared.setActivationPolicy(.prohibited)
        try migration()
        try document()
        let view = NSView(frame: CGRect(origin: .zero, size: viewport))
        view.wantsLayer = true
        guard let host = view.layer else { preconditionFailure("Missing AppKit backing layer") }
        let base = CALayer()
        base.frame = host.bounds
        base.backgroundColor = StudioColor.black.cgColor
        host.addSublayer(base)
        pixels(host, base: base)
        animation(host, base: base)
        precondition(view.window == nil && host.sublayers?.count == 1 && base.superlayer === host)
    }

    private static func migration() throws {
        let v14 = """
        {"brightness":0.14,"saturation":0.8,"contrast":1.1,"speed":0.75,"parallax":0.24,
         "ambience":"rain","intensity":0.7,"vignette":0.6,
         "weather":{"wind":-0.4,"tempo":1.2,"size":1.4},
         "framing":{"rotation":20,"zoom":1.5,"offsetX":0.2,"offsetY":0.1,"upscale":true},
         "overlay":{"clock":"classic","date":true,"seconds":true,"x":0.32,"y":0.26,
                    "size":1.8,"cursor":"trail","strength":0.35}}
        """
        let legacy = try JSONDecoder().decode(WallpaperEffects.self, from: Data(v14.utf8))
        let doc = StudioDocument(legacy)
        let edited = doc.draft
        precondition(!doc.dirty && !doc.undoable && legacy.layers == nil)
        precondition(edited.brightness == legacy.brightness && edited.speed == 0.75 && edited.framing == legacy.framing)
        precondition(edited.stack.count == 2 && edited.ambience == .none && edited.weather == nil)
        precondition(edited.overlay?.cursor == .trail && edited.overlay?.strength == 0.35 && edited.overlay?.clock == .off)
        guard case .text(let clock) = edited.stack[0].content, case .particles(let rain) = edited.stack[1].content else {
            preconditionFailure("Lost legacy clock or rain")
        }
        precondition(clock.kind == .digital && clock.style == .editorial && clock.showDate && clock.seconds)
        precondition(edited.stack[0].x == 0.32 && edited.stack[0].y == 0.26 && edited.stack[0].zoom == 1.8)
        precondition(rain.mode == .rain && rain.intensity == 0.7 && rain.settings == legacy.weather)
        let storage = try JSONEncoder().encode(edited)
        let loaded = try JSONDecoder().decode(WallpaperEffects.self, from: storage)
        precondition(loaded == edited && loaded.forEditing() == edited)
        let plain = WallpaperEffects()
        precondition(plain.forEditing() == plain && !plain.hasMotion)
        print("Studio: legacy weather, clock, cursor, crop and repeated save passed")
    }

    private static func document() throws {
        let start = WallpaperEffects(framing: PhotoFraming(zoom: 1.8))
        let doc = StudioDocument(start)
        let line = StudioLayer(content: .art(.line()))
        doc.insert(line)
        precondition(doc.dirty && doc.undoable && doc.selection == line)
        doc.undo()
        precondition(!doc.dirty && doc.redoable && doc.selected == nil)
        doc.redo()
        let binding = doc.binding(line)
        doc.begin()
        for i in 1...8 { doc.edit(line.id) { $0.x = Double(i) / 10 } }
        doc.end()
        precondition(doc.selection?.x == 0.8)
        doc.undo()
        precondition(doc.selection == line)
        doc.redo()
        doc.edit(line.id) { $0.locked = true }
        let locked = doc.selection!
        binding.wrappedValue.name = "Ignored"
        doc.remove(locked)
        // A context menu can still carry a snapshot from before locking.
        doc.remove(line)
        precondition(doc.selection == locked)
        let date = StudioText.Kind.date.makeLayer()
        doc.insert(date)
        doc.move(locked, to: 0)
        doc.move(line, to: 0)
        precondition(doc.layers == [date, locked])
        doc.duplicate(locked)
        let copy = doc.selection!
        precondition(!copy.locked && copy.id != line.id && copy.content == locked.content && copy.x != locked.x)
        precondition(doc.layers == [date, copy, locked])
        doc.move(copy, to: 0)
        precondition(doc.layers == [copy, date, locked])
        doc.remove(copy)
        precondition(doc.selection == date && doc.layers == [date, locked])
        doc.undo()
        precondition(doc.selection == copy && doc.layers.first == copy)
        doc.addWeather(.snow)
        precondition(!doc.redoable)
        let snow = doc.selection!
        doc.duplicate(snow)
        guard case .particles(let other) = doc.selection?.content else { preconditionFailure() }
        precondition(other.settings.seed != nil && doc.selected != snow.id)
        let style = StudioPreset(name: "Fixture", style: doc.draft)
        let payload = try JSONEncoder().encode(style)
        let restored = try JSONDecoder().decode(StudioPreset.self, from: payload)
        precondition(restored.style == style.style && restored.id == style.id && restored.name == style.name)
        let second = StudioDocument(.init(framing: PhotoFraming(zoom: 3)))
        second.apply(restored.style)
        precondition(second.layers == doc.layers && second.draft.framing?.zoom == 3)
        second.reset()
        precondition(second.layers.isEmpty && second.selected == nil)
        second.undo()
        precondition(second.layers == doc.layers)
        let bounded = StudioDocument(.init())
        for _ in 0..<7 { bounded.addWeather(.stars) }
        precondition(bounded.layers.count == 6 && bounded.notice != nil)
        for _ in 0..<43 { bounded.insert(StudioLayer(content: .art(.circle()))) }
        precondition(bounded.layers.count == 48)
        precondition(WallpaperEffects(layers: [line, line]).normalized.stack == [line])
        print("Studio: lock, gesture history, duplication, move, delete, limits and preset round-trip passed")
    }

    private static func node(_ item: StudioLayer, in host: CALayer) -> CALayer? {
        host.sublayers?.first { $0.name == "Studio." + item.id.uuidString }
    }

    private static func pixels(_ host: CALayer, base: CALayer) {
        // CALayer.render(in:) ignores zPosition. Drive the actual compositor
        // into an offscreen texture and read only the pixels under test.
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else {
            print("Studio: Metal unavailable, skipping pixel readback")
            return
        }
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: Int(host.bounds.width),
                                                            height: Int(host.bounds.height), mipmapped: false)
        desc.storageMode = .shared
        desc.usage = [.renderTarget, .shaderRead, .shaderWrite]
        let target = device.makeTexture(descriptor: desc)!
        let renderer = CARenderer(mtlTexture: target, options: [kCARendererMetalCommandQueue: queue])
        renderer.bounds = host.bounds
        renderer.layer = host
        defer { renderer.layer = nil }
        func sample(x: Int = 360, y: Int = 225) -> [UInt8] {
            CATransaction.flush()
            renderer.beginFrame(atTime: CACurrentMediaTime(), timeStamp: nil)
            renderer.addUpdate(host.bounds)
            renderer.render()
            renderer.endFrame()
            let barrier = queue.makeCommandBuffer()!
            barrier.commit()
            barrier.waitUntilCompleted()
            var bgra = [UInt8](repeating: 0, count: 4)
            target.getBytes(&bgra, bytesPerRow: 4, from: MTLRegionMake2D(x, y, 1, 1), mipmapLevel: 0)
            return [bgra[2], bgra[1], bgra[0], bgra[3]]
        }
        let engine = EffectRenderer(host: host, content: base)
        defer { engine.stop() }
        var disk = StudioArt.circle()
        disk.gradient = false
        disk.color = StudioColor(0x0000ff)
        var panel = StudioArt.rectangle()
        panel.color = StudioColor(0xff0000)
        let top = StudioLayer(content: .art(disk)), below = StudioLayer(content: .art(panel))
        let doc = StudioDocument(.init(layers: [top, below]))
        engine.update(doc.draft)
        let front = node(top, in: host)!, back = node(below, in: host)!
        precondition(front.zPosition > back.zPosition)
        let blue = sample(), red = sample(x: 426)
        precondition(blue[2] > 245 && blue[0] < 10 && red[0] > 245 && red[2] < 10,
                     "Incorrect layer composition: \(blue), \(red)")
        doc.move(below, to: 0)
        engine.update(doc.draft)
        precondition(node(below, in: host) === back && back.zPosition > front.zPosition)
        let reordered = sample()
        precondition(reordered[0] > 245 && reordered[2] < 10, "Reordered pixel: \(reordered)")
        doc.edit(below.id) { $0.visible = false }
        engine.update(doc.draft)
        precondition(back.superlayer == nil && sample()[2] > 245)
        doc.undo()
        doc.edit(below.id) { $0.opacity = 0.5 }
        engine.update(doc.draft)
        let blended = sample()
        precondition((95...200).contains(blended[0]) && (95...200).contains(blended[2]) && blended[1] < 10)
        doc.remove(top)
        engine.update(doc.draft)
        precondition(front.superlayer == nil && sample()[2] < 10)
        print("Studio: NSView offscreen colors, opacity, z-order, hiding and removal passed")
    }

    private static func animation(_ host: CALayer, base: CALayer) {
        let engine = EffectRenderer(host: host, content: base)
        let item = StudioLayer(x: 0.25, y: 0.3, zoom: 2, angle: 90, motion: .swing, duration: 4, depth: 0.5, content: .art(.line()))
        let time = StudioText.Kind.digital.makeLayer()
        let snow = StudioLayer(content: .particles(.init(mode: .snow, intensity: 0.15)))
        let rain = StudioLayer(content: .particles(.init(mode: .rain, intensity: 0.12)))
        var style = WallpaperEffects(brightness: 0.1, parallax: 0.2, vignette: 0.75, layers: [item, time, snow, rain],
                                     vignetteTint: StudioColor(0x341e82), hue: 45, temperature: 0.3)
        engine.update(style)
        precondition(style.hasMotion && style.hasPointerLayers)
        let filters = (base.filters as? [CIFilter])?.map(\.name)
        precondition(filters == ["CIColorControls", "CIHueAdjust", "CITemperatureAndTint"])
        let shade = host.sublayers!.first { $0.name == "Vignette" }!
        precondition(shade.opacity == 0.75 && shade.backgroundColor == style.vignetteTint?.cgColor && shade.mask?.contents != nil)
        let roots = style.stack.map { node($0, in: host)! }
        let line = roots[0].sublayers![0], clock = roots[1].sublayers![0]
        precondition(clock.name == "StudioText" && clock.sublayers?.contains { $0.name == "StudioTitle" && $0.contents != nil } == true)
        precondition(roots[2].sublayers?.first?.name == "Weather.snow" && roots[3].sublayers?.first?.name == "Weather.rain")
        let box = host.convert(line.bounds, from: line)
        precondition(abs(box.midX - 180) < 0.01 && abs(box.midY - 315) < 0.01)
        precondition(abs(box.width - 6) < 0.01 && abs(box.height - 320) < 0.01)
        precondition(item.contains(CGPoint(x: 180, y: 205), in: viewport))
        precondition(!item.contains(CGPoint(x: 250, y: 135), in: viewport))
        var excluded = item
        excluded.opacity = 0
        precondition(!excluded.contains(item.center(in: viewport), in: viewport))
        excluded = item
        excluded.locked = true
        precondition(!excluded.contains(item.center(in: viewport), in: viewport))
        excluded = item
        excluded.visible = false
        precondition(!excluded.contains(item.center(in: viewport), in: viewport))
        let gradient = StudioLayer(content: .art(.gradient()))
        precondition(!gradient.contains(gradient.center(in: viewport), in: viewport))
        let action = line.animation(forKey: "studio.motion") as? CABasicAnimation
        precondition(action?.keyPath == "transform.rotation.z" && action?.duration == 2 && action?.autoreverses == true)
        engine.setPointer(x: 1, y: -1)
        let center = item.center(in: viewport, pointer: CGPoint(x: 1, y: -1))
        let placed = CGPoint(x: center.x, y: viewport.height - center.y)
        precondition(roots[0].position == placed)
        for root in roots { root.beginTime -= 3 }
        engine.setRunning(false)
        engine.setPointer(x: -1, y: 1)
        precondition(roots[0].position == placed)
        let now = CACurrentMediaTime()
        for root in roots {
            precondition(root.speed == 0 && root.timeOffset >= 3)
            let child = root.sublayers![0]
            precondition(child.convertTime(now, from: nil) == child.convertTime(now + 60, from: nil))
        }
        let extra = StudioLayer(motion: .pulse, content: .art(.rectangle()))
        style.stack.insert(extra, at: 0)
        engine.update(style)
        let added = node(extra, in: host)!
        precondition(added.speed == 0 && added.sublayers![0].animation(forKey: "studio.motion") != nil)
        let frozen = roots[0].timeOffset
        engine.setRunning(true)
        precondition(added.speed == 1 && roots.allSatisfy { $0.speed == 1 })
        precondition(abs(roots[0].convertTime(CACurrentMediaTime(), from: nil) - frozen) < 0.1)
        engine.stop()
        precondition(roots.allSatisfy { $0.superlayer == nil } && added.superlayer == nil)
        precondition(base.filters == nil && CATransform3DIsIdentity(base.transform))
        print("Studio: transforms, hit testing, clock, multi-weather, animation, pause, resume and cleanup passed")
    }
}
