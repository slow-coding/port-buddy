//  What each listening process is using right now: CPU, GPU, memory.
//
//  CPU time and GPU time are counters that only grow, so a rate needs two
//  reads: this file keeps the previous one between scans and reports the
//  difference over the wall-clock time in between. That is why the first scan
//  after launch has no CPU or GPU reading (the panel prints "—" for one
//  refresh) and why a gap longer than `maxWindow` reads as unknown instead of
//  as an average over a nap.
//
//  Memory is a level, not a counter, so it needs no history: the physical
//  footprint straight from the kernel is what Activity Monitor shows in its
//  Memory column.
//
//  Sources: proc_pid_rusage() for CPU time and memory; the graphics driver's
//  per-client registry entries for GPU time. Only the current user's own
//  processes can be read — everything else comes back as unknown.

import Darwin
import Foundation

struct ProcessMetrics: Hashable {
    /// Busy share of one CPU core: 1.0 is a core saturated, 2.5 is two and a
    /// half cores. nil = no reading yet (or not readable).
    var cpu: Double?
    /// Busy share of the GPU, same scale: 1.0 is the whole GPU.
    /// nil = no reading, and stays nil for good on Macs whose driver does not
    /// publish per-client times (the panel then shows "—").
    var gpu: Double?
    /// Physical footprint in bytes — Activity Monitor's "Memory".
    var memory: UInt64?

    static let unknown = ProcessMetrics()
}

enum ProcessMetricsSampler {
    /// The previous read of the counters, per process.
    private struct Reading {
        let at: Date
        let cpuTime: UInt64
        let gpuTime: UInt64?
    }

    private static var last: [pid_t: Reading] = [:]
    private static let lock = NSLock()

    /// A gap longer than this reads as unknown: after a sleep the difference
    /// covers hours of nothing and says nothing about the process now.
    private static let maxWindow: TimeInterval = 30
    private static let minWindow: TimeInterval = 0.05

    static func sample(pids: Set<pid_t>, at now: Date = Date()) -> [pid_t: ProcessMetrics] {
        guard !pids.isEmpty else { return [:] }

        // Read the GPU table once for the whole scan, not once per process.
        let gpuTimes = readGPUTimes()

        lock.lock()
        let previous = last
        lock.unlock()

        var readings: [pid_t: Reading] = [:]
        var metrics: [pid_t: ProcessMetrics] = [:]

        for pid in pids {
            guard let usage = readRusage(pid) else {
                metrics[pid] = .unknown     // another user's process, or gone
                continue
            }
            let gpuTime = gpuTimes.map { $0[pid] ?? 0 }
            let before = previous[pid]
            var reading = ProcessMetrics(cpu: rate(from: before?.cpuTime, to: usage.cpuTime,
                                                  between: before?.at, and: now),
                                         gpu: nil,
                                         memory: usage.memory)
            // No GPU table at all means no reading, not zero — a Mac whose
            // driver does not publish this should not look like an idle GPU.
            if let gpuTime {
                reading.gpu = rate(from: before?.gpuTime, to: gpuTime,
                                   between: before?.at, and: now)
            }
            readings[pid] = Reading(at: now, cpuTime: usage.cpuTime, gpuTime: gpuTime)
            metrics[pid] = reading
        }

        lock.lock()
        last = readings     // processes that just exited drop out with it
        lock.unlock()
        return metrics
    }

    /// Counter difference over the time between the two reads.
    private static func rate(from before: UInt64?, to after: UInt64,
                             between start: Date?, and end: Date) -> Double? {
        guard let before, let start else { return nil }
        let seconds = end.timeIntervalSince(start)
        guard seconds >= minWindow, seconds <= maxWindow, after >= before else { return nil }
        return Double(after - before) / (seconds * 1_000_000_000)
    }

    // MARK: - Kernel counters

    /// CPU time and memory of one process. Fails for processes this user does
    /// not own.
    ///
    /// The two time fields come back in mach ticks, **not** in nanoseconds as
    /// the names suggest: measured 2026-10-16 on an M5, a process burning a
    /// whole core for 3.00s of wall clock moved ri_user_time by 73,623,604
    /// units — 73.6M × 125/3 = 3.07s, i.e. the 24 MHz timebase (a plain
    /// "nanoseconds" reading is ~42× too small). Convert before using it.
    private static func readRusage(_ pid: pid_t) -> (cpuTime: UInt64, memory: UInt64)? {
        var info = rusage_info_v4()
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { rebound in
                proc_pid_rusage(pid, RUSAGE_INFO_V4, rebound)
            }
        }
        guard result == 0 else { return nil }
        let ticks = info.ri_user_time + info.ri_system_time
        return (nanoseconds(fromTicks: ticks), info.ri_phys_footprint)
    }

    private static let timebase: mach_timebase_info_data_t = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return info
    }()

    private static func nanoseconds(fromTicks ticks: UInt64) -> UInt64 {
        let base = timebase
        guard base.denom != 0 else { return ticks }
        return ticks * UInt64(base.numer) / UInt64(base.denom)
    }

    /// Nanoseconds of GPU time per process, from the GPU driver's per-client
    /// registry entries: every AGXDeviceUserClient names the process that
    /// opened it ("pid 400, WindowServer") and carries one accumulatedGPUTime
    /// per command queue. Returns nil when the registry has no such entries at
    /// all — Macs whose driver keeps this elsewhere — so that "no data" is
    /// never shown as "0%".
    private static func readGPUTimes() -> [pid_t: UInt64]? {
        let output = PortScanner.runTool("/usr/sbin/ioreg", ["-a", "-r", "-c", "AGXDeviceUserClient"])
        guard let data = output.data(using: .utf8),
              let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
              let nodes = plist as? [[String: Any]], !nodes.isEmpty else { return nil }

        var times: [pid_t: UInt64] = [:]
        for node in nodes {
            guard let creator = node["IOUserClientCreator"] as? String,
                  let pid = processID(in: creator),
                  let queues = node["AppUsage"] as? [[String: Any]] else { continue }
            var total: UInt64 = 0
            for queue in queues {
                total += (queue["accumulatedGPUTime"] as? NSNumber)?.uint64Value ?? 0
            }
            times[pid, default: 0] += total
        }
        return times
    }

    /// "pid 400, WindowServer" → 400
    private static func processID(in creator: String) -> pid_t? {
        guard creator.hasPrefix("pid ") else { return nil }
        let digits = creator.dropFirst(4).prefix { $0.isNumber }
        return digits.isEmpty ? nil : pid_t(digits)
    }
}
