import Foundation
import JavaScriptCore
import Observation

/// The catalog made by the last Update data, kept apart from the one in the app.
struct DownloadedCatalog: Sendable {
    let file: URL

    static let standard = DownloadedCatalog(
        file: URL.applicationSupportDirectory.appending(path: "Data/catalog.json"))

    private struct Stamp: Decodable { let orbitsAsOf: String }

    /// Nil if there is none, or an app update has since brought newer orbits.
    func read(ifNewerThan bundled: String) -> Data? {
        guard let data = try? Data(contentsOf: file),
              let stamp = try? JSONDecoder().decode(Stamp.self, from: data),
              stamp.orbitsAsOf > bundled else { return nil }
        return data
    }

    func write(_ data: Data) throws {
        var folder = file.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // It can be downloaded again, so it should not take up space in backups.
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? folder.setResourceValues(values)
        try data.write(to: file, options: .atomic)
    }
}

enum UpdateError: LocalizedError, Equatable {
    case offline
    /// CelesTrak sends each network one copy per release of its data.
    case alreadySent
    case busy
    case unexpected(String)

    var errorDescription: String? {
        switch self {
        case .offline:
            "The download did not go through. Check your internet connection and try again."
        case .alreadySent:
            "CelesTrak gives each internet connection one copy every 2 hours, and yours has had it. Try again later, or switch between Wi-Fi and cellular."
        case .busy:
            "CelesTrak is not answering right now. Try again in 15 minutes."
        case .unexpected(let detail):
            "The new data could not be read, so nothing was changed. (\(detail))"
        }
    }
}

/// Runs update.js, which holds the website's rules for turning downloads into a catalog.
private actor UpdateScript {
    struct Output: Sendable {
        let catalog: Data
        let added, removed: Int
    }

    private let functions: JSValue

    init() throws {
        guard let source = String(data: try Catalog.resource("update", "js"), encoding: .utf8),
              let context = JSContext() else { throw UpdateError.unexpected("script") }
        context.evaluateScript(source)
        guard let functions = context.objectForKeyedSubscript("OverheadUpdate"), functions.isObject else {
            throw UpdateError.unexpected("script")
        }
        self.functions = functions
    }

    /// Returns the satellites that have to be asked for one by one.
    func begin(orbits: String) throws -> [Int] {
        let text = { (name: String) in String(decoding: try Catalog.resource(name), as: UTF8.self) }
        let wanted = try call("begin", [text("catalog"), text("update-tables"), orbits])
        return wanted.toArray()?.compactMap { ($0 as? NSNumber)?.intValue } ?? []
    }

    func finish(single: [Int: String?], records: String?, objects: String?, payloads: String?, now: Date) throws -> Output {
        let result = try call("finish", [[
            "single": Dictionary(uniqueKeysWithValues: single.map { (String($0), $1 as Any? ?? NSNull()) }),
            "satcat": records as Any? ?? NSNull(),
            "gcatObjects": objects as Any? ?? NSNull(),
            "gcatPayloads": payloads as Any? ?? NSNull(),
            "now": now.formatted(.iso8601),
        ] as [String: Any]])
        guard let catalog = result.forProperty("catalog")?.toString() else { throw UpdateError.unexpected("result") }
        return Output(catalog: Data(catalog.utf8),
                      added: Int(result.forProperty("added").toInt32()),
                      removed: Int(result.forProperty("removed").toInt32()))
    }

    private func call(_ name: String, _ arguments: [Any]) throws -> JSValue {
        functions.context.exception = nil
        let result = functions.invokeMethod(name, withArguments: arguments)
        if let exception = functions.context.exception {
            throw UpdateError.unexpected(exception.toString() ?? name)
        }
        guard let result else { throw UpdateError.unexpected(name) }
        return result
    }
}

/// Downloads the files and turns them into a catalog. Knows nothing about the screen.
struct UpdateJob: Sendable {
    typealias Fetch = @Sendable (URLRequest) async throws -> (data: Data, status: Int)

    enum Step: String, Sendable {
        case download = "Downloading new data"
        case rebuild = "Rebuilding the catalog"
    }

    struct Result: Sendable {
        let catalog: Catalog
        let added, removed: Int
        /// False if the orbits came but some of the details about satellites did not.
        let isComplete: Bool
    }

    /// What ios/tools/pack-data.js makes every 2 hours: all the files below in one, compressed.
    /// One visitor for CelesTrak instead of one per phone.
    static let pack = URL(string: "https://github.com/goldsteinmarcmd/overhead/releases/download/app-data/satellites-v1.bin")!
    private struct Pack: Decodable {
        let made, orbits: String
        let single: [String: String?]
        let satcat, gcatObjects, gcatPayloads: String?
    }
    /// An older pack means that nobody is making new ones.
    static let packLifetime: TimeInterval = 24 * 3600

