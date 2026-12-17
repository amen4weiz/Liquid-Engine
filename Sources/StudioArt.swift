import AppKit
import ImageIO
import UniformTypeIdentifiers

struct StudioArt: Codable, Equatable, Sendable {
    enum Kind: String, Codable, CaseIterable, Sendable {
        case image, circle, rectangle, line, gradient
        var title: String {
            switch self {
            case .image: L("Изображение")
            case .circle: L("Круг")
            case .rectangle: L("Прямоугольник")
            case .line: L("Линия")
            case .gradient: L("Градиент")
            }
        }
    }
    enum Fit: String, Codable, CaseIterable, Sendable { case fit, fill }

    var kind: Kind = .rectangle
    var width = 340.0
    var height = 190.0
    var radius = 28.0
    var strokeWidth = 0.0
    var stroke: StudioColor = .white
    var strokeAlpha = 1.0
    var color = StudioColor(0x71e6d3)
    var second = StudioColor(0x6692ff)
    var alpha = 1.0
    var secondAlpha = 1.0
    var gradient = false
    var angle = 45.0
    var imagePath: String?
    var imageID: UUID?
    var fit: Fit = .fit

    static func circle() -> Self {
        Self(kind: .circle, width: 184, height: 184, radius: 92, gradient: true)
    }
    static func rectangle() -> Self { Self() }
    static func line() -> Self {
        Self(kind: .line, width: 320, height: 6, radius: 3, color: .white, angle: 0)
    }
    static func gradient() -> Self {
        Self(kind: .gradient, radius: 0, color: StudioColor(0x09112a), second: StudioColor(0x304675),
             alpha: 0.78, secondAlpha: 0, gradient: true, angle: 270)
    }
    static func image(_ url: URL) -> Self {
        var art = Self(kind: .image, width: 380, height: 300, radius: 0)
        if url.isFileURL, url.host == nil || url.host == "" || url.host == "localhost" {
            art.imagePath = url.standardizedFileURL.path
            art.imageID = UUID()
        }
        return art.normalized
    }

    var title: String { kind.title }
    var maxRadius: Double { min(width, height) * 0.5 }
    var maxStroke: Double { min(maxRadius, 80) }

    func matchingAspect(_ pixels: CGSize) -> Self {
        guard pixels.width.isFinite, pixels.height.isFinite, pixels.width > 0, pixels.height > 0 else { return self }
        var result = normalized
        let scale = min(max(result.width, result.height) / max(pixels.width, pixels.height),
                        2880 / pixels.width, 1800 / pixels.height)
        result.width = (pixels.width * scale).rounded()
        result.height = (pixels.height * scale).rounded()
        return result.normalized
    }

    var normalized: Self {
        func clamp(_ value: Double, _ range: ClosedRange<Double>, _ fallback: Double = 0) -> Double {
            min(range.upperBound, max(range.lowerBound, value.isFinite ? value : fallback))
        }
        var result = self
        result.width = clamp(width, 1...2880, 340)
        result.height = kind == .circle ? result.width : clamp(height, 1...(kind == .line ? 240 : 1800), 190)
        result.radius = kind == .circle ? result.maxRadius : clamp(radius, 0...result.maxRadius)
        result.strokeWidth = clamp(strokeWidth, 0...result.maxStroke)
        result.alpha = clamp(alpha, 0...1, 1)
        result.secondAlpha = clamp(secondAlpha, 0...1, 1)
        result.strokeAlpha = clamp(strokeAlpha, 0...1, 1)
        result.color = color.normalized
        result.second = second.normalized
        result.stroke = stroke.normalized
        result.angle = clamp(angle, 0...360)
        if kind == .gradient {
            result.gradient = true
            result.radius = 0
            result.strokeWidth = 0
        }
        if kind != .image || imagePath?.hasPrefix("/") != true ||
            (imagePath?.utf8.count ?? 0) > 4096 || imagePath?.contains("\0") == true {
            result.imagePath = nil
            result.imageID = nil
        }
        return result
    }

    func size(in viewport: CGSize) -> CGSize {
        guard viewport.width.isFinite, viewport.height.isFinite, viewport.width > 0, viewport.height > 0 else { return .zero }
        if kind == .gradient { return viewport }
        let unit = min(viewport.width / 1440, viewport.height / 900)
        let art = normalized
        return CGSize(width: art.width * unit, height: art.height * unit)
    }

    // Project the whole rectangle onto the chosen direction. This keeps 45°
    // diagonal on a wide bar as well as a square. Angles run clockwise.
    func endpoints(in size: CGSize) -> (start: CGPoint, end: CGPoint) {
        guard size.width > 0, size.height > 0 else { return (.zero, .zero) }
        let radians = normalized.angle * .pi / 180
        let dx = cos(radians), dy = -sin(radians)
        let extent = (abs(dx) * size.width + abs(dy) * size.height) / 2
        let x = dx * extent / size.width, y = dy * extent / size.height
        return (CGPoint(x: 0.5 - x, y: 0.5 - y), CGPoint(x: 0.5 + x, y: 0.5 + y))
    }

    static let types: [UTType] = [.png, .jpeg, .heic, .heif, .webP, .tiff, .gif, .bmp] +
        [UTType(filenameExtension: "avif")].compactMap { $0 }

    @MainActor static func chooseImage() -> Self? {
        let panel = NSOpenPanel()
        panel.title = L("Изображение для слоя")
        panel.prompt = L("Выбрать")
        panel.allowedContentTypes = types
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        return .image(url)
    }

    func imageInfo() async throws -> CGSize {
        guard let path = normalized.imagePath else { throw ArtImages.Failure.missing }
        return try await ArtImages.shared.dimensions(path)
    }
}

