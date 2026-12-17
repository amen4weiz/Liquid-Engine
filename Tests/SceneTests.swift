import Foundation
import CoreGraphics
import ImageIO
import AVFoundation

private extension Data {
    mutating func words(_ values: Int...) {
        for number in values {
            var word = UInt32(number).littleEndian
            Swift.withUnsafeBytes(of: &word) { append(contentsOf: $0) }
        }
    }

    static func texture(_ payload: Data, format: Int = 0) -> Data {
        var tex = Data("TEXV0005\0TEXI0001\0".utf8)
        tex.words(format, 0, 4, 4, 4, 4, 0)
        tex.append(contentsOf: "TEXB0004\0".utf8)
        tex.words(1, Int(UInt32.max), 0, 1, 4, 4, 0, 0, payload.count)
        tex.append(payload)
        return tex
    }

    static func package(_ files: [(String, Data)]) -> Data {
        var pkg = Data()
        pkg.words(8)
        pkg.append(contentsOf: "PKGV0023".utf8)
        pkg.words(files.count)
        var body = Data()
        for (name, data) in files {
            pkg.words(name.utf8.count)
            pkg.append(contentsOf: name.utf8)
            pkg.words(body.count, data.count)
            body.append(data)
        }
        pkg.append(body)
        return pkg
    }
}

@main
struct SceneTests {
    private static func checkLightGeometry(_ scene: URL) throws {
        try Data("""
        {"general":{"orthogonalprojection":{"width":200,"height":100}},"objects":[
          {"image":"models/util/solidlayer.json","size":"200 100"},
          {"shape":"quad","effects":[{"file":"effects/lightshafts/effect.json","passes":[{
             "combos":{"DIRECTDRAW":1},"constantshadervalues":{
                "point0":"0.4 0.1","point1":"0.6 0.1","point2":"0.8 0.6","point3":"0.2 0.6",
                "colorastart":"1 0 0","colorend":"0 0 1","rayfeather":"0.25 0.05","rayspeed":0}}]}]},
          {"shape":"quad","effects":[{"file":"effects/lightshafts/effect.json","passes":[{
             "combos":{"RAYMODE":1},"constantshadervalues":{
                "point0":"0.75 0.25","point1":"0.75 0.75","point2":"0.25 0.75","point3":"0.25 0.25"}}]}]}
        ]}
        """.utf8).write(to: scene)
        guard let layers = try SceneDecoder.layers(scene)?.layers, layers.count == 3,
              let beam = layers[1].effects.first?.light,
              let halo = layers[2].effects.first?.light else { preconditionFailure("Missing light geometry") }
        precondition(layers[1].effects.first?.speed == 0)
        let bounds = CGRect(x: 0, y: 0, width: 200, height: 100)
        let frame = beam.frame(in: bounds)
        precondition(abs(frame.minX - 40) < 0.01 && abs(frame.minY - 40) < 0.01)
        precondition(abs(frame.width - 120) < 0.01 && abs(frame.height - 50) < 0.01)
        precondition(halo.frame(in: bounds) == CGRect(x: 50, y: 25, width: 100, height: 50))
        for light in [beam, halo] {
            let bytes = light.image.dataProvider!.data! as Data
            let last = light.image.width - 1
            func pixel(_ i: Int, _ j: Int, _ channel: Int = 3) -> UInt8 {
                bytes[j * light.image.bytesPerRow + i * 4 + channel]
            }
            for i in 0...last {
                precondition(pixel(i, 0) == 0 && pixel(i, last) == 0)
                precondition(pixel(0, i) == 0 && pixel(last, i) == 0)
            }
            let m = last / 2
            precondition(pixel(m, m) > 0)
            if light.image === beam.image {
                precondition(pixel(28, 12) == 0 && pixel(28, 106) > 0)
                precondition(pixel(m, 12) > pixel(m, 106))
                precondition(pixel(m, 12, 0) > pixel(m, 12, 2))
                precondition(pixel(m, 106, 0) < pixel(m, 106, 2))
            } else {
                precondition(pixel(m, m) > pixel(m, 30) && pixel(m, 30) == pixel(30, m))
                precondition(pixel(12, 12) == 0)
            }
        }
        precondition(SceneLight(points: Array(repeating: [0.1, 0.1], count: 4)) == nil)
        print("Directional and radial lights have soft transparent borders and follow their UV quads.")
    }

