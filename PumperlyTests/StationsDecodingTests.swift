import XCTest
@testable import Pumperly

final class StationsDecodingTests: XCTestCase {
    func testDecodesLiveFuelResponse() throws {
        let stations = try StationsAPI.decode(Fixture.data("nearest-b7"))
        XCTAssertEqual(stations.count, 5)
        let first = try XCTUnwrap(stations.first)
        XCTAssertEqual(first.externalId, "4508")
        XCTAssertEqual(first.country, "ES")
        XCTAssertEqual(first.name, "Blanca Madrid")
        XCTAssertEqual(first.brand, "Blanca")
        XCTAssertEqual(first.price, 1.969)
        XCTAssertNil(first.priceEur)
        XCTAssertEqual(first.currency, "EUR")
        XCTAssertEqual(first.distanceKm, 1.308, accuracy: 0.0001)
        // GeoJSON order is [longitude, latitude].
        XCTAssertEqual(first.latitude, 40.405278, accuracy: 0.000001)
        XCTAssertEqual(first.longitude, -3.703139, accuracy: 0.000001)
        XCTAssertNil(first.powerKw)
    }

    func testDecodesEuroPriceAlongsideLocalPrice() throws {
        let data = Data("""
        {"features":[{"geometry":{"coordinates":[1,2]},"properties":{
            "id":"A","externalId":"A","country":"CH","name":"Station A","city":"Town",
            "price":1.75,"priceEur":1.90,"currency":"CHF","distanceKm":1
        }}]}
        """.utf8)
        let station = try XCTUnwrap(StationsAPI.decode(data).first)
        XCTAssertEqual(station.priceEur, 1.90)
        XCTAssertEqual(station.price, 1.75)
        XCTAssertEqual(station.currency, "CHF")
    }

    func testDecodesLiveEVResponseWithoutPrices() throws {
        let stations = try StationsAPI.decode(Fixture.data("nearest-ev"))
        XCTAssertEqual(stations.count, 3)
        XCTAssertTrue(stations.allSatisfy { $0.price == nil })
        XCTAssertEqual(stations.first?.powerKw, 360)
        XCTAssertTrue(stations.allSatisfy { $0.evFees == nil })
    }

    func testDecodesOptionalEVPriceAndFees() throws {
        let stations = try StationsAPI.decode(Fixture.data("nearest-ev-mixed"))
        let first = try XCTUnwrap(stations.first)
        XCTAssertEqual(first.price, 0.59)
        XCTAssertEqual(first.powerKw, 150)
        XCTAssertEqual(first.evFees?.sessionFee, 1.5)
        XCTAssertEqual(first.evFees?.perMinute, 0.06)
        XCTAssertEqual(first.evFees?.afterMin, 30)
        XCTAssertNil(stations.last?.evFees)
    }

    func testMalformedEVFeesKeepTheStation() throws {
        let json = """
        {"type": "FeatureCollection", "features": [
          {"type": "Feature", "geometry": {"type": "Point", "coordinates": [-3.70, 40.42]},
           "properties": {"id": "1", "externalId": "x1", "country": "ES", "name": "Station A", "brand": null,
             "city": "Town A", "price": 0.5, "currency": "EUR", "distanceKm": 0.4, "powerKw": 50,
             "evFees": {"sessionFee": "free", "sessionFeeRules": [{"note": "no fee"}], "perMinute": 0.05, "afterMin": 12.6}}},
          {"type": "Feature", "geometry": {"type": "Point", "coordinates": [-3.71, 40.43]},
           "properties": {"id": "2", "externalId": "x2", "country": "ES", "name": "Station B", "brand": null,
             "city": "Town A", "price": null, "currency": "EUR", "distanceKm": 0.9, "powerKw": 22, "evFees": "n/a"}}
        ]}
        """
        let stations = try StationsAPI.decode(Data(json.utf8))
        XCTAssertEqual(stations.map(\.name), ["Station A", "Station B"])
        XCTAssertNil(stations[0].evFees?.sessionFee)
        XCTAssertNil(stations[0].evFees?.sessionFeeRules)
        XCTAssertEqual(stations[0].evFees?.perMinute, 0.05)
        XCTAssertEqual(stations[0].evFees?.afterMin, 13)
        XCTAssertNil(stations[1].evFees?.perMinute)
    }

    func testErrorBodyThrows() {
        let body = Data(#"{"error":"Invalid parameters"}"#.utf8)
        XCTAssertThrowsError(try StationsAPI.decode(body))
    }

    func testRequestURLRoundsCoordinatesAndNamesTheFuel() throws {
        let url = StationsAPI.nearestURL(latitude: 40.416775, longitude: -3.703790, fuel: .e5)
        let components = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
        XCTAssertEqual(components.host, "pumperly.com")
        XCTAssertEqual(components.path, "/api/stations/nearest")
        let query = Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        XCTAssertEqual(query, ["lat": "40.417", "lon": "-3.704", "radius_km": "10", "fuel": "E5",
                               "limit": "50", "sort": "price"])
    }

    func testEVRequestKeepsDistanceOrder() throws {
        let url = StationsAPI.nearestURL(latitude: 1, longitude: 2, fuel: .ev)
        let components = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
        XCTAssertNil(components.queryItems?.first { $0.name == "sort" })
    }

    func testStationPageUsesTheSiteShareFormat() throws {
        let station = try XCTUnwrap(StationsAPI.decode(Fixture.data("nearest-b7")).first)
        XCTAssertEqual(StationsAPI.pageURL(for: station, fuel: .b7).absoluteString,
                       "https://pumperly.com/?station=ES:4508&lat=40.40528&lng=-3.70314&fuel=B7")
        XCTAssertTrue(NavigationPolicy.isAllowed(StationsAPI.pageURL(for: station, fuel: .b7)))
    }

    func testFuelCodesMatchTheSite() {
        XCTAssertEqual(FuelType.allCases.map(\.rawValue).sorted(), [
            "ADBLUE", "B10", "B7", "B7_PREMIUM", "B_AGRICULTURAL", "CNG", "E10", "E5", "E5_98",
            "E5_PREMIUM", "E98_E10", "EV", "H2", "HVO", "LNG", "LPG",
        ])
        XCTAssertEqual(FuelType.defaultFuel, .b7)
        XCTAssertTrue(FuelType.Category.allCases.flatMap(\.fuels).count == FuelType.allCases.count)
    }
}
