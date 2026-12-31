import Foundation
import Observation

/// Which satellites are switched off, by group. Empty sets mean everything shows.
struct SatelliteFilter: Equatable {
    var hiddenCategories: Set<Int> = []
    var hiddenCountries: Set<Int> = []
    var hiddenOwners: Set<Int> = []

    var isActive: Bool { self != SatelliteFilter() }

    func shows(_ s: Satellite) -> Bool {
        !hiddenCategories.contains(s.category) && !hiddenCountries.contains(s.country)
            && !hiddenOwners.contains(s.owner)
    }

    /// The same choices in a newer catalog. Types and countries never change place; owners do.
    func moved(from old: Catalog, to new: Catalog) -> SatelliteFilter {
        guard !hiddenOwners.isEmpty else { return self }
        let hidden = Set(hiddenOwners.map { old.operators[$0].name })
        let known = Set(old.operators.map(\.name))
        // Someone who hid nearly everyone wants to see only a few, so new owners stay hidden too.
        let hidesNew = hiddenOwners.count > old.operators.count / 2
        var next = self
        next.hiddenOwners = Set(new.operators.indices.filter {
            let name = new.operators[$0].name
            return hidden.contains(name) || (hidesNew && !known.contains(name))
        })
        return next
    }
}

/// Somewhere for the globe's camera to go. A new id means a new trip.
struct Flight: Equatable {
    let id = UUID()
    /// Nil keeps the camera over the same ground and only changes its distance.
    let target: GeoPoint?
    /// From Earth's centre, in Earth radii.
    let distance: Double
    /// True goes right up to the selected satellite and false comes back; the rest is then ignored.
    var closeUp: Bool?
}

@MainActor
@Observable
final class AppModel {
    enum Phase {
        case loading
        case ready(Catalog)
        case failed(String)
    }

    enum Tab: Hashable { case globe, browse, overhead, about }

    private(set) var phase: Phase = .loading
    var tab: Tab = .globe
    /// Satellite open in the sheet over the globe.
    var selection: Int?
    var filter = SatelliteFilter() {
        didSet { if filter != oldValue { applyFilter() } }
    }
    private(set) var visible: [Bool] = []
    private(set) var visibleCount = 0
    /// Goes up whenever `visible` changes, so the globe knows to refresh its colours.
    private(set) var filterVersion = 0

    private(set) var snapshot: OrbitSnapshot?
    private(set) var place: Place?
    /// Everything above the horizon at `place`, highest first.
    private(set) var overhead: [OverheadRow] = []
    private(set) var flight: Flight?

    /// Off, satellites are always drawn at their actual size, which is too small to see except close by.
    var isEnlarged = true
    nonisolated static let enlargement = 2500.0
    var magnification: Double { isEnlarged ? Self.enlargement : 1 }
    /// The globe sets these two: what is drawn now, which shrinks to 1 as the camera goes up to
    /// a satellite, and whether it is close to one.
    var drawnMagnification = AppModel.enlargement
    var isCloseUp = false

    @ObservationIgnored private var clock: Task<Void, Never>?
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let downloaded: DownloadedCatalog
    private static let placeKey = "place"

    init(defaults: UserDefaults = .standard, downloaded: DownloadedCatalog = .standard) {
        self.defaults = defaults
        self.downloaded = downloaded
        if let saved = defaults.data(forKey: Self.placeKey) {
            place = try? JSONDecoder().decode(Place.self, from: saved)
        }
    }

    var catalog: Catalog? {
        if case .ready(let catalog) = phase { catalog } else { nil }
    }

    func load() async {
        guard case .loading = phase else { return }
        do {
            let downloaded = downloaded
            await install(try await Task.detached(priority: .userInitiated) {
                try Catalog.load(downloaded: downloaded)
            }.value)
        } catch {
            phase = .failed(error.localizedDescription)
        }
    }

    /// Swaps in a catalog without disturbing what is on screen. Satellites are known by
    /// their position in it, so everything that points at one moves to its new position.
    func install(_ catalog: Catalog) async {
        let first = await Self.positions(catalog)
        // From here on there is no waiting, so the screen never sees half of the change.
        let old = self.catalog
        let selected = selection.flatMap { old?.satellites[$0].norad }.flatMap(catalog.index)
        let choices = old.map { filter.moved(from: $0, to: catalog) } ?? filter
        phase = .ready(catalog)
        snapshot = first
        selection = selected
        filter = choices
        applyFilter()
    }

