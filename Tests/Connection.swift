import Foundation
import CoreImage
import AppKit

@main @MainActor
struct ConnectionTest {
    static func main() async throws {
        var received: CGImage?
        let task = Task {
            try await SteamBridge.login { code in received = code }
        }
        for _ in 1...160 {
            try await Task.sleep(for: .milliseconds(500))
            if let qr = received {
                task.cancel()
                _ = await task.result
                let image = CIImage(cgImage: qr).samplingNearest().transformed(by: .init(scaleX: 8, y: 8))
                let detector = CIDetector(ofType: CIDetectorTypeQRCode, context: nil, options: [CIDetectorAccuracy:CIDetectorAccuracyHigh])!
                let link = (detector.features(in: image).first as? CIQRCodeFeature)?.messageString
                print("QR", qr.width, qr.height, link?.hasPrefix("https://s.team/q/") ?? false)
                if link?.hasPrefix("https://s.team/q/") != true { exit(2) }
                return
            }
        }
        task.cancel()
        _ = await task.result
        print("Missing QR")
        exit(3)
    }
}
