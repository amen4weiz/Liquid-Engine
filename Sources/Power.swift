import AppKit
import IOKit.ps
import Observation

/// Keep independent causes separate so waking a screen can never override
/// a lock, a thermal event, or a request to pause while on battery.
struct PowerState: Equatable {
    var battery = false
    var lowPower = false
    var thermal: ProcessInfo.ThermalState = .nominal
    var sleeping = false
    var screensAsleep = false
    var locked = false
    var inactive = false

    func reason(pauseOnBattery: Bool, pauseOnLowPower: Bool) -> String? {
        if sleeping { return L("Mac в режиме сна") }
        if inactive { return L("Сеанс неактивен") }
        if locked { return L("Экран заблокирован") }
        if screensAsleep { return L("Экран выключен") }
        if thermal == .serious || thermal == .critical { return L("Высокая температура Mac") }
        if lowPower && pauseOnLowPower { return L("Режим энергосбережения") }
        if battery && pauseOnBattery { return L("Питание от батареи") }
        return nil
    }
}

@Observable @MainActor
final class PowerMonitor {
    @ObservationIgnored var onChange: (() -> Void)?
    @ObservationIgnored private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    @ObservationIgnored private var source: CFRunLoopSource?
    private let defaults: UserDefaults
    private var state = PowerState()
    var onBattery: Bool { state.battery }
    var lowPower: Bool { state.lowPower }

    var pauseOnBattery: Bool {
        didSet {
            guard pauseOnBattery != oldValue else { return }
            endOverride()
            defaults.set(pauseOnBattery, forKey: "pauseOnBattery")
            onChange?()
        }
    }

    var pauseOnLowPower: Bool {
        didSet {
            guard pauseOnLowPower != oldValue else { return }
            defaults.set(pauseOnLowPower, forKey: "pauseOnLowPower")
            onChange?()
        }
    }

    private var allowCurrentOnBattery = false
    var reason: String? {
        state.reason(pauseOnBattery: pauseOnBattery && !allowCurrentOnBattery, pauseOnLowPower: pauseOnLowPower)
    }
    var canPlayOnce: Bool {
        state.battery && pauseOnBattery && !allowCurrentOnBattery &&
            state.reason(pauseOnBattery: false, pauseOnLowPower: pauseOnLowPower) == nil
    }
    func playOnce() {
        guard canPlayOnce else { return }
        allowCurrentOnBattery = true
        onChange?()
    }
    func endOverride() { allowCurrentOnBattery = false }


    init(defaults: UserDefaults = .standard,
         session: [String: Any]? = CGSessionCopyCurrentDictionary() as? [String: Any]) {
        self.defaults = defaults
        pauseOnBattery = defaults.object(forKey: "pauseOnBattery") as? Bool ?? true
        pauseOnLowPower = defaults.object(forKey: "pauseOnLowPower") as? Bool ?? true

        // ProcessInfo requires reading thermalState before observing changes.
        refresh()
        if let session {
            state.inactive = session[kCGSessionOnConsoleKey as String] as? Bool == false
            state.locked = session["CGSSessionScreenIsLocked"] as? Bool == true
        }
        observe(.default, .NSProcessInfoPowerStateDidChange)
        observe(.default, ProcessInfo.thermalStateDidChangeNotification)

        let workspace = NSWorkspace.shared.notificationCenter
        observe(workspace, NSWorkspace.willSleepNotification) { $0.sleeping = true }
        observe(workspace, NSWorkspace.didWakeNotification) { $0.sleeping = false }
        observe(workspace, NSWorkspace.screensDidSleepNotification) { $0.screensAsleep = true }
        observe(workspace, NSWorkspace.screensDidWakeNotification) { $0.screensAsleep = false }
        observe(workspace, NSWorkspace.sessionDidResignActiveNotification) { $0.inactive = true }
        observe(workspace, NSWorkspace.sessionDidBecomeActiveNotification) { $0.inactive = false }

        // Best-effort lock signals in addition to public sleep/session events.
        let distributed = DistributedNotificationCenter.default()
        observe(distributed, .init("com.apple.screenIsLocked")) { $0.locked = true }
        observe(distributed, .init("com.apple.screenIsUnlocked")) { $0.locked = false }

        // This IOKit source fires on AC/DC transitions, not every change in
        // remaining battery percentage or estimated battery life.
        let context = Unmanaged.passUnretained(self).toOpaque()
        source = IOPSCreateLimitedPowerNotification({ context in
            guard let context else { return }
            let monitor = Unmanaged<PowerMonitor>.fromOpaque(context).takeUnretainedValue()
            MainActor.assumeIsolated { monitor.refresh() }
        }, context)?.takeRetainedValue()
        if let source { CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes) }
    }

    isolated deinit {
        if let source { CFRunLoopSourceInvalidate(source) }
        for (center, token) in observers { center.removeObserver(token) }
    }

    private func observe(_ center: NotificationCenter, _ name: Notification.Name,
                         update: @escaping (inout PowerState) -> Void = { _ in }) {
        let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh(update) }
        }
        observers.append((center, token))
    }

    private func refresh(_ update: (inout PowerState) -> Void = { _ in }) {
        var next = state
        update(&next)
        next.lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        next.thermal = ProcessInfo.processInfo.thermalState
        if let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
           let source = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String? {
            next.battery = source == kIOPMBatteryPowerKey || source == kIOPMUPSPowerKey
        }
        guard state != next else { return }
        if next.battery != state.battery || next.sleeping || next.locked || next.inactive || next.screensAsleep || next.lowPower {
            endOverride()
        }
        state = next
        onChange?()
    }
}