    static let orbits = URL(string: "https://celestrak.org/NORAD/elements/gp.php?GROUP=active&FORMAT=csv")!
    static let records = URL(string: "https://celestrak.org/satcat/records.php?GROUP=active&FORMAT=csv")!
    static let objects = URL(string: "https://planet4589.org/space/gcat/tsv/cat/satcat100k.tsv")!
    static let payloads = URL(string: "https://planet4589.org/space/gcat/tsv/cat/psatcat100k.tsv")!
    static func orbit(of norad: Int) -> URL {
        URL(string: "https://celestrak.org/NORAD/elements/gp.php?CATNR=\(norad)&FORMAT=csv")!
    }

    /// CelesTrak puts out new orbits this often and asks for one download per release.
    static let releaseInterval: TimeInterval = 2 * 3600

    var fetch: Fetch = Self.download
    var downloaded = DownloadedCatalog.standard
    /// The last orbits downloaded. If an update stops half way, the next try starts from here.
    var orbitsCache = URL.cachesDirectory.appending(path: "orbits.csv")
    /// Nobody asked for this one, so it respects Low Data Mode.
    var isAutomatic = false

    /// Everything an update needs, as the sources sent it. Only the orbits are essential.
    private struct Files {
        var orbits: String
        var single: [Int: String?]
        var records, objects, payloads: String?
        var isComplete: Bool { records != nil && objects != nil && payloads != nil }
    }

    func run(now: Date = .now, onStep: @Sendable (Step) async -> Void) async throws -> Result {
        await onStep(.download)
        let script = try UpdateScript()
        let files: Files
        if let packed = await packedFiles(for: script, now: now) {
            files = packed
        } else {
            try Task.checkCancellation()
            files = try await sourceFiles(for: script, now: now)
        }
        try Task.checkCancellation()

        await onStep(.rebuild)
        let output = try await script.finish(
            single: files.single, records: files.records, objects: files.objects, payloads: files.payloads, now: now)
        let catalog = try await Task.detached(priority: .userInitiated) { try Catalog(json: output.catalog) }.value
        try Task.checkCancellation()
        try downloaded.write(output.catalog)
        return Result(catalog: catalog, added: output.added, removed: output.removed, isComplete: files.isComplete)
    }

    /// Nil if the pack is missing, damaged or old. Then the sources are asked directly.
    private func packedFiles(for script: UpdateScript, now: Date) async -> Files? {
        guard let reply = try? await fetch(request(Self.pack)), reply.status == 200,
              let json = try? (reply.data as NSData).decompressed(using: .zlib) as Data,
              let pack = try? JSONDecoder().decode(Pack.self, from: json),
              let made = try? Date(pack.made, strategy: .iso8601), now.timeIntervalSince(made) < Self.packLifetime,
              let wanted = try? await script.begin(orbits: pack.orbits) else { return nil }
        let single = Dictionary(uniqueKeysWithValues: wanted.map { ($0, pack.single[String($0)] ?? nil) })
        return Files(orbits: pack.orbits, single: single,
                     records: pack.satcat, objects: pack.gcatObjects, payloads: pack.gcatPayloads)
    }

    private func sourceFiles(for script: UpdateScript, now: Date) async throws -> Files {
        let orbits = try await orbitsText(now: now)
        let wanted = try await script.begin(orbits: orbits)
        async let records = optional(Self.records)
        async let objects = optional(Self.objects)
        async let payloads = optional(Self.payloads)
        var single: [Int: String?] = [:]
        for norad in wanted {
            single[norad] = .some(await optional(Self.orbit(of: norad)))
        }
        return await Files(orbits: orbits, single: single, records: records, objects: objects, payloads: payloads)
    }

    private func orbitsText(now: Date) async throws -> String {
        if let saved = try? FileManager.default.attributesOfItem(atPath: orbitsCache.path)[.modificationDate] as? Date,
           (0..<Self.releaseInterval).contains(now.timeIntervalSince(saved)),
           let text = try? String(contentsOf: orbitsCache, encoding: .utf8) {
            return text
        }
        let reply: (data: Data, status: Int)
        do {
            reply = try await fetch(request(Self.orbits))
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            try Task.checkCancellation()
            throw UpdateError.offline
        }
        let text = String(decoding: reply.data, as: UTF8.self)
        switch reply.status {
        case 200 where text.hasPrefix("OBJECT_NAME,"):
            try? reply.data.write(to: orbitsCache, options: .atomic)
            return text
        case 200:
            throw UpdateError.unexpected("CelesTrak sent something else")
        case 403 where text.contains("has not updated"):
            throw UpdateError.alreadySent
        case 500...599:
            throw UpdateError.busy
        default:
            throw UpdateError.unexpected("CelesTrak answered \(reply.status)")
        }
    }

    /// Nil when it cannot be had: the update goes on without it.
    private func optional(_ url: URL) async -> String? {
        guard let reply = try? await fetch(request(url)), reply.status == 200 else { return nil }
        return String(data: reply.data, encoding: .utf8) ?? String(data: reply.data, encoding: .isoLatin1)
    }

    private func request(_ url: URL) -> URLRequest {
        var r = URLRequest(url: url)
        r.allowsConstrainedNetworkAccess = !isAutomatic
        return r
    }

