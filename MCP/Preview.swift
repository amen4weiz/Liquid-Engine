import AppKit
import CoreImage
import ImageIO

// A headless, in-memory composition. Only the supplied recipe and a generated
// backdrop are inputs. It does not use desktop windows or wallpaper storage.
@MainActor
enum StudioPreview {
    private enum Failure: LocalizedError {
        case external, limit, drawing
        var errorDescription: String? {
            switch self {
            case .external: L("Изображения и пути к файлам в предпросмотре запрещены.")
            case .limit: L("Для предпросмотра доступно до 48 слоёв, включая 6 слоёв частиц.")
            case .drawing: L("Не удалось создать PNG для предпросмотра.")
            }
        }
    }

    private static let width = 960
    private static let height = 600
    private static let bounds = CGRect(x: 0, y: 0, width: width, height: height)
    private static let space = CGColorSpace(name: CGColorSpace.sRGB)!
    private static let filters = CIContext(options: [.useSoftwareRenderer: true, .cacheIntermediates: false])

    static func render(_ style: WallpaperEffects) throws -> Data {
        try autoreleasepool {
            // Validate before normalization, including hidden layers, duplicate
            // IDs and stale references on a shape converted from an image.
            guard style.stack.count <= 48 else { throw Failure.limit }
            for layer in style.stack {
                switch layer.content {
                case .art(let art):
                    guard art.kind != .image, art.imagePath == nil, art.imageID == nil else { throw Failure.external }
                case .text(let text):
                    for family in [text.fontName, text.captionFontName] {
                        guard family.utf8.count <= 640, !family.contains(where: { "/\\:\0".contains($0) }) else {
                            throw Failure.external
                        }
                    }
                case .particles: break
                }
            }
            let design = style.forEditing()
            guard design.stack.count <= 48, design.stack.filter({ !$0.canMove }).count <= 6 else { throw Failure.limit }
            // Opaque RGB PNG keeps even a noisy 960 × 600 frame below 2 MiB.
            guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width * 4, space: space,
                                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { throw Failure.drawing }
            try background(in: context, design: design)

            // CALayer.render(in:) ignores zPosition. Composite each isolated
            // subtree back-to-front, retaining the editor's exact transforms.
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            for item in design.stack.reversed() where item.visible && item.opacity > 0 {
                autoreleasepool { draw(item, in: context) }
            }
            CATransaction.commit()
            guard let frame = context.makeImage() else { throw Failure.drawing }
            let bytes = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(bytes, "public.png" as CFString, 1, nil) else {
                throw Failure.drawing
            }
            CGImageDestinationAddImage(destination, frame, nil)
            guard CGImageDestinationFinalize(destination), bytes.length > 0, bytes.length < 2 * 1024 * 1024 else {
                throw Failure.drawing
            }
            return bytes as Data
        }
    }

    private static func draw(_ item: StudioLayer, in context: CGContext) {
        context.saveGState()
        defer { context.restoreGState() }
        context.setAlpha(item.opacity)
        if case .particles(let field) = item.content {
            particles(field, in: context)
            return
        }
        let center = item.center(in: bounds.size)
        context.translateBy(x: center.x, y: bounds.height - center.y)
        context.rotate(by: -item.angle * .pi / 180)
        context.scaleBy(x: item.zoom, y: item.zoom)
        func drawLayer(_ root: CALayer) {
            context.translateBy(x: -root.bounds.midX, y: -root.bounds.midY)
            context.beginTransparencyLayer(auxiliaryInfo: nil)
            root.render(in: context)
            context.endTransparencyLayer()
        }
        switch item.content {
        case .text(let text):
            let renderer = StudioTextRenderer()
            renderer.setRunning(false)
            renderer.update(text, viewport: bounds.size, scale: max(1, item.zoom))
            if text.shadow > 0 {
                context.setShadow(offset: CGSize(width: 0, height: -1.5), blur: 4,
                                  color: CGColor(gray: 0, alpha: text.shadow))
            }
            drawLayer(renderer.root)
            renderer.stop()
        case .art(let art) where art.kind != .image:
            let renderer = StudioArtRenderer()
            renderer.update(art, viewport: bounds.size, scale: max(1, item.zoom))
            drawLayer(renderer.root)
            renderer.stop()
        default: break
        }
    }

    private static func gradient(_ colors: [CGColor], at locations: [CGFloat]? = nil) -> CGGradient {
        CGGradient(colorsSpace: space, colors: colors as CFArray, locations: locations)!
    }

