import XCTest
import simd
@testable import Overhead

final class OverheadTests: XCTestCase {
    private static let catalog = Result { try Catalog.load(downloaded: nil) }
    private var catalog: Catalog { get throws { try Self.catalog.get() } }

    private struct Vectors: Decodable {
        struct Case: Decodable {
            let i: Int
            let pv: [[Double]?]
        }
        let offsetsMin: [Double]
        let cases: [Case]
    }

    /// The app must put satellites exactly where the website's satellite.js does.
    func testOrbitsMatchSatelliteJS() throws {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "sgp4-vectors", withExtension: "json"))
        let vectors = try JSONDecoder().decode(Vectors.self, from: Data(contentsOf: url))
        let catalog = try catalog
        XCTAssertGreaterThan(vectors.cases.count, 500)
        for c in vectors.cases {
            for (offset, expected) in zip(vectors.offsetsMin, c.pv) {
                let state = catalog.orbits[c.i].state(minutesSinceEpoch: offset)
                guard let expected else {
                    XCTAssertNil(state, "\(catalog.satellites[c.i].name) should have decayed")
                    continue
                }
                let name = "\(catalog.satellites[c.i].name) after \(offset) min"
                let got = try XCTUnwrap(state, name)
                XCTAssertLessThan(simd_distance(got.position, SIMD3(expected[0], expected[1], expected[2])), 0.001, name)
                XCTAssertLessThan(simd_distance(got.velocity, SIMD3(expected[3], expected[4], expected[5])), 1e-6, name)
            }
        }
    }

    /// Catches a data refresh that lost something before it reaches the App Store.
    func testCatalogIsComplete() throws {
        let c = try catalog
        XCTAssertGreaterThan(c.satellites.count, 15_000)
        XCTAssertEqual(c.categories.map(\.count).reduce(0, +), c.satellites.count)
        XCTAssertEqual(c.countries.map(\.count).reduce(0, +), c.satellites.count)
        XCTAssertEqual(c.operators.map(\.count).reduce(0, +), c.satellites.count)
        XCTAssertGreaterThanOrEqual(c.dossiers.count, 46)
        XCTAssertGreaterThan(c.places.count, 400)
        let explained = c.satellites.filter { $0.purpose != nil || $0.dossier != nil }.count
        XCTAssertGreaterThan(Double(explained) / Double(c.satellites.count), 0.97)
        XCTAssertTrue(c.dossiers.allSatisfy { d in c.categories.contains { $0.id == d.category } })
        XCTAssertLessThan(c.orbitsAsOf, .now)
        let iss = try XCTUnwrap(c.satellites.first { $0.norad == 25544 })
        XCTAssertEqual(c.dossier(iss)?.shortName, "ISS")
    }

    /// eoPortal is non-commercial and SatNOGS is share-alike, so neither may ship in a paid app.
    func testNoRestrictedSourcesAreBundled() throws {
        let url = try XCTUnwrap(Bundle.main.url(forResource: "catalog", withExtension: "json"))
        let text = try String(contentsOf: url, encoding: .utf8).lowercased()
        for word in ["eoportal", "satnogs", "ucs satellite database"] {
            XCTAssertFalse(text.contains(word), word)
        }
    }

    func testGroundPointAndLookAngles() {
        let paris = GeoPoint(latitude: 48.8584, longitude: 2.2945)
        let above = EarthFrame.position(of: paris, heightKm: 500)
        let ground = EarthFrame.ground(below: above)
        XCTAssertEqual(ground.point.latitude, paris.latitude, accuracy: 1e-6)
        XCTAssertEqual(ground.point.longitude, paris.longitude, accuracy: 1e-6)
        XCTAssertEqual(ground.heightKm, 500, accuracy: 1e-3)

        let straightUp = EarthFrame.look(from: paris, to: above)
        XCTAssertEqual(straightUp.elevation, 90, accuracy: 0.01)
        XCTAssertEqual(straightUp.rangeKm, 500, accuracy: 0.01)

        let north = EarthFrame.look(from: paris, to: EarthFrame.position(of: GeoPoint(latitude: 52, longitude: 2.2945), heightKm: 500))
        XCTAssertEqual(north.compass, "N")
        let east = EarthFrame.look(from: paris, to: EarthFrame.position(of: GeoPoint(latitude: 48.8, longitude: 8), heightKm: 500))
        XCTAssertEqual(east.compass, "E")

        let pole = EarthFrame.ground(below: SIMD3(0, 0, 6856.752))
        XCTAssertEqual(pole.heightKm, 500, accuracy: 0.01)
    }

    func testSunIsOverheadAtTheRightPlace() throws {
        // June solstice 2026: noon UTC at Greenwich, Sun over the Tropic of Cancer.
        let date = try Date("2026-06-21T12:02:00Z", strategy: .iso8601)
        let sun = EarthFrame.ground(below: Sidereal.sunDirection(at: date) * 1.5e8).point
        XCTAssertEqual(sun.latitude, 23.4, accuracy: 0.3)
        XCTAssertEqual(sun.longitude, 0, accuracy: 0.6)
    }

    func testOverheadListIsSortedAndAboveHorizon() throws {
        let c = try catalog
        let snapshot = OrbitSnapshot.compute(c.orbits, at: c.orbitsAsOf)
        let here = GeoPoint(latitude: 40.7, longitude: -74)
        let rows = snapshot.overhead(from: here) { _ in true }
        XCTAssertGreaterThan(rows.count, 300)
        XCTAssertEqual(rows.map(\.look.elevation), rows.map(\.look.elevation).sorted(by: >))
        // The quick reject must not lose anything the exact angle would keep.
        let exact = c.satellites.indices.filter { i in
            snapshot.position(i).map { EarthFrame.look(from: here, to: $0).elevation > 0 } ?? false
        }
        XCTAssertEqual(rows.count, exact.count)
    }

    func testDataAgeWarnsOnlyWhenOrbitsAreStale() {
        let day = 86400.0, start = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertNil(DataAge(recorded: start, now: start + 13 * day).warning)
        XCTAssertEqual(DataAge(recorded: start, now: start + 14 * day).level, .aging)
        XCTAssertEqual(DataAge(recorded: start, now: start + 60 * day).level, .old)
        XCTAssertEqual(DataAge(recorded: start, now: start - day).days, 0)
    }

    func testPlaces() throws {
        let places = try catalog.places
        XCTAssertEqual(places.matching("sao pa").first?.name, "São Paulo")
        XCTAssertEqual(places.matching("york").first?.name, "New York")
        XCTAssertTrue(places.describe(GeoPoint(latitude: 48.9, longitude: 2.3)).hasPrefix("Near Paris"))
        XCTAssertTrue(places.describe(GeoPoint(latitude: 21, longitude: -163)).contains("W of Honolulu"))
        XCTAssertEqual(Place.parseCoordinates("48.8584, 2.2945")?.latitude, 48.8584)
        XCTAssertNil(Place.parseCoordinates("120, 10"))
        XCTAssertNil(Place.parseCoordinates("10 downing street"))
    }

    @MainActor
    func testFilterFollowsShowOnly() async throws {
        let model = AppModel(defaults: UserDefaults(suiteName: "tests")!, downloaded: DownloadedCatalog(file: URL(filePath: "/nowhere")))
        await model.load()
        let c = try XCTUnwrap(model.catalog)
        model.showOnly(.category(0))
        XCTAssertEqual(model.visibleCount, c.categories[0].count)
        // Opening something the filter hides has to bring it back.
        let hidden = try XCTUnwrap(c.satellites.first { $0.category != 0 })
        model.showOnGlobe(hidden.id)
        XCTAssertEqual(model.visibleCount, c.satellites.count)
        XCTAssertEqual(model.selection, hidden.id)
    }

    /// Satellites are drawn at actual size, so a wrong size or scale is a wrong picture.
    func testSatellitesAreInProportionToEarth() throws {
        let height = 2622.0, fromCentre = 7.5
        func pixels(_ meters: Double, _ magnification: Double = 1) -> Double {
            GlobeCamera.pixelsAcross(size: GlobeCamera.earthRadii(meters: meters) * magnification, depth: fromCentre, viewportHeight: height)
        }
        // Something as wide as Earth looks as wide as the globe drawn by the same camera.
        let camera = GlobeCamera(latitude: 0, longitude: 0, distance: fromCentre)
        let pole = camera.viewProjection(aspect: 0.46, lift: 0) * SIMD4<Double>(0, 0, 1, 1)
        XCTAssertEqual(pixels(2 * 6_371_000), pole.y / pole.w * height, accuracy: 1e-6)
        XCTAssertEqual(pixels(109, 2500) / pixels(0.3, 2500), 109 / 0.3, accuracy: 1e-6)

        let c = try catalog
        let iss = try XCTUnwrap(c.satellites.first { $0.norad == 25544 })
        XCTAssertEqual(iss.sizeM, 109)
        XCTAssertLessThan(pixels(iss.sizeM), 0.01)
        XCTAssertGreaterThan(pixels(iss.sizeM, AppModel.enlargement), 10)
        // A fleet's satellites have their own sizes, not one for all.
        let starlinks = Set(c.satellites.filter { c.dossier($0)?.shortName == "Starlink" }.map(\.sizeM))
        XCTAssertTrue(starlinks.isSuperset(of: [9, 29, 60]), "\(starlinks)")
        // GCAT says 1 km, which is in doubt, so STARS-X counts as unknown and is not drawn.
        XCTAssertNotEqual(c.satellites.first { $0.norad == 69502 }?.sizeKnown, true)
    }

    /// Zooming in must end right at the satellite, wherever the camera was, without going through Earth.
    func testCameraComesUpToASatellite() {
        for (radius, meters) in [(1.03, 0.1), (1.066, 109), (1.2, 9), (6.62, 25), (20, 1.3)] {
            for start in [GlobeCamera(), GlobeCamera(latitude: -80, longitude: 170, distance: 1.25),
                          GlobeCamera(latitude: 10, longitude: 100, distance: 45)] {
                var camera = start, approach = Approach(satellite: 0), angle = 0.0
                let closest = GlobeCamera.closeUpDistance(size: GlobeCamera.earthRadii(meters: meters), aspect: 0.46)
                func fly(to distance: Double) {
                    let from = camera.distance
                    for step in 1...600 {
                        angle += 1e-5
                        let p = SIMD3(cos(angle) * 0.8, sin(angle) * 0.8, 0.6) * radius
                        camera.distance = step <= 240 ? from * pow(distance / from, Double(step) / 240) : camera.distance
                        approach.update(&camera, position: p, dt: 1 / 60, closest: closest)
                        XCTAssertGreaterThan(simd_length(camera.eye), 1.0199, "radius \(radius)")
                        if approach.isClose { XCTAssertEqual(camera.center, p) }
                    }
                }
                fly(to: closest)
                XCTAssertTrue(approach.isClose)
                XCTAssertEqual(camera.distance / closest, 1, accuracy: 0.01)
                // Half of a screen that is 0.46 times as wide as it is tall.
                let across = GlobeCamera.pixelsAcross(size: GlobeCamera.earthRadii(meters: meters), depth: camera.distance, viewportHeight: 1000)
                XCTAssertEqual(across, 230, accuracy: 3)
                approach.isLeaving = true
                fly(to: 4)
                XCTAssertTrue(approach.hasLeft(camera))
                XCTAssertEqual(camera.center, .zero)
            }
        }
    }

    /// Satellites open enlarged and must reach exactly their actual size at the end of the way in, without jumps.
    @MainActor func testSatellitesShrinkToActualSizeOnTheWayIn() {
        XCTAssertEqual(AppModel().magnification, 2500)
        for meters in [0.1, 9, 109] {
            let size = GlobeCamera.earthRadii(meters: meters)
            let closest = GlobeCamera.closeUpDistance(size: size, aspect: 0.46)
            XCTAssertEqual(Approach.magnification(2500, distance: closest, closest: closest), 1)
            XCTAssertEqual(Approach.magnification(2500, distance: 4, closest: closest), 2500)
            XCTAssertEqual(Approach.magnification(1, distance: 4, closest: closest), 1)
            var last = 0.0, distance = 4.0
            while distance > closest {
                let m = Approach.magnification(2500, distance: distance, closest: closest)
                let across = GlobeCamera.pixelsAcross(size: size * m, depth: distance, viewportHeight: 1000)
                XCTAssertGreaterThanOrEqual(across, last * 0.989)   // it grows, or stays at half the screen
                XCTAssertLessThan(across, 230.1)
                last = across
                distance *= 0.99
            }
            XCTAssertEqual(last, 230, accuracy: 2.5)
        }
    }
}
