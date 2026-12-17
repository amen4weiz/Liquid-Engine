import Foundation

// Fixed atlas layout for the Shiokaze material. Only RGBA image data at the
// validated package offsets is used. Scripts and package shaders stay inert.
struct SceneMotion: Sendable {
    enum Sheet: String, CaseIterable {
        case coast, wind, drift, tide, zones, signs, quay
        var size: (Int, Int) {
            switch self {
            case .coast: (3840, 2160)
            case .wind, .drift: (6396, 7560)
            case .tide: (4320, 2160)
            case .zones: (1920, 1296)
            case .signs: (2040, 900)
            case .quay: (2048, 1024)
            }
        }
        var byteCount: Int { size.0 * size.1 * 4 }
        var path: String { "materials/shiokaze_\(rawValue).tex" }

        func valid(_ bytes: Data) -> Bool {
            guard bytes.count == 75 else { return false }
            func word(_ offset: Int) -> Int {
                bytes.withUnsafeBytes { Int(UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self))) }
            }
            return bytes.starts(with: "TEXV0005\0TEXI0001\0".utf8) && word(18) == 0 &&
                bytes.dropFirst(46).starts(with: "TEXB0001\0".utf8) && word(59) == 1 && word(55) == 1 &&
                word(26) == size.0 && word(30) == size.1 && word(34) == size.0 && word(38) == size.1 &&
                word(63) == size.0 && word(67) == size.1 && word(71) == byteCount
        }
    }

    struct Settings: Sendable {
        let fabric: SIMD4<Float>
        let shore: SIMD4<Float>
        let rate: Double
        var animates: Bool { fabric != .zero || shore.x + shore.y + shore.z > 0 }
        var clock: Bool { shore.w > 0 }

        init(parameters: [String: Any], defaults: [String: Any]) {
            func scalar(_ value: Any?) -> Double? {
                let v = (value as? [String: Any])?["value"] ?? value
                if let n = (v as? NSNumber)?.doubleValue, n.isFinite { return n }
                if let s = v as? String {
                    if s == "false" { return 0 }
                    if s == "true" { return 1 }
                    if let n = Double(s), n.isFinite { return n }
                }
                return nil
            }
            func flag(_ name: String) -> Float {
                (scalar(defaults[name]) ?? scalar(parameters[name]) ?? 1) > 0.5 ? 1 : 0
            }
            let master = flag("master")
            fabric = SIMD4(flag("hair"), flag("tuft"), flag("jacket"), flag("hem")) * master
            let show = scalar(defaults["clock"]) ?? ((scalar(parameters["dial"]) ?? 0) >= 0 ? 1 : 0)
            let light = scalar(defaults["clocklight"]).map { $0 * 0.01 } ?? scalar(parameters["brightness"]) ?? 0.88
            shore = SIMD4(flag("sea") * master, flag("foam") * master, flag("lights") * master,
                          show > 0 ? Float(min(1.1, max(0, light))) : 0)
            rate = min(1.5, max(0.25, scalar(defaults["rate"]).map { $0 * 0.01 } ?? scalar(parameters["rate"]) ?? 1))
        }
    }

    let package: URL
    let offsets: [Sheet: Int]
    let settings: Settings
    static let maxPackage = 576 << 20

    // The drift sheet carries a 257-sample timing curve. It selects two
    // adjacent wind tiles, including the last-to-first wraparound.
    struct Pair {
        let a: Int, b: Int
        let ratio: Float, span: Float
    }
    static func keys(phase: Double, curve: [Double]) -> Pair {
        let angle = phase * 2 * Double.pi
        let cycle = phase * 2 + 0.233 + 0.027 * sin(angle) + 0.009 * sin(3 * angle)
        let x = min(255.999999, (cycle - floor(cycle)) * 256)
        let i = Int(x)
        let position = min(76.999985, max(0, curve[i] + (curve[i + 1] - curve[i]) * (x - floor(x))))
        let fraction = position - floor(position)
        let second = fraction >= 0.57
        let span = second ? 0.43 : 0.57
        let a = 2 * Int(position) + (second ? 1 : 0)
        return Pair(a: a, b: (a + 1) % 154, ratio: Float((fraction - (second ? 0.57 : 0)) / span), span: Float(span))
    }

    static func dial(_ date: Date, zone: TimeZone = .current) -> SIMD4<Float> {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let c = calendar.dateComponents([.hour, .minute, .weekday, .month, .day], from: date)
        return SIMD4(Float(c.hour ?? 0), Float(c.minute ?? 0), Float((c.weekday ?? 1) - 1),
                     Float((c.month ?? 1) * 100 + (c.day ?? 1)))
    }
}

enum CustomSceneEffects {
    static func resolve(_ effect: [String: Any], parameters: [String: Any], defaults: [String: Any],
                        region: (String) -> (URL, Int, Int)?) -> LiveEffect? {
        guard (effect["file"] as? String)?.lowercased() == "effects/shiokaze/effect.json",
              let (url, _, _) = region(SceneMotion.Sheet.coast.path), url.isFileURL,
              let info = try? url.resourceValues(forKeys: [.fileResourceTypeKey, .fileSizeKey]),
              info.fileResourceType == .regular, let size = info.fileSize, size <= SceneMotion.maxPackage,
              let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        var offsets = [SceneMotion.Sheet: Int]()
        for sheet in SceneMotion.Sheet.allCases {
            guard !Task.isCancelled, let (source, offset, length) = region(sheet.path), source == url,
                  length == sheet.byteCount + 75, offset >= 0, offset <= size - length,
                  (try? handle.seek(toOffset: UInt64(offset))) != nil,
                  let header = try? handle.read(upToCount: 75), sheet.valid(header) else { return nil }
            offsets[sheet] = offset + 75
        }
        let motion = SceneMotion(package: url, offsets: offsets, settings: .init(parameters: parameters, defaults: defaults))
        return LiveEffect(name: "shiokaze", strength: 1, speed: 1, custom: motion)
    }
}
