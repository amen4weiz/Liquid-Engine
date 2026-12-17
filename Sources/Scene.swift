import Foundation
import CoreGraphics
import CoreText
import CryptoKit
import ImageIO
import UniformTypeIdentifiers

struct LiveScene: Sendable {
    let size: CGSize
    let background: CGColor
    let layers: [LiveLayer]
    var unsupportedEffects: [String] = []
    var particles: [SceneParticle] = []
}

// Coordinates use Wallpaper Engine's orthographic scene units: origin at the
// bottom left, rotation in radians, layers in drawing order from back to front.
struct LiveLayer: Sendable {
    var image: CGImage
    let center: CGPoint
    let size: CGSize
    let rotation: CGFloat
    let opacity: Float
    let depth: CGFloat
    let blend: String
    var effects: [LiveEffect]
    var text: SceneText? = nil
    var accent: SceneAccent? = nil
}

struct LiveEffect: Sendable {
    let name: String
    let strength: Double
    let speed: Double
    var custom: SceneMotion? = nil
    var light: SceneLight?
    var filter: SceneFilter?
    var mask: CGImage?
    var direction: Double = 0
    var tint: CGColor?
    var density: Double = 1
}

// Both Rust calls are synchronous. Rust borrows the input only during the call.
// Its callbacks receive a path or a pixel buffer that Swift copies immediately.
private typealias EmitEntry = @convention(c) (UnsafeMutableRawPointer, UnsafePointer<UInt8>, Int, Int, Int) -> Void
private typealias EmitAsset = @convention(c) (UnsafeMutableRawPointer, Int32, UnsafePointer<UInt8>, Int, Int, Int) -> Void

@_silgen_name("liquid_engine_pkg_index")
private func packageIndex(_ header: UnsafeRawPointer, _ count: Int, _ fileSize: Int,
                          _ context: UnsafeMutableRawPointer, _ emit: EmitEntry) -> Int32
@_silgen_name("liquid_engine_tex_decode")
private func decodeTexture(_ bytes: UnsafeRawPointer, _ count: Int,
                           _ context: UnsafeMutableRawPointer, _ emit: EmitAsset)

private enum SceneError: LocalizedError {
    case invalid, noContent, cache

    var errorDescription: String? {
        switch self {
        case .invalid: return L("Не удалось прочитать сцену Wallpaper Engine. Проверьте файлы проекта.")
        case .noContent: return L("В сцене нет доступных слоёв изображения или видео. Проверьте, все ли файлы проекта загружены.")
        case .cache: return L("Не удалось сохранить фон в кэше Liquid Engine. Проверьте свободное место на диске.")
        }
    }
}

private typealias JSON = [String: Any]
private let maxPixels = 8192 * 4096
private let maxMember = 160 << 20

private final class SceneFiles {
    struct Member {
        let offset: Int
        let size: Int
    }

    private let url: URL
    private let root: URL
    private let package: FileHandle?
    private var entries = [String: Member]()
    private var remaining = 384 << 20
    private var jsonBudget = 12 << 20
    private var fonts: [String: CGFont] = [:]
    private var fontBudget = 24 << 20

    init(_ url: URL, size: Int) throws {
        self.url = url
        root = url.deletingLastPathComponent()
        guard url.pathExtension.lowercased() == "pkg" else {
            package = nil
            return
        }
        let file = try FileHandle(forReadingFrom: url)
        package = file
        guard let header = try file.read(upToCount: 4 << 20), !header.isEmpty else { throw SceneError.invalid }
        let ok = header.withUnsafeBytes { bytes in
            packageIndex(bytes.baseAddress!, bytes.count, size, Unmanaged.passUnretained(self).toOpaque()) {
                context, path, count, offset, length in
                let files = Unmanaged<SceneFiles>.fromOpaque(context).takeUnretainedValue()
                if let name = String(bytes: UnsafeBufferPointer(start: path, count: count), encoding: .utf8),
                   let key = SceneFiles.relative(name) {
                    files.entries[key.lowercased()] = Member(offset: offset, size: length)
                }
            }
        }
        guard ok == 1 else { throw SceneError.invalid }
    }

    deinit { try? package?.close() }

    func region(_ name: String) -> (URL, Int, Int)? {
        guard package != nil, let key = Self.relative(name), let entry = entries[key.lowercased()] else { return nil }
        return (url, entry.offset, entry.size)
    }

    // Keep font resources private to this scene. Nothing is installed or
    // registered with the system, and repeated instances share one face.
    func face(_ name: String) -> CGFont? {
        guard let path = Self.relative(name), path.lowercased().hasPrefix("fonts/"),
              ["ttf", "otf"].contains((path as NSString).pathExtension.lowercased()) else { return nil }
        if let face = fonts[path] { return face }
        guard fontBudget > 0, fonts.count < 12,
              let data = read(path, limit: min(fontBudget, 12 << 20)) else { return nil }
        fontBudget -= data.count
        guard data.count >= 12, data.starts(with: [0, 1, 0, 0]) || data.starts(with: "OTTO".utf8),
              let provider = CGDataProvider(data: data as CFData), let face = CGFont(provider) else { return nil }
        fonts[path] = face
        return face
    }

    // Package names are only index keys, never output paths. Loose projects may
    // refer to regular files beneath the project root, without symbolic links.
    static func relative(_ name: String) -> String? {
        guard name.utf8.count <= 1024, !name.contains(":"), !name.contains("\0") else { return nil }
        let path = name.replacingOccurrences(of: "\\", with: "/")
        let parts = path.split(separator: "/").filter { $0 != "." }
        guard !path.hasPrefix("/"), !parts.isEmpty, parts.count <= 32, !parts.contains("..") else { return nil }
        return parts.joined(separator: "/")
    }

