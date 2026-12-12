import Foundation

/// Additional charges in the same currency as the per-kWh price.
struct EVFees: Codable, Equatable, Sendable {
    struct SessionRule: Codable, Equatable, Sendable {
        let fee: Double
    }

    /// The maximum when the fee varies by time or other conditions.
    let sessionFee: Double?
    let sessionFeeRules: [SessionRule]?
    let perMinute: Double?
    let afterMin: Int?

    private enum CodingKeys: String, CodingKey { case sessionFee, sessionFeeRules, perMinute, afterMin }
}

extension EVFees {
    /// Scrapers write these fees as free-form JSON, so one odd field must not fail the whole
    /// response: a field that does not parse reads as missing.
    init(from decoder: Decoder) throws {
        let c = try? decoder.container(keyedBy: CodingKeys.self)
        sessionFee = (try? c?.decodeIfPresent(Double.self, forKey: .sessionFee)) ?? nil
        sessionFeeRules = (try? c?.decodeIfPresent([SessionRule].self, forKey: .sessionFeeRules)) ?? nil
        perMinute = (try? c?.decodeIfPresent(Double.self, forKey: .perMinute)) ?? nil
        afterMin = ((try? c?.decodeIfPresent(Double.self, forKey: .afterMin)) ?? nil)
            .flatMap { $0.isFinite && abs($0) < 100_000 ? Int($0.rounded()) : nil }
    }
}

/// One station from `GET /api/stations/nearest` (a GeoJSON feature, flattened).
struct Station: Codable, Equatable, Sendable {
    let id: String
    let externalId: String
    let country: String
    let name: String
    let brand: String?
    let city: String
    let latitude: Double
    let longitude: Double
    let price: Double?
    /// Used only for ranking. Older responses and cache entries omit this field.
    var priceEur: Double? = nil
    let currency: String
    let distanceKm: Double
    let powerKw: Double?
    var evFees: EVFees? = nil
    /// When the source last reported or confirmed the price, independent of the local fetch.
    var reportedAt: Date? = nil
}

/// Keep a missing or malformed timestamp from losing an otherwise usable station.
private struct PriceReportTime: Decodable {
    let date: Date?

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        guard let text = try? container.decode(String.self) else {
            date = nil
            return
        }
        date = (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(text))
            ?? (try? Date.ISO8601FormatStyle().parse(text))
    }
}

private struct FeatureCollection: Decodable {
    struct Feature: Decodable {
        struct Geometry: Decodable { let coordinates: [Double] }
        struct Properties: Decodable {
            let id: String
            let externalId: String
            let country: String
            let name: String
            let brand: String?
            let city: String
            let price: Double?
            let priceEur: Double?
            let reportedAt: PriceReportTime?
            let currency: String
            let distanceKm: Double
            let powerKw: Double?
            let evFees: EVFees?
        }
        let geometry: Geometry
        let properties: Properties
    }
    let features: [Feature]
}

enum StationsAPI {
    static let radiusKm = 10.0
    /// The API's maximum. Older servers ignore the sort parameter and return the nearest stations.
    static let limit = 50

    /// Rounds a coordinate to 3 decimals (about 110 m) before it leaves the device.
    static func round(_ value: Double) -> Double {
        (value * 1000).rounded() / 1000
    }

    static func nearestURL(latitude: Double, longitude: Double, fuel: FuelType,
                           base: URL = AppConfig.baseURL) -> URL {
        var components = URLComponents(url: base, resolvingAgainstBaseURL: false)!
        components.path = "/api/stations/nearest"
        components.queryItems = [
            URLQueryItem(name: "lat", value: String(round(latitude))),
            URLQueryItem(name: "lon", value: String(round(longitude))),
            URLQueryItem(name: "radius_km", value: String(Int(radiusKm))),
            URLQueryItem(name: "fuel", value: fuel.rawValue),
            URLQueryItem(name: "limit", value: String(limit)),
        ]
        if fuel.hasPrice {
            components.queryItems?.append(URLQueryItem(name: "sort", value: "price"))
        }
        return components.url!
    }

    static func decode(_ data: Data) throws -> [Station] {
        try JSONDecoder().decode(FeatureCollection.self, from: data).features.compactMap { feature in
            let coords = feature.geometry.coordinates
            guard coords.count >= 2 else { return nil }
            let p = feature.properties
            return Station(id: p.id, externalId: p.externalId, country: p.country, name: p.name,
                           brand: p.brand, city: p.city, latitude: coords[1], longitude: coords[0],
                           price: p.price, priceEur: p.priceEur, currency: p.currency,
                           distanceKm: p.distanceKm, powerKw: p.powerKw, evFees: p.evFees,
                           reportedAt: p.reportedAt?.date)
        }
    }

    static func fetchNearest(latitude: Double, longitude: Double, fuel: FuelType,
                             session: URLSession = .shared) async throws -> [Station] {
        var request = URLRequest(url: nearestURL(latitude: latitude, longitude: longitude, fuel: fuel))
        request.timeoutInterval = 15
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(UserAgent.widgetUserAgent(version: AppConfig.appVersion), forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw URLError(.badServerResponse)
        }
        return try decode(data)
    }

    /// The station's page on the site: `/?station=CC:externalId&lat=..&lng=..&fuel=..`
    /// (the share format in GeiserX/Pumperly `src/lib/share-url.ts`). The fuel makes the site
    /// open the layer the station was listed for, so an EV charger opens on the EV layer.
    static func pageURL(for station: Station, fuel: FuelType, base: URL = AppConfig.baseURL) -> URL {
        var components = URLComponents(url: base, resolvingAgainstBaseURL: false)!
        components.path = "/"
        components.queryItems = [
            URLQueryItem(name: "station", value: "\(station.country.uppercased()):\(station.externalId)"),
            URLQueryItem(name: "lat", value: String((station.latitude * 1e5).rounded() / 1e5)),
            URLQueryItem(name: "lng", value: String((station.longitude * 1e5).rounded() / 1e5)),
            URLQueryItem(name: "fuel", value: fuel.rawValue),
        ]
        return components.url!
    }
}
