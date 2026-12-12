import XCTest
@testable import Pumperly

final class TimelineMappingTests: XCTestCase {
    private let english = Locale(identifier: "en_US")
    private let now = Date(timeIntervalSince1970: 1_790_000_000)

    func testPricedFuelShowsCheapestFirst() throws {
        let stations = try StationsAPI.decode(Fixture.data("nearest-b7"))
        let rows = TimelineMapping.rows(from: stations, fuel: .b7, locale: english)
        // Fixture prices: 4508 1.969, 3217 1.979, 4352 1.975, 4711 1.949, 3218 1.955.
        XCTAssertEqual(rows.map(\.name), ["Shell Madrid", "Repsol Madrid", "Blanca Madrid"])
        XCTAssertEqual(rows.map(\.valueText), ["€1.949", "€1.955", "€1.969"])
        XCTAssertEqual(rows.map(\.distanceText), ["1.5 km", "1.6 km", "1.3 km"])
        XCTAssertEqual(rows.first?.url.absoluteString,
                       "https://pumperly.com/?station=ES:4711&lat=40.43&lng=-3.7085&fuel=B7")
    }

    func testRanksByEuroPriceButDisplaysLocalPrices() {
        let chf = station(id: "A", price: 1.75, distance: 1, currency: "CHF", priceEur: 1.90)
        let eur = station(id: "B", price: 1.80, distance: 2, priceEur: 1.80)
        let unpriced = station(id: "C", price: nil, distance: 0.1)
        let rows = TimelineMapping.rows(from: [chf, eur, unpriced], fuel: .b7, locale: english)
        XCTAssertEqual(rows.map(\.id), ["B", "A"])
        XCTAssertEqual(rows.last?.valueText, TimelineMapping.formatPrice(1.75, currency: "CHF", locale: english))
    }

    func testWithoutEuroPricesOnlyRanksTheNearestPricedStationsCurrency() {
        let chf = station(id: "A", price: 1.75, distance: 2, currency: "CHF")
        let eur = station(id: "B", price: 1.80, distance: 1)
        let unpriced = station(id: "C", price: nil, distance: 0.1, currency: "CHF")
        let rows = TimelineMapping.rows(from: [chf, eur, unpriced], fuel: .b7)
        XCTAssertEqual(rows.map(\.id), ["B"])
    }

    func testPartialConversionFallsBackToLocalPricesBeforeLimitingRows() {
        let eur = station(id: "A", price: 1.60, distance: 3, priceEur: 1.60)
        let near = station(id: "B", price: 1.75, distance: 1, currency: "CHF")
        let cheaper = station(id: "C", price: 1.70, distance: 2, currency: "CHF", priceEur: 1.85)
        let rows = TimelineMapping.rows(from: [eur, near, cheaper], fuel: .b7, limit: 1)
        XCTAssertEqual(rows.map(\.id), ["C"])
    }

    func testEqualPricesFallBackToDistance() {
        let near = station(id: "near", price: 1.5, distance: 0.5)
        let far = station(id: "far", price: 1.5, distance: 3)
        let rows = TimelineMapping.rows(from: [far, near], fuel: .e5, locale: english)
        XCTAssertEqual(rows.map(\.id), ["near", "far"])
    }

    func testStationsWithoutPriceAreDroppedForPricedFuels() {
        let rows = TimelineMapping.rows(from: [station(id: "a", price: nil, distance: 0.1),
                                               station(id: "b", price: 1.6, distance: 2)],
                                        fuel: .b7, locale: english)
        XCTAssertEqual(rows.map(\.id), ["b"])
    }

    func testEVSortsByDistanceAndShowsPower() throws {
        let stations = try StationsAPI.decode(Fixture.data("nearest-ev")).reversed()
        let rows = TimelineMapping.rows(from: Array(stations), fuel: .ev, locale: english)
        XCTAssertEqual(rows.map(\.valueText), ["360 kW", "50 kW", "7 kW"])
        XCTAssertEqual(rows.first?.name, "Telpark - Plaza del Carmen")
        // The link opens the EV layer, where the charger lives.
        XCTAssertTrue(rows.allSatisfy { $0.url.absoluteString.hasSuffix("&fuel=EV") })
    }