    func read(_ name: String, limit: Int = maxMember, outsidePackage: Bool = false) -> Data? {
        guard let path = Self.relative(name), remaining > 0 else { return nil }
        let cap = min(remaining, limit)
        do {
            let result: Data?
            if let package, !outsidePackage {
                guard let entry = entries[path.lowercased()], (1...cap).contains(entry.size) else { return nil }
                try package.seek(toOffset: UInt64(entry.offset))
                result = try package.read(upToCount: entry.size)
                guard result?.count == entry.size else { return nil }
            } else {
                var url = root
                let parts = path.split(separator: "/")
                for (i, part) in parts.enumerated() {
                    let last = i == parts.count - 1
                    url.appendPathComponent(String(part), isDirectory: !last)
                    let info = try url.resourceValues(forKeys: [.fileResourceTypeKey, .fileSizeKey])
                    guard info.fileResourceType == (last ? .regular : .directory) else { return nil }
                    if last, (info.fileSize ?? Int.max) > cap { return nil }
                }
                let handle = try FileHandle(forReadingFrom: url)
                defer { try? handle.close() }
                result = try handle.read(upToCount: cap + 1)
            }
            guard let result, (1...cap).contains(result.count) else { return nil }
            remaining -= result.count
            return result
        } catch { return nil }
    }

    func json(_ name: String) -> JSON? {
        guard jsonBudget > 0, name.lowercased().hasSuffix(".json"),
              let data = read(name, limit: min(jsonBudget, 4 << 20)) else { return nil }
        jsonBudget -= data.count
        return try? JSONSerialization.jsonObject(with: data) as? JSON
    }

    func defaults() -> JSON {
        let project: JSON?
        if let data = read("project.json", limit: 1 << 20, outsidePackage: true) {
            project = try? JSONSerialization.jsonObject(with: data) as? JSON
        } else {
            project = json("project.json")
        }
        var properties = (project?["general"] as? JSON)?["properties"] as? JSON ?? [:]
        let changes = WebProperties.saved(url)
        if !changes.isEmpty {
            for field in WebProperties.fields(for: url) {
                guard let edit = changes[field.id], var property = properties[field.id] as? JSON else { continue }
                property["value"] = field.payload(edit)["value"]
                properties[field.id] = property
            }
        }
        return properties
    }

    // Resolve the common scene → model → material → first-pass texture chain.
    // No script, shader or external resource is evaluated.
    func texture(for image: String, override: String?) -> (asset: SceneAsset, pass: JSON, model: JSON)? {
        guard let image = Self.relative(image) else { return nil }
        let model = json(image) ?? [:]
        let material = (model["material"] as? String).flatMap(json) ?? model
        let pass = (material["passes"] as? [JSON])?.first ?? [:]
        let texture = (pass["textures"] as? [Any])?.first as? String
        let implicit = image.lowercased().hasSuffix(".json") ?
            ((image as NSString).lastPathComponent as NSString).deletingPathExtension : image
        guard var name = Self.relative(override ?? texture ?? implicit) else { return nil }
        let ext = (name as NSString).pathExtension.lowercased()
        if !["tex", "jpg", "jpeg", "png", "webp", "mp4", "mov", "m4v"].contains(ext) {
            name += ".tex"
        }
        let names = name.lowercased().hasPrefix("materials/") ? [name] : ["materials/" + name, name]
        for path in names {
            if let data = read(path), let asset = SceneAsset.decode(data) { return (asset, pass, model) }
        }
        return nil
    }

    // Packages built with shared engine models can lack the model or material
    // JSON. Prefer a named background, then a large non-mask texture.
    func background() -> SceneAsset? {
        let candidates = entries.filter { path, entry in
            entry.size <= maxMember && [".tex", ".png", ".jpg", ".jpeg", ".mp4", ".mov"].contains(where: path.hasSuffix)
            && !["mask", "noise", "normalmap", "preview", "particles/"].contains(where: path.contains)
        }.sorted { a, b in
            let aBG = a.key.contains("background")
            let bBG = b.key.contains("background")
            if aBG != bBG { return aBG }
            return a.value.size != b.value.size ? a.value.size > b.value.size : a.key < b.key
        }
        for item in candidates.prefix(12) {
            if let data = read(item.key), let asset = SceneAsset.decode(data) { return asset }
        }
        return nil
    }
}

private enum SceneAsset {
    case image(CGImage)
    case video(Data)

    private final class Output { var value: SceneAsset? }

    static func decode(_ data: Data) -> SceneAsset? {
        guard !data.isEmpty else { return nil }
        if !data.starts(with: "TEXV".utf8) { return encoded(data) }
        let out = Output()
        data.withUnsafeBytes { bytes in
            decodeTexture(bytes.baseAddress!, bytes.count, Unmanaged.passUnretained(out).toOpaque()) {
                context, format, ptr, length, width, height in
                let out = Unmanaged<Output>.fromOpaque(context).takeUnretainedValue()
                let payload = Data(bytes: ptr, count: length)
                if format == 0, let provider = CGDataProvider(data: payload as CFData),
                   let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                                       bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) {
                    out.value = .image(image)
                } else if format != 0 {
                    out.value = SceneAsset.encoded(payload)
                }
            }
        }
        return out.value
    }

    private static func encoded(_ data: Data) -> SceneAsset? {
        // DesktopEngine validates the video track and forbids external AV references.
        if data.count >= 12, data.dropFirst(4).starts(with: "ftyp".utf8) { return .video(data) }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let type = CGImageSourceGetType(source) as String?,
              [UTType.png, .jpeg, .gif, .webP].contains(where: { $0.identifier == type }),
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = info[kCGImagePropertyPixelWidth] as? Int, let h = info[kCGImagePropertyPixelHeight] as? Int,
              (1...16384).contains(w), (1...16384).contains(h), w * h <= maxPixels,
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        return .image(image)
    }
}

private enum PreparedScene {
    case media(SceneAsset)
    case layers(LiveScene)
}

// Resolve authored values and project defaults. Scripts are never evaluated.
private final class SceneRenderer {
    private let files: SceneFiles
    private let properties: JSON
    private let general: JSON
    private let objects: [JSON]
    private var parents: [Int: JSON] = [:]
    private var unsupported = Set<String>()
    private var pixelsFree = 24 * 1024 * 1024
    private var workPixels = maxPixels * 4
    private var lightBudget = 160

