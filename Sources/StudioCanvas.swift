import SwiftUI

struct StudioCanvas: ViewModifier {
    let size: CGSize
    let image: CGSize
    let crop: Bool
    let enabled: Bool
    let handles: Bool
    let document: StudioDocument
    @Binding var pointer: CGPoint
    @Binding var dragging: Bool

    private enum Action {
        case none, move(StudioLayer), resize(StudioLayer), rotate(StudioLayer), crop(PhotoFraming)
    }
    @State private var action: Action = .none
    @State private var magnifying: Action = .none
    @State private var snapX = false
    @State private var snapY = false

    func body(content: Content) -> some View {
        content.overlay {
            if handles, enabled, let item = document.selection, item.canMove, item.visible, !item.locked, item.opacity > 0 {
                let box = item.size(in: size)
                let center = item.center(in: size, pointer: pointer)
                ZStack {
                    if snapX { Rectangle().fill(aqua.opacity(0.82)).frame(width: 1) }
                    if snapY { Rectangle().fill(aqua.opacity(0.82)).frame(height: 1) }
                    Rectangle().stroke(aqua.opacity(0.92), lineWidth: 1)
                        .frame(width: max(1, box.width), height: max(1, box.height))
                        .overlay {
                            ForEach(0..<4, id: \.self) { i in
                                RoundedRectangle(cornerRadius: 2)
                                    .fill(.white).strokeBorder(aqua, lineWidth: 1)
                                    .frame(width: 8, height: 8)
                                    .offset(x: box.width * (i % 2 == 0 ? -0.5 : 0.5), y: box.height * (i < 2 ? -0.5 : 0.5))
                            }
                            Rectangle().fill(aqua).frame(width: 1, height: 16).offset(y: -box.height/2 - 8)
                            Circle().fill(.black.opacity(0.52)).strokeBorder(aqua, lineWidth: 1.5)
                                .frame(width: 10, height: 10).offset(y: -box.height/2 - 20)
                        }
                        .rotationEffect(.degrees(item.angle))
                        .position(center)
                }.allowsHitTesting(false)
            }
        }
        .contentShape(.rect)
        .gesture(pan, isEnabled: enabled)
        .simultaneousGesture(pinch, isEnabled: enabled)
        .onDisappear { document.end() }
    }

    private func start(at point: CGPoint) -> Action {
        if handles, let layer = document.selection, layer.visible, !layer.locked, layer.canMove, layer.opacity > 0 {
            let box = layer.size(in: size)
            let center = layer.center(in: size, pointer: pointer)
            let p = CGPoint(x: point.x - center.x, y: point.y - center.y).applying(
                CGAffineTransform(rotationAngle: -layer.angle * .pi / 180))
            if abs(p.x) < 10 && abs(p.y + box.height/2 + 20) < 10 { return .rotate(layer) }
            if abs(abs(p.x) - box.width/2) < 9 && abs(abs(p.y) - box.height/2) < 9 { return .resize(layer) }
        }
        if handles, let layer = document.layers.first(where: { $0.contains(point, in: size, pointer: pointer) }) {
            document.selected = layer.id
            return .move(layer)
        }
        document.selected = nil
        if crop { return .crop(document.draft.framing ?? .init()) }
        return .none
    }

    private var pan: some Gesture {
        DragGesture(minimumDistance: 0).onChanged { event in
            if !dragging {
                action = start(at: event.startLocation)
                document.begin()
                dragging = true
            }
            guard abs(event.translation.width) + abs(event.translation.height) >= 1 else { return }
            switch action {
            case .none: return
            case .crop(var value):
                value.offsetX += event.translation.width / size.width
                value.offsetY += event.translation.height / size.height
                setFrame(value)
            case .move(let item):
                let x = item.x + event.translation.width / size.width
                let y = item.y + event.translation.height / size.height
                let snap = !NSEvent.modifierFlags.contains(.option)
                snapX = snap && abs(x - 0.5) * size.width < 5
                snapY = snap && abs(y - 0.5) * size.height < 5
                document.edit(item.id) {
                    $0.x = snapX ? 0.5 : min(1, max(0, x))
                    $0.y = snapY ? 0.5 : min(1, max(0, y))
                }
            case .resize(let item):
                let center = item.center(in: size, pointer: pointer)
                let from = hypot(event.startLocation.x - center.x, event.startLocation.y - center.y)
                let dist = hypot(event.location.x - center.x, event.location.y - center.y)
                document.edit(item.id) { $0.zoom = min(4, max(0.1, item.zoom * dist / max(1, from))) }
            case .rotate(let item):
                let center = item.center(in: size, pointer: pointer)
                var angle = atan2(event.location.x - center.x, center.y - event.location.y) * 180 / .pi
                if NSEvent.modifierFlags.contains(.shift) { angle = (angle / 15).rounded() * 15 }
                document.edit(item.id) { $0.angle = angle }
            }
        }.onEnded { _ in
            dragging = false
            action = .none
            snapX = false
            snapY = false
            document.end()
        }
    }

    private var pinch: some Gesture {
        MagnifyGesture().onChanged { event in
            if case .none = magnifying {
                if let layer = document.selection, layer.canMove, layer.visible, !layer.locked {
                    magnifying = .resize(layer)
                } else if crop && document.selected == nil {
                    magnifying = .crop(document.draft.framing ?? .init())
                } else { return }
                document.begin()
            }
            switch magnifying {
            case .resize(let item):
                document.edit(item.id) { $0.zoom = min(4, max(0.1, item.zoom * event.magnification)) }
            case .crop(var frame):
                let old = frame.zoom
                frame.zoom = min(8, max(1, old * event.magnification))
                let focus = event.startAnchor
                frame.offsetX = focus.x - 0.5 + (frame.offsetX - focus.x + 0.5) * frame.zoom / old
                frame.offsetY = focus.y - 0.5 + (frame.offsetY - focus.y + 0.5) * frame.zoom / old
                setFrame(frame)
            default: break
            }
        }.onEnded { _ in magnifying = .none; document.end() }
    }

    private func setFrame(_ frame: PhotoFraming) {
        let clamped = frame.clamped(image: image, viewport: size)
        document.draft.framing = clamped == .init() ? nil : clamped
    }
}
