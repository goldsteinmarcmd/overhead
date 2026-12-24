import SwiftUI

struct BrowseScreen: View {
    let catalog: Catalog
    @State private var query = ""

    var body: some View {
        NavigationStack {
            Group {
                if query.trimmingCharacters(in: .whitespaces).count >= 2 {
                    SearchResults(catalog: catalog, query: query.trimmingCharacters(in: .whitespaces))
                } else {
                    index
                }
            }
            .appList()
            .navigationTitle("Browse")
            .routes(in: catalog)
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always),
                        prompt: "Name, owner or NORAD number")
            .autocorrectionDisabled()
        }
    }

    private var index: some View {
        List {
            Section {
                NavigationLink(value: Route.missions) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Researched missions").font(.headline)
                        Text("Purpose, results and cost for \(catalog.dossiers.count) missions, from Hubble to Starlink")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                NavigationLink(value: Route.owners) {
                    LabeledContent("Owners", value: catalog.operators.count.formatted())
                }
            }
            .listRowBackground(Palette.surface)

            Section("By type") {
                ForEach(catalog.categories.indices, id: \.self) { i in
                    let c = catalog.categories[i]
                    NavigationLink(value: Route.group(.category(i))) {
                        LabeledContent {
                            Text(c.count.formatted())
                        } label: {
                            HStack(spacing: 12) {
                                Swatch(hex: c.color)
                                Text(c.label)
                            }
                        }
                    }
                }
            }
            .listRowBackground(Palette.surface)

            Section("By country") {
                ForEach(catalog.countries.indices.sorted { catalog.countries[$0].count > catalog.countries[$1].count }, id: \.self) { i in
                    let c = catalog.countries[i]
                    NavigationLink(value: Route.group(.country(i))) {
                        LabeledContent("\(c.flag) \(c.label)", value: c.count.formatted())
                    }
                }
            }
            .listRowBackground(Palette.surface)
        }
    }
}

private struct SearchResults: View {
    let catalog: Catalog
    let query: String
    private static let limit = 150

    var body: some View {
        let missions = catalog.dossiers.indices.filter {
            catalog.dossiers[$0].name.localizedCaseInsensitiveContains(query)
                || catalog.dossiers[$0].shortName.localizedCaseInsensitiveContains(query)
        }
        let satellites = matches()
        if missions.isEmpty, satellites.isEmpty {
            ContentUnavailableView.search(text: query)
        } else {
            List {
                if !missions.isEmpty {
                    Section("Researched missions") {
                        ForEach(missions, id: \.self) { MissionRow(catalog: catalog, index: $0) }
                    }
                    .listRowBackground(Palette.surface)
                }
                if !satellites.isEmpty {
                    Section {
                        ForEach(satellites.prefix(Self.limit), id: \.self) {
                            SatelliteRow(catalog: catalog, satellite: catalog.satellites[$0])
                        }
                    } header: {
                        Text("Satellites")
                    } footer: {
                        if satellites.count > Self.limit {
                            Text("Showing the first \(Self.limit) of \(satellites.count.formatted()). Type more to narrow it down.")
                        }
                    }
                    .listRowBackground(Palette.surface)
                }
            }
        }
    }

    /// Name and number matches first, then everything belonging to a matching owner.
    private func matches() -> [Int] {
        let owners = Set(catalog.operators.indices.filter {
            catalog.operators[$0].name.localizedCaseInsensitiveContains(query)
        })
        var direct: [Int] = [], byOwner: [Int] = []
        for s in catalog.satellites {
            if s.name.range(of: query, options: .caseInsensitive) != nil || String(s.norad).hasPrefix(query) {
                direct.append(s.id)
            } else if owners.contains(s.owner) {
                byOwner.append(s.id)
            }
        }
        return direct + byOwner
    }
}

struct SatelliteRow: View {
    let catalog: Catalog
    let satellite: Satellite

    var body: some View {
        NavigationLink(value: Route.satellite(norad: satellite.norad)) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Swatch(hex: catalog.category(satellite).color)
                VStack(alignment: .leading, spacing: 2) {
                    Text(satellite.name)
                    Text(catalog.purposeLine(satellite)).font(.footnote).foregroundStyle(.secondary).lineLimit(2)
                }
            }
        }
    }
}

struct MissionRow: View {
    let catalog: Catalog
    let index: Int

    var body: some View {
        let d = catalog.dossiers[index]
        let single = d.isFleet ? nil : catalog.dossierSatellite[index]
        NavigationLink(value: single.map { .satellite(norad: catalog.satellites[$0].norad) } ?? Route.mission(index)) {
            VStack(alignment: .leading, spacing: 3) {
                Text(d.shortName).font(.headline)
                if let purpose = d.purpose { Text(purpose).font(.subheadline).foregroundStyle(.secondary).lineLimit(3) }
                if let cost = d.costBuild {
                    Text("Build cost: \(cost.display)").font(.footnote).foregroundStyle(Palette.accent)
                }
            }
        }
    }
}

struct MissionsScreen: View {
    let catalog: Catalog

    var body: some View {
        List {
            ForEach(catalog.categories) { category in
                let ids = catalog.dossiers.indices.filter { catalog.dossiers[$0].category == category.id }
                if !ids.isEmpty {
                    Section(category.label) {
                        ForEach(ids, id: \.self) { MissionRow(catalog: catalog, index: $0) }
                    }
                    .listRowBackground(Palette.surface)
                }
            }
        }
        .appList()
        .navigationTitle("Researched missions")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct OwnersScreen: View {
    let catalog: Catalog
    @State private var query = ""

    var body: some View {
        let ids = catalog.operators.indices.filter {
            query.isEmpty || catalog.operators[$0].name.localizedCaseInsensitiveContains(query)
        }
        List(ids, id: \.self) { i in
            NavigationLink(value: Route.owner(name: catalog.operators[i].name)) {
                LabeledContent(catalog.operators[i].name, value: catalog.operators[i].count.formatted())
            }
            .listRowBackground(Palette.surface)
        }
        .overlay { if ids.isEmpty { ContentUnavailableView.search(text: query) } }
        .appList()
        .navigationTitle("Owners")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Find an owner")
        .autocorrectionDisabled()
    }
}

/// Every satellite of one type, owner, country or mission.
struct GroupScreen: View {
    @Environment(AppModel.self) private var model
    let catalog: Catalog
    let group: SatelliteGroup
    @State private var query = ""

    var body: some View {
        let ids = catalog.satellites.lazy
            .filter { group.contains($0) && (query.isEmpty || $0.name.range(of: query, options: .caseInsensitive) != nil) }
            .map(\.id)
        let list = Array(ids)
        List {
            if canShowAlone, query.isEmpty {
                Section {
                    Button("Show only these on the globe", systemImage: "globe.americas") { model.showOnly(group) }
                }
                .listRowBackground(Palette.surface)
            }
            Section(satelliteCount(list.count)) {
                ForEach(list, id: \.self) { SatelliteRow(catalog: catalog, satellite: catalog.satellites[$0]) }
            }
            .listRowBackground(Palette.surface)
        }
        .overlay { if list.isEmpty { ContentUnavailableView.search(text: query) } }
        .appList()
        .navigationTitle(group.title(in: catalog))
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, prompt: "Find by name")
        .autocorrectionDisabled()
    }

    private var canShowAlone: Bool {
        if case .mission = group { false } else { true }
    }
}
