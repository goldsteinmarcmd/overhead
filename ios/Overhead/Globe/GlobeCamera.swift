import Foundation
import simd

/// Looks at Earth's centre, or at a satellite it has come close to, with north always up.
struct GlobeCamera {
    static let fieldOfView = 40.0 * Double.pi / 180
    static let distanceRange = 1.25...45.0

    /// Which way the camera lies from what it turns around, in degrees.
    var latitude = 18.0
    var longitude = -60.0
    /// From what it turns around, in Earth radii.
    var distance = 7.5
    /// What it turns around, in Earth radii from Earth's centre.
    var center = SIMD3<Double>.zero

    var altitude: Double { distance - 1 }

    var direction: SIMD3<Double> {
        get {
            let lat = latitude * .pi / 180, lon = longitude * .pi / 180
            return SIMD3(cos(lat) * cos(lon), cos(lat) * sin(lon), sin(lat))
        }
        set {
            latitude = asin(min(max(newValue.z, -1), 1)) * 180 / .pi
            if hypot(newValue.x, newValue.y) > 1e-9 { longitude = atan2(newValue.y, newValue.x) * 180 / .pi }
        }
    }

    var eye: SIMD3<Double> { center + direction * distance }

    /// `closest` is nearer than usual while the camera is coming up to a satellite.
    mutating func normalize(closest: Double = Self.distanceRange.lowerBound) {
        latitude = min(max(latitude, -86), 86)
        longitude = (longitude + 540).truncatingRemainder(dividingBy: 360)
        if longitude < 0 { longitude += 360 }
        longitude -= 180
        distance = min(max(distance, closest), Self.distanceRange.upperBound)
    }

    /// How wide something looks, in pixels. `depth` is its distance along the line of sight. Both
    /// that and `size` are in Earth radii. Under one pixel, it fills only part of one and is that much fainter.
    static func pixelsAcross(size: Double, depth: Double, viewportHeight: Double) -> Double {
        size * focal * viewportHeight / 2 / depth
    }

    /// Distance at which something of this size, in Earth radii, fills half the width of the screen.
    static func closeUpDistance(size: Double, aspect: Double) -> Double { size * focal / min(1, aspect) }

    static func earthRadii(meters: Double) -> Double { meters / 1000 / 6371 }

    static let focal = 1 / tan(fieldOfView / 2)

    /// Distance at which Earth fills `fraction` of the narrower side of the screen.
    static func framingDistance(aspect: Double, fraction: Double) -> Double {
        let half = tan(fieldOfView / 2) * min(1, aspect) * fraction
        return 1 / sin(atan(half))
    }

    /// The camera's own axes. It looks along minus `back`.
    var axes: (right: SIMD3<Double>, up: SIMD3<Double>, back: SIMD3<Double>) {
        let back = direction
        let right = simd_normalize(simd_cross(SIMD3(0, 0, 1), back))
        return (right, simd_cross(back, right), back)
    }

    /// `lift` moves the globe up the screen, as a share of half its height, to clear the sheet.
    func viewProjection(aspect: Double, lift: Double) -> simd_double4x4 {
        let eye = eye
        let (right, up, back) = axes
        let view = simd_double4x4(rows: [
            SIMD4(right, -simd_dot(right, eye)),
            SIMD4(up, -simd_dot(up, eye)),
            SIMD4(back, -simd_dot(back, eye)),
            SIMD4(0, 0, 0, 1),
        ])
        // Low over the ground, Earth itself comes nearer than usual.
        let near = min(max((simd_length(eye) - 1) * 0.3, 0.005), 0.05), far = 120.0
        let f = Self.focal
        let projection = simd_double4x4(rows: [
            SIMD4(f / aspect, 0, 0, 0),
            SIMD4(0, f, -lift, 0),
            SIMD4(0, 0, far / (near - far), near * far / (near - far)),
            SIMD4(0, 0, -1, 0),
        ])
        return projection * view
    }
}

