import Foundation
import simd

/// Every satellite's position at one moment, in the Earth-fixed frame.
struct OrbitSnapshot: Sendable {
    let date: Date
    /// Kilometres. NaN where the orbit has decayed since it was recorded.
    let positions: [SIMD3<Float>]
    /// Kilometres per second relative to the turning Earth, for smooth motion between snapshots.
    let velocities: [SIMD3<Float>]

    static func compute(_ orbits: [SGP4], at date: Date) -> OrbitSnapshot {
        let julian = date.julianDate
        let gmst = Sidereal.gmst(julianDate: julian)
        let spin = SIMD3(0, 0, EarthFrame.rotationRate)
        var positions = [SIMD3<Float>](repeating: SIMD3(repeating: .nan), count: orbits.count)
        var velocities = [SIMD3<Float>](repeating: .zero, count: orbits.count)
        for (i, orbit) in orbits.enumerated() {
            guard let s = orbit.state(minutesSinceEpoch: (julian - orbit.epochJD) * 1440) else { continue }
            let r = EarthFrame.fixed(fromInertial: s.position, gmst: gmst)
            let v = EarthFrame.fixed(fromInertial: s.velocity, gmst: gmst) - simd_cross(spin, r)
            positions[i] = SIMD3<Float>(r)
            velocities[i] = SIMD3<Float>(v)
        }
        return OrbitSnapshot(date: date, positions: positions, velocities: velocities)
    }

    func position(_ i: Int) -> SIMD3<Double>? {
        guard positions.indices.contains(i), !positions[i].x.isNaN else { return nil }
        return SIMD3<Double>(positions[i])
    }
}

struct OverheadRow: Identifiable, Sendable {
    let id: Int
    let look: LookAngle
}

extension OrbitSnapshot {
    /// Everything above the horizon, highest first.
    func overhead(from observer: GeoPoint, where isVisible: (Int) -> Bool) -> [OverheadRow] {
        let o = EarthFrame.position(of: observer)
        let up = SIMD3<Float>(simd_normalize(o))
        // Quick reject before the exact angle; the slack covers Earth not being a sphere.
        let cut = Float(simd_length(o) * 0.98)
        var rows: [OverheadRow] = []
        for i in positions.indices {
            let p = positions[i]
            guard simd_dot(p, up) > cut, isVisible(i) else { continue }
            let look = EarthFrame.look(from: observer, to: SIMD3<Double>(p))
            if look.elevation > 0 { rows.append(OverheadRow(id: i, look: look)) }
        }
        return rows.sorted { $0.look.elevation > $1.look.elevation }
    }
}