    init(_ files: SceneFiles, descriptor: String) {
        self.files = files
        let scene = files.json(descriptor)
        properties = files.defaults()
        general = scene?["general"] as? JSON ?? [:]
        objects = Array(((scene?["objects"] as? [JSON]) ?? []).prefix(512))
        for object in objects {
            if let id = (object["id"] as? NSNumber)?.intValue { parents[id] = object }
        }
    }

    private func value(_ raw: Any?) -> Any? {
        var result = raw
        for _ in 0..<4 {
            guard let binding = result as? JSON else { break }
            if binding["script"] != nil { unsupported.insert("SceneScript") }
            let user = binding["user"] as? JSON
            let key = binding["user"] as? String ?? user?["name"] as? String
            if let key, let property = properties[key] as? JSON, let selected = property["value"] {
                if let condition = user?["condition"] {
                    return String(describing: selected) == String(describing: condition)
                }
                return selected
            }
            result = binding["value"]
        }
        return result
    }

    private func bool(_ raw: Any?, default fallback: Bool = true) -> Bool {
        let v = value(raw)
        if let n = v as? NSNumber { return n.boolValue }
        if let s = v as? String {
            switch s.lowercased() {
            case "0", "false", "off": return false
            case "1", "true", "on": return true
            default: break
            }
        }
        return fallback
    }

    private func number(_ raw: Any?) -> Double? {
        let scalar = value(raw)
        let n = (scalar as? NSNumber)?.doubleValue ?? (scalar as? String).flatMap(Double.init)
        guard let n, n.isFinite, abs(n) <= 1_000_000 else { return nil }
        return n
    }

    private func vector(_ raw: Any?) -> [Double] {
        let scalar = value(raw)
        if let text = scalar as? String, text.utf8.count < 256 {
            return text.split(whereSeparator: \.isWhitespace).prefix(4).compactMap { number(String($0)) }
        }
        return (scalar as? [Any])?.prefix(4).compactMap(number) ?? []
    }

    private func color(_ raw: Any?, fallback: CGFloat = 0) -> CGColor {
        let rgb = vector(raw).map { min(1, max(0, $0)) }
        guard rgb.count >= 3 else { return CGColor(gray: fallback, alpha: 1) }
        return CGColor(red: rgb[0], green: rgb[1], blue: rgb[2], alpha: 1)
    }

    private func lineage(_ object: JSON) -> [JSON]? {
        var chain = [object]
        var visited = Set<Int>()
        while let id = (chain.last?["parent"] as? NSNumber)?.intValue, let parent = parents[id] {
            guard chain.count < 32, visited.insert(id).inserted else { return nil }
            chain.append(parent)
        }
        guard chain.allSatisfy({ bool($0["visible"]) }), (number(object["alpha"]) ?? 1) > 0 else { return nil }
        return chain
    }

    private func parallax(_ object: JSON) -> CGFloat {
        let raw = object["parallaxDepth"] ?? object["parallaxdepth"]
        guard bool(general["cameraparallax"], default: raw != nil) else { return 0 }
        let depth = vector(raw).prefix(2).map(abs).max() ?? number(raw) ?? 1
        let amount = number(general["cameraparallaxamount"]) ?? 1
        let mouse = number(general["cameraparallaxmouseinfluence"]) ?? 1
        return min(1, max(0, depth * amount * mouse))
    }

    private func blend(_ object: JSON, pass: JSON) -> String {
        let name = value(object["blending"] ?? pass["blending"]) as? String
        switch name?.lowercased() {
        case "additive", "add", "linear dodge": return "additive"
        case "screen": return "screen"
        case "multiply", "multiplicative": return "multiply"
        default: return "normal"
        }
    }

    private func effectName(_ identifier: String) -> String? {
        let key = identifier.prefix(512).lowercased().filter { $0.isLetter }
        if key.contains("cloudmotion") || key.contains("cloudmovement") { return "cloud" }
        if key.contains("glitter") || key.contains("twinkle") { return "glitter" }
        if key == "iris" || key.contains("effectsiris") { return "iris" }
        if key.contains("cursorripple") { return "cursorRipple" }
        if key.contains("ripple") { return "ripple" }
        if key.contains("water") || key.contains("waves") || key.contains("flowmap") { return "water" }
        if key.contains("shake") { return "shake" }
        if key.contains("pulse") || key.contains("pulsat") || key.contains("breathing") { return "pulse" }
        if key.contains("flicker") || key.contains("lightblink") { return "flicker" }
        if key.contains("lightshaft") || key.contains("lightray") || key.contains("godray") { return "light" }
        if key.contains("sway") || key.contains("foliage") || key.contains("oscillate") { return "sway" }
        if key.contains("spin") || key.contains("rotate") || key.contains("rotation") { return "spin" }
        if key.contains("scroll") || key.contains("uvpan") { return "scroll" }
        if key.contains("particle") { return "particles" }
        return nil
    }

