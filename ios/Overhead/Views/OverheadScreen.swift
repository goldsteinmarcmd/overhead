import CoreLocation
import MapKit
import SwiftUI

/// What is above a place right now, highest first.
struct OverheadScreen: View {
    @Environment(AppModel.self) private var model
    let catalog: Catalog
    @State private var finder = PlaceFinder()
    @State private var query = ""
    @State private var isSearching = false
    @State private var minimum = 10.0

    /// iOS 26 draws its own circle around toolbar buttons.
    private static var menuIcon: String {
        if #available(iOS 26, *) { "ellipsis" } else { "ellipsis.circle" }
    }

    var body: some View {
        NavigationStack {
            Group {
                if isSearching, !query.isEmpty {
                    results
                } else if let place = model.place {
                    sky(place)
                } else {
                    welcome
                }
            }
            .appList()
            .navigationTitle("Sky")
            .routes(in: catalog)
            .searchable(text: $query, isPresented: $isSearching,
                        placement: .navigationBarDrawer(displayMode: .always), prompt: "City, address or coordinates")
            .autocorrectionDisabled()
            .onChange(of: query) { finder.search(query, in: catalog.places) }
            .onSubmit(of: .search) { if let first = finder.results.first { choose(first) } }
            .toolbar {
                if model.place != nil {
                    Menu("Place", systemImage: Self.menuIcon) {
                        Button("Use my location", systemImage: "location") { locate() }
                        Button("Show on globe", systemImage: "globe.americas") { model.showPlaceOnGlobe() }
                        Button("Forget this place", systemImage: "trash", role: .destructive) { model.setPlace(nil) }
                    }
                }
            }
            .alert("Location unavailable", isPresented: Binding { finder.problem != nil } set: { if !$0 { finder.problem = nil } }) {
                Button("OK") {}
            } message: {
                Text(finder.problem ?? "")
            }
        }
        .environment(\.positionComesFirst, true)
    }

    private var welcome: some View {
        ContentUnavailableView {
            Label("See what is above you", systemImage: "location.north.circle")
        } description: {
            Text("Choose a place to list every satellite over its horizon. Your location stays on this phone.")
        } actions: {
            Button { locate() } label: {
                if finder.isLocating { ProgressView() } else { Text("Use my location") }
            }
            .buttonStyle(.borderedProminent)
            .foregroundStyle(Palette.background)
            .disabled(finder.isLocating)
            Button("Search for a place") { isSearching = true }
        }
    }

    private var results: some View {
        List {
            Section {
                ForEach(finder.results, id: \.self) { place in
                    Button { choose(place) } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(place.name).foregroundStyle(.primary)
                            Text(place.detail).font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                    .tint(.primary)
                }
                if finder.results.isEmpty, !finder.isSearching { Text("No places found").foregroundStyle(.secondary) }
            } footer: {
                if finder.isOffline {
                    Text("Address search needs an internet connection. Big cities and coordinates like 48.86, 2.29 work without one.")
                }
            }
            .listRowBackground(Palette.surface)
        }
    }

    private func sky(_ place: Place) -> some View {
        let rows = model.overhead.filter { $0.look.elevation >= minimum }
        let age = DataAge(recorded: catalog.orbitsAsOf)
        return List {
            Section {
                VStack(alignment: .leading, spacing: 3) {
                    Text(place.name).font(.title2.weight(.bold).width(.expanded))
                    Text(place.detail).font(.subheadline).foregroundStyle(.secondary)
                }
                .padding(.vertical, 2)
                Picker("Lowest height", selection: $minimum) {
                    Text("All").tag(0.0)
                    Text("Above 10°").tag(10.0)
                    Text("Above 30°").tag(30.0)
                }
                .pickerStyle(.segmented)
                if model.filter.isActive {
                    LabeledContent("Following your globe filters") {
                        Button("Show all") { model.filter = SatelliteFilter() }
                    }
                }
                if age.warning != nil { UpdateRow() }
            } footer: {
                if let warning = age.warning { Text(warning).foregroundStyle(Palette.place) }
            }
            .listRowBackground(Palette.surface)

            Section {
                ForEach(rows.prefix(100)) { row in SkyRow(catalog: model.catalog ?? catalog, row: row) }
                if rows.isEmpty { Text("Nothing here right now").foregroundStyle(.secondary) }
            } header: {
                VStack(alignment: .leading, spacing: 4) {
                    Text("\(satelliteCount(rows.count)) up now")
                    Text("90° is right above you and 0° is the horizon. The distance is a straight line from you to the satellite, so it counts both up and sideways.")
                        .font(.footnote)
                        .textCase(nil)
                }
                .padding(.bottom, 4)
            } footer: {
                Text("\(rows.count > 100 ? "Showing the highest 100. " : "")Above the horizon does not mean you can see it: most satellites are too faint, or only catch the light near dawn and dusk.")
            }
            .listRowBackground(Palette.surface)
        }
    }

    private func choose(_ place: Place) {
        model.setPlace(place)
        query = ""
        isSearching = false
    }

