import CoreLocation

/// One location fix for a timeline refresh, with a timeout so a slow fix never blanks the widget.
@MainActor
final class WidgetLocator: NSObject, CLLocationManagerDelegate {
    enum Outcome: Equatable {
        case coordinate(latitude: Double, longitude: Double)
        /// The user has not allowed the widget to use location: use no position at all.
        case denied
        /// Allowed, but no recent fix arrived in time: a recent position saved by the app may stand in.
        case unavailable
    }

    private let manager = CLLocationManager()
    private var continuation: CheckedContinuation<Outcome, Never>?

    static func locate(timeout: TimeInterval = 10) async -> Outcome {
        await WidgetLocator().run(timeout: timeout)
    }

    private func run(timeout: TimeInterval) async -> Outcome {
        guard manager.isAuthorizedForWidgetUpdates else { return .denied }
        if let fix = Self.recent(manager.location, accuracyAuthorization: manager.accuracyAuthorization) { return fix }
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
        return await withCheckedContinuation { continuation in
            self.continuation = continuation
            manager.requestLocation()
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                guard let self else { return }
                self.finish(Self.recent(self.manager.location, accuracyAuthorization: self.manager.accuracyAuthorization)
                            ?? .unavailable)
            }
        }
    }

    /// Stations "near me" need a fix from the last 15 minutes; an older cached fix is ignored.
    nonisolated static func recent(_ location: CLLocation?, accuracyAuthorization: CLAccuracyAuthorization,
                                   now: Date = Date()) -> Outcome? {
        guard let location, location.isUsableForNearby(now: now, accuracyAuthorization: accuracyAuthorization) else { return nil }
        return .coordinate(latitude: location.coordinate.latitude, longitude: location.coordinate.longitude)
    }

    private func finish(_ outcome: Outcome) {
        continuation?.resume(returning: outcome)
        continuation = nil
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        // A stale cached fix can arrive first; keep waiting for a recent one until the timeout.
        guard let outcome = Self.recent(locations.last, accuracyAuthorization: manager.accuracyAuthorization) else { return }
        MainActor.assumeIsolated { finish(outcome) }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        let denied = (error as? CLError)?.code == .denied
        MainActor.assumeIsolated { finish(denied ? .denied : .unavailable) }
    }
}
