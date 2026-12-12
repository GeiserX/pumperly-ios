import Foundation
import SwiftUI
import WidgetKit

/// Keep power and price separate for speech and the single-value circular widgets.
struct StationRow: Equatable, Identifiable, Sendable {
    struct Charging: Equatable, Sendable {
        let power: String?
        let currency: String
        let sessionFee: String?
        let variableSessionFee: Bool
        let perMinute: String?
        let afterMin: Int?
    }

    let id: String
    let name: String
    let distanceText: String
    let priceText: String?
    let reportedAt: Date?
    let charging: Charging?
    let url: URL

    /// A report can predate the download by weeks, so use a date beyond today.
    func reportText(now: Date = Date(), bundle: Bundle = .main) -> String? {
        guard let reportedAt else { return nil }
        let today = Calendar.current.isDate(reportedAt, inSameDayAs: now)
        let time = reportedAt.formatted(date: today ? .omitted : .numeric, time: .shortened)
        return String(format: NSLocalizedString("price.reportedAt", bundle: bundle, comment: "Price report time"), time)
    }

    var valueText: String? {
        guard let charging else { return priceText }
        let parts = [charging.power, priceText.map { "\($0)/kWh" }].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// Narrow layouts can place the tariff on its own line.
    var stackedValueText: String? {
        guard let power = charging?.power, let priceText else { return valueText }
        return "\(power)\n\(priceText)/kWh"
    }

    var circularValue: String? {
        guard let text = priceText ?? charging?.power,
              let first = text.firstIndex(where: \.isNumber),
              let last = text.lastIndex(where: \.isNumber) else { return nil }
        return String(text[first...last])
    }

    var circularUnit: String? {
        guard let charging else { return nil }
        if priceText != nil { return "\(charging.currency)/kWh" }
        return charging.power == nil ? nil : "kW"
    }
}

struct CheapestNearbyEntry: TimelineEntry, Equatable {
    enum Content: Equatable {
        case stations([StationRow])
        case lastKnownArea([StationRow])
        /// No location yet: the user has to open the app and allow it.
        case needsLocation
        /// The request worked but nothing sells this fuel within the radius.
        case empty
        /// Network or server failure; the next refresh comes sooner.
        case unavailable
    }

    let date: Date
    let fuel: FuelType
    let content: Content
    /// Set when the rows come from the offline cache: the time they were fetched.
    var asOf: Date? = nil

    var isLastKnownArea: Bool {
        if case .lastKnownArea = content { return true }
        return false
    }

    /// Keep the location warning independent of the age of any cached prices.
    func inLastKnownArea(_ useSavedArea: Bool) -> Self {
        guard useSavedArea else { return self }
        let rows: [StationRow]
        switch content {
        case .stations(let stations): rows = stations
        case .empty: rows = []
        default: return self
        }
        return Self(date: date, fuel: fuel, content: .lastKnownArea(rows), asOf: asOf)
    }
}

/// Pure mapping from API results to widget entries, kept apart from WidgetKit and CoreLocation
/// so it can be unit tested.
enum TimelineMapping {
    static let maxRows = 3
    static let refreshInterval: TimeInterval = 60 * 60
    static let retryInterval: TimeInterval = 15 * 60

    /// Priced fuels: cheapest first, ties broken by distance, stations without a price dropped.
    /// EV: nearest first, with optional power and per-kWh price.
    static func rows(from stations: [Station], fuel: FuelType, locale: Locale = .current,
                     limit: Int = maxRows) -> [StationRow] {
        topStations(from: stations, fuel: fuel, limit: limit).map { row(for: $0, fuel: fuel, locale: locale) }
    }

    static func row(for station: Station, fuel: FuelType, locale: Locale = .current) -> StationRow {
        func formatFee(_ amount: Double) -> String {
            amount.formatted(.currency(code: station.currency).precision(.fractionLength(2...6)).locale(locale))
        }
        let fees = station.evFees
        let rules = fees?.sessionFeeRules ?? []
        let sessionFee = fees?.sessionFee ?? rules.map(\.fee).max()
        return StationRow(
            id: station.id,
            name: displayName(station),
            distanceText: formatDistance(station.distanceKm, locale: locale),
            priceText: station.price.map { formatPrice($0, currency: station.currency, locale: locale) },
            reportedAt: station.price == nil ? nil : station.reportedAt,
            charging: fuel == .ev ? StationRow.Charging(
                power: station.powerKw.map { formatPower($0, locale: locale) },
                currency: station.currency,
                sessionFee: sessionFee.map(formatFee),
                variableSessionFee: !rules.isEmpty,
                perMinute: fees?.perMinute.map(formatFee),
                afterMin: fees?.afterMin
            ) : nil,
            url: StationsAPI.pageURL(for: station, fuel: fuel)
        )
    }

