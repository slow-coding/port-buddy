//  TCP listening sockets, read from `lsof` and joined with the process that
//  owns each one: its command line, its working directory and the path of the
//  executable, which is what turns "python3.14" into "shop-web".
//
//  Runs as the logged-in user on purpose: whatever this user cannot see is not
//  listed, and whatever this user cannot signal is marked instead of offered.

import Darwin
import Foundation

struct PortEntry: Hashable {
    let pid: pid_t
    let command: String
    let argv: String
    let uid: uid_t
    let path: String
    let cwd: String
    let startedAt: Date?
    let port: Int
    let hosts: Set<String>
    /// Resident memory of the process. Deliberately outside equality: it moves
    /// on every scan, and two scans that differ only in RSS must not count as
    /// a changed list — that would rebuild the rows every two seconds and
    /// drop an armed terminate button.
    var residentBytes: Int64 = 0
    /// Share of one CPU core, from the difference between two scans. Also
    /// outside equality, and for the same reason: it is a measurement, not a
    /// member of the list. 0 on the first scan, which has nothing to compare
    /// against.
    var cpuPercent: Double = 0
    /// Watts right now, from the difference between two energy readings.
    var energyWatts: Double = 0
    /// Joules this process was charged over the last hour (or since PortBuddy
    /// started, whichever is shorter) — the number the panel ranks by.
    var energyJoules: Double = 0
    /// How much of that hour this figure actually covers.
    var energySpan: TimeInterval = 0

    var isOwn: Bool { uid == getuid() }

    /// Apple's daemons (ControlCenter, rapportd, mDNSResponder …) also listen
    /// as the logged-in user, so uid alone cannot tell "my dev server" from
    /// "the system". Their binaries live in the read-only system trees.
    var isSystem: Bool {
        guard isOwn else { return true }
        guard !path.isEmpty else { return false }
        let roots = ["/System/", "/usr/libexec/", "/usr/sbin/", "/usr/bin/", "/sbin/", "/bin/"]
        return roots.contains { path.hasPrefix($0) }
    }

    var canKill: Bool { isOwn && !isSystem && pid != getpid() }

    var hostSummary: String { hosts.sorted().joined(separator: ", ") }

    /// How long the process has been up; nil when the system would not say.
    var uptime: TimeInterval? {
        guard let startedAt else { return nil }
        return Date().timeIntervalSince(startedAt)
    }

    /// Name of the app bundle a process lives in, if any:
    /// "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" →
    /// "Google Chrome".
    var appName: String {
        guard let marker = path.range(of: ".app/") else { return "" }
        return String(path[path.startIndex..<marker.lowerBound].split(separator: "/").last ?? "")
    }

    /// Project folder a process was started from:
    /// "/Users/you/code/acme-webapp" → "acme-webapp".
    ///
    /// A dev server inherits the directory it was launched in, which is the
    /// only place "which project is this" is written down. Directories that
    /// say nothing (home, /, temp) are dropped so the caller falls back to the
    /// binary name instead of printing "tmp" for every scratch server.
    var projectName: String {
        guard !cwd.isEmpty, let folder = cwd.split(separator: "/").last else { return "" }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let silent = ["/", "/private/tmp", "/tmp", "/var/tmp", "/private/var/tmp", home, home + "/code"]
        guard !silent.contains(cwd) else { return "" }
        return String(folder)
    }

    /// What a row shows: the app, else the project folder, else the binary.
    var displayName: String {
        if !appName.isEmpty { return appName }
        if !projectName.isEmpty { return projectName }
        return command
    }

    /// The app family this socket belongs to — the key the panel aggregates
    /// on. A dev server belongs to the folder it was started from, which is
    /// the only place "which project is this" is written down: two python
    /// servers in two projects stay two groups instead of collapsing into
    /// "Python" (homebrew's python runs out of a `Python.app`, so its app
    /// name says nothing). Anything else belongs to its app, with Chrome's
    /// per-renderer helpers folded back into "Google Chrome".
    var familyName: String {
        let startedInsideAnApp = !appName.isEmpty && cwd.contains(".app/")
        if !projectName.isEmpty, !startedInsideAnApp { return projectName }
        let name = displayName
        if let marker = name.range(of: " Helper") { return String(name[..<marker.lowerBound]) }
        return name
    }

    func adding(argv: String, cwd: String, startedAt: Date?, residentBytes: Int64) -> PortEntry {
        PortEntry(pid: pid, command: command, argv: argv, uid: uid, path: path,
                  cwd: cwd, startedAt: startedAt, port: port, hosts: hosts,
                  residentBytes: residentBytes)
    }

