import Foundation

/// Settings the app writes and the widget reads, stored in the App Group. `fuel` is the one fuel
/// the map, the widget, Siri and the watch use.
struct SharedSettings {
    static let fuelKey = "widget.fuel"
    static let fuelChosenKey = "widget.fuelChosen"
    static let webFuelKey = "web.fuel"
    static let latitudeKey = "location.latitude"
    static let longitudeKey = "location.longitude"
    static let locationDateKey = "location.date"

    /// Allow two hourly widget refreshes without a fix before dropping the "near you" claim.
    static let lastLocationMaxAge: TimeInterval = 2 * 60 * 60
    private static let lastKnownAreaMaxAge: TimeInterval = 7 * 24 * 60 * 60

    let defaults: UserDefaults

    init(defaults: UserDefaults? = UserDefaults(suiteName: AppConfig.appGroup)) {
        self.defaults = defaults ?? .standard
    }

    var fuel: FuelType {
        get { defaults.string(forKey: Self.fuelKey).flatMap(FuelType.init(rawValue:)) ?? .defaultFuel }
        nonmutating set { defaults.set(newValue.rawValue, forKey: Self.fuelKey) }
    }

    /// The fuel the map page last had, so the shell knows when `fuel` changed elsewhere (the sheet,
    /// a Shortcut, the widget) and the map must reload on it. Nil until the shell first sends one.
    var webFuel: FuelType? {
        get { defaults.string(forKey: Self.webFuelKey).flatMap(FuelType.init(rawValue:)) }
        nonmutating set { defaults.set(newValue?.rawValue, forKey: Self.webFuelKey) }
    }

    /// False until the user has confirmed a fuel once; the app opens its settings on first launch.
    var hasChosenFuel: Bool {
        get { defaults.bool(forKey: Self.fuelChosenKey) }
        nonmutating set { defaults.set(newValue, forKey: Self.fuelChosenKey) }
    }

    func clearLocation() {
        for key in [Self.latitudeKey, Self.longitudeKey, Self.locationDateKey] { defaults.removeObject(forKey: key) }
    }

    func reset() {
        for key in [Self.fuelKey, Self.fuelChosenKey, Self.webFuelKey, Self.latitudeKey, Self.longitudeKey, Self.locationDateKey] {
            defaults.removeObject(forKey: key)
        }
    }

    /// Saves the last position the app saw, rounded to about 110 m, for the widget's fallback.
    func saveLocation(latitude: Double, longitude: Double, at date: Date = Date()) {
        defaults.set(StationsAPI.round(latitude), forKey: Self.latitudeKey)
        defaults.set(StationsAPI.round(longitude), forKey: Self.longitudeKey)
        defaults.set(date.timeIntervalSince1970, forKey: Self.locationDateKey)
    }

    /// The saved position, if it is recent enough.
    func lastLocation(now: Date = Date()) -> (latitude: Double, longitude: Double)? {
        guard let saved = savedLocation(now: now), !saved.isLastKnownArea else { return nil }
        return (saved.latitude, saved.longitude)
    }

    /// Only callers that label older results as the last known area may use this fallback.
    func savedLocation(now: Date = Date()) -> (latitude: Double, longitude: Double, isLastKnownArea: Bool)? {
        guard let lat = defaults.object(forKey: Self.latitudeKey) as? Double,
              let lon = defaults.object(forKey: Self.longitudeKey) as? Double,
              let stamp = defaults.object(forKey: Self.locationDateKey) as? Double
        else { return nil }
        let age = now.timeIntervalSince1970 - stamp
        guard age >= 0, age <= Self.lastKnownAreaMaxAge else { return nil }
        return (lat, lon, age > Self.lastLocationMaxAge)
    }
}