    private static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 30
        c.timeoutIntervalForResource = 180
        return URLSession(configuration: c)
    }()

    private static let download: Fetch = { request in
        let (data, response) = try await session.data(for: request)
        return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
    }
}

/// Updates the data when the app opens and when someone taps Update data: one update
/// at a time, and only the ones that were asked for say how they ended.
@MainActor
@Observable
final class DataUpdater {
    struct Outcome: Equatable {
        let title, message: String
    }

    /// Nil when nothing is running.
    private(set) var step: UpdateJob.Step?
    private(set) var outcome: Outcome?
    /// Separate from `outcome` so the words stay put while the alert fades.
    var showsOutcome = false

    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private let job: UpdateJob
    @ObservationIgnored private let defaults: UserDefaults
    private static let lastKey = "lastUpdate", pauseKey = "updatePausedUntil", triedKey = "lastAutomaticUpdate"
    /// The tests run inside the app and turn this off (see project.yml), so as not to use up CelesTrak's patience.
    private static let automaticKey = "automaticUpdates"

    init(job: UpdateJob = UpdateJob(), defaults: UserDefaults = .standard) {
        self.job = job
        self.defaults = defaults
    }

    func start(_ model: AppModel) {
        guard task == nil else { return }
        task = Task {
            let result = await run(model)
            step = nil
            if let result {
                outcome = result
                showsOutcome = true
            }
            task = nil
        }
    }

    /// Gets the newest data quietly, at launch and on every return to the app.
    func appOpened(_ model: AppModel) {
        let isOff = defaults.object(forKey: Self.automaticKey) != nil && !defaults.bool(forKey: Self.automaticKey)
        guard !isOff, task == nil, model.catalog != nil else { return }
        task = Task {
            await runAutomatically(model)
            step = nil
            task = nil
        }
    }

    /// At most once per CelesTrak release, whatever the answer was: a phone that is refused
    /// would otherwise ask again on every opening, and CelesTrak blocks addresses that do.
    func runAutomatically(_ model: AppModel, now: Date = .now) async {
        if let tried = defaults.object(forKey: Self.triedKey) as? Date, Self.isRecent(tried, now) { return }
        if let last = defaults.object(forKey: Self.lastKey) as? Date, Self.isRecent(last, now) { return }
        if let pause = defaults.object(forKey: Self.pauseKey) as? Date, now < pause { return }
        do {
            try await update(model, now: now, automatic: true)
        } catch is CancellationError {
            return
        } catch UpdateError.offline {
            return // Nobody was reached, so the next opening may try again.
        } catch {}
        defaults.set(now, forKey: Self.triedKey)
    }

    func cancel() { task?.cancel() }

    /// Nil if it was cancelled: there is nothing to tell someone who stopped it.
    func run(_ model: AppModel, now: Date = .now) async -> Outcome? {
        if let last = defaults.object(forKey: Self.lastKey) as? Date, Self.isRecent(last, now) {
            return Outcome(title: "You're up to date",
                           message: "Last updated \(last.formatted(.relative(presentation: .named))). New orbits come out every 2 hours.")
        }
        if let pause = defaults.object(forKey: Self.pauseKey) as? Date, now < pause {
            return Outcome(title: "Not updated", message: UpdateError.busy.localizedDescription)
        }
        do {
            let result = try await update(model, now: now, automatic: false)
            return Outcome(title: "Data updated", message: Self.summary(result))
        } catch is CancellationError {
            return nil
        } catch {
            return Outcome(title: "Not updated", message: error.localizedDescription)
        }
    }

    @discardableResult
    private func update(_ model: AppModel, now: Date, automatic: Bool) async throws -> UpdateJob.Result {
        var job = job
        job.isAutomatic = automatic
        do {
            let result = try await job.run(now: now) { step in await MainActor.run { self.step = step } }
            // Trying again straight away is worth it only while something is missing.
            if result.isComplete { defaults.set(now, forKey: Self.lastKey) }
            await model.install(result.catalog)
            return result
        } catch UpdateError.busy {
            defaults.set(now + 15 * 60, forKey: Self.pauseKey)
            throw UpdateError.busy
        }
    }

    /// Whether CelesTrak has probably had nothing new since `date`.
    private static func isRecent(_ date: Date, _ now: Date) -> Bool {
        (0..<UpdateJob.releaseInterval).contains(now.timeIntervalSince(date))
    }

    private static func summary(_ r: UpdateJob.Result) -> String {
        var parts = ["Orbits are from \(r.catalog.orbitsAsOf.formatted(date: .abbreviated, time: .shortened))."]
        if r.added > 0 { parts.append("\(satelliteCount(r.added)) added since this version of the app.") }
        if r.removed > 0 { parts.append("\(satelliteCount(r.removed)) removed, no longer active or in orbit.") }
        if !r.isComplete {
            parts.append("Some details did not download, so new satellites may lack an owner or purpose. Update again to fill them in.")
        }
        return parts.joined(separator: " ")
    }
}
