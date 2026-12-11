//  Interface strings. Chinese when the system language is Chinese, English
//  otherwise; the list is short enough that a table would be more machinery
//  than the problem deserves.

import Foundation

enum L10n {
    /// Which language this process runs in. The bundle declares en and zh-Hans
    /// in CFBundleLocalizations, so macOS resolves the system language (and a
    /// per-app override in System Settings) down to one of them before we ever
    /// ask.
    static let language: String = {
        if let preferred = Bundle.main.preferredLocalizations.first {
            return preferred
        }
        return Locale.preferredLanguages.first ?? "en"
    }()

    private static let isChinese = language.hasPrefix("zh")

    static func t(_ en: String, _ zh: String) -> String { isChinese ? zh : en }

    static var filterAll: String { t("All", "全部") }
    static var filterTip: String { t("Show one project or app", "只看某一个工程 / 应用") }

    static func filterByNameTip(_ name: String) -> String {
        t("Show only “\(name)” · click again to clear", "只看「\(name)」· 再点一下取消")
    }
    static var empty: String { t("Nothing of yours is listening", "你自己的进程没有在监听") }
    static var refreshTip: String { t("Refresh", "刷新") }
    static var terminate: String { t("Terminate", "终止") }
    static var terminateConfirm: String { t("Confirm", "确认") }
    static var killAll: String { t("Terminate all", "全部终止") }
    static var killAllConfirm: String { t("Confirm", "确认") }
    static var quit: String { t("Quit \(AppInfo.displayName)", "退出 \(AppInfo.displayName)") }

    static var settingsTitle: String { t("Settings", "设置") }
    static var settingsTip: String { t("Settings", "设置") }
    static var hotKeyLabel: String { t("Hot key that opens the panel", "打开面板的快捷键") }
    static var hotKeyHint: String {
        t("Click the field, then press the keys. Delete clears it.",
          "点一下输入框再按组合键；Delete 清除。")
    }
    static var noHotKey: String { t("Not set", "未设置") }
    static var recordingHotKey: String { t("Press keys…", "按下组合键…") }
    static var clearHotKey: String { t("Clear", "清除") }
    static var hotKeySaved: String { t("Saved", "已保存") }
    static var hotKeyConflict: String { t("That combination is taken by another app", "这个组合键已被别的应用占用") }
    static var hotKeyFailed: String { t("Could not register that combination", "注册这个组合键失败") }
    static var appearanceLabel: String { t("Appearance", "外观") }
    static var appearanceSystem: String { t("System", "跟随系统") }
    static var appearanceLight: String { t("Light", "浅色") }
    static var appearanceDark: String { t("Dark", "深色") }
    static var launchAtLogin: String { t("Launch at login", "开机自动启动") }
    static var launchAtLoginFailed: String {
        t("Only works when the app runs from /Applications",
          "只有在 /Applications 里运行才能改这项")
    }
    static var done: String { t("Done", "完成") }

    static var terminateTip: String { t("Click twice · hold ⌥ to force", "点两次生效 · 按住 ⌥ 强制") }
    static var terminateGroupTip: String {
        t("Click twice · SIGTERM to every process of this app",
          "点两次生效 · 给这个应用的全部进程发 SIGTERM")
    }
    static var expandTip: String { t("Click to see every port of it", "点开看它的每个端口") }
    static var collapseTip: String { t("Click to fold it back into one line", "点一下收成一行") }
    static var terminateAllTip: String {
        t("Click twice · SIGTERM to every process listed",
          "点两次生效 · 给列表里的进程发 SIGTERM")
    }

    static func copyTip(_ port: Int) -> String {
        t("Copy http://localhost:\(port)", "复制 http://localhost:\(port)")
    }

