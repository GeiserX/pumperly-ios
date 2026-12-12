import CoreLocation

/// When the page receives a position, also fetches the stations near it for the widget fuel and
/// caches them on the device, so the app and the widget have something to show with no network.
/// Throttled: a new fetch after 15 minutes, or sooner after moving 1 km (but never twice within a
/// minute, so driving with the map open does not send a request per kilometre).
@MainActor
final class NearbyPrefetcher {
    struct Attempt: Equatable {
        let date: Date
        let latitude: Double
        let longitude: Double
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

    nonisolated static func shouldFetch(latitude: Double, longitude: Double, now: Date, last: Attempt?) -> Bool {
        guard let last else { return true }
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
        guard inFlight == nil, let cache = cache(),
              Self.shouldFetch(latitude: c.latitude, longitude: c.longitude, now: now, last: last) else { return }
        last = Attempt(date: now, latitude: c.latitude, longitude: c.longitude)
        let fuel = settings.fuel
        inFlight = Task {
            // Revocation already detached this task. A new grant may have started another.
            defer { if !Task.isCancelled { inFlight = nil } }
            guard !Task.isCancelled, OneShotLocator.isAllowed(manager.authorizationStatus),
                  let stations = try? await fetch(c.latitude, c.longitude, fuel),
                  !Task.isCancelled, OneShotLocator.isAllowed(manager.authorizationStatus) else { return }
            try? cache.save(StationCache.Snapshot(savedAt: now, fuel: fuel, latitude: c.latitude,
                                                  longitude: c.longitude, stations: stations))
        }
    }
}