    func testEVPricesDoNotChangeNearestFirstOrder() throws {
        let stations = try StationsAPI.decode(Fixture.data("nearest-ev-mixed"))
        let rows = TimelineMapping.rows(from: Array(stations.reversed()), fuel: .ev, locale: english)
        XCTAssertEqual(rows.map(\.id), ["a", "b", "c"])
        XCTAssertEqual(rows.map(\.valueText), ["150 kW · €0.590/kWh", "50 kW", "€0.390/kWh"])
    }

    func testAtMostThreeRows() {
        let stations = (0..<10).map { station(id: "\($0)", price: 1.5 + Double($0) / 100, distance: 1) }
        XCTAssertEqual(TimelineMapping.rows(from: stations, fuel: .b7, locale: english).count, 3)
    }

    func testEntryStates() {
        XCTAssertEqual(TimelineMapping.entry(date: now, fuel: .b7, result: nil).content, .needsLocation)
        XCTAssertEqual(TimelineMapping.entry(date: now, fuel: .b7, result: .success([])).content, .empty)
        XCTAssertEqual(TimelineMapping.entry(date: now, fuel: .b7, result: .failure(URLError(.notConnectedToInternet))).content,
                       .unavailable)
        let ok = TimelineMapping.entry(date: now, fuel: .b7, result: .success([station(id: "a", price: 1.5, distance: 1)]),
                                       locale: english)
        guard case .stations(let rows) = ok.content else { return XCTFail("expected stations") }
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(ok.fuel, .b7)
        XCTAssertEqual(ok.date, now)
    }

    func testRefreshIsHourlyAndSoonerAfterAFailure() {
        let good = TimelineMapping.entry(date: now, fuel: .b7, result: .success([]))
        XCTAssertEqual(TimelineMapping.nextRefresh(after: good), now.addingTimeInterval(3600))
        let bad = TimelineMapping.entry(date: now, fuel: .b7, result: .failure(URLError(.timedOut)))
        XCTAssertEqual(TimelineMapping.nextRefresh(after: bad), now.addingTimeInterval(900))
    }

    func testWidgetTapTargets() {
        let stations = TimelineMapping.entry(date: now, fuel: .b7, result: .success([station(id: "a", price: 1.5, distance: 1)]))
        XCTAssertEqual(TimelineMapping.tapURL(for: stations).host, "pumperly.com")
        XCTAssertTrue(TimelineMapping.tapURL(for: stations).absoluteString.contains("station=ES:a"))
        let empty = TimelineMapping.entry(date: now, fuel: .b7, result: .success([]))
        XCTAssertEqual(TimelineMapping.tapURL(for: empty), AppConfig.settingsURL)
        let noLocation = TimelineMapping.entry(date: now, fuel: .b7, result: nil)
        XCTAssertEqual(TimelineMapping.tapURL(for: noLocation), AppConfig.baseURL)
        XCTAssertEqual(AppConfig.settingsURL.absoluteString, "pumperly://settings")
    }

    func testSpanishFormatting() {
        let spanish = Locale(identifier: "es_ES")
        let price = TimelineMapping.formatPrice(1.949, currency: "EUR", locale: spanish)
        XCTAssertTrue(price.contains("1,949"), price)
        XCTAssertTrue(price.contains("€"), price)
        XCTAssertEqual(TimelineMapping.formatDistance(1.531, locale: spanish), "1,5 km")
    }

    func testBlankNameFallsBackToBrand() {
        XCTAssertEqual(TimelineMapping.displayName(station(id: "x", price: 1, distance: 1, name: "  ")), "Brand")
    }

    private func station(id: String, price: Double?, distance: Double, name: String = "Station",
                         currency: String = "EUR", priceEur: Double? = nil) -> Station {
        Station(id: id, externalId: id, country: "ES", name: name, brand: "Brand", city: "Madrid",
                latitude: 40.4, longitude: -3.7, price: price, priceEur: priceEur, currency: currency,
                distanceKm: distance, powerKw: nil)
    }
}