    /// Identity is the socket and the process behind it; everything else on
    /// the row is either decoration or a number that moves (see
    /// `residentBytes`).
    static func == (lhs: PortEntry, rhs: PortEntry) -> Bool {
        lhs.pid == rhs.pid && lhs.port == rhs.port && lhs.uid == rhs.uid
            && lhs.command == rhs.command && lhs.argv == rhs.argv
            && lhs.path == rhs.path && lhs.cwd == rhs.cwd
            && lhs.startedAt == rhs.startedAt && lhs.hosts == rhs.hosts
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(pid)
        hasher.combine(port)
    }
}

/// Every socket of one app family: the unit the panel lists and terminates.
struct PortGroup {
    let name: String
    let entries: [PortEntry]

    var ports: [Int] { entries.map { $0.port } }

    /// Distinct processes behind the group. Two sockets of the same process
    /// are one `kill`, which is why the terminate button signals pids and not
    /// rows.
    var pids: [pid_t] {
        var seen = Set<pid_t>()
        return entries.map { $0.pid }.filter { seen.insert($0).inserted }
    }

    var killablePids: [pid_t] {
        var seen = Set<pid_t>()
        return entries.filter { $0.canKill }.map { $0.pid }.filter { seen.insert($0).inserted }
    }

    /// How long the app has been up: its oldest process.
    var uptime: TimeInterval? {
        entries.compactMap { $0.startedAt }.min().map { Date().timeIntervalSince($0) }
    }

    var startedAt: Date? { entries.compactMap { $0.startedAt }.min() }

    /// What the whole app holds resident: one entry per process, because
    /// every socket of the same pid would otherwise be counted again.
    var residentBytes: Int64 {
        var seen = Set<pid_t>()
        var sum: Int64 = 0
        for entry in entries where seen.insert(entry.pid).inserted {
            sum += entry.residentBytes
        }
        return sum
    }

    /// CPU the app is using right now, as a share of one core (it can read
    /// above 100 for something that has several threads busy).
    var cpuPercent: Double { total { $0.cpuPercent } }

    /// What the app draws right now, in watts.
    var energyWatts: Double { total { $0.energyWatts } }

    /// Energy the app was charged over the window: the number that answers
    /// "which of these has been eating the battery all morning".
    var energyJoules: Double { total { $0.energyJoules } }

    /// How much of the window that figure covers — a process started ten
    /// minutes ago has ten minutes of history.
    var energySpan: TimeInterval { entries.map { $0.energySpan }.max() ?? 0 }

    /// Adds one number per distinct process: two sockets of the same pid are
    /// the same process, and counting it twice doubles its cost.
    private func total(_ value: (PortEntry) -> Double) -> Double {
        var seen = Set<pid_t>()
        var sum = 0.0
        for entry in entries where seen.insert(entry.pid).inserted {
            sum += value(entry)
        }
        return sum
    }
}

enum PortScanner {

    /// The previous scan's cumulative counters, so the next one can turn
    /// differences into a rate. CPU share and watts are measurements between
    /// two points in time; a single scan can only report totals.
    private static var lastSample: (at: Date, cpu: [pid_t: Double], energy: [pid_t: Double])?

    /// How many scans have completed in this process, for the debug frame.
    private(set) static var scanCount = 0