    private func effect(_ object: JSON) -> LiveEffect? {
        guard bool(object["visible"]), bool(object["enabled"]) else { return nil }
        let path = object["file"] as? String ?? ""
        let config = files.json(path) ?? [:]
        var identifiers = [path, object["shader"] as? String, config["name"] as? String].compactMap { $0 }
        var parameters = JSON()
        var maskPath: String?
        func collect(_ source: JSON) {
            for (key, item) in source.prefix(96) where key.utf8.count <= 80 {
                let normalized = key.lowercased().filter { $0.isLetter || $0.isNumber }
                parameters[normalized.replacingOccurrences(of: "uieditorproperties", with: "")] = item
            }
        }
        func pass(_ p: JSON) {
            for case let texture as String in ((p["textures"] as? [Any]) ?? []).prefix(8)
                where texture.utf8.count < 512 && (texture.lowercased().hasPrefix("masks/") || texture.lowercased().hasPrefix("materials/masks/")) {
                maskPath = texture
            }
            if let shader = p["shader"] as? String { identifiers.append(shader) }
            if let combos = p["combos"] as? JSON, let mode = combos["RAYMODE"] ?? combos["raymode"] {
                parameters["raymode"] = mode
            }
            collect(p["constantshadervalues"] as? JSON ?? [:])
        }
        for p in ((config["passes"] as? [JSON]) ?? []).prefix(6) {
            if let material = p["material"] as? String {
                identifiers.append(material)
                let definition = files.json(material)
                for component in ((definition?["passes"] as? [JSON]) ?? []).prefix(4) { pass(component) }
            }
            pass(p)
        }
        collect(object)
        pass(object)
        for override in ((object["passes"] as? [JSON]) ?? []).prefix(8) { pass(override) }
        if let name = object["name"] as? String { identifiers.append(name) }
        if let fx = CustomSceneEffects.resolve(object, parameters: parameters, defaults: properties, region: files.region) {
            return fx
        }
        func mask(alpha: Bool = false) -> CGImage? {
            guard let maskPath, pixelsFree > 0, !Task.isCancelled,
                  let relative = SceneFiles.relative(maskPath) else { return nil }
            let prefix = relative.lowercased().hasPrefix("materials/") ? "" : "materials/"
            let suffix = (relative as NSString).pathExtension.isEmpty ? ".tex" : ""
            guard let data = files.read(prefix + relative + suffix),
                  case let .image(original) = SceneAsset.decode(data),
                  let scaled = raster(original, fill: CGColor(gray: 1, alpha: 1), brightness: 1,
                                      mirrorX: false, mirrorY: false, estimate: 64) else { return nil }
            let twoChannels = data.count >= 22 && data.starts(with: "TEXV".utf8) && data[18] == 8
            return alpha ? SceneFilter.alphaMask(scaled, vector: twoChannels) : scaled
        }
        for identifier in identifiers {
            if var filter = SceneFilter(name: identifier, parameters: parameters, value: value) {
                filter.mask = mask()
                if maskPath != nil && filter.mask == nil { unsupported.insert(L("Маска эффекта")); return nil }
                return LiveEffect(name: "filter", strength: 1, speed: 1, filter: filter)
            }
        }
        guard let name = identifiers.lazy.compactMap(effectName).first else {
            if let label = identifiers.first(where: { !$0.isEmpty }), unsupported.count < 32 {
                unsupported.insert(String(label.prefix(160)))
            }
            return nil
        }
        func normalized(_ keys: [String]) -> Double {
            for key in keys {
                let raw = parameters[key] ?? parameters["g" + key]
                if let n = number(raw) ?? vector(raw).map(abs).max() { return min(2, abs(n)) }
            }
            return 1
        }
        var strength = normalized(["strength", "amplitude", "amount", "intensity", "distortion", "wavestrength",
                                   "rippleamount", "ripplestrength", "shakeamplitude", "opacity", "distance", "magnitude"])
        if name == "glitter" { strength = normalized(["alpha", "strength"]) }
        if name == "light" { strength = normalized(["colorwintensity", "strength", "intensity"]) }
        if name == "iris" { strength = normalized(["noiseamount", "strength"]) }
        let speed = normalized(["speed", "rayspeed", "rate", "frequency", "wavespeed", "scrollspeed", "pulsespeed",
                                "rotationspeed", "ripplespeed", "timescale", "flow", "velocity"])
        guard strength > 0, speed > 0 || name == "light" else { return nil }
        var result = LiveEffect(name: name, strength: strength, speed: speed)
        result.direction = number(parameters["direction"]) ?? 0
        result.density = normalized(["density"])
        if let rgb = parameters["colorend"] ?? parameters["color"] { result.tint = color(rgb, fallback: 1) }
        if ["shake", "iris", "glitter", "cloud", "light"].contains(name), maskPath != nil {
            result.mask = mask(alpha: true)
            if result.mask == nil { unsupported.insert(L("Маска эффекта")); return nil }
        }
        if name == "light" {
            let pixels = SceneLight.side * SceneLight.side
            guard pixels <= pixelsFree, pixels <= workPixels, lightBudget > 0, !Task.isCancelled else { return nil }
            lightBudget -= 1
            workPixels -= pixels
            let points = (0..<4).map { vector(parameters["point" + String($0)]) }
            guard let light = SceneLight(radial: number(parameters["raymode"]) == 1, points: points,
                                         start: vector(parameters["colorastart"] ?? parameters["colorstart"]),
                                         end: vector(parameters["colorend"] ?? parameters["color"]),
                                         feather: vector(parameters["rayfeather"]),
                                         exponent: number(parameters["colorwexponent"]) ?? 1, intensity: strength) else {
                unsupported.insert(L("Геометрия световых лучей"))
                return nil
            }
            pixelsFree -= pixels
            result.light = light
        }
        return result
    }

    private func effects(_ object: JSON, pass: JSON) -> [LiveEffect] {
        var result = [LiveEffect]()
        if let shader = pass["shader"] as? String,
           effectName(shader) != nil || SceneFilter(name: shader, parameters: [:], value: value) != nil,
           let implicit = effect(pass) {
            result.append(implicit)
        }
        for entry in ((object["effects"] as? [JSON]) ?? []).prefix(12) {
            if let item = effect(entry), item.filter != nil || !result.contains(where: { $0.name == item.name }) { result.append(item) }
        }
        return result
    }

    private func canvasSize(_ fallback: CGSize) -> CGSize {
        let projection = general["orthogonalprojection"] as? JSON
        let w = number(projection?["width"]) ?? fallback.width
        let h = number(projection?["height"]) ?? fallback.height
        guard w >= 1, h >= 1, w <= 16384, h <= 16384, w*h <= Double(maxPixels) else { return fallback }
        return CGSize(width: w, height: h)
    }

