import Foundation
import QuartzCore

@main @MainActor
struct SceneParticleTests {
    static func main() throws {
        typealias JSON = [String: Any]
        let defaults = GraphicsSettings.advanced
        defer { GraphicsSettings.advanced = defaults }
        GraphicsSettings.advanced = .init()
        func particle(_ name: String, _ overrides: JSON = [:], _ spec: JSON = [:], order: Int? = nil) -> SceneParticle? {
            let object: JSON = ["id": 14, "particle": "particles/" + name + ".json", "instanceoverride": overrides]
            return SceneParticle(object: object, value: { ($0 as? JSON)?["value"] ?? $0 },
                                 position: CGPoint(x: 240, y: 120), scale: CGSize(width: 2, height: 0.8), alpha: 0.5,
                                 definition: spec, rotation: .pi / 4, index: order)
        }
        let stage = CALayer()
        stage.bounds = CGRect(x: 0, y: 0, width: 640, height: 360)
        let plane = CALayer()
        plane.name = "Plane"
        stage.addSublayer(plane)
        let definition: JSON = [
            "emitter": [["name": "boxrandom", "rate": 12, "origin": "0 120 0", "distancemax": "80 40 0"] as JSON],
            "maxcount": 80,
            "initializer": [
                ["name": "lifetimerandom", "min": 2, "max": 2] as JSON,
                ["name": "velocityrandom", "min": "0 -90 0", "max": "0 -90 0"] as JSON,
                ["name": "sizerandom", "min": 6, "max": 6] as JSON,
                ["name": "alpharandom", "min": 0.5, "max": 0.5] as JSON
            ],
            "operator": [["name": "movement", "gravity": "0 -40 0"]]
        ]
        let over: JSON = ["rate": ["value": 0.5], "speed": 0.25, "lifetime": 2, "size": 0.5,
                          "alpha": 0.5, "colorn": "0.5 0.25 0.9"]
        let rain = particle("rainperspective", over, definition, order: 0)!
        precondition(rain.kind == .rain && rain.color == SIMD3(0.5, 0.25, 0.9))
        SceneParticle.install([rain, particle("rain_splashes")!, particle("fog1")!], on: stage)
        let fields = stage.sublayers!
        precondition(fields.map(\.name) == ["SceneParticles.rain", "Plane", "SceneParticles.splash", "SceneParticles.fog"])
        let field = fields[0]
        precondition(field.speed == 0.25 && field.position == rain.position && field.sublayers?.count == 24)
        precondition(abs(field.affineTransform().a - sqrt(2)) < 0.0001)
        let first = field.sublayers![0]
        precondition(first.bounds.width == 3 && first.bounds.height > first.bounds.width)
        guard let group = first.animation(forKey: "flight") as? CAAnimationGroup,
              let keys = group.animations as? [CAKeyframeAnimation],
              let opacity = keys.first(where: { $0.keyPath == "opacity" })?.values as? [Double],
              let points = keys.first(where: { $0.keyPath == "position" })?.values as? [NSValue] else {
            preconditionFailure("Missing particle trajectory")
        }
        precondition(group.duration == 4 && opacity == [0, 0.125, 0.125, 0])
        precondition(abs(points.first!.pointValue.y - points.last!.pointValue.y - 680) < 0.01)
        precondition((first.contents as! CGImage) === (field.sublayers![1].contents as! CGImage))
        stage.speed = 0
        precondition(first.convertTime(5, from: nil) == first.convertTime(100, from: nil))
        stage.sublayers = nil
        let paths = ["spark", "dust", "leaves5", "warp_beam_1", "magic_sparkle", "snow", "fireflies", "bubble"]
        let presets = paths.compactMap { particle($0) }
        precondition(presets.map(\.kind) == [.spark, .dust, .leaf, .beam, .star, .snow, .firefly, .bubble])
        SceneParticle.install(presets, on: stage)
        precondition(stage.sublayers?.count == paths.count)
        for key in ["alpha", "rate", "count", "lifetime", "speed", "size"] {
            precondition(particle("mist", [key: 0]) == nil)
        }
        precondition(particle("rain", [:], ["emitter": [["rate": 0]]]) == nil)
        let stress = Array(repeating: particle("rain", ["rate": 1000, "count": 999])!, count: 1000)
        for percent in [100, 50, 0] {
            stage.sublayers = nil
            GraphicsSettings.advanced = AdvancedGraphics(particlePercent: percent)
            SceneParticle.install(stress, on: stage)
            let fields = stage.sublayers ?? []
            precondition(fields.count == (percent > 0 ? 24 : 0))
            precondition(fields.reduce(0) { $0 + ($1.sublayers?.count ?? 0) } == 336 * percent / 100)
        }
        print("Scene particle tests passed. Emission, overrides, tint, order, pose, trajectories, pause and global budget.")
    }
}
