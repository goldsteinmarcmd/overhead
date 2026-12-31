import Foundation

/// Everything the app knows. It ships inside the app, so the app works without a
/// connection; updates (see DataUpdate.swift) replace the satellites with newer ones.
struct Catalog: Sendable {
    struct Category: Decodable, Sendable, Identifiable {
        let id: String
        let label: String
        let color: String
        let count: Int
    }

    struct Country: Decodable, Sendable, Identifiable {
        let id: String
        let label: String
        let flag: String
        let count: Int
    }

    struct Operator: Decodable, Sendable {
        let name: String
        let count: Int
    }

    struct Instruments: Decodable, Sendable {
        let list: [String]
        let measures: String?
        let url: URL?
    }

    struct Note: Decodable, Sendable {
        let text: String
        let url: URL?
    }

    /// Differs between any two loaded catalogs, because positions in `satellites` do.
    let id = UUID()
    let orbitsAsOf: Date
    let dossiersReviewed: String
    let gcatAsOf: String
    let categories: [Category]
    let countries: [Country]
    let operators: [Operator]
    let satellites: [Satellite]
    let orbits: [SGP4]
    let instruments: [Int: Instruments]
    let notes: [Int: Note]
    let dossiers: [Dossier]
    /// First satellite carrying each dossier; nil when none is in orbit any more.
    let dossierSatellite: [Int?]
    let dossierCount: [Int]
    let places: [Place]
    private let positions: [Int: Int]

    /// Where a satellite is in `satellites`. That differs between catalogs; its NORAD number does not.
    func index(norad: Int) -> Int? { positions[norad] }

    func category(_ s: Satellite) -> Category { categories[s.category] }
    func country(_ s: Satellite) -> Country { countries[s.country] }
    func owner(_ s: Satellite) -> String { operators[s.owner].name }
    func dossier(_ s: Satellite) -> Dossier? { s.dossier.map { dossiers[$0] } }

    /// One line on what the satellite is for, for lists.
    func purposeLine(_ s: Satellite) -> String {
        dossier(s)?.purpose ?? s.purpose ?? category(s).label
    }
}

enum OrbitClass: Int, Sendable {
    case leo, meo, geo, heo

    var short: String { ["LEO", "MEO", "GEO", "HEO"][rawValue] }
    var label: String {
        ["Low Earth orbit", "Medium Earth orbit", "Geostationary belt", "Highly elliptical orbit"][rawValue]
    }
}

struct Satellite: Identifiable, Sendable {
    /// Position in `Catalog.satellites`.
    let id: Int
    let norad: Int
    let name: String
    let category, country, owner: Int
    let orbit: OrbitClass
    let perigeeKm, apogeeKm: Int
    let inclination: Double
    let dossier: Int?
    let sizeM: Double
    /// False when the size is only a typical value for its category.
    let sizeKnown: Bool
    let massKg: Double
    let massEstimated: Bool
    let purpose, sector, program, maker, bus: String?
    let launchDate, launchSite, status, cospar: String?
}

struct Dossier: Decodable, Sendable {
    struct Cost: Decodable, Sendable {
        let display: String
        let confidence: String?
        let note: String?
    }

    struct Result: Decodable, Sendable {
        let text: String
        let year: Int?
        let confidence: String?
        let source: String?
    }

    let key: String
    /// Covers a whole constellation, not one spacecraft.
    let isFleet: Bool
    let name, shortName, category, `operator`, country, flag: String
    let manufacturer, built, launched, settled: String?
    let costBuild, costLaunch, upkeep: Cost?
    let status, designLife, mass, orbit: String?
    let sources: [String]
    let purpose: String?
    let users, instruments, measures: [String]
    let headline: String?
    let results: [Result]
    let stillDoing: String?
}

// MARK: - Loading

extension Catalog {
    enum LoadError: LocalizedError {
        case missing(String)
        case damaged(String)