    // Retain at most 96 MiB of premultiplied pixels. Drawing into a fresh buffer
    // releases the compressed container and the temporary Rust output.
    private func raster(_ source: CGImage?, fill: CGColor, brightness: Double, mirrorX: Bool, mirrorY: Bool,
                        estimate: Int) -> CGImage? {
        let w = source?.width ?? 1, h = source?.height ?? 1
        // A project may declare dozens of tiny procedural layers. Reserve
        // enough for a full 4K backdrop before splitting the remaining pixels.
        let floor = pixelsFree == 24 * 1024 * 1024 ? 3840 * 2160 : 512 * 1024
        let budget = min(pixelsFree, max(floor, 2 * pixelsFree / max(1, estimate)))
        guard budget > 0, workPixels > 0 else { return nil }
        workPixels -= w*h
        let scale = min(1, sqrt(Double(budget) / Double(w * h)), 8192 / Double(max(w,h)))
        let width = max(1, Int(Double(w)*scale)), height = max(1, Int(Double(h)*scale))
        guard width*height <= pixelsFree,
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width*4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let rect = CGRect(x: 0, y: 0, width: width, height: height)
        if let source {
            context.translateBy(x: mirrorX ? rect.width : 0, y: mirrorY ? rect.height : 0)
            context.scaleBy(x: mirrorX ? -1 : 1, y: mirrorY ? -1 : 1)
            context.interpolationQuality = .high
            context.draw(source, in: rect)
            // Apply the image's colour multiplier once, keeping the alpha
            // channel and premultiplication intact for transparent overlays.
            let rgb = fill.numberOfComponents == 4 ? Array((fill.components ?? []).prefix(3)) : [1, 1, 1]
            if rgb.count == 3, let bytes = context.data?.assumingMemoryBound(to: UInt8.self) {
                for channel in 0..<3 {
                    let gain = max(0, min(16, rgb[channel] * brightness))
                    guard gain != 1 else { continue }
                    let table = (0...255).map { UInt8(min(255, (CGFloat($0) * gain).rounded())) }
                    for i in stride(from: 0, to: width*height*4, by: 4) {
                        bytes[i+channel] = min(bytes[i+3], table[Int(bytes[i+channel])])
                    }
                }
            }
        } else {
            context.setFillColor(fill)
            context.fill(rect)
        }
        pixelsFree -= width * height
        return context.makeImage()
    }

    private struct Pose {
        var x = 0.0, y = 0.0, angle = 0.0, sx = 1.0, sy = 1.0, alpha = 1.0
    }

    private func pose(_ chain: [JSON], canvas: CGSize, size: CGSize) -> Pose? {
        var p = Pose()
        for (index, node) in chain.reversed().enumerated() {
            let origin = SceneText.origin(node["origin"], number: number) ?? vector(node["origin"])
            var scale = vector(node["scale"])
            if scale.count < 2, let factor = number(node["scale"]) { scale = [factor, factor] }
            let angles = vector(node["angles"])
            let dx = (origin.count > 1 ? origin[0] : (index == 0 ? canvas.width/2 : 0)) * p.sx
            let dy = (origin.count > 1 ? origin[1] : (index == 0 ? canvas.height/2 : 0)) * p.sy
            p.x += dx*cos(p.angle) - dy*sin(p.angle)
            p.y += dx*sin(p.angle) + dy*cos(p.angle)
            if angles.count >= 3 { p.angle += angles[2] }
            if scale.count > 1 { p.sx *= scale[0]; p.sy *= scale[1] }
            if index == chain.count-1 || !bool(node["disablepropagation"], default: false) {
                p.alpha *= min(1, max(0, number(node["alpha"]) ?? 1))
            }
            guard abs(p.sx) <= 10000, abs(p.sy) <= 10000, p.alpha > 0 else { return nil }
        }
        if let alignment = (chain.first?["alignment"] as? String)?.lowercased() {
            let dx = size.width*p.sx * (alignment.contains("left") ? 0.5 : alignment.contains("right") ? -0.5 : 0)
            let dy = size.height*p.sy * (alignment.contains("bottom") ? 0.5 : alignment.contains("top") ? -0.5 : 0)
            p.x += dx*cos(p.angle) - dy*sin(p.angle)
            p.y += dx*sin(p.angle) + dy*cos(p.angle)
        }
        guard p.sx != 0, p.sy != 0, abs(p.x) < 1_000_000, abs(p.y) < 1_000_000,
              size.width*abs(p.sx) <= 131072, size.height*abs(p.sy) <= 131072 else { return nil }
        return p
    }

    func liveScene() throws -> LiveScene? {
        // Avoid decoding a package's fallback image or video twice when it has
        // no layer graph. The caller follows a nil result with resolve(_:).
        guard !objects.isEmpty,
              case let .layers(scene) = try prepare(),
              !scene.particles.isEmpty || scene.layers.contains(where: {
                  $0.text != nil || $0.accent != nil || !$0.effects.isEmpty || $0.depth > 0
              }) else { return nil }
        return scene
    }

    private func textContent(_ object: JSON, countdown: SceneCountdown?) -> SceneText.Content? {
        let binding = object["text"] as? JSON
        let script = binding?["script"] as? String ?? ""
        let raw = script.isEmpty ? value(object["text"]) : value(binding?["value"])
        let source = raw as? String ?? (raw as? NSNumber)?.stringValue ?? ""
        let fallback = String(source.unicodeScalars.prefix(2048))
        if let countdown, let name = object["name"] as? String, let field = countdown.field(for: name) {
            return .countdown(countdown, field: field, title: fallback)
        }
        let inputs = binding?["scriptproperties"] as? JSON ?? [:]
        let options: JSON = inputs.count <= 128 ? inputs.compactMapValues { value($0) } : [:]
        if script.utf8.count <= 65536, script.lowercased().contains("countdown"),
           let timer = SceneCountdown(options: options) {
            let end = (options["finished"] as? String).map { String($0.unicodeScalars.prefix(128)) } ?? ""
            return .countdown(timer, field: nil, title: end)
        }
        if let clock = SceneClock.parse(script: script, options: options, fallback: fallback) {
            return .clock(clock)
        }
        if !script.isEmpty { unsupported.insert("SceneScript") }
        return fallback.isEmpty ? nil : .literal(fallback)
    }