    static func scan() -> [PortEntry] {
        let moment = Date()
        scanCount += 1
        var entries = parse(lsofOutput())
        let pids = Set(entries.map { $0.pid })
        let argv = commandLines(for: pids)
        var cwds: [pid_t: String] = [:]
        var starts: [pid_t: Date?] = [:]
        var memory: [pid_t: (memory: Int64, cpuSeconds: Double)] = [:]
        var energy: [pid_t: Double] = [:]
        let previous = lastSample
        let elapsed = previous.map { moment.timeIntervalSince($0.at) } ?? 0
        var cpuNow: [pid_t: Double] = [:]
        var energyNow: [pid_t: Double] = [:]
        entries = entries.map { entry in
            let cwd: String
            if let cached = cwds[entry.pid] {
                cwd = cached
            } else {
                cwd = workingDirectory(of: entry.pid)
                cwds[entry.pid] = cwd
            }
            let started: Date?
            if let cached = starts[entry.pid] {
                started = cached
            } else {
                started = startTime(of: entry.pid)
                starts[entry.pid] = started
            }
            let usage: (memory: Int64, cpuSeconds: Double)
            if let cached = memory[entry.pid] {
                usage = cached
            } else {
                usage = taskInfo(of: entry.pid)
                memory[entry.pid] = usage
            }
            let joules: Double
            if let cached = energy[entry.pid] {
                joules = cached
            } else {
                joules = energyJoules(of: entry.pid)
                energy[entry.pid] = joules
            }

            // Rates need something to subtract from. Anything that looks like
            // a restart (a counter going backwards) reads as 0 instead of a
            // negative number nobody wants to see.
            var cpuPercent = 0.0
            var watts = 0.0
            if let previous, elapsed > 0.05,
               let beforeCPU = previous.cpu[entry.pid],
               let beforeEnergy = previous.energy[entry.pid] {
                cpuPercent = max(0, (usage.cpuSeconds - beforeCPU) / elapsed * 100)
                watts = max(0, (joules - beforeEnergy) / elapsed)
            }
            cpuNow[entry.pid] = usage.cpuSeconds
            energyNow[entry.pid] = joules

            var updated = entry.adding(argv: argv[entry.pid] ?? "", cwd: cwd,
                                       startedAt: started, residentBytes: usage.memory)
            updated.cpuPercent = cpuPercent
            updated.energyWatts = watts
            return updated
        }
        // The ledger is fed first and read second: reading it before recording
        // meant a scan could only ever see the previous scan counted, so the
        // first two scans after launch all reported zero.
        EnergyLedger.shared.record(energyNow.mapValues { (at: moment, joules: $0) })
        entries = entries.map { entry in
            guard let consumption = EnergyLedger.shared.consumed(pid: entry.pid) else { return entry }
            var updated = entry
            updated.energyJoules = consumption.joules
            updated.energySpan = consumption.span
            return updated
        }
        lastSample = (moment, cpuNow, energyNow)
        return sort(entries)
    }

    /// Two scans `interval` apart. A one-shot run (`--json`, a self-test) has
    /// no previous sample to subtract, so it pays 0.4s to get real percentages
    /// instead of zeros.
    static func scan(measuringOver interval: TimeInterval = 0.4) -> [PortEntry] {
        _ = scan()
        Thread.sleep(forTimeInterval: interval)
        return scan()
    }

    /// One group per app family, in list order — which is still the order of
    /// the oldest process, so the group that has been up longest stays on top.
    static func groups(_ items: [PortEntry]) -> [PortGroup] {
        var order: [String] = []
        var buckets: [String: [PortEntry]] = [:]
        for item in items {
            let name = item.familyName
            if buckets[name] == nil { order.append(name) }
            buckets[name, default: []].append(item)
        }
        return order.map { PortGroup(name: $0, entries: buckets[$0] ?? []) }
    }

    /// Longest running first, then by port. The server started three days ago
    /// is the one you forgot about; the one from a minute ago is usually the
    /// one you are still working with, so both ends of the list mean
    /// something.
    static func sort(_ items: [PortEntry]) -> [PortEntry] {
        items.sorted { a, b in
            if a.isSystem != b.isSystem { return !a.isSystem }
            switch (a.startedAt, b.startedAt) {
            case let (first?, second?) where first != second:
                return first < second          // earlier start = longer uptime
            case (nil, .some), (.some, nil):
                return a.startedAt != nil      // unknown start goes last
            default:
                break
            }
            if a.port != b.port { return a.port < b.port }
            return a.command.localizedStandardCompare(b.command) == .orderedAscending
        }
    }

    // MARK: - lsof

    private static func lsofOutput() -> String {
        run("/usr/sbin/lsof", ["-nP", "-iTCP", "-sTCP:LISTEN", "-Fpcun"])
    }

    /// lsof `-F` output is one field per line: p = pid, c = command,
    /// u = uid, n = socket name. A socket name carries the port after the
    /// last colon; the same port shows up twice when it is bound on IPv4
    /// and IPv6, and both rows collapse into one entry.
    static func parse(_ text: String) -> [PortEntry] {
        struct ProcessInfo { var command = ""; var uid: uid_t = 0 }
        struct Socket { let pid: pid_t; let port: Int; var hosts: Set<String> }

        var processes: [pid_t: ProcessInfo] = [:]
        var sockets: [String: Socket] = [:]
        var current: pid_t?

        for line in text.split(separator: "\n") {
            guard let tag = line.first else { continue }
            let value = String(line.dropFirst())
            switch tag {
            case "p":
                guard let pid = pid_t(value) else { break }
                current = pid
                if processes[pid] == nil { processes[pid] = ProcessInfo() }
            case "c":
                if let pid = current { processes[pid]?.command = value }
            case "u":
                if let pid = current, let uid = uid_t(value) { processes[pid]?.uid = uid }
            case "n":
                guard let pid = current, let socket = split(value) else { break }
                let key = "\(pid):\(socket.port)"
                if sockets[key] != nil {
                    sockets[key]?.hosts.insert(socket.host)
                } else {
                    sockets[key] = Socket(pid: pid, port: socket.port, hosts: [socket.host])
                }
            default:
                break
            }
        }

        var paths: [pid_t: String] = [:]
        return sockets.values.map { socket in
            let info = processes[socket.pid] ?? ProcessInfo()
            let path: String
            if let cached = paths[socket.pid] {
                path = cached
            } else {
                path = executablePath(of: socket.pid)
                paths[socket.pid] = path
            }
            return PortEntry(pid: socket.pid, command: info.command, argv: "", uid: info.uid,
                             path: path, cwd: "", startedAt: nil, port: socket.port, hosts: socket.hosts)
        }
    }

