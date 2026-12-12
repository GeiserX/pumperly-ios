import SwiftUI
#if os(watchOS)
import WidgetKit
#else
// The iOS unit test target exercises the picker with an injected transport and loader.
@testable import Pumperly
#endif

/// The watch list: the chosen fuel and the cheapest stations near the watch.
@MainActor
final class WatchModel: ObservableObject {
    @Published private(set) var fuel: FuelType
    /// Nil until the first load finishes.
    @Published private(set) var content: CheapestNearbyEntry.Content?
    @Published private(set) var isLoading = false

    private let settings: SharedSettings
    private let sendToPhone: ([String: Any]) -> Void
    private let reloadTimelines: () -> Void
    private let loadEntry: (FuelType, SharedSettings) async -> CheapestNearbyEntry
    private var loadTask: Task<Void, Never>?
    /// When the shown stations were loaded. The watch becomes active on every wrist raise;
    /// within this window that reuses the list instead of a new fix and request.
    private var loadedAt: Date?
    static let reuseInterval: TimeInterval = 5 * 60

    init(settings: SharedSettings, sendToPhone: @escaping ([String: Any]) -> Void,
         reloadTimelines: @escaping () -> Void,
         loadEntry: @escaping (FuelType, SharedSettings) async -> CheapestNearbyEntry) {
        self.settings = settings
        self.sendToPhone = sendToPhone
        self.reloadTimelines = reloadTimelines
        self.loadEntry = loadEntry
        fuel = settings.fuel
    }

    #if os(watchOS)
    convenience init(settings: SharedSettings = SharedSettings()) {
        self.init(settings: settings, sendToPhone: WatchSync.shared.sendToPhone,
                  reloadTimelines: { WidgetCenter.shared.reloadAllTimelines() },
                  loadEntry: { await WatchStations.loadEntry(fuel: $0, askPermission: true, settings: $1) })
        WatchSync.shared.onFuelReceived = { [weak self] fuel in
            self?.fuelReceived(fuel)
        }
        WatchSync.shared.activate()
    }
    #endif

    /// Loads the stations again. Without `force`, a list loaded in the last few minutes stays.
    func refresh(force: Bool = false) {
        if !force {
            if isLoading { return }
            if let loadedAt, Date().timeIntervalSince(loadedAt) < Self.reuseInterval {
                switch content {
                case .stations: return
                case .lastKnownArea(let rows) where !rows.isEmpty: return
                default: break
                }
            }
        }
        loadTask?.cancel()
        isLoading = true
        let fuel = fuel
        loadTask = Task {
            let entry = await loadEntry(fuel, settings)
            guard !Task.isCancelled else { return }
            content = entry.content
            loadedAt = Date()
            isLoading = false
        }
    }

    /// A fuel picked on the watch.
    func select(_ newFuel: FuelType) {
        guard newFuel != fuel else { return }
        WatchSync.selectOnWatch(newFuel, settings: settings, send: sendToPhone)
        reloadTimelines()
        fuel = newFuel
        content = nil
        refresh(force: true)
    }

    /// A fuel sent by the iPhone, already stored by WatchSync.
    private func fuelReceived(_ newFuel: FuelType) {
        guard newFuel != fuel else { return }
        fuel = newFuel
        content = nil
        refresh(force: true)
    }
}
