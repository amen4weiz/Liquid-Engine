import Foundation
import CoreGraphics

@main struct SceneFilterTests {
    static let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    static func context(_ width: Int, _ height: Int) -> CGContext {
        CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                  space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    }

    static func split(width: Int = 96, height: Int = 64) -> CGImage {
        let c = context(width, height)
        c.setFillColor(gray: 0, alpha: 1)
        c.fill(CGRect(x: 0, y: 0, width: width, height: height))
        c.setFillColor(gray: 1, alpha: 1)
        c.fill(CGRect(x: width / 2, y: 0, width: width / 2, height: height))
        return c.makeImage()!
    }

    static func pixel(_ image: CGImage, _ x: Int, _ y: Int = 32) -> [Int] {
        let c = context(image.width, image.height)
        c.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let p = c.data!.assumingMemoryBound(to: UInt8.self).advanced(by: (y * image.width + x) * 4)
        return (0...3).map { Int(p[$0]) }
    }

    static func main() {
        let original = split()
        func filter(_ name: String, _ parameters: [String: Any] = [:]) -> SceneFilter {
            SceneFilter(name: name, parameters: parameters) { value in
                if let binding = value as? [String: Any], binding["user"] as? String == "blur" { return "1 1" }
                return value
            }!
        }
        func draw(_ effects: SceneFilter...) -> CGImage {
            let result = SceneFilter.apply(effects, to: original)
            precondition(result.width == original.width && result.height == original.height)
            return result
        }
        precondition(draw() === original)
        precondition(SceneFilter(name: "workshop/notablur/effect.json", parameters: [:], value: { $0 }) == nil)
        let blur = filter("effects/blur/effect.json", ["g_Scale": ["user": "blur", "value": "0 0"]])
        let precise = filter("effects/workshop/2981960200/blurprecise/effect.json", ["scale": "1 1"])
        let soft = draw(blur)
        precondition(pixel(soft, 44)[0] > pixel(draw(precise), 44)[0])
        precondition(pixel(soft, 95)[3] == 255 && pixel(soft, 0)[3] == 255)
        precondition(pixel(draw(filter("blur", ["scale": [0, 1]])), 47)[0] == 0)
        precondition(pixel(draw(filter("blur", ["scale": "1 0.5"])), 47)[0] > 0)
        let red = filter("tint", ["color": "1 0 0"])
        let translucent = pixel(draw(red, filter("opacity", ["alpha": 0.5])), 85)
        precondition((126...129).contains(translucent[3]) && abs(translucent[0] - translucent[3]) <= 1)
        precondition(translucent[1] == 0 && translucent[2] == 0)
        let gray = pixel(draw(red, filter("grayscale")), 86)
        precondition(gray[0] > 0 && gray[0] == gray[1] && gray[1] == gray[2])
        let glow = draw(filter("bloom", ["bloomtint": "1 0 0", "bloomstrength": 1.0, "bloomthreshold": 0.5]))
        precondition(pixel(glow, 45)[0] > 0 && pixel(glow, 45)[1] == 0 && pixel(glow, 45)[3] == 255)
        let dark = draw(filter("brightnesscontrast", ["brightness": -0.5]))
        precondition(pixel(dark, 86)[0] < 160)
        var invert = filter("invert")
        invert.mask = split(width: 24, height: 16)
        let masked = draw(invert)
        precondition(pixel(masked, 25)[0] == 0 && pixel(masked, 80)[0] == 0)
        precondition((125...130).contains(pixel(draw(filter("invert", ["mix": 0.5])), 25)[0]))
        let shaded = draw(filter("vignette", ["intensity": 2.0]))
        precondition(pixel(shaded, 94, 1)[0] < pixel(shaded, 50)[0])
        for name in ["sepia", "gamma", "exposure", "hueshift", "sharpen", "pixelate", "blur", "bloom"] {
            _ = draw(filter(name, ["radius": Double.infinity, "scale": "NaN", "amount": 1e99, "size": -99999]))
        }
        print("Scene filters: bounded inputs, native effects, bindings, alpha, masks and layer order passed")
    }
}
