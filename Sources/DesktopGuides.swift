import SwiftUI

// Only screen and window geometry. No screen capture, image of a user's
// desktop, widget contents, window names or recording permission are needed.
struct DesktopGeometry: Equatable {
    var size: CGSize = CGSize(width: 1440, height: 900)
    var pixels: CGSize = .zero
    var top: CGFloat = 24
    var shade: CGFloat = 0
    var notch = CGRect.zero
    var dock = CGRect.zero
    var widgets: [CGRect] = []

    @MainActor static func read(_ screen: NSScreen?) -> Self {
        guard let screen else { return .init() }
        let box = screen.frame
        let visible = screen.visibleFrame
        var result = Self(size: box.size, pixels: screen.convertRectToBacking(box).size,
                          top: max(screen.safeAreaInsets.top, box.maxY - visible.maxY),
                          shade: NotchShading.heightFraction(for: screen))
        if let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea,
           screen.safeAreaInsets.top > 0, right.minX > left.maxX {
            result.notch = CGRect(x: left.maxX - box.minX, y: 0, width: right.minX - left.maxX,
                                  height: screen.safeAreaInsets.top)
        }
        let bottom = visible.minY - box.minY
        let left = visible.minX - box.minX
        let right = box.maxX - visible.maxX
        if bottom > 10 {
            result.dock = CGRect(x: box.width * 0.21, y: box.height - bottom,
                                 width: box.width * 0.58, height: bottom - 4)
        } else if left > 10 || right > 10 {
            result.dock = CGRect(x: left > 10 ? 4 : box.width - right, y: box.height * 0.13,
                                 width: max(left, right) - 4, height: box.height * 0.74)
        }
        let origin = CGPoint(x: box.minX, y: (NSScreen.screens.first?.frame.maxY ?? box.maxY) - box.maxY)
        let hosts = Set(NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.notificationcenterui")
            .map(\.processIdentifier))
        guard !hosts.isEmpty, let windows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID)
                as? [[String: Any]] else { return result }
        for window in windows {
            guard let pid = window[kCGWindowOwnerPID as String] as? Int32, hosts.contains(pid),
                  let level = window[kCGWindowLayer as String] as? Int32,
                  level >= CGWindowLevelForKey(.desktopIconWindow), level < CGWindowLevelForKey(.normalWindow),
                  let values = window[kCGWindowBounds as String] as? [String: CGFloat],
                  let frame = CGRect(dictionaryRepresentation: values as CFDictionary),
                  min(frame.width, frame.height) >= 60, frame.width < box.width, frame.height < box.height,
                  (window[kCGWindowAlpha as String] as? Double ?? 1) > 0 else { continue }
            let local = frame.offsetBy(dx: -origin.x, dy: -origin.y)
            guard CGRect(origin: .zero, size: box.size).contains(CGPoint(x: local.midX, y: local.midY)) else { continue }
            // Notification Center includes the soft shadow in each window.
            let inset = min(8, frame.height * 0.05)
            result.widgets.append(local.insetBy(dx: inset, dy: inset))
        }
        return result
    }
}

struct DesktopGuides: View {
    let geometry: DesktopGeometry
    let visible: Bool
    let shade: Bool
    let grid: Bool
    var body: some View {
        GeometryReader { proxy in
            let scale = proxy.size.width / geometry.size.width
            ZStack(alignment: .top) {
                if shade && geometry.shade > 0 {
                    LinearGradient(stops: NotchShading.stops.map { .init(color: .black.opacity($0.opacity), location: $0.location) },
                                   startPoint: .top, endPoint: .bottom)
                        .frame(height: proxy.size.height * geometry.shade)
                }
                if visible {
                    if geometry.top > 0 {
                        HStack(spacing: 17 * scale) {
                            Image(systemName: "apple.logo")
                            Text("Finder").fontWeight(.semibold)
                            Text(L("Файл   Правка   Вид   Переход"))
                            Spacer()
                            Image(systemName: "wifi")
                            Image(systemName: "battery.100percent")
                            Image(systemName: "switch.2")
                            MenuClock()
                        }.font(.system(size: 13 * scale)).foregroundStyle(.white).shadow(radius: 1)
                            .padding(.horizontal, 22 * scale).frame(height: geometry.top * scale)
                            .background(.black.opacity(0.13))
                    }
                    if !geometry.notch.isEmpty {
                        let cutout = geometry.notch
                        UnevenRoundedRectangle(bottomLeadingRadius: 9 * scale, bottomTrailingRadius: 9 * scale)
                            .fill(.black).frame(width: cutout.width * scale, height: cutout.height * scale)
                            .position(x: cutout.midX * scale, y: cutout.midY * scale)
                    }
                    ForEach(geometry.widgets.indices, id: \.self) { i in
                        guide(geometry.widgets[i], scale: scale, isDock: false)
                    }
                    if !geometry.dock.isEmpty { guide(geometry.dock, scale: scale, isDock: true) }
                }
                if grid {
                    Path { p in
                        let w = proxy.size.width, h = proxy.size.height
                        for div in [1.0 / 3, 2.0 / 3] {
                            p.move(to: CGPoint(x: w * div, y: 0))
                            p.addLine(to: CGPoint(x: w * div, y: h))
                            p.move(to: CGPoint(x: 0, y: h * div))
                            p.addLine(to: CGPoint(x: w, y: h * div))
                        }
                    }.stroke(.white.opacity(0.62), lineWidth: 0.7).shadow(radius: 1)
                }
            }.frame(width: proxy.size.width, height: proxy.size.height, alignment: .top)
        }.allowsHitTesting(false).accessibilityHidden(true)
    }

    private func guide(_ rect: CGRect, scale: CGFloat, isDock: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: (isDock ? 23 : 21) * scale, style: .continuous)
        return shape.fill(.ultraThinMaterial)
            .overlay { shape.strokeBorder(.white.opacity(0.35), lineWidth: 0.8) }
            .overlay {
                if !isDock {
                    Image(systemName: "widget.small").font(.system(size: 28 * scale, weight: .light))
                        .foregroundStyle(.white.opacity(0.54))
                }
            }
            .frame(width: rect.width * scale, height: rect.height * scale)
            .position(x: rect.midX * scale, y: rect.midY * scale)
    }
}

// Keep the mock menu bar in sync even if the rest of the preview is static.
private struct MenuClock: View {
    @State private var anchor = UUID()
    var body: some View {
        TimelineView(.everyMinute) { _ in
            Text(Date(), format: .dateTime.hour().minute()).monospacedDigit()
                .environment(\.timeZone, .autoupdatingCurrent)
        }
        .id(anchor)
        .onReceive(NotificationCenter.default.publisher(for: .NSSystemClockDidChange)) { _ in anchor = UUID() }
        .onReceive(NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange)) { _ in anchor = UUID() }
    }
}
