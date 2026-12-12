import SwiftUI
import WidgetKit

/// What every complication family shows, worked out once from the entry.
struct ComplicationSummary: Equatable {
    let symbol: String
    /// The full price and charger details, or a dash.
    let value: String
    /// The station's name, or a short status.
    let detail: String
    /// The station's distance; nil for a status.
    let distance: String?

    var compactValue = "—"
    var compactUnit: String?
    /// One short value for the narrow corner label: a charger's price per kWh alone, else `value`.
    var cornerValue = "—"

    init(entry: CheapestNearbyEntry) {
        switch entry.content {
        case .stations(let rows):
            let first = rows.first
            symbol = entry.fuel.watchSymbol
            value = first?.valueText ?? "—"
            compactValue = first?.circularValue ?? "—"
            compactUnit = first?.circularUnit
            cornerValue = first.flatMap { row in row.charging != nil ? row.priceText.map { "\($0)/kWh" } : nil }
                ?? value
            detail = first?.name ?? ""
            distance = first?.distanceText
        case .lastKnownArea(let rows):
            symbol = "clock.arrow.circlepath"
            value = rows.first?.valueText ?? "—"
            compactValue = rows.first?.circularValue ?? "—"
            compactUnit = rows.first?.circularUnit
            detail = NSLocalizedString(rows.isEmpty ? "location.lastKnownArea.empty" : "location.lastKnownArea", comment: "")
            distance = nil
        case .needsLocation:
            symbol = "location.slash"
            value = "—"
            detail = WatchText.string("watch.short.needsLocation")
            distance = nil
        case .empty:
            symbol = "fuelpump.slash"
            value = "—"
            detail = WatchText.string("watch.short.empty")
            distance = nil
        case .unavailable:
            symbol = "wifi.exclamationmark"
            value = "—"
            detail = WatchText.string("watch.short.offline")
            distance = nil
        }
    }
}

struct ComplicationView: View {
    @Environment(\.widgetFamily) private var family
    let entry: CheapestNearbyEntry

    var body: some View {
        let summary = ComplicationSummary(entry: entry)
        Group {
            switch family {
            case .accessoryCircular:
                ZStack {
                    AccessoryWidgetBackground()
                    VStack(spacing: 0) {
                        Image(systemName: summary.symbol)
                            .accessibilityLabel(summary.detail)
                            .font(.caption2)
                            .widgetAccentable()
                        Text(summary.compactValue)
                            .font(.system(.body, design: .rounded).weight(.semibold))
                            .minimumScaleFactor(0.5)
                            .lineLimit(1)
                        if let unit = summary.compactUnit {
                            Text(unit).font(.system(size: 9, weight: .semibold))
                        }
                    }
                    .padding(4)
                }
            case .accessoryCorner:
                Image(systemName: summary.symbol)
                    .font(.title3)
                    .widgetAccentable()
                    .widgetLabel {
                        Text(summary.distance == nil ? summary.detail : summary.cornerValue)
                    }
            case .accessoryInline:
                Label {
                    Text(summary.distance == nil ? summary.detail : "\(summary.value) \(summary.detail)")
                } icon: {
                    Image(systemName: summary.symbol)
                }
            default:
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 4) {
                        Image(systemName: entry.fuel.watchSymbol)
                            .widgetAccentable()
                        Text(entry.fuel.label)
                            .lineLimit(1)
                    }
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                    Text(summary.value)
                        .font(.system(.headline, design: .rounded).weight(.bold))
                        .widgetAccentable()
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                    Text([summary.detail, summary.distance].compactMap { $0 }.joined(separator: " · "))
                        .font(.caption2)
                        .lineLimit(2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .containerBackground(for: .widget) { Color.clear }
    }
}