    /// "127.0.0.1:8042" / "*:49152" / "[::1]:631" → (host, port)
    private static func split(_ name: String) -> (host: String, port: Int)? {
        guard let colon = name.lastIndex(of: ":") else { return nil }
        let host = String(name[name.startIndex..<colon])
        guard let port = Int(name[name.index(after: colon)...]) else { return nil }
        return (host.isEmpty ? "*" : host, port)
    }

    // MARK: - Per-process detail

    private static func commandLines(for pids: Set<pid_t>) -> [pid_t: String] {
        guard !pids.isEmpty else { return [:] }
        let list = pids.map(String.init).sorted().joined(separator: ",")
        let output = run("/bin/ps", ["-o", "pid=,command=", "-p", list])
        var commands: [pid_t: String] = [:]
        for line in output.split(separator: "\n") {
            let trimmed = line.drop { $0 == " " }
            guard let space = trimmed.firstIndex(of: " "), let pid = pid_t(trimmed[..<space]) else { continue }
            commands[pid] = String(trimmed[trimmed.index(after: space)...])
        }
        return commands
    }

    /// Absolute path of the running executable. Empty for processes this user
    /// may not inspect; those are classified as system anyway.
    private static func executablePath(of pid: pid_t) -> String {
        var buffer = [CChar](repeating: 0, count: 4096)  // PROC_PIDPATHINFO_MAXSIZE
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return "" }
        return String(cString: buffer)
    }

    /// Resident memory and cumulative CPU time of the process, straight from
    /// libproc. 0 when this user may not read them, which the panel renders as
    /// nothing at all.
    private static func taskInfo(of pid: pid_t) -> (memory: Int64, cpuSeconds: Double) {
        var info = proc_taskinfo()
        let size = Int32(MemoryLayout<proc_taskinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &info, size) == size else { return (0, 0) }
        return (Int64(info.pti_resident_size),
                cpuSeconds(from: info.pti_total_user + info.pti_total_system))
    }

    /// libproc hands out CPU time in mach absolute time units, not in
    /// nanoseconds: 24 MHz ticks on Apple silicon (41.67 ns each), 1:1 on
    /// Intel. Reading it as nanoseconds made a core-bound process look like it
    /// used 2% of a core; converting with the machine's own timebase makes it
    /// read 98%, which is what `ps` and `top` say too.
    private static let timebase: (numer: Double, denom: Double) = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return (Double(info.numer), Double(info.denom))
    }()

    private static func cpuSeconds(from ticks: UInt64) -> Double {
        Double(ticks) * timebase.numer / timebase.denom / 1_000_000_000
    }

    /// Cumulative energy charged to the process, in joules. Only libproc knows
    /// it; the panel turns the difference between two readings into watts.
    private static func energyJoules(of pid: pid_t) -> Double {
        var info = rusage_info_v6()
        let status = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { rebound in
                proc_pid_rusage(pid, RUSAGE_INFO_V6, rebound)
            }
        }
        guard status == 0 else { return 0 }
        return Double(info.ri_energy_nj) / 1_000_000_000
    }

    /// When the process was started, straight from libproc.
    private static func startTime(of pid: pid_t) -> Date? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size, info.pbi_start_tvsec > 0 else {
            return nil
        }
        return Date(timeIntervalSince1970: TimeInterval(info.pbi_start_tvsec))
    }

    /// Working directory of the process, straight from libproc.
    private static func workingDirectory(of pid: pid_t) -> String {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return "" }
        return withUnsafeBytes(of: &info.pvi_cdir.vip_path) { buffer in
            guard let base = buffer.baseAddress else { return "" }
            return String(cString: base.assumingMemoryBound(to: CChar.self))
        }
    }

    private static func run(_ tool: String, _ arguments: [String]) -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return ""
        }
        // Drain first, wait after: reading only after waitUntilExit deadlocks
        // as soon as the tool fills the pipe buffer on a busy machine.
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(data: data, encoding: .utf8) ?? ""
    }
}
