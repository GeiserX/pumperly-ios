import CoreLocation

extension CLLocation {
    /// Nearby searches request 100 m accuracy. Apply the same ceiling to cached and delivered fixes.
    nonisolated func isUsableForNearby(now: Date) -> Bool {
        let age = now.timeIntervalSince(timestamp)
        return age >= 0 && age < 15 * 60
            && horizontalAccuracy >= 0 && horizontalAccuracy <= kCLLocationAccuracyHundredMeters
    }
}