    private static func background(in ctx: CGContext, design: WallpaperEffects) throws {
        let sky = gradient([0x08152e, 0x203558, 0x776b8c, 0xda9989, 0x303451].map { StudioColor($0).cgColor },
                           at: [0, 0.34, 0.61, 0.78, 1])
        ctx.drawLinearGradient(sky, start: CGPoint(x: 0, y: 600), end: .zero, options: [])
        func glow(_ x: CGFloat, _ y: CGFloat, _ radius: CGFloat, color: StudioColor, alpha: CGFloat) {
            let center = CGPoint(x: x, y: y)
            let brush = gradient([color.cgColor.copy(alpha: alpha)!, color.cgColor.copy(alpha: 0)!])
            ctx.drawRadialGradient(brush, startCenter: center, startRadius: 0,
                                   endCenter: center, endRadius: radius, options: [])
        }
        glow(155, 330, 420, color: StudioColor(0x5bc9d2), alpha: 0.23)
        glow(730, 190, 310, color: StudioColor(0xffbf94), alpha: 0.43)
        // Three ridgelines with broad slopes and finer detail at each scale.
        for (index, rgb) in [0x514967, 0x283553, 0x0d1d35].enumerated() {
            let phase = Double(index) * 2.3
            ctx.move(to: .zero)
            for i in 0...width {
                let x = Double(i)
                let slope = 43 * sin(x / 147 + phase) + 22 * cos(x / 74 - phase)
                let detail = 5 * sin(x / 25 + phase) + 2.7 * cos(x / 11 - phase) + 0.9 * sin(x / 3)
                let elevation = 210 - 54 * Double(index) + slope + detail
                ctx.addLine(to: CGPoint(x: x, y: elevation))
            }
            ctx.addLine(to: CGPoint(x: width, y: 0))
            ctx.closePath()
            ctx.setFillColor(StudioColor(rgb).cgColor.copy(alpha: 0.72 + CGFloat(index) * 0.12)!)
            ctx.fillPath()
        }
        if design.brightness != 0 || design.contrast != 1 || design.saturation != 1 ||
            (design.hue ?? 0) != 0 || (design.temperature ?? 0) != 0 {
            guard let image = ctx.makeImage() else { throw Failure.drawing }
            var output = CIImage(cgImage: image).applyingFilter("CIColorControls", parameters: [
                kCIInputBrightnessKey: design.brightness, kCIInputContrastKey: design.contrast,
                kCIInputSaturationKey: design.saturation
            ])
            if let angle = design.hue, angle != 0 {
                output = output.applyingFilter("CIHueAdjust", parameters: [kCIInputAngleKey: angle * .pi / 180])
            }
            if let warmth = design.temperature, warmth != 0 {
                output = output.applyingFilter("CITemperatureAndTint", parameters: [
                    "inputNeutral": CIVector(x: 6500 + 3000 * warmth, y: 0), "inputTargetNeutral": CIVector(x: 6500, y: 0)
                ])
            }
            guard let corrected = filters.createCGImage(output, from: bounds, format: .RGBA8, colorSpace: space)
            else { throw Failure.drawing }
            ctx.draw(corrected, in: bounds)
        }
        if design.vignette > 0 {
            let color = (design.vignetteTint ?? .black).cgColor
            let edges = gradient([0, 0.1, 0.43, 0.85].map { color.copy(alpha: design.vignette * $0)! },
                                 at: [0.20, 0.49, 0.74, 1])
            ctx.saveGState()
            ctx.translateBy(x: bounds.midX, y: bounds.midY)
            ctx.scaleBy(x: bounds.width, y: bounds.height)
            ctx.drawRadialGradient(edges, startCenter: .zero, startRadius: 0,
                                   endCenter: .zero, endRadius: 0.71, options: [])
            ctx.restoreGState()
        }
    }

    // Sample a fixed phase directly. A detached CAEmitterLayer has no prior
    // particle history and the snow renderer may consult bundled sprite files.
    private static func particles(_ field: StudioParticles, in ctx: CGContext) {
        let options = field.settings
        let detail = options.detail
        let capacity: Int
        let base: StudioColor
        switch field.mode {
        case .none: return
        case .rain: capacity = 295; base = StudioColor(0xcee5ff)
        case .snow:
            capacity = detail.style == .calm ? 310 : detail.style == .flakes ? 620 : 1050
            base = StudioColor(0xf1f8ff)
        case .fireflies: capacity = 72; base = StudioColor(0xffcf56)
        case .stars: capacity = 196; base = .white
        }
        let count = Int(ceil(field.intensity * Double(capacity)))
        guard count > 0 && detail.opacity > 0 else { return }
        let color = (options.tint ?? base).cgColor
        let halo = gradient([1.0, 0.44, 0.12, 0.0].map { color.copy(alpha: $0)! }, at: [0, 0.13, 0.50, 1])
        var state = UInt64(options.seed ?? 14335)
        func sample() -> Double {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Double(state >> 40) / Double(1 << 24)
        }
        let unit = options.size * bounds.height / 960
        ctx.beginTransparencyLayer(auxiliaryInfo: nil)
        for _ in 0..<count {
            let x = sample() * bounds.width, y = sample() * bounds.height
            let z = min(1, max(0, 0.4 + (pow(sample(), 1.75) - 0.4) * detail.depth))
            let center = CGPoint(x: x, y: y)
            switch field.mode {
            case .rain:
                let length = max(1.5, (14 + z * 36) * unit * detail.dropLength)
                let dx = length * options.wind * 0.48
                ctx.setStrokeColor(color.copy(alpha: detail.opacity * (0.25 + 0.45 * z))!)
                ctx.setLineWidth(max(0.65, (1.1 + 1.4 * z) * unit))
                ctx.move(to: center)
                ctx.addLine(to: CGPoint(x: x - dx, y: y + length))
                ctx.strokePath()
            case .snow, .fireflies, .stars:
                let snow = field.mode == .snow, fly = field.mode == .fireflies
                let size = snow ? (1.7 + z * z * 6) : fly ? (6 + z * 15) : (1.4 + z * 3)
                let radius = max(0.8, size * unit)
                let light = snow ? 0.55 + 0.35 * z : 0.65 + (sample() - 0.5) * 0.7 * detail.flicker
                ctx.setAlpha(light * detail.opacity)
                ctx.drawRadialGradient(halo, startCenter: center, startRadius: 0,
                                       endCenter: center, endRadius: radius, options: [])
                let core = max(0.43, radius * (fly ? 0.12 : 0.28))
                ctx.setFillColor(color)
                ctx.fillEllipse(in: CGRect(x: x - core, y: y - core, width: core * 2, height: core * 2))
            case .none: break
            }
        }
        ctx.endTransparencyLayer()
    }
}
