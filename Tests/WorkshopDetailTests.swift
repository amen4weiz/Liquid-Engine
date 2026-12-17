import AppKit
import SwiftUI

extension AppTests {
    /// Deliver mouse events to an isolated, offscreen hosting window. No
    /// accessibility permission, cursor movement, real Steam or real desktop.
    @MainActor static func workshopDetail() async throws {
        precondition(Bundle.main.bundleIdentifier?.hasPrefix("local.liquidengine.qa.") == true)
        let model = LibraryModel()
        let example = model.items[0]
        let active = Wallpaper(id: example.id, title: example.title, kind: .video, url: example.url,
                               preview: example.preview, workshopID: "12345", issue: nil)
        let item = WorkshopItem(id: "12345", title: "Test", kind: .video, preview: nil, bytes: 42, resolution: "1920 × 1080")
        model.items = [active]
        model.current = active
        model.currentKind = .video
        model.manualPause = true
        model.workshopDetail = item
        let host = NSHostingView(rootView: LibraryView(model: model).ignoresSafeArea())
        host.sizingOptions = []
        let window = LibraryWindow(contentRect: NSRect(x: -5200, y: -5200, width: 900, height: 600),
                              styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
        window.model = model
        window.isReleasedWhenClosed = false
        window.isMovableByWindowBackground = true
        window.contentView = host
        defer { window.close() }
        func settle() async throws {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(130))
            host.displayIfNeeded()
        }
        func click(_ point: NSPoint) async throws {
            let time = ProcessInfo.processInfo.systemUptime
            var mouseEvents: [NSEvent] = []
            for (index, type) in [NSEvent.EventType.leftMouseDown, .leftMouseUp].enumerated() {
                let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                    timestamp: time + Double(index) * 0.02, windowNumber: window.windowNumber,
                    context: nil, eventNumber: index, clickCount: 1, pressure: 1)!
                precondition(event.window === window)
                mouseEvents.append(event)
            }
            // AppKit controls can enter mouse tracking while dispatching down.
            NSApp.postEvent(mouseEvents[1], atStart: true)
            window.sendEvent(mouseEvents[0])
            try await settle()
        }
        try await settle()
        if CommandLine.arguments.contains("--render") { try await snapshot(host, name: "workshop-detail") }
        precondition(window.previewPanel?.window === window && window.previewClose?.window === window)
        let center = NSPoint(x: host.bounds.midX, y: host.bounds.midY)
        try await click(center)
        precondition(model.workshopDetail == item, "Cover must not dismiss the preview")
        try await click(NSPoint(x: 55, y: 170))
        precondition(model.workshopDetail == nil, "Clicking outside the preview must dismiss it")
        model.workshopDetail = item
        try await settle()
        guard let close = window.previewClose else { preconditionFailure("No close button") }
        let rect = close.convert(close.bounds, to: nil)
        precondition(rect.width >= 30 && rect.height >= 30 && rect.minX > center.x && rect.minY > center.y)
        try await click(NSPoint(x: rect.midX, y: rect.midY))
        precondition(model.workshopDetail == nil, "The close button must dismiss the preview")
        precondition(model.current == active && model.manualPause && !model.updating && model.download.isEmpty)
        model.workshopDetail = item
        precondition(model.dismissWorkshopDetail() && !model.dismissWorkshopDetail())
        print("Workshop preview passed. Mouse clicks on the cover, outside the card and on the close button, paused wallpaper retained.")
    }
}
