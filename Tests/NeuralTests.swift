import CoreGraphics
import Foundation

@main
struct NeuralTests {
    private static let rgb = CGColorSpace(name: CGColorSpace.sRGB)!

    private static func bitmap(_ width: Int, _ height: Int) -> CGContext {
        CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                  space: rgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    }

    private static func color(_ r: Int, _ g: Int, _ b: Int, alpha: CGFloat = 1) -> CGColor {
        CGColor(colorSpace: rgb, components: [CGFloat(r) / 255, CGFloat(g) / 255, CGFloat(b) / 255, alpha])!
    }

    private static func bytes(_ image: CGImage) -> [UInt8] {
        let context = bitmap(image.width, image.height)
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return Array(UnsafeBufferPointer(start: context.data!.assumingMemoryBound(to: UInt8.self),
                                         count: image.width * image.height * 4))
    }

    static func main() async throws {
        let old = Data(#"{"rotation":0,"zoom":1,"offsetX":0,"offsetY":0,"upscale":true}"#.utf8)
        let legacy = try JSONDecoder().decode(PhotoFraming.self, from: old)
        precondition(legacy.neural == nil && legacy.upscale)
        let framing = PhotoFraming(neural: true)
        let encoded = try JSONEncoder().encode(framing.normalized)
        let decoded = try JSONDecoder().decode(PhotoFraming.self, from: encoded)
        precondition(decoded == framing)
        let source = bitmap(491, 273)
        source.setFillColor(color(60, 60, 60))
        source.fill(CGRect(x: 0, y: 0, width: 491, height: 273))
        source.setFillColor(color(220, 220, 220))
        for x in [100, 232, 464] {
            source.fill(CGRect(x: x, y: 0, width: 1, height: 273))
        }
        let image = source.makeImage()!
        let size = CGSize(width: 982, height: 546)
        let unchanged = try await framing.neuralEnhanced(image, viewport: CGSize(width: 300, height: 160))
        precondition(unchanged == nil)
        let prediction = try await framing.neuralEnhanced(image, viewport: size)!
        precondition(prediction.width == 982 && prediction.height == 546)
        let pixels = bytes(prediction)
        // Direct float32 reference from the eight TensorFlow convolutions on
        // a single vertical line. Two of these lines lie on input tile joins.
        let reference = [60, 60, 60, 60, 60, 60, 62, 59, 59, 78, 188, 204, 89, 50, 61, 54, 57, 60, 60, 59, 60, 59]
        for x in [100, 232, 464] {
            for y in [0, 81, 82, 240, 545] {
                for (i, expected) in reference.enumerated() {
                    let index = 4 * (y * 982 + x * 2 - 10 + i)
                    for channel in 0..<3 {
                        precondition(abs(Int(pixels[index + channel]) - expected) <= 4,
                                     "Unexpected prediction at \(x), \(y), \(i): \(pixels[index + channel]) != \(expected)")
                    }
                }
            }
        }
        let classic = try await legacy.enhanced(image, viewport: size)!
        precondition(bytes(classic) != pixels)

        let split = bitmap(300, 240)
        split.setFillColor(color(200, 30, 60))
        split.fill(CGRect(x: 0, y: 0, width: 300, height: 120))
        split.setFillColor(color(40, 190, 75, alpha: 0.5))
        split.fill(CGRect(x: 0, y: 120, width: 300, height: 120))
        let rotated = try await PhotoFraming(rotation: 90, neural: true)
            .neuralEnhanced(split.makeImage()!, viewport: CGSize(width: 480, height: 600))!
        let halves = bytes(rotated)
        let left = 4 * (300 * 480 + 120), right = 4 * (300 * 480 + 360)
        precondition(halves[left] > 170 && halves[left + 1] < 60 && halves[left + 3] == 255)
        precondition(halves[right] < 40 && halves[right + 1] > 80 && abs(Int(halves[right + 3]) - 128) < 2)
        let tilted = try await PhotoFraming(rotation: -29.5, zoom: 1.3, offsetX: 2, offsetY: -1, neural: true)
            .neuralEnhanced(image, viewport: size)!
        let tiltPixels = bytes(tilted)
        for i in stride(from: 3, to: tiltPixels.count, by: 4) {
            precondition(tiltPixels[i] == 255, "An empty pixel appeared along a rotated tile edge")
        }
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await framing.neuralEnhanced(image, viewport: size)
        }
        do {
            _ = try await cancelled.value
            preconditionFailure("Neural render ignored cancellation")
        } catch is CancellationError {}
        print("FSRCNN ×2: Core ML weights, pixel reference, tile seams, rotation, alpha, cancellation and old presets OK")
    }
}
