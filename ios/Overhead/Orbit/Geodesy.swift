import Foundation
import simd

extension Date {
    var julianDate: Double { timeIntervalSince1970 / 86400 + 2440587.5 }
}

enum Sidereal {
    /// Greenwich mean sidereal time in radians: how far Earth has turned.
    static func gmst(julianDate: Double) -> Double {
        let t = (julianDate - 2451545.0) / 36525
        let seconds = -6.2e-6 * t * t * t + 0.093104 * t * t
            + (876600.0 * 3600 + 8640184.812866) * t + 67310.54841
        let angle = (seconds * .pi / 180 / 240).truncatingRemainder(dividingBy: 2 * .pi)
        return angle < 0 ? angle + 2 * .pi : angle
    }

    /// Unit vector from Earth to the Sun in the Earth-fixed frame, good to about 0.01°.
    static func sunDirection(at date: Date) -> SIMD3<Double> {
        let deg = Double.pi / 180
        let n = date.julianDate - 2451545.0
        let anomaly = (357.528 + 0.9856003 * n) * deg
        let longitude = (280.460 + 0.9856474 * n + 1.915 * sin(anomaly) + 0.020 * sin(2 * anomaly)) * deg
        let tilt = (23.439 - 0.0000004 * n) * deg
        let inertial = SIMD3(cos(longitude), cos(tilt) * sin(longitude), sin(tilt) * sin(longitude))
        return EarthFrame.fixed(fromInertial: inertial, gmst: gmst(julianDate: date.julianDate))
    }
}

struct GeoPoint: Equatable, Hashable, Sendable {
    /// Degrees, north and east positive.
    var latitude: Double
    var longitude: Double

    var text: String {
        let ns = latitude >= 0 ? "N" : "S"
        let ew = longitude >= 0 ? "E" : "W"
        return String(format: "%.1f°%@ %.1f°%@", abs(latitude), ns, abs(longitude), ew)
    }
}

/// Where a satellite sits in someone's sky.
struct LookAngle: Equatable, Sendable {
    /// Degrees above the horizon; 90 is straight up.
    var elevation: Double
    /// Degrees clockwise from north.
    var azimuth: Double
    var rangeKm: Double

    var compass: String {
        let names = ["N", "NNE", "NE", "ENE", "E", "ESE", "SE", "SSE",
                     "S", "SSW", "SW", "WSW", "W", "WNW", "NW", "NNW"]
        return names[Int((azimuth / 22.5).rounded()) % 16]
    }
}

/// Conversions around the Earth-fixed frame (x through 0°N 0°E, z through the north pole), in km.
enum EarthFrame {
    static let equatorialRadiusKm = 6378.137
    static let flattening = 1 / 298.257223563
    static let rotationRate = 7.2921150e-5

    static func fixed(fromInertial r: SIMD3<Double>, gmst: Double) -> SIMD3<Double> {
        let c = cos(gmst), s = sin(gmst)
        return SIMD3(c * r.x + s * r.y, -s * r.x + c * r.y, r.z)
    }

    static func position(of point: GeoPoint, heightKm: Double = 0) -> SIMD3<Double> {
        let lat = point.latitude * .pi / 180, lon = point.longitude * .pi / 180
        let e2 = flattening * (2 - flattening)
        let n = equatorialRadiusKm / (1 - e2 * sin(lat) * sin(lat)).squareRoot()
        return SIMD3((n + heightKm) * cos(lat) * cos(lon), (n + heightKm) * cos(lat) * sin(lon),
                     (n * (1 - e2) + heightKm) * sin(lat))
    }

    /// The point on the ground directly below, and the height above it.
    static func ground(below r: SIMD3<Double>) -> (point: GeoPoint, heightKm: Double) {
        let e2 = flattening * (2 - flattening)
        let p = (r.x * r.x + r.y * r.y).squareRoot()
        let lon = atan2(r.y, r.x)
        var lat = atan2(r.z, p)
        var c = 1.0
        for _ in 0..<20 {
            c = 1 / (1 - e2 * sin(lat) * sin(lat)).squareRoot()
            lat = atan2(r.z + equatorialRadiusKm * c * e2 * sin(lat), p)
        }
        // p / cos(lat) breaks down over the poles, so use the matching form there.
        let height = abs(cos(lat)) > 0.01
            ? p / cos(lat) - equatorialRadiusKm * c
            : abs(r.z) / abs(sin(lat)) - equatorialRadiusKm * c * (1 - e2)
        return (GeoPoint(latitude: lat * 180 / .pi, longitude: lon * 180 / .pi), height)
    }

    static func look(from observer: GeoPoint, to satellite: SIMD3<Double>) -> LookAngle {
        let lat = observer.latitude * .pi / 180, lon = observer.longitude * .pi / 180
        let d = satellite - position(of: observer)
        let south = sin(lat) * cos(lon) * d.x + sin(lat) * sin(lon) * d.y - cos(lat) * d.z
        let east = -sin(lon) * d.x + cos(lon) * d.y
        let up = cos(lat) * cos(lon) * d.x + cos(lat) * sin(lon) * d.y + sin(lat) * d.z
        let range = simd_length(d)
        var azimuth = atan2(east, -south) * 180 / .pi
        if azimuth < 0 { azimuth += 360 }
        return LookAngle(elevation: asin(up / range) * 180 / .pi, azimuth: azimuth, rangeKm: range)
    }

    /// Great-circle distance and compass bearing from one place to another.
    static func course(from a: GeoPoint, to b: GeoPoint) -> (km: Double, bearing: Double) {
        let deg = Double.pi / 180
        let la = a.latitude * deg, lb = b.latitude * deg
        let dLon = (b.longitude - a.longitude) * deg
        let h = pow(sin((lb - la) / 2), 2) + cos(la) * cos(lb) * pow(sin(dLon / 2), 2)
        let km = 2 * 6371 * asin(min(1, h.squareRoot()))
        var bearing = atan2(sin(dLon) * cos(lb), cos(la) * sin(lb) - sin(la) * cos(lb) * cos(dLon)) / deg
        if bearing < 0 { bearing += 360 }
        return (km, bearing)
    }
}
