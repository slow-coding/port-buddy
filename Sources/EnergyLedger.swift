//  Cumulative energy per process, an hour deep.
//
//  The question the panel exists to answer is "what is eating this machine",
//  and that question is about a period, not an instant: a 6 W spike that lasts
//  a second is nothing, a 6 W app that has been running all morning is the
//  reason the fan is on. libproc only hands out a cumulative energy counter
//  per process, so the ledger keeps the last hour of readings and the column
//  is simply "newest minus oldest still in the window".
//
//  Everything here is in memory and starts empty when the app starts: the
//  column means "over the last hour (or since launch, whichever is shorter)",
//  and the tooltip says which of the two it was.

import Foundation

final class EnergyLedger {
    static let shared = EnergyLedger()

    /// How far back the cumulative figure looks.
    static let window: TimeInterval = 3600

    /// One reading per process: when it was taken and how many joules that
    /// process had been charged at that point (cumulative, straight from
    /// `proc_pid_rusage`).
    private var series: [pid_t: [(at: Date, joules: Double)]] = [:]
    private let lock = NSLock()

    struct Consumption {
        let joules: Double
        /// How much of the window this figure actually covers. A process that
        /// started ten minutes ago has ten minutes of history, not an hour.
        let span: TimeInterval
    }

    /// Appends this scan's readings and throws away what fell out of the
    /// window. Processes that are gone lose their history, so a recycled pid
    /// cannot inherit someone else's energy.
    func record(_ batch: [pid_t: (at: Date, joules: Double)]) {
        guard !batch.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }

        let now = batch.map { $0.value.at }.max() ?? Date()
        let cutoff = now.addingTimeInterval(-Self.window)
        var seen = Set<pid_t>()

        for (pid, reading) in batch {
            seen.insert(pid)
            var history = series[pid] ?? []
            if let last = history.last {
                if reading.joules < last.joules * 0.5 {
                    // A counter that fell off a cliff is a new process wearing
                    // an old pid: this is not the same history any more.
                    history.removeAll()
                } else if reading.joules < last.joules {
                    // Small steps backwards are the controller's own rounding,
                    // not a measurement. Keeping them would reset the window
                    // every few seconds and the column would never fill up.
                    continue
                }
            }
            history.append(reading)
            // Keep one reading older than the window as the baseline, so the
            // figure is always "since the window opened", not "since some
            // arbitrary sample inside it".
            while history.count > 2, history[1].at < cutoff {
                history.removeFirst()
            }
            series[pid] = history
        }
        for pid in series.keys where !seen.contains(pid) { series[pid] = nil }
    }

    /// What one process used inside the window, or nil when there is only one
    /// reading so far (a single point has no difference to report).
    func consumed(pid: pid_t) -> Consumption? {
        lock.lock()
        defer { lock.unlock() }
        guard let history = series[pid], history.count > 1,
              let first = history.first, let last = history.last else { return nil }
        return Consumption(joules: max(0, last.joules - first.joules),
                           span: last.at.timeIntervalSince(first.at))
    }
}
