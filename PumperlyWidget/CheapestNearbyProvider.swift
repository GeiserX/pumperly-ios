import CoreLocation
import WidgetKit

struct CheapestNearbyProvider: TimelineProvider {
    func placeholder(in context: Context) -> CheapestNearbyEntry {
        TimelineMapping.sample(fuel: SharedSettings().fuel)
    }

    func getSnapshot(in context: Context, completion: @escaping (CheapestNearbyEntry) -> Void) {
        if context.isPreview {
            completion(TimelineMapping.sample(fuel: SharedSettings().fuel))
            return
        }
        Task { completion(await Self.loadEntry()) }
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<CheapestNearbyEntry>) -> Void) {
        Task {
            let entry = await Self.loadEntry()
            completion(Timeline(entries: [entry], policy: .after(TimelineMapping.nextRefresh(after: entry))))
        }
    }

    /// A live fix first. Only when the widget may use location but no fix came in time does the
    /// last position the app saved stand in. Without permission no position is used or sent.
    /// A good answer is cached on the device; a failed fetch shows the cached stations instead
    /// when they are for this fuel, at most a day old and taken near this position.
    @MainActor
    static func loadEntry(now: Date = Date()) async -> CheapestNearbyEntry {
        let settings = SharedSettings()
        let fuel = settings.fuel
        let coordinate: CLLocationCoordinate2D
        var isLastKnownArea = false
        let outcome = await WidgetLocator.locate()
        let manager = CLLocationManager()
        guard manager.isAuthorizedForWidgetUpdates else {
            return TimelineMapping.entry(date: now, fuel: fuel, result: nil)
        }
        switch outcome {
        case .coordinate(let latitude, let longitude):
            coordinate = CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
        case .unavailable:
            // The phone may have saved a fix while the widget waited for location.
            guard let saved = settings.savedLocation() else {
                return TimelineMapping.entry(date: now, fuel: fuel, result: nil)
            }
            isLastKnownArea = saved.isLastKnownArea
            coordinate = CLLocationCoordinate2D(latitude: saved.latitude, longitude: saved.longitude)
        case .denied:
            return TimelineMapping.entry(date: now, fuel: fuel, result: nil)
        }
        let cache = StationCache.appGroup
        do {
            let stations = try await StationsAPI.fetchNearest(latitude: coordinate.latitude,
                                                              longitude: coordinate.longitude, fuel: fuel)
            guard manager.isAuthorizedForWidgetUpdates else {
                return TimelineMapping.entry(date: now, fuel: fuel, result: nil)
            }
            try? cache?.save(StationCache.Snapshot(savedAt: now, fuel: fuel, latitude: coordinate.latitude,
                                                   longitude: coordinate.longitude, stations: stations))
            return TimelineMapping.entry(date: now, fuel: fuel, result: .success(stations))
                .inLastKnownArea(isLastKnownArea)
        } catch {
            guard manager.isAuthorizedForWidgetUpdates else {
                return TimelineMapping.entry(date: now, fuel: fuel, result: nil)
            }
            return TimelineMapping.entry(date: now, fuel: fuel, result: .failure(error),
                                         cached: cache?.load(fuel: fuel, now: now),
                                         near: (coordinate.latitude, coordinate.longitude))
                .inLastKnownArea(isLastKnownArea)
        }
    }
}