    private func locate() {
        Task { if let place = await finder.locate(near: catalog.places) { choose(place) } }
    }
}

private struct SkyRow: View {
    @Environment(\.dynamicTypeSize) private var textSize
    let catalog: Catalog
    let row: OverheadRow

    var body: some View {
        let satellite = catalog.satellites[row.id]
        let height = "\(Int(row.look.elevation))° \(row.look.compass)"
        let range = "\(Int(row.look.rangeKm).formatted()) km away"
        NavigationLink(value: Route.satellite(norad: satellite.norad)) {
            HStack(spacing: 12) {
                Swatch(hex: catalog.category(satellite).color)
                VStack(alignment: .leading, spacing: 2) {
                    Text(satellite.name)
                    if textSize.isAccessibilitySize {
                        // Two columns leave no room for the name at the largest text sizes.
                        Text("\(height), \(range)").monospacedDigit()
                    }
                    Text(catalog.category(satellite).label).font(.footnote).foregroundStyle(.secondary)
                }
                if !textSize.isAccessibilitySize {
                    Spacer(minLength: 8)
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(height)
                        Text(range).font(.footnote).foregroundStyle(.secondary)
                    }
                    .monospacedDigit()
                }
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// Finds places: bundled cities first, then Apple Maps when there is a connection.
@MainActor
@Observable
final class PlaceFinder: NSObject, CLLocationManagerDelegate {
    private(set) var results: [Place] = []
    private(set) var isSearching = false
    private(set) var isOffline = false
    private(set) var isLocating = false
    var problem: String?

    @ObservationIgnored private var lookup: Task<Void, Never>?
    @ObservationIgnored private lazy var manager: CLLocationManager = {
        let m = CLLocationManager()
        m.delegate = self
        m.desiredAccuracy = kCLLocationAccuracyKilometer
        return m
    }()
    @ObservationIgnored private var waiting: CheckedContinuation<CLLocation?, Never>?

    func search(_ query: String, in cities: [Place]) {
        lookup?.cancel()
        isOffline = false
        let text = query.trimmingCharacters(in: .whitespaces)
        if let exact = Place.parseCoordinates(text) {
            results = [exact]
            isSearching = false
            return
        }
        let local = cities.matching(text)
        results = local
        guard text.count >= 3 else { isSearching = false; return }
        isSearching = true
        lookup = Task {
            // Wait for a pause in typing before asking Apple Maps.
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            let request = MKLocalSearch.Request()
            request.naturalLanguageQuery = text
            request.resultTypes = .address
            do {
                let found = try await MKLocalSearch(request: request).start().mapItems.compactMap(Self.place)
                guard !Task.isCancelled else { return }
                let extra = found.filter { f in
                    !local.contains { EarthFrame.course(from: $0.point, to: f.point).km < 25 && $0.name == f.name }
                }
                results = local + extra
            } catch {
                guard !Task.isCancelled else { return }
                isOffline = (error as? MKError)?.code != .placemarkNotFound
            }
            isSearching = false
        }
    }

    private static func place(_ item: MKMapItem) -> Place? {
        let mark = item.placemark, c = mark.coordinate
        guard let name = item.name ?? mark.locality ?? mark.name else { return nil }
        let detail = [mark.locality, mark.administrativeArea, mark.country]
            .compactMap { $0 }.filter { $0 != name }.joined(separator: ", ")
        return Place(name: name, detail: detail, latitude: c.latitude, longitude: c.longitude)
    }

    /// Reads the location once. The name comes from the bundled cities, so nothing leaves the phone.
    func locate(near cities: [Place]) async -> Place? {
        guard !isLocating else { return nil }
        isLocating = true
        defer { isLocating = false }
        switch manager.authorizationStatus {
        case .denied, .restricted:
            problem = "Allow location access for Overhead in Settings, or search for a place instead."
            return nil
        default: break
        }
        let location = await withCheckedContinuation { c in
            waiting = c
            if manager.authorizationStatus == .notDetermined {
                manager.requestWhenInUseAuthorization()
            } else {
                manager.requestLocation()
            }
        }
        guard let location else {
            problem = manager.authorizationStatus == .denied
                ? "Allow location access for Overhead in Settings, or search for a place instead."
                : "Your location could not be found. Try again, or search for a place."
            return nil
        }
        let point = GeoPoint(latitude: location.coordinate.latitude, longitude: location.coordinate.longitude)
        return Place(name: "My location", detail: cities.describe(point), latitude: point.latitude, longitude: point.longitude)
    }

    private func finish(_ location: CLLocation?) {
        waiting?.resume(returning: location)
        waiting = nil
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        MainActor.assumeIsolated {
            guard waiting != nil else { return }
            switch self.manager.authorizationStatus {
            case .notDetermined: break
            case .denied, .restricted: finish(nil)
            default: self.manager.requestLocation()
            }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        MainActor.assumeIsolated { finish(locations.last) }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        MainActor.assumeIsolated { finish(nil) }
    }
}
