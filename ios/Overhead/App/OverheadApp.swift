import SwiftUI

@main
struct OverheadApp: App {
    @State private var model = AppModel()
    @State private var updater = DataUpdater()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .environment(updater)
                .tint(Palette.accent)
                .preferredColorScheme(.dark)
                .task {
                    await model.load()
                    updater.appOpened(model)
                }
                .onChange(of: scenePhase, initial: true) { _, phase in
                    model.setRunning(phase == .active)
                    if phase == .active { updater.appOpened(model) }
                }
        }
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        switch model.phase {
        case .loading:
            ZStack {
                Palette.background.ignoresSafeArea()
                ProgressView("Preparing orbits")
            }
        case .failed(let reason):
            ZStack {
                Palette.background.ignoresSafeArea()
                ContentUnavailableView(
                    "The satellite catalog could not be opened", systemImage: "exclamationmark.triangle",
                    description: Text("\(reason) Deleting the app and installing it again from the App Store should fix this."))
            }
        case .ready(let catalog):
            MainTabs(catalog: catalog)
                .updateAlert()
        }
    }
}

private struct MainTabs: View {
    @Environment(AppModel.self) private var model
    let catalog: Catalog

    var body: some View {
        @Bindable var model = model
        TabView(selection: $model.tab) {
            GlobeScreen(catalog: catalog)
                .tabItem { Label("Globe", systemImage: "globe.americas.fill") }
                .tag(AppModel.Tab.globe)
            BrowseScreen(catalog: catalog)
                .tabItem { Label("Browse", systemImage: "list.bullet") }
                .tag(AppModel.Tab.browse)
            OverheadScreen(catalog: catalog)
                .tabItem { Label("Sky", systemImage: "location.north.circle.fill") }
                .tag(AppModel.Tab.overhead)
            AboutScreen(catalog: catalog)
                .tabItem { Label("About", systemImage: "info.circle") }
                .tag(AppModel.Tab.about)
        }
    }
}
