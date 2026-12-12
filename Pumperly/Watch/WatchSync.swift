import Foundation
import WatchConnectivity
import WidgetKit

/// The phone publishes the current fuel as application context. Only a user selection on the
/// watch sends a message back. A queued transfer can arrive after a newer interactive message,
/// so keep the time of the choice across launches and reuse it when publishing the same fuel.
final class WatchSync: NSObject, WCSessionDelegate {
    static let shared = WatchSync()

    static let fuelKey = "fuel"
    private static let pickedAtKey = "fuelPickedAt"
    private static let lastPublishedKey = "watch.lastPublishedFuel"
    private static let lastReceivedKey = "watch.lastPhoneFuel"

    static func context(for fuel: FuelType) -> [String: Any] {
        [fuelKey: fuel.rawValue]
    }

    static func fuel(from context: [String: Any]) -> FuelType? {
        (context[fuelKey] as? String).flatMap(FuelType.init(rawValue:))
    }

    /// Starts the session once. Safe to call repeatedly.
    @MainActor
    func activate() {
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        if session.delegate !== self { session.delegate = self }
        if session.activationState == .notActivated { session.activate() }
    }

    // MARK: Watch side

    @MainActor var onFuelReceived: (@MainActor (FuelType) -> Void)?

    @MainActor
    static func selectOnWatch(_ fuel: FuelType, settings: SharedSettings,
                              at time: TimeInterval = Date().timeIntervalSince1970,
                              send: ([String: Any]) -> Void) {
        settings.fuel = fuel
        let stamp = max(time, settings.defaults.double(forKey: pickedAtKey).nextUp)
        settings.defaults.set(stamp, forKey: pickedAtKey)
        send([fuelKey: fuel.rawValue, pickedAtKey: stamp])
    }

    /// Applying the phone's context never goes through the watch picker.
    @MainActor
    @discardableResult
    func apply(_ context: [String: Any], settings: SharedSettings = SharedSettings()) -> FuelType? {
        guard let fuel = Self.fuel(from: context) else { return nil }
        let defaults = settings.defaults
        if let time = context[Self.pickedAtKey] as? TimeInterval {
            guard time.isFinite, time >= 0 else { return nil }
            if let last = defaults.object(forKey: Self.pickedAtKey) as? TimeInterval, time <= last { return nil }
            defaults.set(time, forKey: Self.pickedAtKey)
        } else {
            // Older phone versions send just the fuel. Ignore repeated activation deliveries.
            guard defaults.string(forKey: Self.lastReceivedKey) != fuel.rawValue else { return nil }
        }
        defaults.set(fuel.rawValue, forKey: Self.lastReceivedKey)
        guard settings.fuel != fuel else { return nil }
        settings.fuel = fuel
        #if os(watchOS)
        WidgetCenter.shared.reloadAllTimelines()
        #endif
        onFuelReceived?(fuel)
        return fuel
    }

    #if os(watchOS)
    @MainActor private var pendingPick: [String: Any]?

    @MainActor
    func sendToPhone(_ pick: [String: Any]) {
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        guard session.activationState == .activated else {
            pendingPick = pick
            activate()
            return
        }
        pendingPick = nil
        if session.isReachable {
            session.sendMessage(pick, replyHandler: nil) { _ in
                // Reachability can change between the check and delivery.
                session.transferUserInfo(pick)
            }
        } else {
            session.transferUserInfo(pick)
        }
    }

    func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        DispatchQueue.main.async { self.apply(applicationContext) }
    }
    #endif

    // MARK: iPhone side

    #if os(iOS)
    @MainActor
    func send(fuel: FuelType) {
        guard WCSession.isSupported() else { return }
        Self.recordPhoneFuel(fuel, defaults: SharedSettings().defaults)
        activate()
        flush()
    }

    /// A shell refresh must not give an existing choice a newer timestamp.
    private static func recordPhoneFuel(_ fuel: FuelType, defaults: UserDefaults) {
        guard defaults.string(forKey: lastPublishedKey) != fuel.rawValue else { return }
        let stamp = max(Date().timeIntervalSince1970, defaults.double(forKey: pickedAtKey).nextUp)
        defaults.set(stamp, forKey: pickedAtKey)
        defaults.set(fuel.rawValue, forKey: lastPublishedKey)
    }

    /// Activation and installation publish the stored choice, even if the map is already on it.
    @MainActor
    static func publishCurrentFuel(settings: SharedSettings, update: ([String: Any]) -> Void) {
        let fuel = settings.fuel
        // The initial snapshot predates any queued watch pick.
        if settings.defaults.string(forKey: lastPublishedKey) == nil {
            settings.defaults.set(fuel.rawValue, forKey: lastPublishedKey)
        } else {
            recordPhoneFuel(fuel, defaults: settings.defaults)
        }
        var context = Self.context(for: fuel)
        context[pickedAtKey] = settings.defaults.double(forKey: pickedAtKey)
        update(context)
    }

    @MainActor
    private func flush() {
        let session = WCSession.default
        guard session.activationState == .activated, session.isPaired, session.isWatchAppInstalled else { return }
        Self.publishCurrentFuel(settings: SharedSettings()) { context in
            // On failure the next activation or watch state change reads the latest settings again.
            try? session.updateApplicationContext(context)
        }
    }

    @MainActor
    @discardableResult
    static func receiveWatchPick(_ pick: [String: Any], settings: SharedSettings, reload: () -> Void) -> Bool {
        guard let fuel = fuel(from: pick), let time = pick[pickedAtKey] as? TimeInterval,
              time.isFinite, time > settings.defaults.double(forKey: pickedAtKey) else { return false }
        settings.defaults.set(time, forKey: pickedAtKey)
        settings.defaults.set(fuel.rawValue, forKey: lastPublishedKey)
        if !settings.hasChosenFuel || settings.fuel != fuel {
            // Leave webFuel alone so the shell picks up the change on activation.
            settings.fuel = fuel
            settings.hasChosenFuel = true
            reload()
        }
        return true
    }

    private func receive(_ pick: [String: Any]) {
        DispatchQueue.main.async {
            let accepted = Self.receiveWatchPick(pick, settings: SharedSettings()) {
                WidgetCenter.shared.reloadAllTimelines()
            }
            // Keep the context current for a reinstall. The originating watch knows this timestamp.
            if accepted { self.flush() }
        }
    }

    func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        receive(message)
    }

    func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any]) {
        receive(userInfo)
    }

    func sessionDidBecomeInactive(_ session: WCSession) {}

    func sessionDidDeactivate(_ session: WCSession) {
        session.activate()
    }

    func sessionWatchStateDidChange(_ session: WCSession) {
        DispatchQueue.main.async { self.flush() }
    }
    #endif

    func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState,
                 error: Error?) {
        guard activationState == .activated else { return }
        DispatchQueue.main.async {
            #if os(iOS)
            self.flush()
            #else
            self.apply(session.receivedApplicationContext)
            if let pick = self.pendingPick { self.sendToPhone(pick) }
            #endif
        }
    }
}