    /// The whole group in one tooltip: what it is, which ports, how long up.
    static func groupTip(_ group: PortGroup) -> String {
        var lines = [group.name]
        let ports = group.ports.map { ":\($0)" }.joined(separator: "  ")
        let sockets = group.entries.count == 1
            ? t("1 port", "1 个端口")
            : t("\(group.entries.count) ports", "\(group.entries.count) 个端口")
        let processes = group.pids.count == 1
            ? t("1 process", "1 个进程")
            : t("\(group.pids.count) processes", "\(group.pids.count) 个进程")
        lines.append("\(sockets) · \(processes)")
        lines.append(ports)
        if let uptime = group.uptime {
            let elapsed = L10n.uptime(uptime)
            lines.append(t("up \(elapsed)", "已运行 \(elapsed)"))
        }
        if !L10n.memory(group.residentBytes).isEmpty {
            let memory = L10n.memory(group.residentBytes)
            lines.append(t("memory \(memory)", "内存 \(memory)"))
        }
        if !L10n.energy(group.energyJoules).isEmpty {
            let energy = L10n.energy(group.energyJoules)
            let span = L10n.window(group.energySpan)
            lines.append(t("energy \(energy) over the last \(span)", "耗电 \(energy)（近 \(span)）"))
        }
        if !L10n.watts(group.energyWatts).isEmpty {
            let watts = L10n.watts(group.energyWatts)
            lines.append(t("now drawing \(watts)", "此刻 \(watts)"))
        }
        if let folder = group.entries.map({ $0.cwd }).first(where: { !$0.isEmpty }) {
            lines.append(folder)
        }
        if group.entries.count == 1, let entry = group.entries.first,
           !entry.path.isEmpty, entry.path != entry.argv {
            lines.append(entry.path)
        }
        return lines.joined(separator: "\n")
    }

    static func statusTip(mine: Int) -> String {
        isChinese ? "\(mine) 个自己的服务在监听"
                  : (mine == 1 ? "1 of your services is listening" : "\(mine) of your services are listening")
    }

    /// Foot of the panel: what the list adds up to. Deliberately says what
    /// the rows above it cover, so a filter does not lie about the machine.
    static func footerGroups(_ apps: Int, _ sockets: Int) -> String {
        t("\(apps) apps · \(sockets) ports", "\(apps) 个应用 · \(sockets) 个端口")
    }

    static func footerMemory(_ memory: String) -> String {
        memory.isEmpty ? "" : t("\(memory) in total", "合计 \(memory)")
    }

    /// "energy · cpu · memory" in one line, the same three numbers the rows
    /// carry and the default order ranks by. Empty parts are skipped, so a
    /// machine with nothing measurable still shows a clean total.
    static func footerLoad(energy: String, cpu: String, memory: String) -> String {
        let parts = [energy, cpu, memory].filter { !$0.isEmpty }
        guard !parts.isEmpty else { return "" }
        let body = parts.joined(separator: " · ")
        return t("total \(body)", "合计 \(body)")
    }

    /// Share of one core: 0.4% / 8.3% / 137%. Above ten it is an integer —
    /// the tenth of a percent does not change any decision.
    static func cpu(_ percent: Double) -> String {
        if percent < 0.05 { return "0%" }
        if percent >= 10 { return String(format: "%.0f%%", percent) }
        return String(format: "%.1f%%", percent)
    }

    /// Watts: 0.4 W / 1.2 W / 18 W. Empty at zero, so nothing reads as an
    /// empty cell rather than as a measurement of nothing.
    static func watts(_ value: Double) -> String {
        // Below a tenth of a watt the reading is noise, not a measurement:
        // an idle app should not get a column of "0.0 W" that means nothing.
        guard value >= 0.05 else { return "" }
        if value >= 10 { return String(format: "%.0f W", value) }
        return String(format: "%.1f W", value)
    }

    /// Energy over the window, in watt-hours: 0.4 Wh / 12 Wh / 143 Wh. Below a
    /// tenth of a watt-hour there is nothing to rank, so it reads as empty.
    static func energy(_ joules: Double) -> String {
        let wattHours = joules / 3600
        guard wattHours >= 0.05 else { return "" }
        if wattHours >= 10 { return String(format: "%.0f Wh", wattHours) }
        return String(format: "%.1f Wh", wattHours)
    }

    /// The machine itself, from the power management controller.
    static func machineLoad(_ watts: String) -> String {
        watts.isEmpty ? t("machine —", "整机 —") : t("machine \(watts)", "整机 \(watts)")
    }

    /// Battery line: charge state plus what it is taking or giving.
    static func battery(percent: Int?, watts: Double?, state: MachinePower) -> String {
        var parts: [String] = []
        parts.append(percent.map { t("battery \($0)%", "电池 \($0)%") }
            ?? t("no battery", "没有电池"))
        let wattsText = watts.map { L10n.watts(abs($0)) } ?? ""
        if state.isCharging {
            parts.append(wattsText.isEmpty ? t("charging", "充电中")
                                         : t("charging \(wattsText)", "充电 \(wattsText)"))
        } else if state.onExternalPower {
            parts.append(t("plugged in", "已接电源"))
        } else if !wattsText.isEmpty {
            parts.append(t("on battery \(wattsText)", "放电 \(wattsText)"))
        }
        return parts.joined(separator: " · ")
    }