/// Where things are on screen, from their position as seen from the camera. That stays precise
/// a metre away, which a position measured from Earth's centre does not.
struct Lens {
    let axes: (right: SIMD3<Double>, up: SIMD3<Double>, back: SIMD3<Double>)
    let aspect, lift: Double

    init(_ camera: GlobeCamera, aspect: Double, lift: Double) {
        axes = camera.axes
        self.aspect = aspect
        self.lift = lift
    }

    func clip(fromEye p: SIMD3<Double>) -> SIMD4<Double> {
        let depth = -simd_dot(axes.back, p)
        return SIMD4(simd_dot(axes.right, p) * GlobeCamera.focal / aspect,
                     simd_dot(axes.up, p) * GlobeCamera.focal + lift * depth, 0.5 * depth, depth)
    }
}

extension simd_float4x4 {
    init(rounding m: simd_double4x4) {
        self.init(SIMD4<Float>(m.columns.0), SIMD4<Float>(m.columns.1),
                  SIMD4<Float>(m.columns.2), SIMD4<Float>(m.columns.3))
    }
}

/// Brings the camera up to a satellite as it zooms in, and back to Earth.
struct Approach {
    /// Earth radii from the satellite; nearer than this, the camera turns around it.
    static let close = 1.05
    private static let lowestEye = 1.02

    var satellite: Int
    /// On the way back to Earth.
    var isLeaving = false
    /// What the camera turns around: 0 is Earth's centre, 1 the satellite.
    private(set) var share = 0.0
    private var lastUp: SIMD3<Double>?

    init(satellite: Int) { self.satellite = satellite }

    var isClose: Bool { share == 1 }

    /// How much to enlarge satellites from here. Going up to one, it grows to half the screen and
    /// stays there while all of them shrink, so that at the end it is seen at its actual size.
    static func magnification(_ chosen: Double, distance: Double, closest: Double) -> Double {
        let m = distance / closest
        return m < 1.01 ? 1 : min(m, chosen)
    }
    /// Back at Earth's centre, with nothing left to do.
    func hasLeft(_ camera: GlobeCamera) -> Bool {
        isLeaving && share == 0 && camera.distance >= GlobeCamera.distanceRange.lowerBound
    }

    /// Call every frame, after the camera has moved. `position` is the satellite's, from Earth's centre in Earth radii.
    mutating func update(_ camera: inout GlobeCamera, position: SIMD3<Double>, dt: Double, closest: Double) {
        let height = simd_length(position)
        let up = position / height
        var direction = camera.direction
        // Close by, the view turns with the satellite as it goes around Earth.
        if isClose, let lastUp {
            let axis = simd_cross(lastUp, up), c = simd_dot(lastUp, up)
            direction = direction * c + simd_cross(axis, direction) + axis * (simd_dot(axis, direction) / (1 + c))
        }
        lastUp = up

        let x = min(max((camera.distance - Self.close) / (2.35 * height - Self.close), 0), 1)
        let wanted = isLeaving && camera.distance >= Self.close ? 0 : 1 - x * x * (3 - 2 * x)
        share += min(max(wanted - share, -3 * dt), 3 * dt)
        if !isClose {
            // Until it has got there, coming closer could put the camera inside Earth.
            camera.distance = max(camera.distance, Self.close)
        } else if camera.distance < closest {
            camera.distance *= pow(closest / camera.distance, 1 - exp(-8 * dt))
        }

        // Keep the camera above ground by tilting it towards the satellite's side.
        let reach = height * share
        if reach > 0 {
            let d = camera.distance
            let least = (Self.lowestEye * Self.lowestEye - reach * reach - d * d) / (2 * reach * d)
            let now = simd_dot(direction, up)
            if now < least {
                var side = direction - up * now
                if simd_length(side) < 1e-4 { side = simd_cross(up, abs(up.z) < 0.9 ? SIMD3(0, 0, 1) : SIMD3(1, 0, 0)) }
                direction = up * least + simd_normalize(side) * max(1 - least * least, 0).squareRoot()
            }
        }
        camera.direction = simd_normalize(direction)
        camera.center = position * share
    }
}
