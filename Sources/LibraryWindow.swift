import AppKit
import SwiftUI

/// The title bar extends over the content, and normally permits background
/// dragging. Route preview dismissal before a drag or the grid can claim
/// the click. Both hit regions come from the actual SwiftUI layout.
final class LibraryWindow: NSWindow {
    weak var model: LibraryModel?
    weak var previewPanel: NSView?
    weak var previewClose: NSView?

    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown, attachedSheet == nil,
           let model, model.workshopDetail != nil,
           let panel = previewPanel, panel.window === self, !panel.bounds.isEmpty {
            let location = event.locationInWindow
            let outside = !panel.bounds.contains(panel.convert(location, from: nil))
            let close = previewClose.map { $0.window === self && $0.bounds.contains($0.convert(location, from: nil)) } ?? false
            if outside || close {
                model.dismissWorkshopDetail()
                return
            }
        }
        super.sendEvent(event)
    }
}

struct WorkshopHitRegion: NSViewRepresentable {
    enum Target { case panel, close }
    let target: Target

    final class Marker: NSView {
        var target = Target.panel
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window = window as? LibraryWindow else { return }
            switch target {
            case .panel: window.previewPanel = self
            case .close: window.previewClose = self
            }
        }
    }

    func makeNSView(context: Context) -> Marker {
        let marker = Marker()
        marker.target = target
        return marker
    }
    func updateNSView(_ nsView: Marker, context: Context) {}
}
