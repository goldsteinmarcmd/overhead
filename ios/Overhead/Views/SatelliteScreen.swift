import SwiftUI

/// Screens that can be pushed from any navigation stack. Satellites and owners go by
/// number and name, which stay the same when an update replaces the catalog.
enum Route: Hashable {
    case satellite(norad: Int), owner(name: String), group(SatelliteGroup), mission(Int), missions, owners
}

extension View {
    func routes(in catalog: Catalog) -> some View {
        navigationDestination(for: Route.self) { route in
            switch route {
            case .satellite(let norad):
                if let i = catalog.index(norad: norad) {
                    SatelliteScreen(catalog: catalog, satellite: catalog.satellites[i])
                } else {
                    NoLongerListed()
                }
            case .owner(let name):
                if let i = catalog.operators.firstIndex(where: { $0.name == name }) {
                    GroupScreen(catalog: catalog, group: .owner(i))
                } else {
                    NoLongerListed()
                }
            case .mission(let i): MissionScreen(catalog: catalog, index: i)
            case .group(let group): GroupScreen(catalog: catalog, group: group)
            case .missions: MissionsScreen(catalog: catalog)
            case .owners: OwnersScreen(catalog: catalog)
            }
        }
    }
}

extension EnvironmentValues {
    /// Set in Sky, where people open a satellite to find out where it is.
    @Entry var positionComesFirst = false
}

/// In place of a screen whose satellite was dropped by an update while it was open.
private struct NoLongerListed: View {
    var body: some View {
        ContentUnavailableView("No longer listed", systemImage: "globe",
                               description: Text("The newest data no longer includes this. It may have left orbit."))
            .background(Palette.background)
    }
}

struct SatelliteScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(\.positionComesFirst) private var positionComesFirst
    let catalog: Catalog
    let satellite: Satellite
    /// Shown in the sheet over the globe, so there is no need to offer going there.
    var isOnGlobe = false

    private var dossier: Dossier? { catalog.dossier(satellite) }
    private var title: String {
        if let dossier, !dossier.isFleet { dossier.shortName } else { satellite.name }
    }

    var body: some View {
        List {
            Section {
                SatelliteHeader(catalog: catalog, satellite: satellite, title: title)
                if !isOnGlobe {
                    Button("Show on globe", systemImage: "globe.americas.fill") { model.showOnGlobe(satellite.id) }
                } else if model.isCloseUp {
                    Button("Zoom out", systemImage: "minus.magnifyingglass") { model.zoom(in: false) }
                } else if satellite.sizeKnown {
                    Button("Zoom in to actual size", systemImage: "plus.magnifyingglass") { model.zoom(in: true) }
                }
            }
            .listRowBackground(Palette.surface)

            if positionComesFirst { position }
            if let dossier {
                DossierSections(dossier: dossier, fleetCount: satellite.dossier.map { catalog.dossierCount[$0] } ?? 0)
            }
            if let instruments = catalog.instruments[satellite.norad] { InstrumentsSection(instruments: instruments) }
            if !positionComesFirst { position }
            FactsSection(catalog: catalog, satellite: satellite, dossier: dossier)
            if let note = catalog.notes[satellite.norad] {
                Section("From NASA's archive") {
                    Text(note.text)
                    if let url = note.url { Link("Open the NASA record", destination: url) }
                }
                .listRowBackground(Palette.surface)
            }
            if let dossier { SourcesSection(sources: dossier.sources) }
        }
        .contentMargins(.top, isOnGlobe ? 0 : nil, for: .scrollContent)
        .appList()
        .navigationTitle(isOnGlobe ? "" : title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if isOnGlobe {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { model.select(nil) } }
            }
        }
    }
}

private extension SatelliteScreen {
    @ViewBuilder var position: some View {
        FromPlaceSection(satellite: satellite)
        RightNowSection(catalog: catalog, satellite: satellite)
    }
}

private struct SatelliteHeader: View {
    let catalog: Catalog
    let satellite: Satellite
    let title: String

    var body: some View {
        let category = catalog.category(satellite), country = catalog.country(satellite)
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.title2.weight(.bold).width(.expanded))
                .accessibilityAddTraits(.isHeader)
            HStack(spacing: 7) {
                Swatch(hex: category.color)
                Text(category.label)
            }
            .font(.subheadline)
            Text("\(catalog.owner(satellite)), \(country.label)")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            if catalog.dossier(satellite) == nil {
                Text(satellite.purpose ?? "No purpose has been published for this satellite.")
                    .padding(.top, 4)
            }
        }
        .padding(.vertical, 4)
    }
}

/// Purpose, results and cost: the researched part of a mission.
struct DossierSections: View {
    let dossier: Dossier
    let fleetCount: Int