    // MARK: - Clock

    /// Recomputes every orbit once a second while the app is in front.
    func setRunning(_ running: Bool) {
        clock?.cancel()
        clock = nil
        guard running else { return }
        clock = Task { [weak self] in
            while !Task.isCancelled {
                if let self, let catalog = self.catalog { await self.tick(catalog) }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private func tick(_ catalog: Catalog) async {
        let next = await Self.positions(catalog)
        // An update may have replaced the catalog in the meantime.
        guard self.catalog?.id == catalog.id else { return }
        snapshot = next
        refreshOverhead()
    }

    private static func positions(_ catalog: Catalog) async -> OrbitSnapshot {
        let orbits = catalog.orbits
        return await Task.detached(priority: .userInitiated) { OrbitSnapshot.compute(orbits, at: .now) }.value
    }

    // MARK: - Choices

    func select(_ id: Int?) { selection = id }

    /// Opens a satellite on the globe from anywhere in the app.
    func showOnGlobe(_ id: Int) {
        if !visible[id] { filter = SatelliteFilter() }
        selection = id
        tab = .globe
        guard let r = snapshot?.position(id) else { return }
        let radii = (r.x * r.x + r.y * r.y + r.z * r.z).squareRoot() / 6371
        flight = Flight(target: EarthFrame.ground(below: r).point, distance: max(4, radii * 1.9))
    }

    /// Goes right up to the selected satellite, where it can be seen at its actual size, or comes back.
    func zoom(in closer: Bool) { flight = Flight(target: nil, distance: 4, closeUp: closer) }

    /// Hides everything on the globe except one group.
    func showOnly(_ group: SatelliteGroup) {
        guard let catalog else { return }
        var next = SatelliteFilter()
        switch group {
        case .category(let i): next.hiddenCategories = Set(catalog.categories.indices).subtracting([i])
        case .country(let i): next.hiddenCountries = Set(catalog.countries.indices).subtracting([i])
        case .owner(let i): next.hiddenOwners = Set(catalog.operators.indices).subtracting([i])
        case .mission: return
        }
        filter = next
        selection = nil
        tab = .globe
        flight = Flight(target: nil, distance: catalog.framingDistance(for: group))
    }

    func setPlace(_ new: Place?) {
        place = new
        defaults.set(new.flatMap { try? JSONEncoder().encode($0) }, forKey: Self.placeKey)
        refreshOverhead()
    }

    func showPlaceOnGlobe() {
        guard let place else { return }
        selection = nil
        tab = .globe
        flight = Flight(target: place.point, distance: 3)
    }

    private func applyFilter() {
        guard let catalog else { return }
        visible = catalog.satellites.map(filter.shows)
        visibleCount = visible.count(where: { $0 })
        filterVersion += 1
        if let selection, !visible[selection] { self.selection = nil }
        refreshOverhead()
    }

    private func refreshOverhead() {
        guard let place, let snapshot else { overhead = []; return }
        let visible = visible
        overhead = snapshot.overhead(from: place.point) { visible[$0] }
    }
}

private extension Catalog {
    /// Far enough back to see most of a group's orbits: GPS circles at four Earth radii.
    func framingDistance(for group: SatelliteGroup) -> Double {
        let radii = satellites.lazy.filter(group.contains)
            .map { 1 + Double($0.perigeeKm + $0.apogeeKm) / 2 / 6371 }
            .sorted()
        guard !radii.isEmpty else { return 7.5 }
        // An iPhone screen is about 0.46 times as wide as it is tall.
        return max(7.5, radii[radii.count / 2] * GlobeCamera.framingDistance(aspect: 0.46, fraction: 0.95))
    }
}

/// A set of satellites that has its own list screen.
enum SatelliteGroup: Hashable {
    case category(Int), country(Int), owner(Int), mission(Int)

    func title(in c: Catalog) -> String {
        switch self {
        case .category(let i): c.categories[i].label
        case .country(let i): c.countries[i].label
        case .owner(let i): c.operators[i].name
        case .mission(let i): c.dossiers[i].shortName
        }
    }

    func contains(_ s: Satellite) -> Bool {
        switch self {
        case .category(let i): s.category == i
        case .country(let i): s.country == i
        case .owner(let i): s.owner == i
        case .mission(let i): s.dossier == i
        }
    }
}
