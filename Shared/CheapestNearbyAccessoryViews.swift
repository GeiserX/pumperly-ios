import SwiftUI
import WidgetKit

/// Text for the Lock Screen (accessory) families of the Cheapest nearby widget. Pure functions
/// over the entry, so the tests can check them without rendering a view.
enum AccessoryText {
    static let table = "Accessory"
    static let dash = "—"

    /// The station the accessory families show: the first row, the cheapest (or nearest for EV).
    static func cheapest(_ entry: CheapestNearbyEntry) -> StationRow? {
        switch entry.content {
        case .stations(let rows), .lastKnownArea(let rows): return rows.first
        default: return nil
        }
    }

    /// A short fuel code that fits the inline line, such as "B7" or "GLP".
    static func shortCode(_ fuel: FuelType, bundle: Bundle = .main) -> String {
        NSLocalizedString("short.\(fuel.rawValue)", tableName: table, bundle: bundle, comment: "Short fuel code")
    }

    /// The short message for an entry with no station to show, nil when there is one.
    static func message(entry: CheapestNearbyEntry, bundle: Bundle = .main) -> String? {
        let key: String
        switch entry.content {
        case .stations(let rows):
            if !rows.isEmpty { return nil }
            key = "message.empty"
        case .lastKnownArea(let rows):
            guard rows.isEmpty else { return nil }
            return NSLocalizedString("location.lastKnownArea.empty", bundle: bundle, comment: "")
        case .needsLocation: key = "message.needsLocation"
        case .empty: key = "message.empty"
        case .unavailable: key = "message.unavailable"
        }
        return NSLocalizedString(key, tableName: table, bundle: bundle, comment: "Lock Screen widget message")
    }

    static func areaLabel(entry: CheapestNearbyEntry, bundle: Bundle = .main) -> String? {
        guard entry.isLastKnownArea else { return nil }
        return NSLocalizedString("location.lastKnownArea", bundle: bundle, comment: "")
    }

    /// WidgetKit can render future entries in advance. Use the day the entry takes effect.
    static func cachedTime(entry: CheapestNearbyEntry) -> String? {
        entry.asOf.map { TimelineMapping.asOfText($0, now: entry.date) }
    }

    /// One line, such as "B7 1,459 € · Repsol Madrid 1,1 km", or "B7 · Offline".
    static func inline(entry: CheapestNearbyEntry, bundle: Bundle = .main) -> String {
        let code = shortCode(entry.fuel, bundle: bundle)
        guard let row = cheapest(entry) else {
            return "\(code) · \(message(entry: entry, bundle: bundle) ?? dash)"
        }
        let detail = areaLabel(entry: entry, bundle: bundle).map { "· \($0)" } ?? row.distanceText
        let cached = cachedTime(entry: entry).map { " · " + TimelineMapping.asOfDescription($0, bundle: bundle) } ?? ""
        return "\(code) \(row.valueText ?? dash)\(cached) · \(row.name) \(detail)"
    }

    /// The fallback when the full line does not fit: "B7 1,459 €", or the bare message.
    static func inlineCompact(entry: CheapestNearbyEntry, bundle: Bundle = .main) -> String {
        guard let row = cheapest(entry) else { return message(entry: entry, bundle: bundle) ?? dash }
        let time = cachedTime(entry: entry).map { "\($0) · " } ?? ""
        let price = "\(time)\(shortCode(entry.fuel, bundle: bundle)) \(row.valueText ?? dash)"
        guard let label = areaLabel(entry: entry, bundle: bundle) else { return price }
        return "\(price) · \(label)"
    }

    static func circularValue(entry: CheapestNearbyEntry) -> String {
        cheapest(entry)?.circularValue ?? dash
    }

    static func circularUnit(entry: CheapestNearbyEntry) -> String? {
        cheapest(entry)?.circularUnit
    }

    /// The last line of the rectangular family: "1,459 € · 1,1 km".
    static func rectangularDetail(_ row: StationRow, entry: CheapestNearbyEntry, bundle: Bundle = .main) -> String {
        let detail = areaLabel(entry: entry, bundle: bundle) ?? row.distanceText
        return "\(row.valueText ?? dash) · \(detail)"
    }

    static func fuelSymbol(_ fuel: FuelType) -> String {
        fuel == .ev ? "bolt.car.fill" : "fuelpump.fill"
    }