        var errorDescription: String? {
            switch self {
            case .missing(let file): "\(file) is missing from the app."
            case .damaged(let file): "\(file) could not be read."
            }
        }
    }

    /// The catalog from the last Update data if it is newer than the one in the app, else the app's.
    static func load(downloaded: DownloadedCatalog?) throws -> Catalog {
        let bundled: CatalogFile = try decode(resource("catalog"), "catalog.json")
        if let data = downloaded?.read(ifNewerThan: bundled.orbitsAsOf),
           let file: CatalogFile = try? decode(data, "catalog.json"),
           let catalog = try? Catalog(file: file, research: bundled) {
            return catalog
        }
        return try Catalog(file: bundled)
    }

    /// A file that ships with the app.
    static func resource(_ name: String, _ type: String = "json") throws -> Data {
        guard let url = Bundle.main.url(forResource: name, withExtension: type),
              let data = try? Data(contentsOf: url) else {
            throw LoadError.missing("\(name).\(type)")
        }
        return data
    }

    private static func decode<T: Decodable>(_ data: Data, _ name: String) throws -> T {
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw LoadError.damaged(name)
        }
    }

    /// From the text of a catalog.json this version of the app made.
    init(json: Data) throws {
        try self.init(file: Self.decode(json, "catalog.json"))
    }

    /// - Parameter research: The app's own file, for a download that an app update may have
    ///   outlived: which satellites belong to which mission, how big they are, and what is
    ///   known of their instruments, has to be this version's.
    private init(file: CatalogFile, research: CatalogFile? = nil) throws {
        let dossiers: [Dossier] = try Self.decode(Self.resource("dossiers"), "dossiers.json")
        let places: [Place] = try Self.decode(Self.resource("places"), "places.json")
        let c = file.satellites
        let n = file.count
        guard file.schema == CatalogFile.currentSchema, n > 0, c.lengths.allSatisfy({ $0 == n }),
              let asOf = try? Date(file.orbitsAsOf, strategy: .iso8601) else {
            throw LoadError.damaged("catalog.json")
        }
        let missions = file.missions(in: dossiers)
        let researched = research?.missions(in: dossiers) ?? [:]
        // An older version may have trusted a size that this one knows to be wrong.
        let sizes = research.flatMap { $0.sizesFrom == file.sizesFrom ? nil : $0.sizes } ?? [:]
        let strings = file.strings
        func text(_ index: Int) -> String? { index < 0 ? nil : strings[index] }

        var satellites: [Satellite] = []
        var orbits: [SGP4] = []
        satellites.reserveCapacity(n)
        orbits.reserveCapacity(n)
        var firstSatellite = [Int?](repeating: nil, count: dossiers.count)
        var perDossier = [Int](repeating: 0, count: dossiers.count)
        for i in 0..<n {
            let dossier = researched[c.norad[i]] ?? missions[c.norad[i]] ?? nil
            if let dossier {
                perDossier[dossier] += 1
                if firstSatellite[dossier] == nil { firstSatellite[dossier] = i }
            }
            let size = sizes[c.norad[i]] ?? (meters: c.sizeM[i], isKnown: c.sizeKnown[i] == 1)
            satellites.append(Satellite(
                id: i, norad: c.norad[i], name: c.name[i],
                category: c.category[i], country: c.country[i], owner: c.operator[i],
                orbit: OrbitClass(rawValue: c.orbit[i]) ?? .leo,
                perigeeKm: c.perigeeKm[i], apogeeKm: c.apogeeKm[i], inclination: c.inclination[i],
                dossier: dossier,
                sizeM: size.meters, sizeKnown: size.isKnown,
                massKg: c.massKg[i], massEstimated: c.massEstimated[i] == 1,
                purpose: text(c.purpose[i]), sector: text(c.sector[i]), program: text(c.program[i]),
                maker: text(c.maker[i]), bus: text(c.bus[i]),
                launchDate: text(c.launchDate[i]), launchSite: text(c.launchSite[i]),
                status: text(c.status[i]), cospar: text(c.cospar[i])))
            orbits.append(SGP4(.init(
                epochJD: c.epochJD[i], bstar: c.bstar[i], inclination: c.inclination[i], raan: c.raan[i],
                eccentricity: c.eccentricity[i], argPerigee: c.argPerigee[i],
                meanAnomaly: c.meanAnomaly[i], meanMotion: c.meanMotion[i])))
        }

        self.orbitsAsOf = asOf
        self.dossiersReviewed = file.dossiersReviewed
        self.gcatAsOf = file.gcatAsOf
        self.categories = file.categories
        self.countries = file.countries
        self.operators = file.operators
        self.satellites = satellites
        self.orbits = orbits
        let known = research ?? file
        self.instruments = Dictionary(uniqueKeysWithValues: known.instruments.compactMap { k, v in Int(k).map { ($0, v) } })
        self.notes = Dictionary(uniqueKeysWithValues: known.notes.compactMap { k, v in Int(k).map { ($0, v) } })
        self.dossiers = dossiers
        self.dossierSatellite = firstSatellite
        self.dossierCount = perDossier
        self.places = places
        self.positions = Dictionary(zip(c.norad, 0..<n), uniquingKeysWith: { first, _ in first })
    }
}