    var body: some View {
        Section {
            if let purpose = dossier.purpose { Text(purpose) }
            if !dossier.instruments.isEmpty {
                LabeledContent("Carries", value: list(dossier.instruments))
            }
            if !dossier.measures.isEmpty {
                LabeledContent("Provides", value: list(dossier.measures))
            }
        } header: {
            Text("What it's for")
        } footer: {
            if dossier.isFleet, fleetCount > 1 {
                Text("Covers all \(fleetCount.formatted()) \(dossier.shortName) satellites in the catalog.")
            }
        }
        .listRowBackground(Palette.surface)

        if dossier.headline != nil || !dossier.results.isEmpty {
            Section("What it has done") {
                if let headline = dossier.headline { Text(headline).fontWeight(.semibold) }
                ForEach(dossier.results.indices, id: \.self) { i in ResultRow(result: dossier.results[i]) }
                if let still = dossier.stillDoing { LabeledContent("Now", value: still) }
            }
            .listRowBackground(Palette.surface)
        }

        Section("What it cost") {
            CostRow(label: "Build", cost: dossier.costBuild)
            CostRow(label: "Launch", cost: dossier.costLaunch)
            CostRow(label: "Upkeep", cost: dossier.upkeep)
        }
        .listRowBackground(Palette.surface)
    }

    private func list(_ items: [String]) -> String {
        let text = items.joined(separator: ", ")
        return text.prefix(1).uppercased() + text.dropFirst()
    }
}

