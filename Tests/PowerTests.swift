import AppKit

@main
struct PowerTests {
    @MainActor
    static func main() {
        var state = PowerState()
        func reason(_ battery: Bool = true, _ low: Bool = true) -> String? {
            state.reason(pauseOnBattery: battery, pauseOnLowPower: low)
        }
        precondition(reason() == nil)
        state.battery = true
        precondition(reason() == "Питание от батареи")
        precondition(reason(false) == nil)
        state.lowPower = true
        precondition(reason() == "Режим энергосбережения")
        precondition(reason(true, false) == "Питание от батареи")
        precondition(reason(false, false) == nil)
        for temperature in [ProcessInfo.ThermalState.serious, .critical] {
            state.thermal = temperature
            precondition(reason(false, false) == "Высокая температура Mac")
        }
        state.thermal = .fair
        precondition(reason(false, false) == nil)
        state.locked = true
        state.screensAsleep = true
        state.sleeping = true
        precondition(reason() == "Mac в режиме сна")
        state.sleeping = false
        state.screensAsleep = false
        precondition(reason(false, false) == "Экран заблокирован")
        state.inactive = true
        state.locked = false
        precondition(reason(false, false) == "Сеанс неактивен")

        let suite = "LiquidEnginePowerTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        weak var weakMonitor: PowerMonitor?
        do {
            let monitor = PowerMonitor(defaults: defaults)
            weakMonitor = monitor
            precondition(monitor.pauseOnBattery && monitor.pauseOnLowPower)
            precondition(monitor.lowPower == ProcessInfo.processInfo.isLowPowerModeEnabled)
            var callbacks = 0
            monitor.onChange = { callbacks += 1 }
            monitor.pauseOnLowPower = false
            if monitor.canPlayOnce {
                monitor.playOnce()
                precondition(monitor.reason == nil && monitor.pauseOnBattery)
                let events = NSWorkspace.shared.notificationCenter
                events.post(name: NSWorkspace.screensDidSleepNotification, object: nil)
                events.post(name: NSWorkspace.screensDidWakeNotification, object: nil)
                precondition(monitor.reason == "Питание от батареи")
                callbacks = 1
            }
            monitor.pauseOnBattery = false
            monitor.pauseOnBattery = false
            precondition(callbacks == 2)
            let initialReason = monitor.reason
            let local = NSWorkspace.shared.notificationCenter
            local.post(name: NSWorkspace.willSleepNotification, object: nil)
            precondition(monitor.reason == "Mac в режиме сна")
            local.post(name: NSWorkspace.screensDidSleepNotification, object: nil)
            local.post(name: NSWorkspace.didWakeNotification, object: nil)
            let alwaysFirst = ["Сеанс неактивен", "Экран заблокирован"]
            precondition(monitor.reason == (alwaysFirst.contains(initialReason ?? "") ? initialReason : "Экран выключен"))
            local.post(name: NSWorkspace.screensDidWakeNotification, object: nil)
            precondition(callbacks == 6 && monitor.reason == initialReason)
        }
        precondition(weakMonitor == nil)
        let restored = PowerMonitor(defaults: defaults)
        precondition(!restored.pauseOnBattery && !restored.pauseOnLowPower)
        print("Power tests passed. Battery \(restored.onBattery), Low Power Mode \(restored.lowPower)")
    }
}
