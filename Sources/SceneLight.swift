import CoreGraphics
import Foundation
import simd

/// A small, premultiplied texture prepared once in the scene decoder. Only
/// the rectangle enclosing the authored quad needs to be composited.
struct SceneLight: Sendable {
    private typealias V = SIMD3<Double>
    static let side = 144
    let image: CGImage
    private let region: CGRect

    // Texture UVs start at the upper left. The scene and Core Animation are Y-up.
    func frame(in bounds: CGRect) -> CGRect {
        CGRect(x: bounds.minX + region.minX * bounds.width, y: bounds.maxY - region.maxY * bounds.height,
               width: region.width * bounds.width, height: region.height * bounds.height)
    }

    static let standard = SceneLight()

    init?(radial: Bool = false, points: [[Double]] = [], start: [Double] = [], end: [Double] = [],
          feather: [Double] = [], exponent: Double = 1, intensity: Double = 1) {
        let corners: [V]
        if points.isEmpty || points.allSatisfy(\.isEmpty) {
            corners = radial ? [V(0,0,1), V(1,0,1), V(1,1,1), V(0,1,1)]
                             : [V(0.4,0.25,1), V(0.6,0.25,1), V(0.8,0.8,1), V(0.2,0.8,1)]
        } else {
            guard points.count == 4, points.allSatisfy({ $0.count >= 2 }) else { return nil }
            corners = points.map { V($0[0], $0[1], 1) }
        }
        let x = corners.map(\.x), y = corners.map(\.y)
        let rect = CGRect(x: x.min()!, y: y.min()!, width: x.max()! - x.min()!, height: y.max()! - y.min()!)
            .intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        guard !rect.isEmpty else { return nil }

        // Project the four corners to a unit square. Its top edge is the
        // emitter. Perspective keeps the light anchored as the beam widens.
        let basis = simd_double3x3(columns: (corners[0], corners[1], corners[3]))
        guard abs(basis.determinant) > 1e-10 else { return nil }
        let inverse = basis.inverse
        let weights = (inverse * corners[2]) * V(-1, 1, 1)
        guard weights.min() > 1e-8 else { return nil } // folded or degenerate quad
        let transform = simd_double3x3(diagonal: 1 / weights) * inverse
        let side = Self.side
        guard let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
                                      bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let data = context.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        data.initialize(repeating: 0, count: side * side * 4)
        let color = { (rgb: [Double], fallback: V) -> V in
            guard rgb.count >= 3 else { return fallback }
            return simd_clamp(V(rgb[0], rgb[1], rgb[2]), V.zero, V(repeating: 1))
        }
        let far = color(end, V(1, 0.91, 0.73))
        let near = color(start, far)
        let power = max(0.25, min(5, exponent))
        let edge = min(0.5, max(0.12, feather.first ?? 0.28))
        let tip = min(0.5, max(0.14, feather.dropFirst().first ?? 0.16))
        let gain = min(2, max(0, intensity)) * (radial ? 0.36 : 0.14)

        func smooth(_ t: Double) -> Double {
            let q = min(1, max(0, t))
            return q * q * (3 - 2 * q)
        }
        // Keep a transparent border even when a project extends beyond its plane.
        for j in 1..<(side - 1) {
            let fy = Double(j) / Double(side - 1)
            for i in 1..<(side - 1) {
                let fx = Double(i) / Double(side - 1)
                let q = transform * V(rect.minX + fx * rect.width, rect.minY + fy * rect.height, 1)
                let z = q.sum()
                guard z > 0 else { continue }
                let u = q.y / z, v = q.z / z
                guard u > 0, u < 1, v > 0, v < 1 else { continue }
                let distance: Double, falloff: Double
                if radial {
                    distance = hypot(2 * u - 1, 2 * v - 1)
                    guard distance < 1 else { continue }
                    falloff = (1 - smooth(distance)) * (1 - distance)
                } else {
                    distance = v
                    let width = smooth(min(u, 1 - u) / edge) * (0.25 + 3 * u * (1 - u))
                    falloff = width * smooth(min(v, 1 - v) / tip) * (1 - v)
                }
                let border = smooth(min(fx, 1 - fx, fy, 1 - fy) / 0.06)
                let alpha = (255 * gain * falloff * border).rounded()
                let tint = near + (far - near) * pow(distance, power)
                let offset = (j * side + i) * 4
                for c in 0..<3 { data[offset + c] = UInt8((tint[c] * alpha).rounded()) }
                data[offset + 3] = UInt8(alpha)
            }
        }
        guard let texture = context.makeImage() else { return nil }
        image = texture
        region = rect
    }
}
