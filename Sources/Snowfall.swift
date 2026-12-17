// SnowViewRepresentable & EffectsViewRepresentable, Stefan Blos (2022).
// Adapted from GetStream/EffectsLibrary eaf607b under Apache 2.0.
// AppKit port: no UIKit/SwiftUI view, positive Y up, layered snow, steady
// state at first frame, bounded particle count and wind relative to height.
// See Resources/Snow-NOTICE.txt and EffectsLibrary-LICENSE.txt.
import AppKit
import QuartzCore
import ImageIO

enum SnowStyle: String, Codable, Sendable {
    case calm, flakes, blizzard

    var speed: CGFloat {
        switch self { case .calm: 0.72; case .flakes: 1; case .blizzard: 1.53 }
    }
}

@MainActor
struct SnowEmitter {
    let size: CGSize
    let settings: WeatherSettings

    static let crystals: [CGImage] = [1, 2, 5, 7].compactMap { number in
        guard let url = Bundle.main.url(forResource: "SnowCrystal\(number)", withExtension: "png"),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 128,
            kCGImageSourceShouldCacheImmediately: true
        ] as CFDictionary)
    }

    // The line extends upwind. A gust can bring particles in from either side
    // without leaving a triangular gap by the edge of the display.
    func createBaseLayer(plane: Int, powder: CGImage, rate: CAFrameRateRange) -> CAEmitterLayer {
        let config = settings.detail
        let height = size.height
        let drift = config.drift(wind: settings.wind)
        let margin = height * (0.12 + 0.09 * config.swirl)
        let width = size.width + 2 * margin + abs(drift) * height
        let containerLayer = CAEmitterLayer()
        containerLayer.name = "Powder.\(plane)"
        containerLayer.bounds = CGRect(origin: .zero, size: size)
        containerLayer.anchorPoint = .zero
        containerLayer.emitterPosition = CGPoint(x: (size.width - drift * height) / 2, y: height + height * 0.03)
        containerLayer.fillMode = .forwards
        containerLayer.renderMode = .unordered
        containerLayer.emitterShape = .line
        containerLayer.emitterSize = CGSize(width: width, height: 0)
        let originalSeed = 1817 + UInt32(plane * 571)
        if let variant = settings.seed {
            let mix = (variant &* 0x9e3779b9) &+ 0x85ebca6b
            containerLayer.seed = originalSeed ^ mix
        } else {
            containerLayer.seed = originalSeed
        }
        let transit = [18.8, 13.2, 9.5][plane]
        let particleCount: CGFloat = switch config.style {
        case .calm: 510
        case .flakes: 720
        case .blizzard: 1480
        }
        let count = particleCount * [0.46, 0.36, 0.18][plane] * min(2, width / max(height * 1.6, 1))
        let cell = createCell(with: powder, plane: plane, transit: transit, drift: drift, count: count)
        containerLayer.emitterCells = [cell]
        containerLayer.speed = Float(settings.tempo * config.style.speed)
        containerLayer.timeOffset = Double(cell.lifetime + cell.lifetimeRange)
        if config.swirl > 0 {
            let gust = CAKeyframeAnimation(keyPath: "position.x")
            let amplitude = height * [0.011, 0.019, 0.027][plane] * config.swirl
            gust.values = [0.0, -0.5, -0.26, 0.90, 0.45, 0.52, -0.74, -0.57, 0.0].map { NSNumber(value: $0 * amplitude) }
            gust.calculationMode = .cubic
            gust.duration = [22.7, 18.3, 14.6][plane]
            gust.repeatCount = .infinity
            if settings.seed != nil {
                gust.timeOffset = Double(containerLayer.seed) / Double(UInt32.max) * gust.duration
            }
            gust.preferredFrameRateRange = rate
            containerLayer.add(gust, forKey: "gust")
        }
        return containerLayer
    }

    // Update the named cell in place. Replacing the emitter would restart
    // its simulation and make distant powder jump during colour edits.
    static func setTint(_ color: StudioColor?, on layer: CAEmitterLayer) {
        guard let alpha = layer.emitterCells?.first?.color?.alpha else { return }
        layer.setValue(powderColor(color, alpha: alpha), forKeyPath: "emitterCells.powder.color")
    }

    private static func powderColor(_ color: StudioColor?, alpha: CGFloat) -> CGColor {
        color?.cgColor.copy(alpha: alpha) ?? CGColor(red: 0.94, green: 0.97, blue: 1, alpha: alpha)
    }

    private func createCell(with content: CGImage, plane: Int, transit: CGFloat,
                            drift: CGFloat, count: CGFloat) -> CAEmitterCell {
        let config = settings.detail
        let cell = CAEmitterCell()
        cell.name = "powder"
        cell.contents = content
        cell.contentsScale = 1
        let depth = (CGFloat(plane) - 1) * config.depth
        let dimension = (5 + 2.3 * depth) * settings.size * min(size.width, size.height) / 960
        cell.scale = dimension / CGFloat(content.width)
        cell.scaleRange = cell.scale * 0.34
        cell.scaleSpeed = cell.scale * 0.09 / transit
        cell.magnificationFilter = CALayerContentsFilter.linear.rawValue
        cell.minificationFilter = CALayerContentsFilter.trilinear.rawValue
        cell.spinRange = 0.55
        cell.velocity = size.height * hypot(1, drift) / transit
        cell.velocityRange = cell.velocity * 0.17
        cell.emissionLongitude = -.pi / 2 + atan(drift)
        cell.emissionRange = 0.12 * config.swirl
        cell.yAcceleration = -0.06 * size.height / (transit * transit)
        cell.birthRate = Float(count / transit)
        cell.lifetime = Float(transit * 1.32)
        cell.lifetimeRange = Float(transit * 0.05)
        cell.alphaRange = 0.13
        cell.alphaSpeed = -0.08 / Float(transit)
        cell.fillMode = .forwards
        cell.color = Self.powderColor(settings.tint, alpha: 0.55 + 0.15 * depth)
        return cell
    }
}