// One decoder across the editor and all displays. The weak cache shares a
// decoded bitmap only while some visible layer still owns it.
private actor ArtImages {
    static let shared = ArtImages()
    private let images = NSMapTable<NSString, CGImage>.strongToWeakObjects()

    enum Failure: LocalizedError {
        case missing, size, invalid
        var errorDescription: String? {
            switch self {
            case .missing: L("Файл недоступен. Выберите изображение заново.")
            case .size: L("Выберите изображение до 64 МиБ и 100 Мп.")
            case .invalid: L("Не удалось открыть изображение. Проверьте формат файла.")
            }
        }
    }

    private func openImage(_ path: String) throws -> (CGImageSource, CGSize) {
        try Task.checkCancellation()
        guard path.hasPrefix("/"), let type = UTType(filenameExtension: (path as NSString).pathExtension),
              StudioArt.types.contains(type) else { throw Failure.invalid }
        let url = URL(fileURLWithPath: path)
        guard let info = try? url.resourceValues(forKeys: [.fileResourceTypeKey, .fileSizeKey]),
              info.fileResourceType == .regular, let count = info.fileSize, count > 0 else { throw Failure.missing }
        guard count <= 64 * 1024 * 1024 else { throw Failure.size }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let id = CGImageSourceGetType(source) as String?, StudioArt.types.contains(where: { $0.identifier == id }),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int
        else { throw Failure.invalid }
        guard (1...65536).contains(w), (1...65536).contains(h), w * h <= 100_000_000 else { throw Failure.size }
        let rotated = (props[kCGImagePropertyOrientation] as? Int ?? 1) >= 5
        return (source, rotated ? CGSize(width: h, height: w) : CGSize(width: w, height: h))
    }

    func dimensions(_ path: String) throws -> CGSize { try openImage(path).1 }

    func load(_ path: String, id: UUID?, pixels: Int) throws -> CGImage {
        let key = "\(id?.uuidString ?? "")|\(pixels)|\(path)" as NSString
        try Task.checkCancellation()
        if let hit = images.object(forKey: key) { return hit }
        let (source, size) = try openImage(path)
        let areaLimit = sqrt(8_000_000 / (size.width * size.height))
        let limit = min(pixels, Int(max(size.width, size.height) * min(1, areaLimit)))
        try Task.checkCancellation()
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: limit
        ] as CFDictionary), CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete else { throw Failure.invalid }
        try Task.checkCancellation()
        if images.count >= 32 { images.removeAllObjects() }
        images.setObject(image, forKey: key)
        return image
    }
}

@MainActor
final class StudioArtRenderer {
    let root = CALayer()
    private let surface = CALayer()
    private let gradient = CAGradientLayer()
    private var reading: Task<Void, Never>?
    private var previous: StudioArt?
    private var pixelLimit = 0

    init() {
        surface.name = "StudioArt.Content"
        gradient.name = "StudioArt.Gradient"
        root.addSublayer(surface)
        surface.addSublayer(gradient)
    }

    func update(_ value: StudioArt, viewport: CGSize, scale: CGFloat) {
        let art = value.normalized
        let size = art.size(in: viewport)
        let factor = scale.isFinite ? min(8, max(1, scale)) : 1
        guard previous != art || root.bounds.size != size || surface.contentsScale != factor else { return }
        let before = previous
        previous = art
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        root.bounds = CGRect(origin: .zero, size: size)
        surface.frame = root.bounds
        surface.contentsScale = factor
        let unit = size.width / art.width
        surface.cornerRadius = art.radius * unit
        surface.masksToBounds = surface.cornerRadius > 0 || art.kind == .image
        surface.borderWidth = art.strokeWidth * unit
        surface.borderColor = art.stroke.cgColor.copy(alpha: art.strokeAlpha)
        let photo = art.kind == .image
        gradient.isHidden = photo || !art.gradient
        surface.backgroundColor = photo || art.gradient ? nil : art.color.cgColor.copy(alpha: art.alpha)
        if !gradient.isHidden {
            gradient.frame = surface.bounds
            gradient.contentsScale = factor
            gradient.colors = [art.color.cgColor.copy(alpha: art.alpha)!, art.second.cgColor.copy(alpha: art.secondAlpha)!]
            let points = art.endpoints(in: size)
            gradient.startPoint = points.start
            gradient.endPoint = points.end
        }

        let changed = before?.imagePath != art.imagePath || before?.imageID != art.imageID
        if changed || !photo || size == .zero {
            reading?.cancel()
            reading = nil
            surface.contents = nil
            pixelLimit = 0
        }
        guard photo, let path = art.imagePath, size != .zero else { return }
        surface.contentsGravity = art.fit == .fill ? .resizeAspectFill : .resizeAspect
        let target = min(4096, max(size.width, size.height) * factor * 1.5)
        let pixels = max(512, Int(ceil(target / 512)) * 512)
        guard pixels != pixelLimit else { return }
        pixelLimit = pixels
        reading?.cancel()
        reading = Task { [weak self] in
            if !changed { try? await Task.sleep(for: .milliseconds(90)) }
            guard !Task.isCancelled,
                  let bitmap = try? await ArtImages.shared.load(path, id: art.imageID, pixels: pixels),
                  !Task.isCancelled, let self else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            self.surface.contents = bitmap
            CATransaction.commit()
            self.reading = nil
        }
    }

    func stop() {
        reading?.cancel()
        reading = nil
        previous = nil
        pixelLimit = 0
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        surface.contents = nil
        surface.backgroundColor = nil
        surface.borderWidth = 0
        gradient.colors = nil
        CATransaction.commit()
    }

    deinit { reading?.cancel() }
}