    private func textLayer(_ object: JSON, chain: [JSON], canvas: CGSize, countdown: SceneCountdown?,
                           now: Date) -> LiveLayer? {
        guard let content = textContent(object, countdown: countdown) else { return nil }
        let sample = content.string(at: now)
        let points = min(123, max(1, number(object["pointsize"]) ?? 24))
        let declared = vector(object["size"])
        let wrap = bool(object["limitwidth"], default: false)
        let maxWidth = wrap ? min(4096, max(8, number(object["maxwidth"]) ?? 4096)) : 4096
        let rows = bool(object["limitrows"], default: false)
            ? Int(min(32, max(1, number(object["maxrows"]) ?? 1))) : 32
        let lines = sample.split(separator: "\n", omittingEmptySubsequences: false)
        let naturalWidth = Double(lines.map(\.count).max() ?? 1) * points * 4.2 + 8
        let naturalHeight = Double(min(rows, max(1, lines.count))) * points * 5.8
        let w = declared.count >= 2 ? declared[0] : min(maxWidth, naturalWidth)
        let h = declared.count >= 2 ? declared[1] : min(2048, naturalHeight)
        guard (1...4096).contains(w), (1...2048).contains(h) else { return nil }
        let size = CGSize(width: ceil(w), height: ceil(h))
        let pixels = Int(size.width * size.height)
        guard pixels <= min(pixelsFree, 4096 * 1024), let p = pose(chain, canvas: canvas, size: size) else { return nil }
        let name = String(((value(object["font"]) as? String) ?? "").unicodeScalars.prefix(512))
        let font = SceneText.makeFont(name, face: files.face(name), points: points,
                                      bold: bool(object["bold"], default: false),
                                      italic: bool(object["italic"], default: false))
        let spacing = vector(object["spacing"]).map { max(-64, min(256, $0)) }
        let horizontal = (value(object["horizontalalign"]) as? String)?.lowercased()
        let vertical = (value(object["verticalalign"]) as? String)?.lowercased()
        let align = CGPoint(x: horizontal == "left" ? 0 : horizontal == "right" ? 1 : 0.5,
                            y: vertical == "top" ? 1 : vertical == "bottom" ? 0 : 0.5)
        var opacity = p.alpha, stack = [LiveEffect]()
        var shadow: SceneText.Shadow?
        for item in ((object["effects"] as? [JSON]) ?? []).prefix(12) {
            guard bool(item["visible"]), bool(item["enabled"]) else { continue }
            let file = (item["file"] as? String)?.lowercased() ?? ""
            let constants = ((item["passes"] as? [JSON])?.first?["constantshadervalues"] as? JSON) ?? [:]
            if file.hasSuffix("/textshadow/effect.json") || file.hasSuffix("/dropshadow/effect.json") {
                let offset = vector(constants["shadowOffset"] ?? constants["offset"]).map { min(128, max(-128, $0)) }
                let alpha = max(0, min(1, number(constants["alpha"]) ?? 0.5))
                let tint = color(constants["shadowColor"] ?? constants["color"])
                let blur = min(32, max(0, number(constants["blur"]) ?? 2))
                shadow = SceneText.Shadow(color: tint.copy(alpha: alpha) ?? tint,
                                          offset: offset.count >= 2 ? CGSize(width: offset[0], height: offset[1]) :
                                            CGSize(width: 2, height: -2), blur: blur)
            } else if file.hasSuffix("/opacity/effect.json") {
                opacity *= max(0, min(1, number(constants["alpha"]) ?? 1))
            } else if let effect = effect(item) {
                stack.append(effect)
            }
        }
        guard opacity > 0 else { return nil }
        let text = SceneText(content: content, font: font, color: color(object["color"], fallback: 1), size: size,
                             spacing: spacing.count >= 2 ? CGSize(width: spacing[0], height: spacing[1]) : .zero,
                             alignment: align, rows: rows, wrap: wrap,
                             ellipsis: bool(object["limituseellipsis"], default: false), shadow: shadow,
                             mirrorX: p.sx < 0, mirrorY: p.sy < 0)
        guard let image = text.image(sample) else { return nil }
        pixelsFree -= pixels
        return LiveLayer(image: image, center: CGPoint(x: p.x, y: p.y),
                         size: CGSize(width: size.width * abs(p.sx), height: size.height * abs(p.sy)),
                         rotation: p.angle, opacity: Float(opacity), depth: parallax(object),
                         blend: blend(object, pass: [:]), effects: stack, text: text)
    }

