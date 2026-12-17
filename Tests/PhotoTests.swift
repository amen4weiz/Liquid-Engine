import AppKit
import ImageIO
import UniformTypeIdentifiers

@main
struct PhotoTests {
    static func main() async throws {
        let old = Data(#"{"brightness":0,"saturation":1,"contrast":1,"speed":1,"parallax":0,"ambience":"none","intensity":0.5,"vignette":0}"#.utf8)
        let legacy = try JSONDecoder().decode(WallpaperEffects.self, from: old)
        precondition(legacy.framing == nil)
        let saved = WallpaperEffects(framing: PhotoFraming(rotation: 423, zoom: 99, offsetX: .nan, upscale: true)).normalized
        precondition(saved.framing == PhotoFraming(rotation: 63, zoom: 8, upscale: true))
        let loaded = try JSONDecoder().decode(WallpaperEffects.self, from: JSONEncoder().encode(saved))
        precondition(saved == loaded)
        testLayout()
        let source = bitmap(width: 120, height: 80)
        source.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        source.fill(CGRect(x: 0, y: 0, width: 120, height: 40))
        source.setFillColor(CGColor(red: 0, green: 1, blue: 0, alpha: 1))
        source.fill(CGRect(x: 0, y: 40, width: 120, height: 40))
        let original = source.makeImage()!
        try await testBackdrop(original)
        let url = URL(fileURLWithPath: ".build/photo-\(UUID().uuidString).jpg")
        defer { try? FileManager.default.removeItem(at: url) }
        let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, original, [kCGImagePropertyOrientation: 6] as CFDictionary)
        precondition(CGImageDestinationFinalize(destination))
        let oriented = try await PhotoFraming.preview(url, maxPixelSize: 60)
        precondition(oriented.width == 40 && oriented.height == 60)
        checkClockwise(oriented)

        let viewport = CGSize(width: 240, height: 360)
        let automatic = try await PhotoFraming().enhanced(original, viewport: viewport)
        let small = try await PhotoFraming(upscale: true).enhanced(original, viewport: CGSize(width: 60, height: 40))
        precondition(automatic == nil && small == nil)
        let frame = PhotoFraming(rotation: 90, upscale: true)
        let enhanced = try await frame.enhanced(original, viewport: viewport)!
        precondition(enhanced.width == 240 && enhanced.height == 360)
        checkClockwise(enhanced)
        // Non-multiple of the 1024 px tile size on both axes.
        let tiled = try await PhotoFraming(upscale: true).enhanced(original, viewport: CGSize(width: 1620, height: 1080))!
        let full = bitmap(width: 1620, height: 1080)
        full.draw(tiled, in: CGRect(x: 0, y: 0, width: 1620, height: 1080))
        let data = full.data!.assumingMemoryBound(to: UInt8.self)
        for x in [0, 1023, 1024, 1619] {
            for y in [0, 55, 56, 400, 680, 1023, 1024, 1079] {
                let index = 4 * (y * 1620 + x)
                precondition(data[index + (y < 540 ? 1 : 0)] > 180)
            }
        }
        let crop = PhotoFraming(rotation: -23, zoom: 8, offsetX: 100, offsetY: 100, upscale: true)
        let zoomed = try await crop.enhanced(original, viewport: viewport)!
        let pixels = bitmap(width: 240, height: 360)
        pixels.draw(zoomed, in: CGRect(origin: .zero, size: viewport))
        let bytes = pixels.data!.assumingMemoryBound(to: UInt8.self)
        for corner in [0, 239, 359 * 240, 360 * 240 - 1] {
            precondition(bytes[4 * corner + 3] == 255)
        }
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await PhotoFraming.preview(url)
        }
        do {
            _ = try await cancelled.value
            preconditionFailure("Photo decoding ignored cancellation")
        } catch is CancellationError {}
        print("Photos: geometry, blurred backdrop, Retina, EXIF, Lanczos, cancellation and legacy settings OK")
    }

    private static func testBackdrop(_ original: CGImage) async throws {
        let background = try await PhotoFraming.blurredBackdrop(original)
        precondition(background.width == 120 && background.height == 80)
        let output = bitmap(width: 120, height: 80)
        output.draw(background, in: CGRect(x: 0, y: 0, width: 120, height: 80))
        let pixels = output.data!.assumingMemoryBound(to: UInt8.self)
        // The colour boundary softens, the bright edge dims and the corners stay opaque.
        let center = 4 * (120 * 40 + 60)
        precondition(pixels[center] > 30 && pixels[center + 1] > 30)
        precondition((100...230).contains(pixels[1]) && pixels[0] < 30)
        for corner in [0, 119, 120 * 79, 120 * 80 - 1] {
            precondition(pixels[4 * corner + 3] == 255)
        }
        let portrait = bitmap(width: 512, height: 1024).makeImage()!
        let reduced = try await PhotoFraming.blurredBackdrop(portrait)
        precondition(reduced.width == 192 && reduced.height == 384)
        let sample = bitmap(width: 1, height: 1)
        sample.draw(reduced, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        precondition(sample.data!.assumingMemoryBound(to: UInt8.self)[3] == 255)
    }

    private static func bitmap(width: Int, height: Int) -> CGContext {
        CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    }

    private static func checkClockwise(_ image: CGImage) {
        let context = bitmap(width: image.width, height: image.height)
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let bytes = context.data!.assumingMemoryBound(to: UInt8.self)
        let middle = image.height / 2 * image.width
        let left = 4 * (middle + image.width / 4), right = 4 * (middle + 3 * image.width / 4)
        precondition(bytes[left] > 180 && bytes[left + 1] < 80)
        precondition(bytes[right] < 80 && bytes[right + 1] > 180)
    }

    private static func testLayout() {
        let frame = CGSize(width: 1512, height: 982)
        let retina = CGSize(width: frame.width * 2, height: frame.height * 2)
        for image in [CGSize(width: 120, height: 80), CGSize(width: 480, height: 4096)] {
            for angle in [-270.0, -180, -89.9, -35, 0, 20, 45, 90, 177, 270] {
                for zoom in [1.0, 1.3, 8] {
                    let framing = PhotoFraming(rotation: angle, zoom: zoom, offsetX: -4, offsetY: 3)
                    let layout = framing.layout(image: image, viewport: frame)
                    let clamped = framing.clamped(image: image, viewport: frame)
                    let desktop = clamped.layout(image: image, viewport: retina)
                    precondition(abs(desktop.center.x - 2 * layout.center.x) < 1e-6)
                    precondition(abs(desktop.center.y - 2 * layout.center.y) < 1e-6)
                    let inverse = layout.transform(in: frame).inverted()
                    let bounds = CGRect(origin: .zero, size: layout.size).insetBy(dx: -1e-6, dy: -1e-6)
                    for x in [0, frame.width] {
                        for y in [0, frame.height] {
                            precondition(bounds.contains(CGPoint(x: x, y: y).applying(inverse)))
                        }
                    }
                }
            }
        }
    }
}
