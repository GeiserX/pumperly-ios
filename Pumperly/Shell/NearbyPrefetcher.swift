import CoreLocation

/// When the page receives a position, also fetches the stations near it for the widget fuel and
/// caches them on the device, so the app and the widget have something to show with no network.
/// A fuel change fetches immediately on the next fix. For the same fuel, fetch after 15 minutes
/// or after moving 1 km, at most once a minute.
@MainActor
final class NearbyPrefetcher {
    struct Attempt: Equatable {
        let date: Date
        let latitude: Double
        let longitude: Double
        let fuel: FuelType
    }

    static let interval: TimeInterval = 15 * 60
    static let minimumInterval: TimeInterval = 60
    static let distanceKm = 1.0

    typealias Fetch = @MainActor (Double, Double, FuelType) async throws -> [Station]

    private let settings: SharedSettings
    private let cache: () -> StationCache?
    private let fetch: Fetch
    private var last: Attempt?
    private(set) var inFlight: Task<Void, Never>?

    init(settings: SharedSettings = SharedSettings(),
         cache: @escaping () -> StationCache? = { StationCache.appGroup },
         fetch: @escaping Fetch = { latitude, longitude, fuel in
             try await StationsAPI.fetchNearest(latitude: latitude, longitude: longitude, fuel: fuel)
         }) {
        self.settings = settings
        self.cache = cache
        self.fetch = fetch
    }

    nonisolated static func shouldFetch(latitude: Double, longitude: Double, fuel: FuelType,
                                        now: Date, last: Attempt?) -> Bool {
        guard let last, last.fuel == fuel else { return true }
        let elapsed = now.timeIntervalSince(last.date)
        if elapsed >= interval || elapsed < 0 { return true }
        guard elapsed >= minimumInterval else { return false }
        return StationCache.distanceKm(last.latitude, last.longitude, latitude, longitude) >= distanceKm
    }

    func permissionRevoked() {
        inFlight?.cancel()
        inFlight = nil
        last = nil
        settings.clearLocation()
        cache()?.clear()
    }

    func positionDelivered(_ location: CLLocation, manager: CLLocationManager, now: Date = Date()) {
        guard OneShotLocator.isAllowed(manager.authorizationStatus) else { return }
        let c = location.coordinate
        settings.saveLocation(latitude: c.latitude, longitude: c.longitude, at: location.timestamp)
        let fuel = settings.fuel
        guard inFlight == nil || last?.fuel != fuel, let cache = cache(),
              Self.shouldFetch(latitude: c.latitude, longitude: c.longitude, fuel: fuel,
                               now: now, last: last) else { return }
        inFlight?.cancel()
        last = Attempt(date: now, latitude: c.latitude, longitude: c.longitude, fuel: fuel)
        inFlight = Task {
            // Revocation or a fuel switch may have replaced this task.
            defer { if !Task.isCancelled { inFlight = nil } }
            guard !Task.isCancelled, OneShotLocator.isAllowed(manager.authorizationStatus),
                  let stations = try? await fetch(c.latitude, c.longitude, fuel),
                  !Task.isCancelled, settings.fuel == fuel,
                  OneShotLocator.isAllowed(manager.authorizationStatus) else { return }
            try? cache.save(StationCache.Snapshot(savedAt: now, fuel: fuel, latitude: c.latitude,
                                                  longitude: c.longitude, stations: stations))
        }
    }
}
