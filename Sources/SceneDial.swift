import AppKit
import CoreText

// These materials put placeholder digits on a white utility layer. Replace
// the whole surface with a native clock, preserving the authored layer pose.
enum SceneDial {
    private enum Style { case garage, road }

    private static func style(_ path: String) -> Style? {
        guard path.utf8.count <= 256 else { return nil }
        switch path.lowercased().replacingOccurrences(of: "\\", with: "/") {
        case "effects/garage_clock/effect.json", "effects/garage_clock":
            return .garage
        case "effects/shore_clock/effect.json", "effects/road_clock/effect.json",
             "effects/shore_clock", "effects/road_clock":
            return .road
        default: return nil
        }
    }

    static func recognizes(_ path: String) -> Bool { style(path) != nil }

    static func text(path: String, parameters: [String: Any], value: (Any?) -> Any?, size: CGSize,
                     defaults: [String: Any] = [:], mirrorX: Bool = false, mirrorY: Bool = false) -> SceneText? {
        guard let style = style(path), (1...4096).contains(size.width), (1...2048).contains(size.height),
              size.width * size.height <= 1_048_576 else { return nil }
        func flag(_ raw: Any?) -> Bool? {
            guard let raw else { return nil }
            // The snapshot values for clock parameters can carry scripts.
            // Never hand such a binding to the general property resolver.
            let input: Any?
            if let binding = raw as? [String: Any], binding["script"] != nil {
                input = binding["value"]
            } else {
                input = value(raw)
            }
            if let number = input as? NSNumber { return number.doubleValue > 0 }
            switch (input as? String)?.lowercased() {
            case "false", "0", "off": return false
            case "true", "1", "on": return true
            default: return nil
            }
        }
        let garage = style == .garage
        let visible = flag(defaults[garage ? "showclock" : "clock"]) ?? flag(parameters["clock"]) ?? true
        guard visible else { return nil }
        // A two-digit vector such as "0 0" represents live seconds, even
        // when the saved sample itself was midnight.
        let seconds = !garage && (flag(parameters["seconds"]) ?? (parameters["seconds"] != nil))
        let time = seconds ? "HH:mm:ss" : "HH:mm"
        let date = garage ? "dd.MM  ·  W" : "yyyy.MM.dd"
        guard let clock = SceneClock(time + "\n" + date, language: nil, week: "short", twelve: false) else { return nil }
        let pixels = CGSize(width: ceil(size.width), height: ceil(size.height))
        let points = min(pixels.height * 0.53, pixels.width * (seconds ? 0.21 : 0.32))
        let heading = NSFont.monospacedDigitSystemFont(ofSize: points, weight: .medium)
        let caption = NSFont.monospacedDigitSystemFont(ofSize: points * (garage ? 0.40 : 0.53), weight: .semibold)
        let tint = garage ? CGColor(red: 0.84, green: 0.96, blue: 1, alpha: 0.92) : CGColor(gray: 1, alpha: 0.94)
        let shadow = SceneText.Shadow(color: CGColor(gray: 0, alpha: 0.65),
                                      offset: CGSize(width: 0, height: -points * 0.025), blur: points * 0.06)
        return SceneText(content: .clock(clock), font: heading as CTFont, color: tint, size: pixels,
                         spacing: CGSize(width: 0, height: points * 0.04), alignment: CGPoint(x: 0.5, y: 0.5),
                         rows: 2, wrap: false, ellipsis: false, shadow: shadow,
                         mirrorX: mirrorX, mirrorY: mirrorY, captionFont: caption as CTFont)
    }
}
