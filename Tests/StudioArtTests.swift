import AppKit
import ImageIO

@main
struct StudioArtTests {
    static func fixture(_ url: URL, jpeg: Bool = false) throws {
        let c = CGContext(data: nil, width: 2048, height: 1024, bitsPerComponent: 8, bytesPerRow: 0,
                          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.setFillColor(red: 0.4, green: 0.8, blue: 1, alpha: 0.5)
        c.fill(CGRect(x: 0, y: 0, width: 2048, height: 1024))
        let file = CGImageDestinationCreateWithURL(url as CFURL, (jpeg ? "public.jpeg" : "public.png") as CFString, 1, nil)!
        CGImageDestinationAddImage(file, c.makeImage()!, [kCGImagePropertyOrientation: jpeg ? 6 : 1] as CFDictionary)
        guard CGImageDestinationFinalize(file) else { throw CocoaError(.fileWriteUnknown) }
    }

    @MainActor static func main() async throws {
        let viewport = CGSize(width: 1440, height: 900)
        let small = CGSize(width: 720, height: 700)
        let rect = StudioArt.rectangle()
        precondition(rect.size(in: viewport) == CGSize(width: rect.width, height: rect.height))
        precondition(rect.size(in: small).width == rect.width / 2)
        precondition(rect.size(in: .zero) == .zero)
        var circle = StudioArt.circle()
        circle.width = 120
        circle.height = 40
        precondition(circle.size(in: viewport) == CGSize(width: 120, height: 120))
        var line = StudioArt.line()
        line.alpha = .nan
        line.height = -8
        line.width = .infinity
        line.strokeWidth = 77
        line.radius = 99
        let valid = line.normalized
        precondition(valid.width.isFinite && valid.height == 1 && valid.alpha == 1)
        precondition(valid.strokeWidth == 0.5 && valid.radius == 0.5)
        var fade = StudioArt.gradient()
        precondition(fade.size(in: small) == small)
        fade.angle = 45
        let (start, end) = fade.endpoints(in: viewport)
        let dx = viewport.width * (end.x - start.x), dy = viewport.height * (end.y - start.y)
        precondition(dx > 0 && dy < 0 && abs(dx + dy) < 0.001)
        fade.angle = 90
        let vertical = fade.endpoints(in: viewport)
        precondition(abs(vertical.start.y - 1) < 0.001 && abs(vertical.end.y) < 0.001)
        let renderer = StudioArtRenderer()
        renderer.root.opacity = 0.3
        renderer.root.position = CGPoint(x: 52, y: 70)
        renderer.root.zPosition = 3
        let transform = CGAffineTransform(rotationAngle: 0.45).scaledBy(x: 2, y: 2)
        renderer.root.setAffineTransform(transform)
        renderer.update(fade, viewport: viewport, scale: 2)
        let surface = renderer.root.sublayers![0]
        let gradient = surface.sublayers![0] as! CAGradientLayer
        precondition(!gradient.isHidden && gradient.colors?.count == 2 && renderer.root.bounds.size == viewport)
        precondition((gradient.colors?.last as! CGColor).alpha == 0)
        renderer.update(circle, viewport: small, scale: 2)
        precondition(surface.cornerRadius == 30 && surface.bounds.width == 60)
        renderer.update(valid, viewport: viewport, scale: 1)
        precondition(surface.borderWidth == 0.5 && gradient.isHidden)
        precondition(renderer.root.opacity == 0.3 && renderer.root.position == CGPoint(x: 52, y: 70))
        precondition(renderer.root.zPosition == 3 && renderer.root.affineTransform() == transform)
        print("StudioArt: shape geometry, gradient direction, transparency and outer transform passed")

        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        let png = root.appendingPathComponent("alpha.png")
        let jpg = root.appendingPathComponent("portrait.jpg")
        try fixture(png)
        try fixture(jpg, jpeg: true)
        var photo = StudioArt.image(png)
        photo.width = 256
        photo.height = 128
        let size = try await photo.imageInfo()
        precondition(size == CGSize(width: 2048, height: 1024))
        let portrait = StudioArt.image(jpg)
        let rotated = try await portrait.imageInfo()
        precondition(rotated == CGSize(width: 1024, height: 2048))
        let matched = portrait.matchingAspect(rotated)
        precondition(matched.height == matched.width * 2)
        let model = [rect, valid, circle, fade, photo, portrait]
        let saved = try JSONEncoder().encode(model)
        let loaded = try JSONDecoder().decode([StudioArt].self, from: saved)
        precondition(loaded == model)
        renderer.update(photo, viewport: viewport, scale: 1)
        for _ in 0..<100 {
            if surface.contents != nil { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let image = surface.contents as! CGImage
        precondition(image.width == 512 && image.height == 256)
        precondition([CGImageAlphaInfo.last, .first, .premultipliedFirst, .premultipliedLast].contains(image.alphaInfo))
        precondition(surface.contentsGravity == .resizeAspect)
        photo.fit = .fill
        renderer.update(photo, viewport: viewport, scale: 1)
        precondition(surface.contentsGravity == .resizeAspectFill)
        renderer.update(portrait, viewport: viewport, scale: 1)
        renderer.update(rect, viewport: viewport, scale: 1)
        try await Task.sleep(for: .milliseconds(90))
        precondition(surface.contents == nil)
        renderer.update(portrait, viewport: viewport, scale: 1)
        renderer.stop()
        try await Task.sleep(for: .milliseconds(90))
        precondition(surface.contents == nil)
        try fm.removeItem(at: jpg)
        do { _ = try await portrait.imageInfo(); preconditionFailure("Accepted a missing file") }
        catch { precondition(error.localizedDescription.contains("недоступен")) }
        let external = StudioArt.image(URL(string: "https://example.invalid/a.png")!)
        precondition(external.imagePath == nil)
        print("StudioArt: persistence, alpha PNG, EXIF, sampling limit, cancellation and missing file passed")
    }
}
