import Foundation

struct Place: Codable, Hashable, Sendable {
    var name: String
    /// Region or country, for telling two places with one name apart.
    var detail: String
    var latitude: Double
    var longitude: Double

    var point: GeoPoint { GeoPoint(latitude: latitude, longitude: longitude) }

    init(name: String, detail: String, latitude: Double, longitude: Double) {
        self.name = name
        self.detail = detail
        self.latitude = latitude
        self.longitude = longitude
    }

    /// Bundled cities are `[name, ISO country code, latitude, longitude]`; saved places are keyed.
    init(from decoder: Decoder) throws {
        if var row = try? decoder.unkeyedContainer() {
            name = try row.decode(String.self)
            let code = try row.decode(String.self)
            detail = Locale.current.localizedString(forRegionCode: code) ?? code
            latitude = try row.decode(Double.self)
            longitude = try row.decode(Double.self)
        } else {
            let box = try decoder.container(keyedBy: CodingKeys.self)
            name = try box.decode(String.self, forKey: .name)
            detail = try box.decode(String.self, forKey: .detail)
            latitude = try box.decode(Double.self, forKey: .latitude)
            longitude = try box.decode(Double.self, forKey: .longitude)
        }
    }

    /// "48.8584, 2.2945" typed straight into the search box.
    static func parseCoordinates(_ text: String) -> Place? {
        let parts = text.split(whereSeparator: { $0 == "," || $0 == " " }).compactMap { Double($0) }
        guard parts.count == 2, text.contains(","), abs(parts[0]) <= 90, abs(parts[1]) <= 180 else { return nil }
        let point = GeoPoint(latitude: parts[0], longitude: parts[1])
        return Place(name: point.text, detail: "Coordinates", latitude: parts[0], longitude: parts[1])
    }
}

extension [Place] {
    func matching(_ query: String, limit: Int = 8) -> [Place] {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard q.count >= 2 else { return [] }
        let hits = filter { $0.name.range(of: q, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
        // Names that start with what was typed come first.
        let starts = hits.filter { $0.name.range(of: q, options: [.caseInsensitive, .diacriticInsensitive, .anchored]) != nil }
        let rest = hits.filter { hit in !starts.contains(hit) }
        return Array((starts + rest).prefix(limit))
    }

    /// "Near Lima, Peru" or "840 km SW of Lima, Peru", worked out without a network.
    func describe(_ point: GeoPoint) -> String {
        var best: (place: Place, km: Double, bearing: Double)?
        for place in self {
            let c = EarthFrame.course(from: place.point, to: point)
            if best == nil || c.km < best!.km { best = (place, c.km, c.bearing) }
        }
        guard let best else { return point.text }
        let spot = best.place.detail == best.place.name ? best.place.name : "\(best.place.name), \(best.place.detail)"
        if best.km < 120 { return "Near \(spot)" }
        let direction = LookAngle(elevation: 0, azimuth: best.bearing, rangeKm: 0).compass
        let km = Int((best.km / 10).rounded()) * 10
        return "\(km.formatted()) km \(direction) of \(spot)"
    }
}