    /// The same symbols the Home Screen widget shows for each message.
    static func messageSymbol(entry: CheapestNearbyEntry) -> String {
        switch entry.content {
        case .lastKnownArea: return "clock.arrow.circlepath"
        case .needsLocation: return "location.slash"
        case .unavailable: return "wifi.exclamationmark"
        case .empty, .stations: return "fuelpump.slash"
        }
    }
}

/// The Lock Screen families. A tap opens the same page as the Home Screen widget.
struct CheapestNearbyAccessoryView: View {
    @Environment(\.widgetFamily) private var family
    let entry: CheapestNearbyEntry

    var body: some View {
        Group {
            switch family {
            case .accessoryCircular: AccessoryCircularView(entry: entry)
            case .accessoryInline: AccessoryInlineView(entry: entry)
            default: AccessoryRectangularView(entry: entry)
            }
        }
        .widgetURL(TimelineMapping.tapURL(for: entry))
        .containerBackground(for: .widget) { Color.clear }
    }
}

struct AccessoryCircularView: View {
    @Environment(\.widgetRenderingMode) private var renderingMode
    let entry: CheapestNearbyEntry

    var body: some View {
        ZStack {
            AccessoryWidgetBackground()
            if let message = AccessoryText.message(entry: entry) {
                Image(systemName: AccessoryText.messageSymbol(entry: entry))
                    .font(.title3.weight(.semibold))
                    .accessibilityLabel(message)
            } else {
                VStack(spacing: 0) {
                    if let label = AccessoryText.areaLabel(entry: entry) {
                        Text(label)
                            .font(.system(size: 9, weight: .semibold))
                            .multilineTextAlignment(.center)
                            .lineLimit(entry.asOf == nil ? 2 : 1)
                            .minimumScaleFactor(0.55)
                    }
                    if let time = AccessoryText.cachedTime(entry: entry) {
                        AsOfLabel(text: time)
                            .font(.system(size: 9, weight: .semibold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.6)
                            .layoutPriority(1)
                    } else if !entry.isLastKnownArea {
                        Image(systemName: AccessoryText.fuelSymbol(entry.fuel))
                            .font(.caption2.weight(.semibold))
                            .widgetAccentable()
                    }
                    Text(AccessoryText.circularValue(entry: entry))
                        .font(.system(.title3, design: .rounded).weight(.bold))
                        .foregroundStyle(renderingMode == .fullColor ? Color("BrandGreen") : Color.primary)
                        .minimumScaleFactor(0.5)
                        .lineLimit(1)
                    if let unit = AccessoryText.circularUnit(entry: entry) {
                        Text(unit)
                            .font(.system(size: 9, weight: .semibold, design: .rounded))
                    }
                }
                .padding(.horizontal, 4)
            }
        }
    }
}

struct AccessoryRectangularView: View {
    @Environment(\.widgetRenderingMode) private var renderingMode
    let entry: CheapestNearbyEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 4) {
                Label(entry.fuel.label, systemImage: AccessoryText.fuelSymbol(entry.fuel))
                    .font(.headline)
                    .widgetAccentable()
                if let time = AccessoryText.cachedTime(entry: entry) {
                    AsOfLabel(text: time)
                        .font(.caption2)
                        .layoutPriority(1)
                }
            }
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            if let row = AccessoryText.cheapest(entry) {
                Text(row.name)
                    .font(.body.weight(.semibold))
                    .lineLimit(1)
                Text(AccessoryText.rectangularDetail(row, entry: entry))
                    .font(.system(.body, design: .rounded).weight(.bold))
                    .foregroundStyle(renderingMode == .fullColor ? Color("BrandGreen") : Color.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            } else {
                Label(AccessoryText.message(entry: entry) ?? AccessoryText.dash,
                      systemImage: AccessoryText.messageSymbol(entry: entry))
                    .font(.body)
                    .lineLimit(2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct AccessoryInlineView: View {
    let entry: CheapestNearbyEntry

    var body: some View {
        // Keep the clock and fetch time even when the station name does not fit.
        let symbol = entry.asOf == nil ? AccessoryText.fuelSymbol(entry.fuel) : "clock"
        let full = AccessoryText.inline(entry: entry)
        ViewThatFits {
            Label(full, systemImage: symbol)
            Label(AccessoryText.inlineCompact(entry: entry), systemImage: symbol)
                .accessibilityLabel(full)
        }
    }
}
