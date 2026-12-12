import CoreLocation

extension CLLocation {
    nonisolated func isRecentAndValid(now: Date) -> Bool {
        let age = now.timeIntervalSince(timestamp)
        return age >= 0 && age < 15 * 60 && horizontalAccuracy >= 0
    }

    /// Allow uncertainty up to half the search radius. With Precise Location off,
    /// a wider area may be the best location the user has chosen to share.
    nonisolated func isUsableForNearby(now: Date, accuracyAuthorization: CLAccuracyAuthorization) -> Bool {
        isRecentAndValid(now: now)
            && (accuracyAuthorization == .reducedAccuracy || horizontalAccuracy <= StationCache.maxDistanceKm * 1_000)
    }
}