    func prepare() throws -> PreparedScene {
        var layers = [LiveLayer]()
        var canvas: CGSize?
        var estimate = min(64, objects.filter { $0["image"] != nil }.count)
        var attempted = 0
        var systems = [SceneParticle]()
        var proceduralCount = 0
        let background = color(general["clearcolor"])
        let now = Date()
        var controller: (index: Int, countdown: SceneCountdown)?
        for (index, object) in objects.enumerated() {
            if let visible = object["visible"] as? JSON,
               let countdown = SceneCountdown.controller(visible, value: value) {
                if !countdown.valid { unsupported.insert(L("Дата отсчёта")) }
                controller = (index, countdown)
                break
            }
        }
        var textCount = 0
        for (index, object) in objects.enumerated() {
            try Task.checkCancellation()
            if controller?.index == index { continue }
            guard let chain = lineage(object) else { continue }
            if object["sound"] != nil { unsupported.insert("SceneSound") }
            if object["text"] != nil {
                guard textCount < 48 else { continue }
                textCount += 1
                let frame = canvas ?? canvasSize(CGSize(width: 1920, height: 1080))
                if let layer = textLayer(object, chain: chain, canvas: frame, countdown: controller?.countdown, now: now) {
                    canvas = frame
                    layers.append(layer)
                }
                continue
            }
            let frame = canvas ?? canvasSize(CGSize(width: 1920, height: 1080))
            if let particle = value(object["particle"]) as? String {
                guard systems.count < 24, let p = pose(chain, canvas: frame, size: .zero) else { continue }
                if let system = SceneParticle(object: object, value: value, position: CGPoint(x: p.x, y: p.y),
                                              scale: CGSize(width: p.sx, height: p.sy), alpha: p.alpha,
                                              definition: files.json(particle) ?? [:], rotation: p.angle, index: layers.count) {
                    systems.append(system)
                }
                continue
            }
            // Some materials generate their entire surface instead of supplying
            // an image. Their placeholder white texture is intentionally absent.
            let passes = ((object["effects"] as? [JSON]) ?? []).prefix(12)
            if let first = passes.first, let path = first["file"] as? String, path.utf8.count <= 512,
               bool(first["visible"]), bool(first["enabled"]) {
                let constants = ((first["passes"] as? [JSON])?.first?["constantshadervalues"] as? JSON) ?? [:]
                let dial = SceneDial.recognizes(path)
                let accent = SceneAccent(path: path, parameters: constants, value: value, defaults: properties) { name in
                    guard proceduralCount < 96, pixelsFree > 0, !Task.isCancelled,
                          let raw = files.read("materials/" + name + ".tex", limit: 4 << 20),
                          case let .image(texture) = SceneAsset.decode(raw) else { return nil }
                    return raster(texture, fill: CGColor(gray: 1, alpha: 1), brightness: 1, mirrorX: false,
                                  mirrorY: false, estimate: 64)
                }
                let rays = object["shape"] != nil && effectName(path) == "light"
                if dial || rays || accent != nil {
                    let dims = vector(object["size"])
                    let size = dims.count >= 2 ? CGSize(width: ceil(dims[0]), height: ceil(dims[1])) : frame
                    guard (1...16384).contains(size.width), (1...16384).contains(size.height),
                          let p = pose(chain, canvas: frame, size: size) else { continue }
                    var text: SceneText?
                    let image: CGImage
                    var fx = [LiveEffect]()
                    if dial {
                        let pixels = Int(size.width * size.height)
                        guard textCount < 48, pixels <= pixelsFree,
                              let clock = SceneDial.text(path: path, parameters: constants, value: value,
                                  size: size, defaults: properties, mirrorX: p.sx < 0, mirrorY: p.sy < 0),
                              let sample = clock.image(clock.content.string(at: now)) else { continue }
                        image = sample
                        text = clock
                        textCount += 1
                        pixelsFree -= pixels
                    } else {
                        guard proceduralCount < 96, let placeholder = raster(nil, fill: CGColor(gray: 0, alpha: 0),
                            brightness: 1, mirrorX: false, mirrorY: false, estimate: 1) else { continue }
                        image = placeholder
                        proceduralCount += 1
                        if rays, let ray = effect(first) { fx = [ray] }
                    }
                    canvas = frame
                    layers.append(LiveLayer(image: image, center: CGPoint(x: p.x, y: p.y),
                        size: CGSize(width: size.width * abs(p.sx), height: size.height * abs(p.sy)),
                        rotation: p.angle, opacity: Float(p.alpha), depth: parallax(object),
                        blend: blend(object, pass: [:]), effects: fx, text: text, accent: accent))
                    continue
                }
            }
            guard let image = value(object["image"]) as? String else { continue }
            if image.lowercased().hasSuffix("composelayer.json") {
                let stack = effects(object, pass: [:])
                for i in layers.indices {
                    let free = max(0, 12-layers[i].effects.count)
                    layers[i].effects.append(contentsOf: stack.prefix(free))
                }
                continue
            }
            attempted += 1
            if attempted > 64 || pixelsFree <= 0 || workPixels <= 0 { continue }
            defer { estimate = max(1, estimate - 1) }
            let video: Data? = autoreleasepool {
                let instance = object["instance"] as? JSON
                let override = (instance?["textures"] as? [Any])?.first as? String
                let isSolid = image.lowercased().hasSuffix("solidlayer.json")
                let texture = isSolid ? nil : files.texture(for: image, override: override)
                let source: CGImage?
                switch texture?.asset {
                case let .image(layer): source = layer
                case let .video(data): return data
                case nil:
                    guard isSolid else { return nil }
                    source = nil
                }
                let declared = vector(object["size"] ?? texture?.model["size"])
                let natural = CGSize(width: source?.width ?? 1920, height: source?.height ?? 1080)
                let size = declared.count >= 2 ? CGSize(width: declared[0], height: declared[1]) : natural
                let useSize = isSolid && size.width >= 1 && size.height >= 1 && size.width <= 8192 && size.height <= 4096
                let frame = canvas ?? canvasSize(useSize ? size : natural)
                guard size.width > 0, size.height > 0, let p = pose(chain, canvas: frame, size: size),
                      let image = raster(source, fill: color(object["color"], fallback: 1),
                                         brightness: number(object["brightness"]) ?? 1,
                                         mirrorX: p.sx < 0, mirrorY: p.sy < 0, estimate: estimate) else { return nil }
                canvas = frame
                let pass = texture?.pass ?? [:]
                var stack = effects(object, pass: pass)
                if bool(general["camerashake"], default: false) {
                    let strength = min(2, abs(number(general["camerashakeamplitude"]) ?? 1))
                    let speed = min(2, abs(number(general["camerashakespeed"]) ?? 1))
                    if strength > 0, speed > 0 {
                        stack.append(LiveEffect(name: "shake", strength: strength, speed: speed))
                    }
                }
                layers.append(LiveLayer(image: image, center: CGPoint(x: p.x, y: p.y),
                                        size: CGSize(width: size.width*abs(p.sx), height: size.height*abs(p.sy)),
                                        rotation: p.angle, opacity: Float(p.alpha), depth: parallax(object),
                                        blend: blend(object, pass: pass), effects: stack))
                return nil
            }
            if let video { return .media(.video(video)) }
        }
        if layers.isEmpty, !systems.isEmpty,
           let blank = raster(nil, fill: CGColor(gray: 0, alpha: 0), brightness: 1, mirrorX: false, mirrorY: false, estimate: 1) {
            let frame = canvasSize(CGSize(width: 1920, height: 1080))
            canvas = frame
            layers.append(LiveLayer(image: blank, center: CGPoint(x: frame.width/2, y: frame.height/2),
                size: frame, rotation: 0, opacity: 1, depth: 0, blend: "normal", effects: []))
        }
        if let canvas, !layers.isEmpty {
            if !systems.isEmpty { layers[0].effects.append(LiveEffect(name: "particles", strength: 1, speed: 1)) }
            let bloom = bool(general["bloom"], default: false) ?
                SceneFilter(name: "bloom", parameters: general, value: value) : nil
            // Bake static filters once per texture. Preserve the authored
            // order, including effects applied to a composition layer.
            for index in layers.indices {
                try Task.checkCancellation()
                var filters = layers[index].effects.compactMap(\.filter)
                if let bloom, layers[index].image.width > 1, layers[index].text == nil { filters.append(bloom) }
                if !filters.isEmpty {
                    layers[index].image = SceneFilter.apply(filters, to: layers[index].image)
                    if layers[index].text == nil { layers[index].effects.removeAll { $0.filter != nil } }
                }
            }
            return .layers(LiveScene(size: canvas, background: background, layers: layers,
                                     unsupportedEffects: unsupported.sorted(), particles: systems))
        }
        if (attempted > 0 || objects.isEmpty), let asset = files.background() { return .media(asset) }
        throw SceneError.noContent
    }