    /// Resident memory in the unit that keeps the number short:
    /// 0 B / 12.4 MB / 1.8 GB. Empty for 0, which means "could not read it".
    static func memory(_ bytes: Int64) -> String {
        guard bytes > 0 else { return "" }
        let units = ["B", "KB", "MB", "GB", "TB"]
        var value = Double(bytes)
        var index = 0
        while value >= 1024, index < units.count - 1 {
            value /= 1024
            index += 1
        }
        if index == 0 { return "\(Int(value)) B" }
        return String(format: value < 10 ? "%.1f %@" : "%.0f %@", value, units[index])
    }

    /// Short memory for a row where two numbers share the space:
    /// 12 M / 842 M / 1.8 G.
    static func memoryCompact(_ bytes: Int64) -> String {
        guard bytes > 0 else { return "" }
        let units = ["B", "K", "M", "G", "T"]
        var value = Double(bytes)
        var index = 0
        while value >= 1024, index < units.count - 1 {
            value /= 1024
            index += 1
        }
        if index == 0 { return "\(Int(value)) B" }
        return String(format: value < 10 ? "%.1f %@" : "%.0f %@", value, units[index])
    }

    /// Sort menu titles, one per key and direction. The panel's default is
    /// the first pair: what costs the most right now.
    static func sortTitle(_ mode: SortMode) -> String {
        switch (mode.key, mode.order) {
        case (.cost, .descending): return t("Most energy used first", "累计耗电最多优先")
        case (.cost, .ascending): return t("Least energy used first", "累计耗电最少优先")
        case (.uptime, .ascending): return t("Longest running first", "运行最久优先")
        case (.uptime, .descending): return t("Newest first", "最近启动优先")
        case (.memory, .descending): return t("Most memory first", "内存最多优先")
        case (.memory, .ascending): return t("Least memory first", "内存最少优先")
        case (.ports, .descending): return t("Most ports first", "端口最多优先")
        case (.ports, .ascending): return t("Fewest ports first", "端口最少优先")
        case (.name, .ascending): return t("Name A→Z", "名字 A→Z")
        case (.name, .descending): return t("Name Z→A", "名字 Z→A")
        case (.portNumber, .ascending): return t("Lowest port first", "端口号小优先")
        case (.portNumber, .descending): return t("Highest port first", "端口号大优先")
        }
    }

    static var sortTip: String { t("Order the rows", "换排序") }

    static func sortCurrentTip(_ title: String) -> String {
        t("Order: \(title)", "排序：\(title)")
    }

    /// How much of the hour the energy figure covers: 8m / 42m / 1h.
    static func window(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds))
        if total < 90 { return "\(total)s" }
        let minutes = total / 60
        if minutes < 60 { return "\(minutes)m" }
        return t("\(minutes / 60)h \(minutes % 60)m", "\(minutes / 60)h\(minutes % 60)m")
    }

    /// Compact, language-neutral: 45s / 12m / 2h14m / 3d4h.
    static func uptime(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds))
        if total < 60 { return "\(total)s" }
        let minutes = total / 60
        if minutes < 60 { return "\(minutes)m" }
        let hours = minutes / 60
        if hours < 24 {
            let rest = minutes % 60
            return rest == 0 ? "\(hours)h" : "\(hours)h\(rest)m"
        }
        return "\(hours / 24)d\(hours % 24)h"
    }

    static func rowTip(_ entry: PortEntry) -> String {
        var lines = [entry.displayName]
        lines.append(entry.argv.isEmpty ? entry.command : entry.argv)
        lines.append("pid \(entry.pid) · :\(entry.port) · \(entry.hostSummary)")
        if let started = entry.startedAt, let uptime = entry.uptime {
            let stamp = DateFormatter.localizedString(from: started, dateStyle: .short, timeStyle: .medium)
            let elapsed = L10n.uptime(uptime)
            lines.append(t("up \(elapsed) since \(stamp)", "已运行 \(elapsed)（\(stamp) 启动）"))
        }
        let memory = L10n.memory(entry.residentBytes)
        if !memory.isEmpty { lines.append(t("memory \(memory)", "内存 \(memory)")) }
        let energy = L10n.energy(entry.energyJoules)
        if !energy.isEmpty {
            let span = L10n.window(entry.energySpan)
            lines.append(t("energy \(energy) over the last \(span)", "耗电 \(energy)（近 \(span)）"))
        }
        if !entry.cwd.isEmpty { lines.append(entry.cwd) }
        if !entry.path.isEmpty, entry.path != entry.argv { lines.append(entry.path) }
        return lines.joined(separator: "\n")
    }
}
