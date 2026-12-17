import Foundation
// Synthetic QR, login and list calls only. No Keychain operations.
@main struct SteamBridgeTests {
    @MainActor static func main() async throws {
        var qr = false
        let sample = try await SteamBridge.login { qr = $0.width == 29 }
        precondition(qr && sample.username == "synthetic")
        let favorites = try await SteamBridge.ids(sample, subscriptions: false)
        let subscriptions = try await SteamBridge.ids(sample, subscriptions: true)
        precondition(favorites.isEmpty && subscriptions == ["123","456"])
        for (flag, expected) in [( "expired", SteamBridge.Failure.expired), ("denied", .denied), ("partial", .invalid), ("malformed", .invalid), ("missing", .invalid), ("other", .unavailable)] {
            do {
                _ = try await SteamBridge.ids(.init(username: flag, token: "fake"), subscriptions: true)
                preconditionFailure("Accepted bad result")
            } catch let error as SteamBridge.Failure { precondition(error == expected) }
        }
        let start = Date()
        let child = Task { try await SteamBridge.ids(.init(username: "sleep", token: "fake"), subscriptions: false) }
        try await Task.sleep(for: .milliseconds(150))
        child.cancel()
        do { _ = try await child.value; preconditionFailure("Not cancelled") } catch is CancellationError {}
        precondition(Date().timeIntervalSince(start) < 3)
        print("Offline helper passed QR, session, both lists, exit codes, validation and cancellation")
    }
}