    static func main() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("LiquidEngineSceneTest-\(UUID().uuidString)")
        let folder = root.appendingPathComponent("project")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        var outputs = Set<URL>()
        defer {
            try? fm.removeItem(at: root)
            for url in outputs { try? fm.removeItem(at: url) }
        }
        let pkg = folder.appendingPathComponent("scene.pkg")
        let scene = folder.appendingPathComponent("scene.json")
        let background = Data.texture(Data([0, 0xf8, 0, 0, 0, 0, 0, 0]), format: 7)
        let overlay = Data.texture(Data(Array(repeating: [UInt8(0), 0, 255, 255], count: 16).flatMap { $0 }))
        let descriptor = Data("""
        {
            "general":{"orthogonalprojection":{"width":128,"height":64}},
            "objects":[
                {"image":"models/base.json","size":"128 64","origin":"64 32 0"},
                {"image":"overlay.tex","size":"64 64","origin":"96 32 0"},
                {"image":"overlay.tex","size":"128 64","visible":{"value":false}}
            ]
        }
        """.utf8)
        try Data.package([
            ("scene.json", descriptor),
            ("models\\base.json", Data(#"{"material":"materials/base.json"}"#.utf8)),
            ("materials/base.json", Data(#"{"passes":[{"textures":["base"]}]}"#.utf8)),
            ("materials/base.tex", background),
            ("materials/overlay.tex", overlay),
            ("../do-not-write.me", Data([42]))
        ]).write(to: pkg)
        let result = try SceneDecoder.resolve(pkg)
        outputs.insert(result.url)
        precondition(result.kind == .image && result.url.pathExtension == "jpg")
        precondition(!fm.fileExists(atPath: root.appendingPathComponent("do-not-write.me").path))
        let source = CGImageSourceCreateWithURL(result.url as CFURL, nil)!
        let image = CGImageSourceCreateImageAtIndex(source, 0, nil)!
        precondition(image.width == 128 && image.height == 64)
        let ctx = CGContext(data: nil, width: 128, height: 64, bitsPerComponent: 8, bytesPerRow: 512,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: 128, height: 64))
        let pixels = ctx.data!.assumingMemoryBound(to: UInt8.self)
        precondition(pixels[32 * 4] > 220 && pixels[32 * 4 + 2] < 30, "Background must be red")
        precondition(pixels[96 * 4] < 30 && pixels[96 * 4 + 2] > 220, "Overlay must be blue")
        let cached = try SceneDecoder.resolve(pkg)
        precondition(cached.url == result.url)
        let flat = try SceneDecoder.layers(pkg)
        precondition(flat == nil)

        // A published project keeps its property defaults outside the archive.
        // Inside, object → model → material → texture and effect → material →
        // shader are distinct references. No scripts or GPU code are executed.
        let project = folder.appendingPathComponent("project.json")
        try Data("""
        {"type":"scene","file":"scene.json","general":{"properties":{
            "mode":{"type":"combo","value":2},
            "water":{"type":"slider","value":0.65},
            "hidden":{"type":"bool","value":false}
        }}}
        """.utf8).write(to: project)
        let liveJSON = Data("""
        {"version":1,"general":{"clearcolor":"0.2 0.4 0.6","cameraparallax":true,
          "cameraparallaxamount":0.5,"orthogonalprojection":{"width":128,"height":64}},
         "objects":[
           {"id":1,"origin":"64 32 0","size":"128 64","image":"models/sea.json","parallaxDepth":"0 0",
            "effects":[
              {"file":"effects/waterwaves/effect.json","passes":[{"constantshadervalues":{
                "g_Strength":{"user":"water","value":1},"speed":1.4}}]},
              {"file":"effects/rotate/effect.json","visible":{"user":"hidden","value":true}},
              {"file":"effects/unsupported/effect.json"}]},
           {"id":2,"origin":"10 20 0","scale":"2 3 1","alpha":0.5},
           {"id":3,"parent":2,"image":"overlay.tex","origin":"3 4 0","size":"20 10","alpha":0.6,
            "angles":"0 0 0.4","blending":"screen","parallaxDepth":"0.8 0.8",
            "visible":{"user":{"name":"mode","condition":"2"},"value":false},
            "effects":[{"file":"effects/custom/effect.json","passes":[{"constantshadervalues":{"frequency":4}}]}]},
           {"id":4,"image":"overlay.tex","visible":{"user":"hidden","value":true}},
           {"id":5,"particle":"particles/dust.json","instanceoverride":{"alpha":0.5,"speed":1.2}},
           {"id":6,"image":"models/util/composelayer.json","effects":[{"file":"effects/shake/effect.json"}]},
           {"id":7,"parent":7,"image":"overlay.tex"}
         ]}
        """.utf8)
        try Data.package([
            ("scene.json", liveJSON),
            ("models/sea.json", Data(#"{"material":"materials/wave.json"}"#.utf8)),
            ("materials/wave.json", Data(#"{"passes":[{"shader":"genericimage2","blending":"additive","textures":["sea"]}]}"#.utf8)),
            ("materials/sea.tex", background), ("materials/overlay.tex", overlay),
            ("effects/custom/effect.json", Data(#"{"passes":[{"material":"materials/custom.json"}]}"#.utf8)),
            ("materials/custom.json", Data(#"{"passes":[{"shader":"effects/flicker"}]}"#.utf8))
        ]).write(to: pkg)
        let parsed = try SceneDecoder.layers(pkg)
        guard let live = parsed else { preconditionFailure("Missing live scene") }
        precondition(live.size == CGSize(width: 128, height: 64) && live.layers.count == 2)
        precondition(live.unsupportedEffects == ["effects/unsupported/effect.json"])
        let sea = live.layers[0], detail = live.layers[1]
        precondition(sea.depth == 0 && sea.blend == "additive")
        precondition(sea.effects.map(\.name) == ["water", "shake", "particles"])
        precondition(sea.effects[0].strength == 0.65 && sea.effects[0].speed == 1.4)
        precondition(detail.effects.map(\.name) == ["flicker", "shake"] && detail.effects[0].speed == 2)
        precondition(detail.center == CGPoint(x: 16, y: 32) && detail.size == CGSize(width: 40, height: 30))
        precondition(detail.blend == "screen" && detail.depth == 0.4 && detail.opacity == 0.3 && detail.rotation == 0.4)
        print("Scene effects, transforms, properties and material bindings passed")

        let jpeg = try Data(contentsOf: result.url)
        try Data.package([("materials/background.tex", Data.texture(jpeg))]).write(to: pkg)
        let embedded = try SceneDecoder.resolve(pkg)
        outputs.insert(embedded.url)
        let still = CGImageSourceCreateWithURL(embedded.url as CFURL, nil)!
        precondition(CGImageSourceCreateImageAtIndex(still, 0, nil)?.width == 128)

        func expectFailure(_ input: URL) {
            do {
                let unexpected = try SceneDecoder.resolve(input)
                outputs.insert(unexpected.url)
                preconditionFailure("Accepted \(input.lastPathComponent)")
            } catch { }
        }
        try Data([8, 0, 0, 0]).write(to: pkg)
        expectFailure(pkg)

        let external = root.appendingPathComponent("external.tex")
        try background.write(to: external)
        try Data(#"{"objects":[{"image":"../external.tex"}]}"#.utf8).write(to: scene)
        expectFailure(scene)
        let alias = folder.appendingPathComponent("alias.tex")
        try fm.createSymbolicLink(at: alias, withDestinationURL: external)
        try Data(#"{"objects":[{"image":"alias.tex"}]}"#.utf8).write(to: scene)
        expectFailure(scene)
        try fm.removeItem(at: alias)
        try background.write(to: alias)
        let loose = try SceneDecoder.resolve(scene)
        outputs.insert(loose.url)
        precondition(loose.kind == .image)

        try Data("""
        {"general":{"orthogonalprojection":{"width":128,"height":64}},"objects":[
          {"image":"models/util/solidlayer.json","size":"128 64","color":"0.2 0.3 0.4"},
          {"image":"alias.tex","size":"128 64","color":"0.5 1 1","brightness":0.5,"effects":[
            {"file":"effects/waterripple/effect.json"}, {"name":"Light Shafts"},
            {"name":"Pulse"}, {"name":"Foliage Sway"}, {"name":"Spin"}, {"name":"Scroll"},
            {"name":"Shake","passes":[{"constantshadervalues":{"strength":0}}]}
          ]}
        ]}
        """.utf8).write(to: scene)
        let looseLive = try SceneDecoder.layers(scene)
        guard let looseLive, looseLive.layers.count == 2 else { preconditionFailure("Missing solid + image") }
        let tinted = looseLive.layers[1]
        precondition(tinted.effects.map(\.name) == ["ripple", "light", "pulse", "sway", "spin", "scroll"])
        let tintedRed = CFDataGetBytePtr(tinted.image.dataProvider!.data!)![0]
        precondition((62...66).contains(tintedRed))

        let masks = folder.appendingPathComponent("materials/masks")
        try fm.createDirectory(at: masks, withIntermediateDirectories: true)
        try background.write(to: masks.appendingPathComponent("local.tex"))
        try Data("""
        {"general":{"orthogonalprojection":{"width":128,"height":64}},"objects":[
          {"image":"alias.tex","size":"128 64","effects":[
            {"file":"effects/cloudmotion/effect.json","passes":[{"constantshadervalues":{
              "ui_editor_properties_speed":0.1,"ui_editor_properties_amount":0.026}}]},
            {"file":"effects/iris/effect.json","passes":[{"textures":[null,"masks/local"]}]},
            {"file":"effects/blur/effect.json","passes":[{"textures":[null,"masks/local"]}]},
            {"file":"effects/glitter/effect.json"}]},
          {"id":5,"shape":"quad","effects":[{"file":"effects/lightshafts/effect.json"}]},
          {"particle":"particles/rain.json"},{"particle":"particles/presets/fog1.json"},
          {"image":"models/white.json","size":"128 64","effects":[{"file":"effects/garage_dust_drift/effect.json"}]},
          {"image":"models/white.json","size":"340 170","effects":[{"file":"effects/shore_clock/effect.json"}]}
        ]}
        """.utf8).write(to: scene)
        let compound = try SceneDecoder.layers(scene)
        guard let compound else { preconditionFailure("Missing live scene with masked effects") }
        precondition(compound.layers.count == 4 && compound.particles.count == 2)
        precondition(compound.unsupportedEffects.isEmpty)
        let initial = compound.layers[0].effects
        precondition(initial.map(\.name) == ["cloud", "iris", "glitter", "particles"])
        precondition(initial[0].speed == 0.1 && initial[0].strength == 0.026)
        precondition(initial[1].mask != nil && compound.layers[1].effects.first?.name == "light")
        precondition(compound.layers[2].accent != nil && compound.layers[3].text != nil)
        print("Compound scene passed. Animated masks, shader parameters, lights, particles, dust and clock.")

        try checkLightGeometry(scene)

        let sample = URL(fileURLWithPath: "Resources/aurora.mp4")
        if fm.fileExists(atPath: sample.path) {
            let video = try Data(contentsOf: sample)
            try Data.package([("materials/background.tex", Data.texture(video))]).write(to: pkg)
            let videoLayers = try SceneDecoder.layers(pkg)
            precondition(videoLayers == nil)
            let movie = try SceneDecoder.resolve(pkg)
            outputs.insert(movie.url)
            let restored = try Data(contentsOf: movie.url)
            precondition(movie.kind == .video && restored == video)
            let playable = try await AVURLAsset(url: movie.url).load(.isPlayable)
            precondition(playable)
            print("Scene embedded video playback passed")
        }
        print("Scene archive, composition, cache and path checks passed")
    }
}
