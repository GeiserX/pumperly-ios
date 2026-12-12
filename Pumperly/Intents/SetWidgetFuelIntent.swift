import AppIntents
import WidgetKit

/// Sets the fuel the Cheapest nearby widget shows, as the settings screen does.
struct SetWidgetFuelIntent: AppIntent {
    static let title = LocalizedStringResource("intent.setFuel.title", table: "Intents")
    static let description = IntentDescription(
        LocalizedStringResource("intent.setFuel.description", table: "Intents"))

    @Parameter(title: LocalizedStringResource("param.fuel", table: "Intents"))
    var fuel: FuelChoice

    init() {}

    init(fuel: FuelChoice) {
        self.fuel = fuel
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        apply(to: SharedSettings(), reload: { WidgetCenter.shared.reloadAllTimelines() })
        await WatchSync.shared.finishIntentDelivery()
        return .result(dialog: IntentDialog(stringLiteral: Self.dialog(for: fuel.fuel)))
    }

    /// A Shortcut may run without ever opening the map.
    @MainActor
    func apply(to settings: SharedSettings, reload: () -> Void,
               notifyWatch: @MainActor (FuelType) -> Void = { _ in WatchSync.shared.phoneFuelSelected() }) {
        settings.fuel = fuel.fuel
        settings.hasChosenFuel = true
        reload()
        notifyWatch(fuel.fuel)
    }

    static func dialog(for fuel: FuelType, bundle: Bundle = .main) -> String {
        String(format: bundle.localizedString(forKey: "dialog.setFuel", value: nil, table: "Intents"), fuel.label)
    }
}
