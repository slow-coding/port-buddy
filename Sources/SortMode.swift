//  How the aggregated rows are ordered.
//
//  The panel is a two-second glance, and which end of the list answers the
//  question changes with the question: "what did I start just now" reads from
//  the top when the newest is first, "what is eating memory" reads from the
//  top when the heaviest is. So every key runs both ways, and the choice is
//  remembered across launches.
//
//  Ordering a family: cost is energy over the last hour first, CPU share now
//  as the tie-break, memory after that (the default — the list should answer
//  "what has been eating this machine" without a click); uptime is the oldest
//  process in it, memory is what the whole family holds resident, ports is how
//  many sockets it owns, and the port number is the lowest one it listens on.

import Foundation

enum SortKey: String, CaseIterable {
    case cost
    case uptime
    case memory
    case ports
    case name
    case portNumber

    /// The direction that answers the usual question for this key.
    var defaultOrder: SortOrder {
        switch self {
        case .cost, .memory, .ports: return .descending
        case .uptime, .name, .portNumber: return .ascending
        }
    }
}

enum SortOrder: String {
    case ascending
    case descending
}

struct SortMode: Equatable {
    var key: SortKey
    var order: SortOrder

    static let standard = SortMode(key: .cost, order: .descending)

    init(key: SortKey, order: SortOrder? = nil) {
        self.key = key
        self.order = order ?? key.defaultOrder
    }

    /// "memory" / "memory-desc" / "uptime-asc" — the form the command line
    /// and the defaults file carry. The direction is optional; left out, the
    /// key's usual one is used.
    init?(storage raw: String) {
        guard !raw.isEmpty else { return nil }
        var keyPart = raw
        var order: SortOrder?
        if let dash = raw.lastIndex(of: "-") {
            let tail = String(raw[raw.index(after: dash)...])
            if tail == "asc" {
                keyPart = String(raw[..<dash])
                order = .ascending
            } else if tail == "desc" {
                keyPart = String(raw[..<dash])
                order = .descending
            }
        }
        guard let key = SortKey(rawValue: keyPart) else { return nil }
        self.init(key: key, order: order)
    }

    var storage: String {
        "\(key.rawValue)-\(order == .ascending ? "asc" : "desc")"
    }
}

enum GroupSort {
    /// Stable in what matters: the chosen key first, then the name, then the
    /// lowest port, so two rows that tie never swap places between refreshes.
    static func apply(_ groups: [PortGroup], mode: SortMode) -> [PortGroup] {
        groups.sorted { a, b in
            let primary = compare(a, b, mode.key)
            if primary != 0 { return mode.order == .ascending ? primary < 0 : primary > 0 }
            let name = a.name.localizedStandardCompare(b.name)
            if name != .orderedSame { return name == .orderedAscending }
            return (a.ports.min() ?? 0) < (b.ports.min() ?? 0)
        }
    }

    private static func compare(_ a: PortGroup, _ b: PortGroup, _ key: SortKey) -> Int {
        switch key {
        case .cost:
            // The hour first: a 6 W spike for a second is nothing next to 6 W
            // all morning. Joules are coarse enough that 100 of them (0.03 Wh)
            // are noise, not a difference; then CPU now, then memory.
            let energy = compare(a.energyJoules, b.energyJoules, tolerance: 100)
            if energy != 0 { return energy }
            let cpu = compare(a.cpuPercent, b.cpuPercent, tolerance: 0.2)
            if cpu != 0 { return cpu }
            return compare(Double(a.residentBytes), Double(b.residentBytes), tolerance: 1_000_000)
        case .uptime:
            let first = a.startedAt ?? .distantFuture
            let second = b.startedAt ?? .distantFuture
            return first == second ? 0 : (first < second ? -1 : 1)
        case .memory:
            return compare(Double(a.residentBytes), Double(b.residentBytes), tolerance: 1)
        case .ports:
            return a.entries.count == b.entries.count ? 0
                : (a.entries.count < b.entries.count ? -1 : 1)
        case .name:
            let result = a.name.localizedStandardCompare(b.name)
            return result == .orderedSame ? 0 : (result == .orderedAscending ? -1 : 1)
        case .portNumber:
            let first = a.ports.min() ?? 0
            let second = b.ports.min() ?? 0
            return first == second ? 0 : (first < second ? -1 : 1)
        }
    }

    private static func compare(_ a: Double, _ b: Double, tolerance: Double) -> Int {
        if abs(a - b) <= tolerance { return 0 }
        return a < b ? -1 : 1
    }
}
