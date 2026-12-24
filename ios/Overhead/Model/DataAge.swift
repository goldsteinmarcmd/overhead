import Foundation

/// How far the bundled orbits can be trusted today.
///
/// Orbits are recorded when data is updated and predicted forward from there. Drag
/// and manoeuvres make low satellites run ahead or behind: comparing the catalog of
/// July 2026 with December 2026, the median low satellite was about 5,000 km from
/// its prediction after five months. What satellites are for does not go stale.
struct DataAge: Equatable {
    enum Level { case fresh, aging, old }

    let recorded: Date
    let days: Int

    init(recorded: Date, now: Date = .now) {
        self.recorded = recorded
        days = max(0, Int(now.timeIntervalSince(recorded) / 86400))
    }

    var level: Level {
        switch days {
        case ..<14: .fresh
        case ..<45: .aging
        default: .old
        }
    }

    var recordedText: String {
        "Orbits recorded \(recorded.formatted(date: .abbreviated, time: .omitted))"
    }

    /// Nothing to warn about while the orbits are fresh.
    var warning: String? {
        switch level {
        case .fresh: nil
        case .aging:
            "These orbits are \(days) days old. Low satellites may be some minutes ahead of or behind where they are shown. Update data for newer ones."
        case .old:
            "These orbits are \(days) days old, so low satellites may be far from where they are shown. High orbits hold up better. Update data for newer ones."
        }
    }
}