    /// The stations the rows show, in the same order.
    static func topStations(from stations: [Station], fuel: FuelType, limit: Int = maxRows) -> [Station] {
        let sorted: [Station]
        if fuel.hasPrice {
            let priced = stations.filter { $0.price != nil }
            guard let nearest = priced.min(by: { $0.distanceKm < $1.distanceKm }) else { return [] }
            // If even one conversion is missing, compare only the nearest priced station's currency.
            let useEuroPrices = priced.allSatisfy { $0.priceEur != nil }
            sorted = priced.compactMap { station -> (station: Station, price: Double)? in
                guard useEuroPrices || station.currency == nearest.currency,
                      let price = useEuroPrices ? station.priceEur : station.price else { return nil }
                return (station, price)
            }.sorted {
                ($0.price, $0.station.distanceKm) < ($1.price, $1.station.distanceKm)
            }.map { $0.station }
        } else {
            sorted = stations.sorted { $0.distanceKm < $1.distanceKm }
        }
        return Array(sorted.prefix(limit))
    }

    static func entry(date: Date, fuel: FuelType, result: Result<[Station], Error>?,
                      locale: Locale = .current) -> CheapestNearbyEntry {
        let content: CheapestNearbyEntry.Content
        switch result {
        case .none:
            content = .needsLocation
        case .failure:
            content = .unavailable
        case .success(let stations):
            let rows = rows(from: stations, fuel: fuel, locale: locale)
            content = rows.isEmpty ? .empty : .stations(rows)
        }
        return CheapestNearbyEntry(date: date, fuel: fuel, content: content)
    }

    /// The last known stations, marked with the time they were fetched. A snapshot with no
    /// rows for its fuel says nothing useful offline, so it reads as unavailable.
    static func entry(date: Date, snapshot: StationCache.Snapshot, locale: Locale = .current) -> CheapestNearbyEntry {
        let rows = rows(from: snapshot.stations, fuel: snapshot.fuel, locale: locale)
        guard !rows.isEmpty, date < snapshot.savedAt.addingTimeInterval(StationCache.maxAge) else {
            return CheapestNearbyEntry(date: date, fuel: snapshot.fuel, content: .unavailable)
        }
        return CheapestNearbyEntry(date: date, fuel: snapshot.fuel, content: .stations(rows), asOf: snapshot.savedAt)
    }

    /// Like `entry(date:fuel:result:)`, but a failed fetch falls back to the cached stations
    /// when they are for the same fuel, at most a day old and taken near `position`.
    static func entry(date: Date, fuel: FuelType, result: Result<[Station], Error>?,
                      cached: StationCache.Snapshot?, near position: (latitude: Double, longitude: Double)? = nil,
                      locale: Locale = .current) -> CheapestNearbyEntry {
        if case .failure = result, let cached, cached.isUsable(fuel: fuel, now: date),
           position.map({ cached.isNear(latitude: $0.latitude, longitude: $0.longitude) }) ?? true {
            let fallback = entry(date: date, snapshot: cached, locale: locale)
            if case .stations = fallback.content { return fallback }
        }
        return entry(date: date, fuel: fuel, result: result, locale: locale)
    }

    /// A reload request can be delayed. Remove rows at their deadline even without another fetch.
    /// A successful fetch starts a new snapshot on the entry date, including on the watch.
    static func timeline(for entry: CheapestNearbyEntry) -> Timeline<CheapestNearbyEntry> {
        var entries = [entry]
        switch entry.content {
        case .stations(let rows), .lastKnownArea(let rows):
            if !rows.isEmpty {
                let expiry = (entry.asOf ?? entry.date).addingTimeInterval(StationCache.maxAge)
                // The cached time needs a weekday once the local day changes.
                if let savedAt = entry.asOf,
                   let midnight = Calendar.current.dateInterval(of: .day, for: entry.date)?.end,
                   midnight < expiry {
                    entries.append(CheapestNearbyEntry(date: midnight, fuel: entry.fuel,
                                                       content: entry.content, asOf: savedAt))
                }
                entries.append(CheapestNearbyEntry(date: expiry, fuel: entry.fuel, content: .unavailable))
            }
        default: break
        }
        return Timeline(entries: entries, policy: .after(nextRefresh(after: entry)))
    }

