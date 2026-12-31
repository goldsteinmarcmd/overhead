import XCTest
@testable import Overhead

final class DataUpdateTests: XCTestCase {
    private static let bundled = Result { try Catalog.load(downloaded: nil) }

    private var folder: URL!
    private var bundled: Catalog!
    private var now: Date!

    override func setUpWithError() throws {
        folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        bundled = try Self.bundled.get()
        // CelesTrak dates some orbits a few hours ahead, so go well past those.
        now = bundled.orbitsAsOf + 5 * 86400
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: folder) }

    /// Answers from memory and counts what was asked for.
    private actor Server {
        var replies: [URL: (Data, Int)] = [:]
        var asked: [URL] = []
        init(_ replies: [URL: (String, Int)], pack: Data? = nil) {
            self.replies = replies.mapValues { (Data($0.0.utf8), $0.1) }
            if let pack { self.replies[UpdateJob.pack] = (pack, 200) }
        }
        func answer(_ url: URL) throws -> (data: Data, status: Int) {
            asked.append(url)
            guard let reply = replies[url] else { throw URLError(.notConnectedToInternet) }
            return (reply.0, reply.1)
        }
        func count(_ url: URL) -> Int { asked.filter { $0 == url }.count }
    }

    private func job(_ server: Server) -> UpdateJob {
        UpdateJob(fetch: { try await server.answer($0.url!) },
                  downloaded: DownloadedCatalog(file: folder.appending(path: "Data/catalog.json")),
                  orbitsCache: folder.appending(path: "orbits.csv"))
    }

    /// The real list, four days later: one satellite launched, one gone.
    private func orbits() throws -> String {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "raw-gp-active", withExtension: "csv"))
        var lines = try String(contentsOf: url, encoding: .utf8).split(whereSeparator: \.isNewline).map(String.init)
        let gone = try XCTUnwrap(lines.lastIndex { $0.hasPrefix("STARLINK") })
        lines.remove(at: gone)
        let epoch = (bundled.orbitsAsOf + 4 * 86400).formatted(.iso8601).dropLast()
        lines.append("NEWBIRD 1,2026-900A,\(epoch).500000,15.2,.0005,97.5,10.0,20.0,30.0,0,U,150001,999,12,.1E-3,.1E-5,0")
        return lines.joined(separator: "\r\n")
    }

    private let gcatObjects = """
    #JCAT\tLaunch_Tag\tPiece\tLDate\tOwner\tState\tManufacturer\tBus\tMass\tMassFlag\tLength\tDiameter\tSpan\tSpanFlag
    # Updated 2026 Dec 24
    S150001   \t2026-900\t2026-900A\t2026 Dec 24\tESA\tI-ESA\tESA\tTestbus\t 120 \t\t1.5\t1\t4\t
    """
    private let gcatPayloads = """
    #JCAT\tProgram\tClass\tCategory\tDiscipline\tComment
    # Updated 2026 Dec 24
    S150001   \tNewbird\tC\tEOSCI\tGEOD\tMeasures ice
    """
    private let records = """
    OBJECT_NAME,OBJECT_ID,NORAD_CAT_ID,OBJECT_TYPE,OPS_STATUS_CODE,OWNER,LAUNCH_DATE,LAUNCH_SITE,DECAY_DATE
    NEWBIRD 1,2026-900A,150001,PAY,+,ESA,2026-12-24,FRGUI,
    ISS (ZARYA),1998-067A,25544,PAY,P,ISS,1998-11-20,TYMSC,
    """

    func testUpdateAddsNewSatellitesAndKeepsWhatIsKnown() async throws {
        let server = Server([UpdateJob.orbits: (try orbits(), 200), UpdateJob.records: (records, 200),
                             UpdateJob.objects: (gcatObjects, 200), UpdateJob.payloads: (gcatPayloads, 200),
                             UpdateJob.orbit(of: 5): ("No GP data found", 404)])
        let job = job(server)
        let result = try await job.run(now: now) { _ in }
        let c = result.catalog
        XCTAssertTrue(result.isComplete)
        XCTAssertEqual(result.added, 1)
        XCTAssertEqual(result.removed, 1)
        XCTAssertEqual(c.satellites.count, bundled.satellites.count)
        XCTAssertEqual(c.orbitsAsOf, bundled.orbitsAsOf + 4 * 86400)

        let new = try XCTUnwrap(c.satellites.first { $0.norad == 150001 })
        XCTAssertEqual(new.name, "NEWBIRD 1")
        XCTAssertEqual(new.purpose, "Earth science — geodesy. Measures ice.")
        XCTAssertEqual(c.owner(new), "ESA")
        XCTAssertEqual(c.category(new).id, "earth")
        XCTAssertEqual(new.launchSite, "Kourou, French Guiana")
        XCTAssertEqual(new.sizeM, 4)
        XCTAssertNotNil(c.orbits[new.id].state(minutesSinceEpoch: 60))

        let iss = try XCTUnwrap(c.satellites.first { $0.norad == 25544 })
        XCTAssertEqual(c.dossier(iss)?.shortName, "ISS")
        XCTAssertEqual(iss.status, "Partially operational")
        let before = try XCTUnwrap(bundled.satellites.first { $0.norad == 25544 })
        XCTAssertEqual(iss.launchDate, before.launchDate)
        XCTAssertEqual(c.instruments.count, bundled.instruments.count)
        XCTAssertEqual(c.categories.map(\.count).reduce(0, +), c.satellites.count)
        XCTAssertEqual(c.operators.map(\.count).reduce(0, +), c.satellites.count)

        // The next launch of the app opens the new one.
        XCTAssertEqual(try Catalog.load(downloaded: job.downloaded).orbitsAsOf, c.orbitsAsOf)
    }

    /// As ios/tools/pack-data.js writes it.
    private func pack(made: Date) throws -> Data {
        let json = try JSONSerialization.data(withJSONObject: [
            "made": made.formatted(.iso8601), "orbits": try orbits(), "single": ["5": NSNull()],
            "satcat": records, "gcatObjects": gcatObjects, "gcatPayloads": gcatPayloads,
        ] as [String: Any])
        return try (json as NSData).compressed(using: .zlib) as Data
    }

    /// The usual way: one download from GitHub, and CelesTrak is left alone.
    func testUpdateFromPack() async throws {
        let server = Server([:], pack: try pack(made: now - 3600))
        let result = try await job(server).run(now: now) { _ in }
        XCTAssertTrue(result.isComplete)
        let new = try XCTUnwrap(result.catalog.index(norad: 150001).map { result.catalog.satellites[$0] })
        XCTAssertEqual(new.purpose, "Earth science — geodesy. Measures ice.")
        XCTAssertNotNil(result.catalog.index(norad: 5), "Vanguard 1 keeps its last orbit")
        let asked = await server.asked
        XCTAssertEqual(asked, [UpdateJob.pack])
    }

    /// If the pack stops being made, the app has to get by without it.
    func testUpdateWithoutUsablePack() async throws {
        let old = try pack(made: now - 2 * 86400)
        for bad in [old, Data("<html>Not found</html>".utf8), old.prefix(1000)] {
            try? FileManager.default.removeItem(at: folder.appending(path: "orbits.csv"))
            let server = Server(try everything(), pack: bad)
            let result = try await job(server).run(now: now) { _ in }
            XCTAssertNotNil(result.catalog.index(norad: 150001))
            let count = await server.count(UpdateJob.orbits)
            XCTAssertEqual(count, 1)
        }
    }

    /// GCAT and SATCAT are a bonus: orbits must arrive without them.
    func testUpdateWorksWithOrbitsAlone() async throws {
        let result = try await job(Server([UpdateJob.orbits: (try orbits(), 200)])).run(now: now) { _ in }
        let new = try XCTUnwrap(result.catalog.satellites.first { $0.norad == 150001 })
        XCTAssertFalse(result.isComplete)
        XCTAssertNil(new.purpose)
        XCTAssertEqual(result.catalog.owner(new), "Undisclosed")
        // Vanguard 1 is asked for on its own. Without an answer, its last orbit stays.
        XCTAssertTrue(result.catalog.satellites.contains { $0.norad == 5 })
        let explained = { (c: Catalog) in c.satellites.filter { $0.purpose != nil }.count }
        XCTAssertGreaterThanOrEqual(explained(result.catalog), explained(bundled) - 1)
    }

    func testFailuresChangeNothing() async throws {
        let cut = String(try orbits().prefix(200_000))
        let blocked = "GP data has not updated since your last successful download of GROUP=active"
        let cases: [([URL: (String, Int)], UpdateError?)] = [
            ([:], .offline),
            ([UpdateJob.orbits: (blocked, 403)], .alreadySent),
            ([UpdateJob.orbits: ("Down", 503)], .busy),
            ([UpdateJob.orbits: ("<html>Sign in to Wi-Fi</html>", 200)], nil),
            ([UpdateJob.orbits: (cut, 200)], nil),
        ]
        for (replies, expected) in cases {
            try? FileManager.default.removeItem(at: folder.appending(path: "orbits.csv"))
            let job = job(Server(replies))
            do {
                _ = try await job.run(now: now) { _ in }
                XCTFail("should have failed: \(String(describing: expected))")
            } catch {
                if let expected { XCTAssertEqual(error as? UpdateError, expected) }
                XCTAssertTrue(error is UpdateError, "\(error)")
            }
            XCTAssertFalse(FileManager.default.fileExists(atPath: job.downloaded.file.path))
        }
    }

    /// CelesTrak refuses a second copy, so a retry has to use the first one.
    func testRetryDoesNotDownloadOrbitsAgain() async throws {
        let server = Server([UpdateJob.orbits: (try orbits(), 200)])
        let job = job(server)
        _ = try await job.run(now: .now) { _ in }
        _ = try await job.run(now: .now) { _ in }
        let count = await server.count(UpdateJob.orbits)
        XCTAssertEqual(count, 1)
    }

    /// A damaged or outdated download must never keep the app from opening.
    func testBadDownloadFallsBackToTheAppsData() throws {
        let store = DownloadedCatalog(file: folder.appending(path: "Data/catalog.json"))
        for text in ["", "{", #"{"orbitsAsOf":"2099-01-01T00:00:00Z"}"#, #"{"orbitsAsOf":"2001-01-01T00:00:00Z"}"#] {
            try store.write(Data(text.utf8))
            XCTAssertEqual(try Catalog.load(downloaded: store).satellites.count, bundled.satellites.count)
        }
    }

    /// Someone who updates data and then gets an app version with new missions sees those too.
    func testAppUpdateBringsItsResearchToAnOlderDownload() throws {
        var old = try XCTUnwrap(JSONSerialization.jsonObject(with: Catalog.resource("catalog")) as? [String: Any])
        var satellites = try XCTUnwrap(old["satellites"] as? [String: Any])
        satellites["dossier"] = Array(repeating: -1, count: bundled.satellites.count)
        old["satellites"] = satellites
        old["dossierKeys"] = [String]()
        old["instruments"] = [String: Any]()
        old["notes"] = [String: Any]()
        old["orbitsAsOf"] = now.formatted(.iso8601)
        // As build 4 saved it: STARS-X 1 km long, a grey disc a fifth as wide as the screen.
        let stars = try XCTUnwrap((satellites["norad"] as? [Int])?.firstIndex(of: 69502))
        var sizes = try XCTUnwrap(satellites["sizeM"] as? [Double])
        var known = try XCTUnwrap(satellites["sizeKnown"] as? [Int])
        sizes[stars] = 1000
        known[stars] = 1
        satellites["sizeM"] = sizes
        satellites["sizeKnown"] = known
        old["satellites"] = satellites
        let mark = old.removeValue(forKey: "sizesFrom")
        XCTAssertNotNil(mark)
        let store = DownloadedCatalog(file: folder.appending(path: "Data/catalog.json"))
        try store.write(JSONSerialization.data(withJSONObject: old))

        let c = try Catalog.load(downloaded: store)
        XCTAssertEqual(c.orbitsAsOf.formatted(.iso8601), now.formatted(.iso8601))
        XCTAssertEqual(c.dossierCount, bundled.dossierCount)
        XCTAssertEqual(c.instruments.count, bundled.instruments.count)
        XCTAssertEqual(c.notes.count, bundled.notes.count)
        XCTAssertFalse(c.satellites[stars].sizeKnown)
        XCTAssertEqual(c.satellites.map(\.sizeM), bundled.satellites.map(\.sizeM))

        // What this version downloaded itself is newer than what it shipped with.
        old["sizesFrom"] = mark
        try store.write(JSONSerialization.data(withJSONObject: old))
        XCTAssertEqual(try Catalog.load(downloaded: store).satellites[stars].sizeM, 1000)
    }

    /// An app and updater of their own, with nothing remembered from other tests.
    @MainActor
    private func app(_ server: Server) async throws -> (AppModel, DataUpdater) {
        let suite = "update-tests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        let job = job(server)
        let model = AppModel(defaults: defaults, downloaded: job.downloaded)
        await model.load()
        return (model, DataUpdater(job: job, defaults: defaults))
    }

    private func everything() throws -> [URL: (String, Int)] {
        [UpdateJob.orbits: (try orbits(), 200), UpdateJob.records: (records, 200),
         UpdateJob.objects: (gcatObjects, 200), UpdateJob.payloads: (gcatPayloads, 200)]
    }

    @MainActor
    func testButtonInstallsTheDataAndThenWaits() async throws {
        let server = Server(try everything())
        let (model, updater) = try await app(server)
        let first = await updater.run(model, now: now)
        XCTAssertEqual(first?.title, "Data updated")
        XCTAssertNotNil(model.catalog?.index(norad: 150001))
        XCTAssertEqual(model.visibleCount, model.catalog?.satellites.count)
        XCTAssertEqual(model.snapshot?.positions.count, model.catalog?.satellites.count)

        let asked = await server.asked.count
        let second = await updater.run(model, now: now + 3600)
        XCTAssertEqual(second?.title, "You're up to date")
        let askedAfter = await server.asked.count
        XCTAssertEqual(asked, askedAfter)
    }

    /// An update at launch must not take away what someone has just opened.
    @MainActor
    func testUpdateKeepsWhatIsOnScreen() async throws {
        let (model, updater) = try await app(Server(try everything()))
        let old = try XCTUnwrap(model.catalog)
        // Listed after the satellite that disappears, so its position changes.
        let open = try XCTUnwrap(old.satellites.last { old.operators[$0.owner].count > 20 })
        let owner = old.owner(open)
        model.showOnly(.owner(open.owner))
        model.select(open.id)
        let shown = model.visibleCount

        await updater.runAutomatically(model, now: now)
        let new = try XCTUnwrap(model.catalog)
        XCTAssertNotEqual(new.id, old.id)
        let selected = try new.satellites[XCTUnwrap(model.selection)]
        XCTAssertEqual(selected.norad, open.norad)
        XCTAssertNotEqual(selected.id, open.id)
        XCTAssertEqual(model.visibleCount, shown)
        XCTAssertTrue(zip(new.satellites, model.visible).allSatisfy { $1 == (new.owner($0) == owner) })
        XCTAssertNil(updater.outcome, "nobody asked, so nothing should pop up")
    }

    @MainActor
    func testAutomaticUpdateAsksOncePerRelease() async throws {
        let blocked = "GP data has not updated since your last successful download of GROUP=active"
        for (replies, isRetried) in [(try everything(), false), ([UpdateJob.orbits: (blocked, 403)], false),
                                     ([UpdateJob.orbits: ("Down", 503)], false), ([:], true)] {
            try? FileManager.default.removeItem(at: folder.appending(path: "orbits.csv"))
            try? FileManager.default.removeItem(at: folder.appending(path: "Data"))
            let server = Server(replies)
            let (model, updater) = try await app(server)
            await updater.runAutomatically(model, now: now)
            await updater.runAutomatically(model, now: now + 3600)
            let soon = await server.count(UpdateJob.orbits)
            XCTAssertEqual(soon, isRetried ? 2 : 1, "\(replies.values.map(\.1))")
            try? FileManager.default.removeItem(at: folder.appending(path: "orbits.csv"))
            await updater.runAutomatically(model, now: now + 3 * 3600)
            let later = await server.count(UpdateJob.orbits)
            XCTAssertEqual(later, soon + 1)
        }
    }
}
