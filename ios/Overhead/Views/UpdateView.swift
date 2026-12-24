import SwiftUI

/// Update data as a list row, with progress in its place while it runs.
struct UpdateRow: View {
    @Environment(AppModel.self) private var model
    @Environment(DataUpdater.self) private var updater

    var body: some View {
        if let step = updater.step {
            HStack(spacing: 12) {
                ProgressView()
                Text(step.rawValue).foregroundStyle(.secondary)
                Spacer()
                Button("Cancel") { updater.cancel() }.buttonStyle(.borderless)
            }
        } else {
            Button("Update data", systemImage: "arrow.clockwise") { updater.start(model) }
        }
    }
}

/// The date of the orbits and Update data, over the globe.
struct UpdatePill: View {
    @Environment(AppModel.self) private var model
    @Environment(DataUpdater.self) private var updater
    let age: DataAge

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 14) { content }
            VStack(spacing: 0) { content }.padding(.top, 10)
        }
        .font(.footnote)
        .padding(.horizontal, 14)
        .background(Palette.background.opacity(0.75), in: RoundedRectangle(cornerRadius: 22))
    }

    @ViewBuilder private var content: some View {
        if let step = updater.step {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(step.rawValue).foregroundStyle(.secondary)
            }
            .frame(minHeight: 44)
            action("Cancel") { updater.cancel() }
        } else {
            Text(age.level == .fresh ? age.recordedText : "Orbits are \(age.days) days old")
                .foregroundStyle(age.level == .fresh ? Color.secondary : Palette.place)
                .multilineTextAlignment(.center)
            action("Update data") { updater.start(model) }
        }
    }

    private func action(_ title: String, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            Text(title).fontWeight(.semibold).frame(minHeight: 44).contentShape(Rectangle())
        }
    }
}

extension View {
    /// Says how an update ended, whichever screen it was started from.
    func updateAlert() -> some View { modifier(UpdateAlert()) }
}

private struct UpdateAlert: ViewModifier {
    @Environment(DataUpdater.self) private var updater

    func body(content: Content) -> some View {
        @Bindable var updater = updater
        content.alert(updater.outcome?.title ?? "", isPresented: $updater.showsOutcome) {
            Button("OK") {}
        } message: {
            Text(updater.outcome?.message ?? "")
        }
    }
}
