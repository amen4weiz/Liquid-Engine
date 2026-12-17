import CoreGraphics
import CoreImage
import CoreML
import CryptoKit
import Foundation

// Called only by PhotoProcessor, off the main thread. The bundled model is
// independent of the network, account and library. Nothing is written to disk
// except Core ML's temporary compiled model, which contains no input pixels.
enum NeuralUpscale {
    private static let side = 256
    // Receptive field radius: 2 px in conv1, then 1 px in each of conv3...6.
    // The extra margin gives Core Graphics clean samples during final rotation.
    private static let margin = 12
    private static let step = side - 2 * margin

    enum Failure: LocalizedError {
        case model, memory, prediction
        var errorDescription: String? {
            switch self {
            case .model: L("Не удалось открыть встроенную модель FSRCNN.")
            case .memory: L("Для улучшения фото недостаточно памяти или разрешение слишком велико.")
            case .prediction: L("Не удалось улучшить фото с помощью Core ML.")
            }
        }
    }

    private static func compile() throws -> URL {
        var url = Bundle.main.url(forResource: "FSRCNNx2", withExtension: "mlmodel")
        if url == nil, Bundle.main.bundleURL.pathExtension != "app" {
            // Standalone test executable launched from the project directory.
            url = URL(fileURLWithPath: "Resources/FSRCNNx2.mlmodel")
        }
        guard let url, let bytes = try? Data(contentsOf: url),
              SHA256.hash(data: bytes).map({ String(format: "%02x", $0) }).joined()
                == "bf0869ce9f1971c4eb5f316ba8010c727e3113fe0fdb641d93803ba4da15abf5",
              let compiled = try? MLModel.compileModel(at: url) else { throw Failure.model }
        return compiled
    }

    static func render(_ source: CGImage, framing: PhotoFraming, viewport target: CGSize,
                       context: CIContext) throws -> CGImage? {
        try Task.checkCancellation()
        let viewport = CGSize(width: target.width.rounded(), height: target.height.rounded())
        guard viewport.width > 0, viewport.height > 0, viewport.width <= 8192, viewport.height <= 8192,
              viewport.width * viewport.height <= 34_000_000 else { throw Failure.memory }
        let sourceSize = CGSize(width: source.width, height: source.height)
        let layout = framing.layout(image: sourceSize, viewport: viewport)
        let scale = layout.size.width / sourceSize.width
        guard scale > 1.001 else { return nil }

        let compiled = try compile()
        defer { try? FileManager.default.removeItem(at: compiled) }
        let configuration = MLModelConfiguration()
        configuration.computeUnits = .all
        guard let model = try? MLModel(contentsOf: compiled, configuration: configuration) else {
            throw Failure.model
        }
        try Task.checkCancellation()
        let color = source.colorSpace?.model == .rgb ? source.colorSpace : CGColorSpace(name: CGColorSpace.sRGB)
        guard let color,
              let surface = CGContext(data: nil, width: Int(viewport.width), height: Int(viewport.height),
                                    bitsPerComponent: 8, bytesPerRow: 0, space: color,
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw Failure.memory
        }
        var buffer: CVPixelBuffer?
        let attributes: [CFString: Any] = [kCVPixelBufferIOSurfacePropertiesKey: [:],
                                           kCVPixelBufferMetalCompatibilityKey: true]
        guard CVPixelBufferCreate(nil, side, side, kCVPixelFormatType_32BGRA, attributes as CFDictionary,
                                  &buffer) == kCVReturnSuccess, let buffer else { throw Failure.memory }
        let input = try MLDictionaryFeatureProvider(dictionary: ["source": MLFeatureValue(pixelBuffer: buffer)])
        let frame = CGRect(origin: .zero, size: viewport)
        let sourceRect = CGRect(origin: .zero, size: sourceSize)
        let transform = layout.transform(in: viewport).scaledBy(x: scale, y: scale)
        let visible = frame.applying(transform.inverted()).integral.intersection(sourceRect)
        guard !visible.isNull else { throw Failure.prediction }
        let transparent = [.first, .last, .premultipliedFirst, .premultipliedLast].contains(source.alphaInfo)
        var pixels = CIImage(cgImage: source).clampedToExtent()
        if transparent {
            // Predict straight RGB. The original alpha is applied separately.
            pixels = pixels.applyingFilter("CIColorMatrix", parameters: [
                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0),
                "inputBiasVector": CIVector(x: 0, y: 0, z: 0, w: 1)
            ])
        }
        defer { context.clearCaches() }

        // Draw into a single screen-sized bitmap. Avoid creating a 4x-area
        // intermediate image, especially when zoomed into a panorama.
        surface.concatenate(transform)
        surface.setAllowsAntialiasing(false)
        surface.interpolationQuality = .high
        surface.setBlendMode(.copy)
        for y in stride(from: Int(visible.minY), to: Int(visible.maxY), by: step) {
            for x in stride(from: Int(visible.minX), to: Int(visible.maxX), by: step) {
                try Task.checkCancellation()
                let area = CGRect(x: x, y: y, width: step, height: step)
                guard area.applying(transform).intersects(frame) else { continue }
                try autoreleasepool {
                    let tile = area.insetBy(dx: -CGFloat(margin), dy: -CGFloat(margin))
                    let sample = pixels.transformed(by: CGAffineTransform(translationX: -tile.minX, y: -tile.minY))
                    context.render(sample, to: buffer, bounds: CGRect(origin: .zero, size: tile.size), colorSpace: color)
                    guard let prediction = try? model.prediction(from: input),
                          let result = prediction.featureValue(for: "photo")?.imageBufferValue,
                          CVPixelBufferGetWidth(result) == side * 2, CVPixelBufferGetHeight(result) == side * 2,
                          CVPixelBufferGetPixelFormatType(result) == kCVPixelFormatType_32BGRA,
                          CVPixelBufferLockBaseAddress(result, .readOnly) == kCVReturnSuccess else {
                        throw Failure.prediction
                    }
                    defer { CVPixelBufferUnlockBaseAddress(result, .readOnly) }
                    let format = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue
                    guard let data = CVPixelBufferGetBaseAddress(result),
                          let image = CGContext(data: data, width: side * 2, height: side * 2, bitsPerComponent: 8,
                                                bytesPerRow: CVPixelBufferGetBytesPerRow(result),
                                                space: color, bitmapInfo: format)?.makeImage() else {
                        throw Failure.memory
                    }
                    surface.saveGState()
                    surface.clip(to: area)
                    surface.draw(image, in: tile)
                    surface.restoreGState()
                }
            }
        }
        try Task.checkCancellation()
        if transparent {
            surface.setBlendMode(.destinationIn)
            surface.draw(source, in: sourceRect)
        }
        guard let output = surface.makeImage() else { throw Failure.memory }
        return output
    }
}