/// catalog.json as ios/tools/build-app-data.js writes it: one array per field.
private struct CatalogFile: Decodable {
    struct Columns: Decodable {
        let norad: [Int]
        let name: [String]
        let category, country, `operator`, orbit, perigeeKm, apogeeKm, dossier: [Int]
        let epochJD, bstar, inclination, raan, eccentricity, argPerigee, meanAnomaly, meanMotion: [Double]
        let sizeM, massKg: [Double]
        let sizeKnown, massEstimated: [Int]
        let purpose, sector, program, maker, bus, launchDate, launchSite, status, cospar: [Int]

        var lengths: [Int] {
            [norad.count, name.count]
                + [category, country, `operator`, orbit, perigeeKm, apogeeKm, dossier, sizeKnown, massEstimated,
                   purpose, sector, program, maker, bus, launchDate, launchSite, status, cospar].map(\.count)
                + [epochJD, bstar, inclination, raan, eccentricity, argPerigee, meanAnomaly, meanMotion,
                   sizeM, massKg].map(\.count)
        }
    }

    /// Raise this with `schema` in build-app-data.js when the layout changes, so
    /// that catalogs downloaded by an older version are not read.
    static let currentSchema = 1

    let schema: Int
    let orbitsAsOf, dossiersReviewed, gcatAsOf: String
    /// Marks the build whose sizes these are. A download keeps the mark of the app that made
    /// it; versions before build 5 left none.
    let sizesFrom: String?
    let dossierKeys: [String]
    let count: Int
    let categories: [Catalog.Category]
    let countries: [Catalog.Country]
    let operators: [Catalog.Operator]
    let strings: [String]
    let satellites: Columns
    let instruments: [String: Catalog.Instruments]
    let notes: [String: Catalog.Note]

    var sizes: [Int: (meters: Double, isKnown: Bool)] {
        let c = satellites
        return Dictionary(zip(c.norad, zip(c.sizeM, c.sizeKnown).map { (meters: $0, isKnown: $1 == 1) }),
                          uniquingKeysWith: { first, _ in first })
    }

    /// Each satellite's position in `dossiers`, or nil for one with no mission of its own.
    func missions(in dossiers: [Dossier]) -> [Int: Int?] {
        let positions = dossierKeys.map { key in dossiers.firstIndex { $0.key == key } }
        return Dictionary(zip(satellites.norad, satellites.dossier.map { $0 < 0 ? nil : positions[$0] }),
                          uniquingKeysWith: { first, _ in first })
    }
}
