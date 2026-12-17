import Foundation
import CoreGraphics

struct StudioColor: Codable, Equatable, Hashable, Sendable {
    var red: Double
    var green: Double
    var blue: Double

    init(red: Double, green: Double, blue: Double) {
        self.red = red
        self.green = green
        self.blue = blue
    }

    init(_ rgb: Int) {
        self.init(red: Double(rgb >> 16 & 255) / 255,
                  green: Double(rgb >> 8 & 255) / 255, blue: Double(rgb & 255) / 255)
    }

    init?(hex: String) {
        var value = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.first == "#" { value.removeFirst() }
        guard value.count == 6, value.allSatisfy(\.isHexDigit), let rgb = Int(value, radix: 16) else { return nil }
        self.init(rgb)
    }

    static let white = Self(0xffffff)
    static let black = Self(0x000000)

    var normalized: Self {
        func clamp(_ v: Double) -> Double { v.isFinite ? min(1, max(0, v)) : 0 }
        return Self(red: clamp(red), green: clamp(green), blue: clamp(blue))
    }

    var hex: String {
        let c = normalized
        return String(format: "#%02X%02X%02X", Int((c.red*255).rounded()), Int((c.green*255).rounded()), Int((c.blue*255).rounded()))
    }

    var cgColor: CGColor {
        let c = normalized
        return CGColor(srgbRed: c.red, green: c.green, blue: c.blue, alpha: 1)
    }
}
