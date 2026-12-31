import SwiftUI

struct GlobeScreen: View {
    @Environment(AppModel.self) private var model
    let catalog: Catalog

    private static let peekHeight: CGFloat = 270
    private static let peek = PresentationDetent.height(peekHeight)
    @State private var detent = peek
    @State private var showsFilters = false

    var body: some View {
        GeometryReader { screen in
            let height = screen.size.height + screen.safeAreaInsets.top + screen.safeAreaInsets.bottom
            GlobeView(model: model,
                      coveredFraction: model.selection == nil ? 0 : Double(Self.peekHeight / max(height, 1)))
                .ignoresSafeArea()
        }
        .background(Palette.background)
        .overlay(alignment: .top) { header }
        .overlay(alignment: .bottom) { status }
        // Satellites would otherwise show through the tab names.
        .toolbarBackground(.visible, for: .tabBar)
        .sheet(isPresented: sheetBinding) {
            // Both from the model, so that an update can never mix two catalogs.
            if let id = model.selection, let catalog = model.catalog {
                NavigationStack {
                    SatelliteScreen(catalog: catalog, satellite: catalog.satellites[id], isOnGlobe: true)
                        .routes(in: catalog)
                }
                .id(catalog.satellites[id].norad)
                .presentationDetents([Self.peek, .large], selection: $detent)
                .presentationBackgroundInteraction(.enabled(upThrough: Self.peek))
                .presentationContentInteraction(.scrolls)
                .presentationBackground(Palette.background)
            }
        }
        .sheet(isPresented: $showsFilters) {
            FilterScreen(catalog: catalog)
                .presentationBackground(Palette.background)
        }
    }

    private var sheetBinding: Binding<Bool> {
        Binding {
            model.selection != nil && model.tab == .globe
        } set: { shown in
            if !shown, model.tab == .globe {
                model.select(nil)
                detent = Self.peek
            }
        }
    }

    private var header: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Overhead")
                    .font(.largeTitle.weight(.heavy).width(.expanded))
                    .accessibilityAddTraits(.isHeader)
                Text(satelliteCount(model.visibleCount))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .contentTransition(.numericText())
                SizeNote(model: model)
            }
            .allowsHitTesting(false)
            Spacer()
            Button {
                model.selection = nil
                showsFilters = true
            } label: {
                Image(systemName: model.filter.isActive
                      ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                    .font(.title2)
                    .frame(width: 44, height: 44)
                    .background(.ultraThinMaterial, in: Circle())
            }
            .accessibilityLabel(model.filter.isActive ? "Filters, on" : "Filters")
        }
        .padding(.horizontal, 20)
        .padding(.top, 8)
        .padding(.bottom, 28)
        // Keeps the text readable when satellites pass behind it.
        .background {
            LinearGradient(stops: [.init(color: Palette.background.opacity(0.9), location: 0),
                                   .init(color: Palette.background.opacity(0.8), location: 0.7),
                                   .init(color: Palette.background.opacity(0), location: 1)],
                           startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()
                .allowsHitTesting(false)
        }
    }

    @ViewBuilder private var status: some View {
        if model.selection == nil {
            VStack(spacing: 8) {
                if model.filter.isActive {
                    Button("Show all \(catalog.satellites.count.formatted())") { model.filter = SatelliteFilter() }
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.capsule)
                        .background(.ultraThinMaterial, in: Capsule())
                }
                Button(model.isEnlarged ? "Show actual size" : "Enlarge ×\(AppModel.enlargement.formatted())") {
                    model.isEnlarged.toggle()
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .background(.ultraThinMaterial, in: Capsule())
                UpdatePill(age: DataAge(recorded: catalog.orbitsAsOf))
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 8)
        }
    }
}

// MARK: - Filters

struct FilterScreen: View {
    private enum Kind: String, CaseIterable { case type = "Type", owner = "Owner", country = "Country" }

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let catalog: Catalog
    @State private var kind = Kind.type
    @State private var ownerQuery = ""

    var body: some View {
        @Bindable var model = model
        NavigationStack {
            List {
                Section {
                    Picker("Filter by", selection: $kind) {
                        ForEach(Kind.allCases, id: \.self) { Text($0.rawValue) }
                    }
                    .pickerStyle(.segmented)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                }
                switch kind {
                case .type:
                    toggles(Array(catalog.categories.indices), hidden: $model.filter.hiddenCategories) { i in
                        HStack(spacing: 12) {
                            Swatch(hex: catalog.categories[i].color)
                            name(catalog.categories[i].label, catalog.categories[i].count)
                        }
                    }
                case .country:
                    toggles(catalog.countries.indices.sorted { catalog.countries[$0].count > catalog.countries[$1].count },
                            hidden: $model.filter.hiddenCountries) { i in
                        name("\(catalog.countries[i].flag) \(catalog.countries[i].label)", catalog.countries[i].count)
                    }
                case .owner:
                    Section { TextField("Find an owner", text: $ownerQuery).autocorrectionDisabled() }
                        .listRowBackground(Palette.surface)
                    toggles(owners, hidden: $model.filter.hiddenOwners) { i in
                        name(catalog.operators[i].name, catalog.operators[i].count)
                    }
                }
            }
            .appList()
            .navigationTitle("Filters")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Reset") { model.filter = SatelliteFilter() }.disabled(!model.filter.isActive)
                }
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
    }

    private var owners: [Int] {
        catalog.operators.indices.filter {
            ownerQuery.isEmpty || catalog.operators[$0].name.localizedCaseInsensitiveContains(ownerQuery)
        }
    }

    private func name(_ text: String, _ count: Int) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(text)
            Text(satelliteCount(count)).font(.footnote).foregroundStyle(.secondary)
        }
    }

    private func toggles<Label: View>(
        _ ids: [Int], hidden: Binding<Set<Int>>, @ViewBuilder label: @escaping (Int) -> Label
    ) -> some View {
        Section {
            ForEach(ids, id: \.self) { i in
                Toggle(isOn: Binding {
                    !hidden.wrappedValue.contains(i)
                } set: { on in
                    if on { hidden.wrappedValue.remove(i) } else { hidden.wrappedValue.insert(i) }
                }) { label(i) }
            }
        } header: {
            HStack {
                Text("\(model.visibleCount.formatted()) showing")
                Spacer()
                Button("Show all") { hidden.wrappedValue.subtract(ids) }
                    .disabled(hidden.wrappedValue.isDisjoint(with: ids))
                Button("Hide all") { hidden.wrappedValue.formUnion(ids) }
                    .disabled(hidden.wrappedValue.isSuperset(of: ids))
                    .padding(.leading, 12)
            }
            .font(.footnote)
            .textCase(nil)
        }
        .listRowBackground(Palette.surface)
    }
}

/// On its own, because it changes many times a second while the camera goes up to a satellite.
private struct SizeNote: View {
    let model: AppModel

    var body: some View {
        let times = model.drawnMagnification
        Text(times > 1 ? "Enlarged ×\(times.formatted(.number.precision(.significantDigits(1...2))))"
             : model.isCloseUp ? "At actual size" : "At actual size: too small to see from here")
            .font(.footnote)
            .monospacedDigit()
            .foregroundStyle(.secondary)
    }
}
