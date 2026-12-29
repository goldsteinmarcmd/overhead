import Foundation
import simd

/// Looks at Earth's centre from above a point on the ground, north always up.
struct GlobeCamera {
    static let fieldOfView = 40.0 * Double.pi / 180
    static let distanceRange = 1.25...45.0

    /// Degrees.
    var latitude = 18.0
    var longitude = -60.0
    /// From Earth's centre, in Earth radii.
    var distance = 7.5

    var altitude: Double { distance - 1 }

    var eye: SIMD3<Double> {
        let lat = latitude * .pi / 180, lon = longitude * .pi / 180
        return SIMD3(cos(lat) * cos(lon), cos(lat) * sin(lon), sin(lat)) * distance
    }

    mutating func normalize() {
        latitude = min(max(latitude, -86), 86)
        longitude = (longitude + 540).truncatingRemainder(dividingBy: 360)
        if longitude < 0 { longitude += 360 }
        longitude -= 180
        distance = min(max(distance, Self.distanceRange.lowerBound), Self.distanceRange.upperBound)
    }

    /// How wide something looks, in pixels. `depth` is its distance along the line of sight in
    /// Earth radii. A satellite under one pixel is too small to see and is not drawn.
    static func pixelsAcross(meters: Double, magnification: Double = 1, depth: Double, viewportHeight: Double) -> Double {
        satelliteScale(magnification: magnification, viewportHeight: viewportHeight) * earthRadii(meters: meters) / depth
    }

    static func satelliteScale(magnification: Double, viewportHeight: Double) -> Double {
        magnification * viewportHeight / 2 / tan(fieldOfView / 2)
    }

    static func earthRadii(meters: Double) -> Double { meters / 1000 / 6371 }

    /// Distance at which Earth fills `fraction` of the narrower side of the screen.
    static func framingDistance(aspect: Double, fraction: Double) -> Double {
        let half = tan(fieldOfView / 2) * min(1, aspect) * fraction
        return 1 / sin(atan(half))
    }

    /// `lift` moves the globe up the screen, as a share of half its height, to clear the sheet.
    func viewProjection(aspect: Double, lift: Double) -> simd_float4x4 {
        let eye = eye
        let back = simd_normalize(eye)
        let right = simd_normalize(simd_cross(SIMD3(0, 0, 1), back))
        let up = simd_cross(back, right)
        let view = simd_double4x4(rows: [
            SIMD4(right, -simd_dot(right, eye)),
            SIMD4(up, -simd_dot(up, eye)),
            SIMD4(back, -simd_dot(back, eye)),
            SIMD4(0, 0, 0, 1),
        ])
        let near = 0.05, far = 120.0
        let f = 1 / tan(Self.fieldOfView / 2)
        let projection = simd_double4x4(rows: [
            SIMD4(f / aspect, 0, 0, 0),
            SIMD4(0, f, -lift, 0),
            SIMD4(0, 0, far / (near - far), near * far / (near - far)),
            SIMD4(0, 0, -1, 0),
        ])
        let m = projection * view
        return simd_float4x4(SIMD4<Float>(m.columns.0), SIMD4<Float>(m.columns.1),
                             SIMD4<Float>(m.columns.2), SIMD4<Float>(m.columns.3))
    }
}