    /// About hourly; sooner after a failure, including one covered by cached rows.
    static func nextRefresh(after entry: CheapestNearbyEntry) -> Date {
        if let savedAt = entry.asOf {
            return min(entry.date.addingTimeInterval(retryInterval), savedAt.addingTimeInterval(StationCache.maxAge))
        }
        return entry.date.addingTimeInterval(entry.content == .unavailable ? retryInterval : refreshInterval)
    }

    /// When cached rows were fetched: the time for today, weekday and time for an older day.
    static func asOfText(_ date: Date, now: Date = Date(), locale: Locale = .current,
                         timeZone: TimeZone = .current) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.timeZone = timeZone
        formatter.setLocalizedDateFormatFromTemplate(calendar.isDate(date, inSameDayAs: now) ? "jmm" : "EEEjmm")
        return formatter.string(from: date)
    }

    static func asOfDescription(_ time: String, bundle: Bundle = .main) -> String {
        let format = NSLocalizedString("offline.asOf", tableName: "Offline", bundle: bundle,
                                       comment: "Widget: cached rows, with the time")
        return String(format: format, time)
    }

    /// Where a tap on the whole widget goes: the cheapest station, the settings when nothing
    /// sells this fuel nearby (so the user can pick another), the start page otherwise.
    static func tapURL(for entry: CheapestNearbyEntry) -> URL {
        switch entry.content {
        case .stations(let rows): return rows.first?.url ?? AppConfig.baseURL
        case .lastKnownArea(let rows): return rows.first?.url ?? AppConfig.settingsURL
        case .empty: return AppConfig.settingsURL
        case .needsLocation, .unavailable: return AppConfig.baseURL
        }
    }

    static func displayName(_ station: Station) -> String {
        let name = station.name.trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? (station.brand ?? station.city) : name
    }

    static func formatPrice(_ price: Double, currency: String, locale: Locale) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .currency
        formatter.locale = locale
        formatter.currencyCode = currency
        formatter.minimumFractionDigits = 3
        formatter.maximumFractionDigits = 3
        return formatter.string(from: NSNumber(value: price)) ?? String(format: "%.3f %@", price, currency)
    }

    static func formatDistance(_ km: Double, locale: Locale) -> String {
        let formatter = NumberFormatter()
        formatter.locale = locale
        formatter.minimumFractionDigits = 1
        formatter.maximumFractionDigits = 1
        return "\(formatter.string(from: NSNumber(value: km)) ?? String(km)) km"
    }

    static func formatPower(_ kw: Double, locale: Locale) -> String {
        let formatter = NumberFormatter()
        formatter.locale = locale
        formatter.maximumFractionDigits = 0
        return "\(formatter.string(from: NSNumber(value: kw)) ?? String(Int(kw))) kW"
    }

    /// Shown in the widget gallery and while the first timeline loads.
    static func sample(date: Date = Date(), fuel: FuelType = .b7) -> CheapestNearbyEntry {
        entry(date: date, fuel: fuel, result: .success(sampleStations))
    }

    static let sampleStations: [Station] = [
        Station(id: "1", externalId: "4508", country: "ES", name: "Blanca Madrid", brand: "Blanca",
                city: "Madrid", latitude: 40.40528, longitude: -3.70314, price: 1.459,
                currency: "EUR", distanceKm: 0.4, powerKw: nil),
        Station(id: "2", externalId: "3217", country: "ES", name: "Repsol Madrid", brand: "Repsol",
                city: "Madrid", latitude: 40.40442, longitude: -3.70539, price: 1.472,
                currency: "EUR", distanceKm: 1.1, powerKw: nil),
        Station(id: "3", externalId: "1234", country: "ES", name: "Cepsa Atocha", brand: "Cepsa",
                city: "Madrid", latitude: 40.40701, longitude: -3.69102, price: 1.489,
                currency: "EUR", distanceKm: 2.3, powerKw: nil),
    ]
}

private struct StationsAsOfKey: EnvironmentKey {
    static let defaultValue: String? = nil
}

extension EnvironmentValues {
    /// When the widget's rows come from the offline cache, the time they were fetched.
    var stationsAsOf: String? {
        get { self[StationsAsOfKey.self] }
        set { self[StationsAsOfKey.self] = newValue }
    }
}

/// A clock and the time the cached rows were fetched.
struct AsOfLabel: View {
    let text: String

    var body: some View {
        HStack(spacing: 2) {
            Image(systemName: "clock")
            Text(text)
        }
        .foregroundStyle(.secondary)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(TimelineMapping.asOfDescription(text))
    }
}