    static func render(_ files: SceneFiles, descriptor: String) throws -> SceneAsset {
        let prepared = try SceneRenderer(files, descriptor: descriptor).prepare()
        switch prepared {
        case .media(let asset): return asset
        case .layers(let scene):
            guard let canvas = CGContext(data: nil, width: Int(scene.size.width), height: Int(scene.size.height),
                                         bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                         bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { throw SceneError.noContent }
            canvas.setFillColor(scene.background)
            canvas.fill(CGRect(origin: .zero, size: scene.size))
            for layer in scene.layers {
                canvas.saveGState()
                switch layer.blend {
                case "additive": canvas.setBlendMode(.plusLighter)
                case "multiply": canvas.setBlendMode(.multiply)
                case "screen": canvas.setBlendMode(.screen)
                default: break
                }
                canvas.setAlpha(CGFloat(layer.opacity))
                canvas.translateBy(x: layer.center.x, y: layer.center.y)
                canvas.rotate(by: layer.rotation)
                let bounds = CGRect(x: -layer.size.width/2, y: -layer.size.height/2,
                                    width: layer.size.width, height: layer.size.height)
                canvas.draw(layer.image, in: bounds)
                if let effect = layer.effects.first(where: { $0.light != nil }), let light = effect.light {
                    if let mask = effect.mask ?? (layer.image.width > 1 ? layer.image : nil) {
                        canvas.clip(to: bounds, mask: mask)
                    }
                    canvas.draw(light.image, in: light.frame(in: bounds))
                }
                canvas.restoreGState()
            }
            guard let image = canvas.makeImage() else { throw SceneError.noContent }
            return .image(image)
        }
    }
}

enum SceneDecoder {
    // Limit memory use when several wallpaper selections arrive in quick succession.
    private static let lock = NSLock()

    static func layers(_ input: URL) throws -> LiveScene? {
        lock.lock()
        defer { lock.unlock() }
        try Task.checkCancellation()
        var url = input
        url.removeAllCachedResourceValues()
        guard url.isFileURL, let info = try? url.resourceValues(forKeys: [.fileSizeKey, .fileResourceTypeKey]),
              info.fileResourceType == .regular, let size = info.fileSize, size > 0,
              let files = try? SceneFiles(url, size: size) else { throw SceneError.invalid }
        let name = url.pathExtension.lowercased() == "pkg" ? "scene.json" : url.lastPathComponent
        return try SceneRenderer(files, descriptor: name).liveScene()
    }

    static func resolve(_ input: URL) throws -> (url: URL, kind: WallpaperKind) {
        lock.lock()
        defer { lock.unlock() }
        try Task.checkCancellation()
        var url = input
        url.removeAllCachedResourceValues()
        guard url.isFileURL, let info = try? url.resourceValues(forKeys: [.fileSizeKey, .fileResourceTypeKey, .contentModificationDateKey]),
              info.fileResourceType == .regular, let size = info.fileSize, size > 0 else { throw SceneError.invalid }

        let package = url.pathExtension.lowercased() == "pkg"
        let cache = URL.cachesDirectory.appending(path: "Liquid Engine/Scenes", directoryHint: .isDirectory)
        let project = url.deletingLastPathComponent().appendingPathComponent("project.json")
        let defaultsTime = try? project.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        let prefs = WebProperties.saved(url)
        let version = try? JSONSerialization.data(withJSONObject: prefs, options: [.sortedKeys])
        let identity = "scene-v6|\(version?.base64EncodedString() ?? "")|\(url.path)|\(size)|\(info.contentModificationDate?.timeIntervalSince1970 ?? 0)|\(defaultsTime?.timeIntervalSince1970 ?? 0)"
        let key = SHA256.hash(data: Data(identity.utf8)).map { String(format: "%02x", $0) }.joined()
        let jpg = cache.appendingPathComponent(key + ".jpg")
        let mp4 = cache.appendingPathComponent(key + ".mp4")
        // A loose scene's dependencies may change independently from scene.json.
        if package {
            for (file, kind) in [(jpg, WallpaperKind.image), (mp4, .video)] {
                if (try? file.resourceValues(forKeys: [.fileResourceTypeKey]).fileResourceType) == .regular {
                    return (file, kind)
                }
            }
        }

        guard let files = try? SceneFiles(url, size: size) else { throw SceneError.invalid }
        let asset = try SceneRenderer.render(files, descriptor: package ? "scene.json" : url.lastPathComponent)
        try Task.checkCancellation()
        do {
            try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
            switch asset {
            case .video(let data):
                try data.write(to: mp4, options: .atomic)
                return (mp4, .video)
            case .image(let image):
                let bytes = NSMutableData()
                guard let destination = CGImageDestinationCreateWithData(bytes, UTType.jpeg.identifier as CFString, 1, nil)
                else { throw SceneError.cache }
                CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.96] as CFDictionary)
                guard CGImageDestinationFinalize(destination) else { throw SceneError.cache }
                try (bytes as Data).write(to: jpg, options: .atomic)
                return (jpg, .image)
            }
        } catch { throw SceneError.cache }
    }
}