private struct ResultRow: View {
    let result: Dossier.Result

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let year = result.year {
                Text(String(year)).font(.subheadline.weight(.semibold)).foregroundStyle(Palette.accent)
            }
            Text(result.text)
            if let source = result.source {
                Text([source, result.confidence].compactMap { $0 }.joined(separator: ", "))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

private struct CostRow: View {
    let label: String
    let cost: Dossier.Cost?

    var body: some View {
        if let cost {
            VStack(alignment: .leading, spacing: 4) {
                Text(label).font(.subheadline).foregroundStyle(.secondary)
                Text(cost.display).font(.title3.weight(.semibold))
                if let confidence = cost.confidence {
                    Text(confidence.prefix(1).uppercased() + confidence.dropFirst())
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(Palette.accent)
                }
                if let note = cost.note { Text(note).font(.subheadline).foregroundStyle(.secondary) }
            }
            .padding(.vertical, 2)
            .accessibilityElement(children: .combine)
        }
    }
}

private struct InstrumentsSection: View {
    let instruments: Catalog.Instruments

    var body: some View {
        Section("Instruments") {
            if !instruments.list.isEmpty { Text(instruments.list.formatted(.list(type: .and, width: .narrow))) }
            if let measures = instruments.measures { Text(measures).foregroundStyle(.secondary) }
            if let url = instruments.url { Link("Open the CEOS record", destination: url) }
        }
        .listRowBackground(Palette.surface)
    }
}

/// Where to look from the chosen place, and how far away that is.
private struct FromPlaceSection: View {
    @Environment(AppModel.self) private var model
    let satellite: Satellite

    var body: some View {
        if let place = model.place, let r = model.snapshot?.position(satellite.id) {
            let look = EarthFrame.look(from: place.point, to: r)
            let isUp = look.elevation > 0
            let along = EarthFrame.course(from: place.point, to: EarthFrame.ground(below: r).point).km
            Section {
                LabeledContent("Look", value: isUp ? "\(Int(look.elevation))° up, facing \(look.compass)" : "Below the horizon")
                if isUp { LabeledContent("Straight line", value: "\(Int(look.rangeKm).formatted()) km") }
                LabeledContent("Along the ground", value: "\(Int(along).formatted()) km")
            } header: {
                Text("From \(place.name)")
            } footer: {
                Text((isUp ? "The straight line runs from you to the satellite. " : "")
                    + "Along the ground is how far you would travel to be right under it.")
            }
            .monospacedDigit()
            .listRowBackground(Palette.surface)
        }
    }
}

private struct RightNowSection: View {
    @Environment(AppModel.self) private var model
    let catalog: Catalog
    let satellite: Satellite

    var body: some View {
        let age = DataAge(recorded: catalog.orbitsAsOf)
        Section {
            if let snapshot = model.snapshot, let r = snapshot.position(satellite.id) {
                let ground = EarthFrame.ground(below: r)
                let v = SIMD3<Double>(snapshot.velocities[satellite.id])
                let w = EarthFrame.rotationRate
                let inertial = SIMD3(v.x - w * r.y, v.y + w * r.x, v.z)
                let speed = (inertial * inertial).sum().squareRoot()
                LabeledContent("Over", value: catalog.places.describe(ground.point))
                LabeledContent("Height", value: "\(Int(ground.heightKm).formatted()) km above the ground")
                LabeledContent("Speed", value: String(format: "%.1f km/s", speed))
            } else {
                Text("This orbit has decayed since it was recorded, so there is no position to show.")
            }
        } header: {
            Text("Right now")
        } footer: {
            Text(age.warning ?? age.recordedText)
                .foregroundStyle(age.level == .fresh ? Color.secondary : Palette.place)
        }
        .monospacedDigit()
        .listRowBackground(Palette.surface)
    }
}

private struct FactsSection: View {
    let catalog: Catalog
    let satellite: Satellite
    let dossier: Dossier?

    var body: some View {
        // A fleet's own mass and launch date describe its first spacecraft, not this one.
        let own = dossier.flatMap { $0.isFleet ? nil : $0 }
        Section("Facts") {
            fact("Built", own?.built)
            fact("Launched", own?.launched ?? launch)
            fact("In service", own?.settled)
            fact("Status", own?.status ?? satellite.status)
            fact("Design life", dossier?.designLife)
            fact("Mass", own?.mass ?? mass)
            fact("Size", size)
            fact("Maker", own?.manufacturer ?? satellite.maker)
            fact("Platform", satellite.bus)
            fact("Program", satellite.program)
            fact("Orbit", "\(satellite.orbit.label), \(satellite.perigeeKm.formatted()) to \(satellite.apogeeKm.formatted()) km")
            fact("Tilt to equator", String(format: "%.1f°", satellite.inclination))
            fact("Sector", satellite.sector.map { $0.prefix(1).uppercased() + $0.dropFirst() })
            fact("NORAD number", String(satellite.norad))
            fact("Launch ID", satellite.cospar)
        }
        .listRowBackground(Palette.surface)
    }

    @ViewBuilder private func fact(_ label: String, _ value: String?) -> some View {
        if let value { LabeledContent(label, value: value).textSelection(.enabled) }
    }

    private var launch: String? {
        guard let date = satellite.launchDate else { return nil }
        let day = (try? Date(date, strategy: .iso8601.year().month().day()))?
            .formatted(Date.FormatStyle(date: .abbreviated, time: .omitted, timeZone: .gmt)) ?? date
        return [day, satellite.launchSite].compactMap { $0 }.joined(separator: ", ")
    }

    private var mass: String? {
        guard satellite.massKg > 0 else { return nil }
        let kg = satellite.massKg.formatted(.number.precision(.significantDigits(1...6)))
        return satellite.massEstimated ? "About \(kg) kg (estimate)" : "\(kg) kg"
    }

    private var size: String? {
        guard satellite.sizeKnown else { return nil }
        return satellite.sizeM >= 1
            ? "\(satellite.sizeM.formatted(.number.precision(.fractionLength(0...1)))) m across"
            : "\(Int((satellite.sizeM * 100).rounded())) cm across"
    }
}

private struct SourcesSection: View {
    let sources: [String]

    var body: some View {
        if !sources.isEmpty {
            Section("Sources") {
                ForEach(sources, id: \.self) { Text($0).font(.footnote).foregroundStyle(.secondary) }
            }
            .listRowBackground(Palette.surface)
        }
    }
}

/// A researched mission on its own, for fleets and for anything no longer in orbit.
struct MissionScreen: View {
    let catalog: Catalog
    let index: Int

    var body: some View {
        let dossier = catalog.dossiers[index], count = catalog.dossierCount[index]
        List {
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Text(dossier.name).font(.title2.weight(.bold).width(.expanded))
                    Text("\(dossier.operator), \(dossier.country)").font(.subheadline).foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)
                if count > 0 {
                    NavigationLink("\(count.formatted()) in orbit", value: Route.group(.mission(index)))
                } else {
                    Text("No longer in orbit").foregroundStyle(.secondary)
                }
            }
            .listRowBackground(Palette.surface)
            DossierSections(dossier: dossier, fleetCount: count)
            Section("Facts") {
                ForEach(facts(dossier), id: \.0) { LabeledContent($0.0, value: $0.1) }
            }
            .listRowBackground(Palette.surface)
            SourcesSection(sources: dossier.sources)
        }
        .appList()
        .navigationTitle(dossier.shortName)
        .navigationBarTitleDisplayMode(.inline)
    }

    private func facts(_ d: Dossier) -> [(String, String)] {
        [("Built", d.built), ("First launch", d.launched), ("In service", d.settled), ("Status", d.status),
         ("Design life", d.designLife), ("Mass", d.mass), ("Orbit", d.orbit), ("Maker", d.manufacturer)]
            .compactMap { label, value in value.map { (label, $0) } }
    }
}
