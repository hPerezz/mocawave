import Combine
import Foundation
import IOKit.ps

/// When the work nobody is waiting for stops: the artist paused it, or the Mac is on its battery.
/// What they ask for by hand goes on either way.
@MainActor final class DJRest: ObservableObject {
    nonisolated deinit {}

    enum Reason { case paused, battery }
    static let shared = DJRest()
    static let key = "DJListen.paused"

    @Published private(set) var reason: Reason?
    private let settings: UserDefaults
    private let onBattery: () -> Bool
    /// "Go on" on the battery, until the charger comes or goes.
    private var anyway = false
    private var low = false
    private var watching: AnyCancellable?

    init(settings: UserDefaults = .standard, onBattery: @escaping () -> Bool = DJRest.saving) {
        self.settings = settings
        self.onBattery = onBattery
        low = onBattery()
        settle()
        watching = NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange).receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.look() }
        // Told by the system when the charger comes or goes. There is one of these for as long as the app is open.
        if self.settings === UserDefaults.standard,
           let source = IOPSNotificationCreateRunLoopSource({ _ in Task { @MainActor in DJRest.shared.look() } }, nil)?.takeRetainedValue() {
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        }
    }

    /// On the battery, or in Low Power Mode.
    nonisolated static func saving() -> Bool {
        if ProcessInfo.processInfo.isLowPowerModeEnabled { return true }
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue() else { return false }
        return IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String? == kIOPMBatteryPowerKey
    }

    func look() {
        let now = onBattery()
        if now != low { anyway = false }
        low = now
        settle()
    }

    func pause() { settings.set(true, forKey: Self.key); settle() }

    func goOn() {
        settings.set(false, forKey: Self.key)
        anyway = low
        settle()
    }

    private func settle() {
        let next: Reason? = settings.bool(forKey: Self.key) ? .paused : low && !anyway ? .battery : nil
        if next != reason { reason = next }
    }
}
