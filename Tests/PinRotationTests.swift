import AppKit

extension AppTests {
    @MainActor static func pinRotation() async throws {
        let prefs = UserDefaults.standard
        let saved = ["current", "paused", "rotate", "pauseOnBattery", "pauseOnLowPower",
                     "pinRotationEnabled", "pinRotationInterval", "pinRotationSeen", "pinRotationNextChange"].map { ($0, prefs.object(forKey: $0)) }
        defer { for (key, value) in saved { prefs.set(value, forKey: key) } }
        // This fixture owns no desktop surface and must also run on a locked CI host.
        let model = LibraryModel(power: PowerMonitor(session: [kCGSessionOnConsoleKey as String: true]))
        let rotation = model.pinRotation
        let folder = rotation.history.folder
        let target = UInt32.max
        guard let home = ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"],
              folder.path.hasPrefix(home + "/"), Bundle.main.bundleIdentifier?.hasPrefix("local.liquidengine.qa.") == true,
              !NSScreen.screens.contains(where: {
                  ($0.deviceDescription[.init("NSScreenNumber")] as? NSNumber)?.uint32Value == target
              }) else { preconditionFailure("Requires a disposable app home and no matching display") }
        defer {
            model.stop()
            try? FileManager.default.removeItem(at: folder)
        }
        model.display = target
        model.power.pauseOnBattery = false
        model.power.pauseOnLowPower = false
        model.tab = .pinterest
        let permanent = model.items
        let feed = ["aurora", "dusk", "tide", "orbit"].map { URL(string: "https://i.pinimg.com/736x/" + $0 + ".jpg")! }
        let pins = feed.enumerated().map { PinCandidate(url: $0.element, pinID: String(100 + $0.offset)) }
        let repost = URL(string: "https://i.pinimg.com/736x/reposted.jpg")!
        let fresh = [1, 2, 5].map { URL(string: "https://i.pinimg.com/736x/SnowCrystal\($0).png")! }
        var visits = 0, downloads = [URL](), timerDelays = [TimeInterval]()
        var firstTick: CheckedContinuation<Void, Never>?
        var pendingPhoto: CheckedContinuation<Void, Never>?
        var response = pins
        rotation.getFeed = { _, useOpen in
            visits += 1
            precondition(useOpen == (visits == 1))
            return response
        }
        rotation.download = { url, destination in
            downloads.append(url)
            if downloads.count == 2 {
                await withCheckedContinuation { pendingPhoto = $0 }
                try Task.checkCancellation()
            }
            let source = url == repost ? downloads[0] : url
            let name = source.deletingPathExtension().lastPathComponent
            return try PinImage.save(Bundle.main.url(forResource: name, withExtension: source.pathExtension)!, in: destination)
        }
        var clock = Date(timeIntervalSinceReferenceDate: 820_000_000)
        rotation.now = { clock }
        rotation.wait = { delay in
            timerDelays.append(delay)
            if timerDelays.count == 1 {
                await withCheckedContinuation { firstTick = $0 }
                try Task.checkCancellation()
            } else {
                try await Task.sleep(for: .seconds(600))
            }
        }
        func wait(line: Int = #line, _ ready: () -> Bool) async throws {
            for _ in 0..<400 {
                if ready() { return }
                try await Task.sleep(for: .milliseconds(12))
            }
            preconditionFailure("Pin rotation timed out at line \(line), enabled \(rotation.enabled), eligible \(model.canRotatePins), busy \(rotation.busy), transfers \(downloads.count), visits \(visits), waits \(timerDelays), \(rotation.notice ?? model.status)")
        }
        precondition(!rotation.enabled && rotation.minutes == 5)
        model.playlist.enabled = true
        rotation.start(model)
        try await wait { !rotation.busy && firstTick != nil }
        precondition(model.current?.kind == .image && rotation.history.recent == [model.current!.url])
        precondition(!model.playlist.enabled && rotation.enabled && visits == 1 && downloads.count == 1)
        precondition(model.items == permanent && model.tab == .pinterest && timerDelays == [300])

        // Release only the original countdown. Restarting it on any swipe would
        // leave this tick cancelled and the next photo would never be requested.
        let first = model.current!
        model.suspendUI()
        func changeSpace(home: Bool) {
            model.onHomeSpace = home
            model.scheduleNext()
        }
        for home in [false, true, false, true, false] {
            changeSpace(home: home)
            precondition(model.canRotatePins && !rotation.busy && model.current == first)
            precondition(model.pauseReason == nil && model.status == "Автосмена · 5 мин")
        }
        firstTick!.resume()
        firstTick = nil
        try await wait { pendingPhoto != nil || timerDelays.count > 1 }
        precondition(timerDelays == [300] && rotation.busy && pendingPhoto != nil)
        precondition(!model.onHomeSpace && model.current == first && downloads.count == 2)

        // A second round of swipes must not cancel the in-flight transfer.
        for home in [true, false, true, false] {
            changeSpace(home: home)
            precondition(rotation.busy && model.current == first)
        }
        pendingPhoto!.resume()
        pendingPhoto = nil
        try await wait { timerDelays.count >= 2 && !rotation.busy }
        precondition(timerDelays == [300, 300] && visits == 1 && downloads.count == 2 && Set(downloads).count == 2)
        precondition(!model.onHomeSpace && model.current?.kind == .image && model.current != first)
        precondition(rotation.history.recent == [model.current!.url, first.url] && rotation.notice == nil)
        changeSpace(home: true)

        func next() async throws {
            rotation.advance(model)
            try await wait { !rotation.busy }
        }
        // Skip through the rest of the batch immediately, before the next timer.
        for _ in 2..<feed.count { try await next() }
        let original = rotation.history.recent
        let current = model.current
        precondition(visits == 1 && original.count == 4 && Set(downloads) == Set(feed))
        func checkOrigins() {
            for (file, source) in zip(original.reversed(), downloads) {
                let expected = pins.first { $0.url == source }!.pinID
                precondition(PinOrigin.read(file) == expected)
            }
        }
        checkOrigins()
        try await next()
        precondition(visits > 1 && downloads.count == 4 && model.current == current)
        precondition(rotation.history.recent == original && rotation.notice != nil)

        // A new pin address can contain the very same bytes.
        response = [PinCandidate(url: repost, pinID: "555")]
        try await next()
        precondition(downloads.last == repost && model.current == current && rotation.history.recent == original)
        checkOrigins()
        for photo in fresh.prefix(2) {
            let pinID = photo == fresh[0] ? nil : "789"
            response = [PinCandidate(url: photo, pinID: pinID)]
            try await next()
            precondition(downloads.last == photo && model.current?.url == rotation.history.recent.first)
            precondition(rotation.notice == nil && !original.contains(model.current!.url))
            precondition(PinOrigin.read(model.current!.url) == pinID)
        }
        let recent = rotation.history.recent
        precondition(recent.count == 5 && Array(recent.suffix(3)) == Array(original.prefix(3)))
        precondition(!FileManager.default.fileExists(atPath: original.last!.path))

        // The first photo has left the five-file cache. Stopping and restarting
        // the mode must still exclude its pin, even if the feed is unchanged.
        rotation.stop()
        response = pins
        let beforeRestart = downloads.count
        rotation.getFeed = { _, _ in response }
        rotation.start(model)
        try await wait { !rotation.busy }
        precondition(downloads.count == beforeRestart && rotation.history.recent == recent)
        precondition(model.current?.url == recent.first && rotation.notice != nil)
        response = [PinCandidate(url: fresh[2], pinID: "987")]
        print("Rapid Pinterest skips passed. Fresh feed on exhaustion, duplicate URL and content rejection, single fresh arrivals, five files and restart.")
        let active = model.current!
        precondition(PinRotation().restored(active.id) == active && PinRotation().enabled)
        precondition(PinOrigin.read(active.url) == "789")
        // Relaunch during a pending interval. An installation from 1.5.6 has
        // only its history index, whereas a newer one also stores a deadline.
        guard let lastChange = rotation.history.lastChange else { preconditionFailure("Missing history date") }
        for previousVersion in [false, true] {
            if previousVersion { prefs.removeObject(forKey: "pinRotationNextChange") }
            let restored = PinRotation()
            let initial = previousVersion ? lastChange : clock
            restored.now = { initial.addingTimeInterval(120) }
            var restoredDelay: TimeInterval?
            restored.wait = { delay in
                restoredDelay = delay
                try await Task.sleep(for: .seconds(600))
            }
            restored.getFeed = { _, _ in preconditionFailure("Feed requested before its deadline") }
            restored.sync(model)
            try await wait { restoredDelay != nil }
            precondition(abs(restoredDelay! - 180) < 0.01)
            restored.suspend()
        }
        rotation.setMinutes(15, model: model)
        try await wait { timerDelays.last == 900 }
        changeSpace(home: false)
        precondition(model.canRotatePins)
        // Simulate a temporary graphics reload without losing the elapsed time.
        model.updating = true
        model.scheduleNext()
        clock.addTimeInterval(260)
        model.updating = false
        model.scheduleNext()
        try await wait { timerDelays.last == 640 }

        // Sleeping past three intervals must request one new photo on wake.
        // Return a known duplicate so that the original fixture stays installed.
        let events = NSWorkspace.shared.notificationCenter
        model.power.onChange = { [weak model] in model?.syncPause() }
        events.post(name: NSWorkspace.willSleepNotification, object: nil)
        precondition(!model.canRotatePins && model.power.reason != nil)
        clock.addTimeInterval(2700)
        var wakeRequests = 0
        rotation.getFeed = { _, _ in wakeRequests += 1; return pins }
        let waitsBeforeWake = timerDelays.count
        events.post(name: NSWorkspace.didWakeNotification, object: nil)
        try await wait { !rotation.busy && timerDelays.count > waitsBeforeWake }
        precondition(wakeRequests == 1 && timerDelays.last == 900 && model.current == active)
        precondition(prefs.object(forKey: "pinRotationNextChange") as? Date == clock.addingTimeInterval(900))
        rotation.getFeed = { _, _ in response }
        model.togglePause()
        precondition(prefs.object(forKey: "pinRotationNextChange") == nil)
        rotation.advance(model)
        precondition(!rotation.busy && model.manualPause && !model.canRotatePins && model.pauseReason != nil && downloads.count == beforeRestart)
        model.togglePause()
        var began = false
        rotation.download = { _, _ in
            began = true
            try await Task.sleep(for: .seconds(300))
            throw PinImage.Problem.interrupted
        }
        rotation.advance(model)
        try await wait { began }
        changeSpace(home: true)
        precondition(rotation.busy)
        model.apply(permanent[0])
        try await wait { !model.updating }
        precondition(!rotation.busy && !rotation.enabled && model.current == permanent[0])
        precondition(model.error == nil && rotation.history.recent == recent)
        rotation.getFeed = { _, _ in [] }
        rotation.start(model)
        try await wait { !rotation.busy }
        precondition(rotation.notice != nil && model.current == permanent[0])
        model.pinterest.onSignOut?()
        precondition(!rotation.enabled && !prefs.bool(forKey: "pinRotationEnabled"))
        precondition(prefs.object(forKey: "pinRotationSeen") == nil)
        precondition(prefs.object(forKey: "pinRotationNextChange") == nil)
        print("Pinterest rotation passed. Repeated Space switches during countdown and download, off-Space commit, closed window, 1.5.6 migration, relaunch, wake, pause, manual replacement, empty feed and sign-out.")
    }
}
