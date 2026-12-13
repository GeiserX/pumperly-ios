import Foundation
import WatchConnectivity
import WidgetKit

#if os(iOS)
extension Notification.Name {
    static let watchFuelReceived = Notification.Name("watchFuelReceived")
}
#endif

extension SharedSettings {
    private static let pendingPickKey = "watch.pendingPick"

    /// Survives the watch app being suspended before the session activates.
    var pendingWatchPick: [String: Any]? {
        get { defaults.dictionary(forKey: Self.pendingPickKey) }
        nonmutating set { defaults.set(newValue, forKey: Self.pendingPickKey) }
    }
}

/// The phone publishes the current fuel as application context. Only a user selection on the
/// watch sends a message back. A queued transfer can arrive after a newer interactive message,
/// so keep the time of the choice across launches and reuse it when publishing the same fuel.
final class WatchSync: NSObject, WCSessionDelegate {
    static let shared = WatchSync()

    static let fuelKey = "fuel"
    private static let pickedAtKey = "fuelPickedAt"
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
        let pick: [String: Any] = [fuelKey: fuel.rawValue, pickedAtKey: stamp]
        settings.pendingWatchPick = pick
        send(pick)
    }

    /// Applying the phone's context never goes through the watch picker.
    @MainActor
    @discardableResult
    func apply(_ context: [String: Any], settings: SharedSettings = SharedSettings()) -> FuelType? {
        guard let fuel = Self.fuel(from: context) else { return nil }
        let defaults = settings.defaults
        if let time = context[Self.pickedAtKey] as? TimeInterval {
            guard time.isFinite, time >= 0 else { return nil }
            if let last = defaults.object(forKey: Self.pickedAtKey) as? TimeInterval {
                if time < last { return nil }
                // Legacy zero-timestamp replays must not overwrite a watch-only pick.
                if time == 0, last == 0, defaults.string(forKey: Self.lastReceivedKey) == fuel.rawValue { return nil }
                // Phone wins ties when both sides picked at the same positive timestamp with different fuels.
                if time == last, settings.fuel == fuel { return nil }
            } else if time == 0, defaults.string(forKey: Self.lastReceivedKey) == fuel.rawValue {
                // Legacy watch with no stored timestamp: record 0 without overwriting a watch-only pick.
                defaults.set(0.0, forKey: Self.pickedAtKey)
                return nil
            }
            defaults.set(time, forKey: Self.pickedAtKey)
            // This phone choice supersedes any selection still waiting for activation.
            settings.pendingWatchPick = nil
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
    @MainActor
    func sendToPhone(_ pick: [String: Any]) {
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        guard session.activationState == .activated else {
            activate()
            return
        }
        // Always queue a transfer: it survives the watch app being suspended. A reachable phone
        // also gets it at once; the phone drops the later duplicate by its timestamp.
        session.transferUserInfo(pick)
        if session.isReachable {
            session.sendMessage(pick, replyHandler: nil, errorHandler: nil)
        }
        SharedSettings().pendingWatchPick = nil
    }

    func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        DispatchQueue.main.async { self.apply(applicationContext) }
    }
    #endif

    // MARK: iPhone side

    #if os(iOS)
    @MainActor private var awaitingActivation = false

    @MainActor
    func phoneFuelSelected() {
        Self.recordPhoneChoice(defaults: SharedSettings().defaults)
        refreshCurrentFuel()
    }

    /// Shell and settings refreshes only republish the stored choice.
    @MainActor
    func refreshCurrentFuel() {
        guard WCSession.isSupported() else { return }
        awaitingActivation = true
        activate()
        flush()
    }

    /// A Shortcut can be suspended as soon as perform() returns. Give the activation
    /// callback time to publish, then leave any further retry to the next activation.
    @MainActor
    func finishIntentDelivery() async {
        await Self.waitForActivation(isActive: { !self.awaitingActivation })
    }

    @MainActor
    static func waitForActivation(isActive: () -> Bool,
                                  pause: () async throws -> Void = { try await Task.sleep(for: .milliseconds(100)) }) async {
        for _ in 0..<15 {
            guard !isActive() else { return }
            do { try await pause() } catch { return }
        }
    }

    @MainActor
    static func recordPhoneChoice(defaults: UserDefaults,
                                  at time: TimeInterval = Date().timeIntervalSince1970) {
        let stamp = max(time, defaults.double(forKey: pickedAtKey).nextUp)
        defaults.set(stamp, forKey: pickedAtKey)
    }

    /// Activation and installation publish the stored choice, even if the map is already on it.
    @MainActor
    static func publishCurrentFuel(settings: SharedSettings, update: ([String: Any]) -> Void) {
        var context = Self.context(for: settings.fuel)
        // A phone with no recorded choice predates every queued watch pick.
        context[pickedAtKey] = settings.defaults.double(forKey: pickedAtKey)
        // WatchConnectivity can coalesce equal contexts across installations. Only
        // fuelPickedAt orders choices, so a fresh publication cannot override a newer pick.
        context["publicationID"] = UUID().uuidString
        update(context)
    }

    @MainActor
    private func flush() {
        let session = WCSession.default
        guard session.activationState == .activated else { return }
        awaitingActivation = false
        guard session.isPaired, session.isWatchAppInstalled else { return }
        Self.publishCurrentFuel(settings: SharedSettings()) { context in
            // On failure the next activation or watch state change reads the latest settings again.
            try? session.updateApplicationContext(context)
        }
    }

    @MainActor
    @discardableResult
    static func receiveWatchPick(_ pick: [String: Any], settings: SharedSettings,
                                 reload: () -> Void, flush: () -> Void) -> Bool {
        guard let fuel = fuel(from: pick), let time = pick[pickedAtKey] as? TimeInterval,
              time.isFinite, time > settings.defaults.double(forKey: pickedAtKey) else { return false }
        settings.defaults.set(time, forKey: pickedAtKey)
        if !settings.hasChosenFuel || settings.fuel != fuel {
            // Only a committed map navigation changes webFuel.
            settings.fuel = fuel
            settings.hasChosenFuel = true
            reload()
        }
        NotificationCenter.default.post(name: .watchFuelReceived, object: nil)
        // Keep the context current for a reinstall. The originating watch knows this timestamp.
        flush()
        return true
    }

    private func receive(_ pick: [String: Any]) {
        DispatchQueue.main.async {
            Self.receiveWatchPick(pick, settings: SharedSettings(), reload: {
                WidgetCenter.shared.reloadAllTimelines()
            }, flush: self.flush)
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
        #if os(iOS)
        // A failed activation must not make every later Siri run wait for it.
        guard activationState == .activated else {
            DispatchQueue.main.async { self.awaitingActivation = false }
            return
        }
        #else
        guard activationState == .activated else { return }
        #endif
        DispatchQueue.main.async {
            #if os(iOS)
            self.flush()
            #else
            self.apply(session.receivedApplicationContext)
            if let pick = SharedSettings().pendingWatchPick { self.sendToPhone(pick) }
            #endif
        }
    }
}
