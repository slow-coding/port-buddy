//  Everything inside the popover: header (filter, refresh, terminate-all) and
//  one row per listening socket that belongs to this user.
//
//  System daemons are not listed at all. Processes of the same project repeat
//  (one dev server per port), so the header carries a filter that narrows the
//  list to a single project or app.
//
//  Laid out with manual frames against a fixed 300pt width: the panel is a
//  short fixed-size list and manual frames make the popover height exact,
//  which Auto Layout inside NSScrollView does not give for free.

import AppKit

class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

// MARK: - Row model

/// One line of the panel. A group row stands for every socket of one app
/// family — that aggregation is what the list is built on — and carries all of
/// those pids, so terminating it takes the whole app down with the same two
/// clicks a single row always needed. Opening a group adds one row per socket
/// underneath it.
struct PanelRow {
    let key: String
    let title: String
    let entries: [PortEntry]
    let isGroup: Bool
    let expanded: Bool
    let tip: String

    var isChild: Bool { !isGroup }
    var ports: [Int] { entries.map { $0.port } }
    /// Only a group holding more than one socket has anything to open.
    var isExpandable: Bool { isGroup && entries.count > 1 }
    var firstEntry: PortEntry? { entries.first }
    var filterName: String { isGroup ? title : (firstEntry?.displayName ?? title) }

    /// Signals go to processes, not rows: one socket per pid would otherwise
    /// send the same signal twice.
    var killablePids: [pid_t] {
        var seen = Set<pid_t>()
        return entries.filter { $0.canKill }.map { $0.pid }.filter { seen.insert($0).inserted }
    }

    var canKill: Bool { !killablePids.isEmpty }

    /// A group is up as long as its oldest process.
    var uptime: TimeInterval? {
        isGroup ? entries.compactMap { $0.startedAt }.min().map { Date().timeIntervalSince($0) }
                : firstEntry?.uptime
    }

    var uptimeText: String? { uptime.map(L10n.uptime) }

    /// What the app holds resident — or, for one socket's row, the whole
    /// process behind it. Every pid counted once.
    var residentBytes: Int64 {
        var seen = Set<pid_t>()
        var total: Int64 = 0
        for entry in entries where seen.insert(entry.pid).inserted {
            total += entry.residentBytes
        }
        return total
    }

    /// CPU share and watts of the app, or of the one process behind a socket.
    /// The sum runs per distinct pid, so a socket row reports its process.
    var cpuPercent: Double { sum(by: { $0.cpuPercent }) }

    var energyWatts: Double { sum(by: { $0.energyWatts }) }

    /// Joules over the hour window — what the default order ranks by.
    var energyJoules: Double { sum(by: { $0.energyJoules }) }

    var energySpan: TimeInterval { entries.map { $0.energySpan }.max() ?? 0 }

    var memoryText: String { L10n.memory(residentBytes) }

    /// The right-hand cell of an app row: what it cost over the window, what
    /// it costs right now, what it holds — the three numbers the default order
    /// ranks by, in that order. Energy comes first because that is the one
    /// that answers "who has been eating the battery all morning".
    var costText: String {
        [L10n.energy(energyJoules), L10n.cpu(cpuPercent), L10n.memoryCompact(residentBytes)]
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    private func sum(by value: (PortEntry) -> Double) -> Double {
        var seen = Set<pid_t>()
        var total = 0.0
        for entry in entries where seen.insert(entry.pid).inserted {
            total += value(entry)
        }
        return total
    }

    init(entry: PortEntry) {
        key = "p:\(entry.pid):\(entry.port)"
        title = entry.displayName
        entries = [entry]
        isGroup = false
        expanded = false
        tip = L10n.rowTip(entry)
    }

    init(group: PortGroup, expanded: Bool) {
        key = "g:\(group.name)"
        title = group.name
        entries = group.entries
        isGroup = true
        self.expanded = expanded
        tip = L10n.groupTip(group)
    }
}

final class PortPanel: FlippedView {
    /// 360 instead of the original 300: an app row has to carry a name, a CPU
    /// share, a wattage and a memory figure at once, and cutting the name to
    /// fit them was cutting "Visual Studio Code" in half.
    static let contentWidth: CGFloat = 360

    private let headerHeight: CGFloat = 32
    private let rowHeight: CGFloat = 26
    private let listTopPadding: CGFloat = 4
    private let maxListHeight: CGFloat = 420
    private let footerHeight: CGFloat = 31
    private let bottomPadding: CGFloat = 8

    var onKill: ((PanelRow, Bool) -> Void)?
    var onKillAll: (() -> Void)?
    var onRefresh: (() -> Void)?
    var onCopy: ((PortEntry) -> Void)?
    /// Called after the filter changed or a group was opened; the owner
    /// re-renders.
    var onLayoutChange: (() -> Void)?
    var onOpenSettings: (() -> Void)?

    /// nil means every group is shown.
    private(set) var activeFilter: String?
    /// The rows on screen, in order — what "terminate all" acts on.
    private(set) var rows: [PanelRow] = []
    /// Every socket behind those rows, flattened. An open group and its
    /// closed form describe the same sockets, so this is the same list either
    /// way.
    var visible: [PortEntry] { rows.flatMap { $0.entries } }
    /// App families the user opened to see one row per port.
    private var expanded: Set<String> = []

    private let refreshButton = NSButton()
    private let settingsButton = NSButton()
    private let sortButton = NSButton()
    private let filterButton = NSPopUpButton(frame: .zero, pullsDown: false)
    /// Remembered across launches, like the appearance.
    private(set) var sortMode: SortMode = Settings.sortMode
    private let scrollView = NSScrollView()
    private let listView = FlippedView()
    private let footLeft = NSTextField(labelWithString: "")
    private let footRight = NSTextField(labelWithString: "")
    private let footMachine = NSTextField(labelWithString: "")
    private let footBattery = NSTextField(labelWithString: "")
    private var rowButtons: [String: TerminateButton] = [:]
    private var nameButtons: [String: NSButton] = [:]
    /// The row views by key, so the numbers can be refreshed in place.
    private var rowViews: [String: PortRow] = [:]
    /// Which row (pid:port) is waiting for its second click. Held here rather
    /// than only inside the button so a row rebuild does not lose it.
    private var armedKey: String?

    private lazy var killAllButton: TerminateButton = {
        let button = TerminateButton(idle: L10n.killAll, armed: L10n.killAllConfirm,
                                     frame: NSRect(x: 0, y: 0, width: 96, height: 22))
        button.toolTip = L10n.terminateAllTip
        button.onFire = { [weak self] _ in self?.onKillAll?() }
        button.onArmChange = { [weak self, weak button] armed in
            guard let self, let button, armed else { return }
            self.disarm(except: button)
        }
        return button
    }()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        buildChrome()
    }

    required init?(coder: NSCoder) {
        fatalError("PortPanel is created in code only")
    }

    // MARK: - Chrome

    private func buildChrome() {
        // Opaque panel. The popover's own backdrop is a translucent material:
        // over a dark wallpaper the light appearance turns grey and the text
        // stops carrying. Filling the panel keeps both appearances clean.
        wantsLayer = true
        layer?.cornerRadius = 11
        layer?.masksToBounds = false
        applyBackground()

        refreshButton.image = NSImage(systemSymbolName: "arrow.clockwise", accessibilityDescription: L10n.refreshTip)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 11, weight: .medium))
        refreshButton.isBordered = false
        refreshButton.contentTintColor = .secondaryLabelColor
        refreshButton.toolTip = L10n.refreshTip
        refreshButton.target = self
        refreshButton.action = #selector(refreshClicked)

        settingsButton.image = NSImage(systemSymbolName: "gearshape", accessibilityDescription: L10n.settingsTip)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 11, weight: .medium))
        settingsButton.isBordered = false
        settingsButton.contentTintColor = .secondaryLabelColor
        settingsButton.toolTip = L10n.settingsTip
        settingsButton.target = self
        settingsButton.action = #selector(settingsClicked)

        filterButton.controlSize = .small
        filterButton.font = .systemFont(ofSize: 11)
        filterButton.bezelStyle = .rounded
        filterButton.target = self
        filterButton.action = #selector(filterChanged)

        sortButton.isBordered = false
        sortButton.target = self
        sortButton.action = #selector(sortClicked)
        sortButton.contentTintColor = .secondaryLabelColor
        applySortButton()

        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.documentView = listView

        for label in [footLeft, footRight, footMachine, footBattery] {
            label.font = .monospacedDigitSystemFont(ofSize: 10, weight: .regular)
            label.textColor = .tertiaryLabelColor
            addSubview(label)
        }
        footRight.alignment = .right
        footBattery.alignment = .right

        for view in [filterButton, sortButton, refreshButton, settingsButton, killAllButton] { addSubview(view) }
        addSubview(scrollView)
    }

    // MARK: - Render

    /// Dynamic colours must be resolved against this view's own appearance:
    /// resolving them at init (no window yet) can bake in the light variant
    /// and then never change, because an already-dark view gets no
    /// appearance notification.
    private func applyBackground() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        applyBackground()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyBackground()
    }

    /// Rebuilds every row and returns the height the popover needs.
    @discardableResult
    func render(_ entries: [PortEntry]) -> CGFloat {
        rowButtons.removeAll()
        nameButtons.removeAll()
        rowViews.removeAll()
        for view in listView.subviews { view.removeFromSuperview() }

        let mine = entries.filter { !$0.isSystem }
        let groups = PortScanner.groups(mine)
        if let active = activeFilter, !groups.contains(where: { $0.name == active }) {
            activeFilter = nil   // the group left the table, fall back to all
        }
        rebuildFilterMenu(groups, total: mine.count)

        rows = Self.rows(of: sortedGroups(mine), expanded: expanded)

        var y: CGFloat = listTopPadding
        for row in rows {
            y = addRow(row, at: y)
        }
        if rows.isEmpty {
            y = addEmptyState(at: 0)
        }

        if let armedKey, let row = rows.first(where: { $0.key == armedKey }),
           let button = rowButtons[row.key] {
            button.arm(autoDisarmAfter: 2.5)
        }

        let listHeight = min(max(y, 44), maxListHeight)
        listView.frame = NSRect(x: 0, y: 0, width: Self.contentWidth, height: y)
        scrollView.frame = NSRect(x: 0, y: headerHeight + 1, width: Self.contentWidth, height: listHeight)

        let footerY = headerHeight + 1 + listHeight + 2
        footLeft.frame = NSRect(x: 12, y: footerY, width: 130, height: 13)
        footRight.frame = NSRect(x: Self.contentWidth - 12 - 200, y: footerY, width: 200, height: 13)
        footMachine.frame = NSRect(x: 12, y: footerY + 15, width: 150, height: 13)
        footBattery.frame = NSRect(x: Self.contentWidth - 12 - 220, y: footerY + 15, width: 220, height: 13)
        updateFooter()

        killAllButton.frame = NSRect(x: Self.contentWidth - 12 - 88, y: 5, width: 88, height: 22)
        settingsButton.frame = NSRect(x: killAllButton.frame.minX - 8 - 20, y: 5, width: 20, height: 22)
        refreshButton.frame = NSRect(x: settingsButton.frame.minX - 6 - 20, y: 5, width: 20, height: 22)
        sortButton.frame = NSRect(x: refreshButton.frame.minX - 6 - 20, y: 5, width: 20, height: 22)
        filterButton.frame = NSRect(x: 12, y: 5, width: sortButton.frame.minX - 8 - 12, height: 22)

        let height = headerHeight + 1 + listHeight + 2 + footerHeight + bottomPadding
        /* 只改大小，**不动原点**。面板是 popover 的内容视图，位置由 popover 给：它住在
           NSPopoverFrame（非翻转）里，正确的位置是 (13,13) —— 而 frame 的 origin .zero
           在非翻转的父视图里是**左下角**，正好比该在的位置低/左一个内缩。AppKit 通常会在
           接着的 contentSize 之后把它摆回去，偶尔不摆：那时整块内容往下掉 13pt、最后一行
           被切（用户 2026-10-16 早上那张截图就是这个）。这里不再碰原点，就轮不到它抖。 */
        if frame.size.height != height || frame.size.width != Self.contentWidth {
            frame = NSRect(origin: frame.origin, size: NSSize(width: Self.contentWidth, height: height))
        }
        return height
    }

    /// The line under the list: what the rows on screen add up to. A filter
    /// narrows both, which is the point — "these two apps hold 3.4 GB" is a
    /// decision, "the machine holds 12 GB" is not.
    private func updateFooter() {
        // Distinct sockets: an opened group repeats its own sockets as child
        // rows, and the footer counts things, not lines.
        var sockets = Set<String>()
        var seenPids = Set<pid_t>()
        var bytes: Int64 = 0
        var cpu: Double = 0
        var energy: Double = 0
        var families = Set<String>()
        for entry in visible {
            sockets.insert("\(entry.pid):\(entry.port)")
            families.insert(entry.familyName)
            guard seenPids.insert(entry.pid).inserted else { continue }
            bytes += entry.residentBytes
            cpu += entry.cpuPercent
            energy += entry.energyJoules
        }
        footLeft.stringValue = L10n.footerGroups(families.count, sockets.count)
        footRight.stringValue = L10n.footerLoad(energy: L10n.energy(energy),
                                                cpu: L10n.cpu(cpu),
                                                memory: L10n.memory(bytes))

        // Whole machine + battery: the two numbers that say whether all this
        // matters right now, read from the power management controller.
        let power = PowerSource.read()
        footMachine.stringValue = L10n.machineLoad(L10n.watts(power.systemWatts ?? 0))
        footBattery.stringValue = L10n.battery(percent: power.batteryPercent,
                                               watts: power.batteryWatts,
                                               state: power)
    }

    /// Same rows, newer numbers. Rebuilding the rows would drop an armed
    /// terminate button, so the memory column and the footer are rewritten on
    /// the views that are already there. Returns false when the shape of the
    /// list changed and the caller has to render instead.
    @discardableResult
    func updateStats(_ entries: [PortEntry]) -> Bool {
        let mine = entries.filter { !$0.isSystem }
        let rebuilt = Self.rows(of: sortedGroups(mine), expanded: expanded)
        // The same rows in a different order is still the same list: the new
        // numbers changed which end of it is on top. Only a row appearing or
        // leaving needs a rebuild.
        guard Set(rebuilt.map { $0.key }) == Set(rows.map { $0.key }) else { return false }
        rows = rebuilt
        for (index, row) in rebuilt.enumerated() {
            guard let view = rowViews[row.key] else { return false }
            view.setModel(row)
            view.frame = NSRect(x: 0, y: listTopPadding + CGFloat(index) * rowHeight,
                                width: Self.contentWidth, height: rowHeight)
        }
        updateFooter()
        return true
    }

    /// The groups as the panel shows them: filtered to one name if the user
    /// picked one, then ordered by the current sort.
    private func sortedGroups(_ mine: [PortEntry]) -> [PortGroup] {
        let groups = PortScanner.groups(mine)
        let shown = activeFilter.map { name in groups.filter { $0.name == name } } ?? groups
        return GroupSort.apply(shown, mode: sortMode)
    }

    /// The groups a filter can pick: one per app family, in list order, which
    /// is still the order of the oldest process. A group with more than one
    /// socket carries the rows of every one of them, so opening it is a pure
    /// layout change — nothing is re-scanned behind the user's back.
    private static func rows(of groups: [PortGroup], expanded: Set<String>) -> [PanelRow] {
        var out: [PanelRow] = []
        for group in groups {
            let open = expanded.contains(group.name) && group.entries.count > 1
            out.append(PanelRow(group: group, expanded: open))
            if open { out.append(contentsOf: group.entries.map { PanelRow(entry: $0) }) }
        }
        return out
    }

    private func rebuildFilterMenu(_ groups: [PortGroup], total: Int) {
        let menu = NSMenu()
        let all = NSMenuItem(title: "\(L10n.filterAll) · \(total)", action: nil, keyEquivalent: "")
        all.representedObject = nil
        menu.addItem(all)
        for group in groups {
            let item = NSMenuItem(title: "\(group.name) · \(group.entries.count)", action: nil, keyEquivalent: "")
            item.representedObject = group.name
            menu.addItem(item)
        }
        menu.addItem(.separator())
        for item in menu.items where item.representedObject as? String == activeFilter {
            item.state = .on
        }
        if activeFilter == nil, let first = menu.items.first {
            first.state = .on
        }
        filterButton.menu = menu
        // Never disable it: with a filter on, the popup is the way back to
        // "all", and greying it out reads as a broken control.
        filterButton.isEnabled = true
        filterButton.toolTip = L10n.filterTip
    }

    /// The terminate button of whichever row stands for that socket: the app
    /// family's row by default, the socket's own row once the group is open.
    func terminateButton(port: Int) -> TerminateButton? {
        row(containing: port).flatMap { rowButtons[$0.key] }
    }

    func nameButton(port: Int) -> NSButton? {
        row(containing: port).flatMap { nameButtons[$0.key] }
    }

    func terminateButton(group name: String) -> TerminateButton? { rowButtons["g:\(name)"] }

    /// Opens a group without going through its count (debug entry point).
    func expandGroup(_ name: String) {
        expanded.insert(name)
    }

    /// Which family this port is filed under — the caller uses it to set up
    /// a self-test without knowing how the row was built.
    func groupName(forPort port: Int) -> String? {
        row(containing: port).map { $0.isGroup ? $0.title : $0.filterName }
    }

    private func row(containing port: Int) -> PanelRow? {
        let hits = rows.filter { row in row.entries.contains { $0.port == port } }
        return hits.first(where: { !$0.isGroup }) ?? hits.first
    }

    /// Sets the filter without going through the menu (debug entry point).
    func applyFilter(_ name: String?) {
        activeFilter = name
    }

    func disarmAll() {
        killAllButton.disarm()
        for button in rowButtons.values { button.disarm() }
    }

    private func disarm(except keep: TerminateButton) {
        if killAllButton !== keep { killAllButton.disarm() }
        for button in rowButtons.values where button !== keep { button.disarm() }
    }

    private func addRow(_ item: PanelRow, at y: CGFloat) -> CGFloat {
        let row = PortRow(row: item)
        row.frame = NSRect(x: 0, y: y, width: Self.contentWidth, height: rowHeight)
        row.onKill = { [weak self] item, force in self?.onKill?(item, force) }
        row.onCopy = { [weak self] entry in self?.onCopy?(entry) }
        // Clicking a name filters to it; clicking the same name again clears
        // the filter, so the way out is always under the pointer.
        row.onFilter = { [weak self] name in
            guard let self else { return }
            self.activeFilter = self.activeFilter == name ? nil : name
            self.disarmAll()
            self.armedKey = nil
            self.onLayoutChange?()
        }
        // The count in front of a group opens it into one row per port; the
        // same click folds it back.
        row.onExpand = { [weak self] name in
            guard let self else { return }
            if self.expanded.contains(name) { self.expanded.remove(name) } else { self.expanded.insert(name) }
            self.disarmAll()
            self.armedKey = nil
            self.onLayoutChange?()
        }
        listView.addSubview(row)
        rowViews[item.key] = row
        if let button = row.nameButton { nameButtons[item.key] = button }
        if let button = row.terminateButton {
            button.identifier = NSUserInterfaceItemIdentifier("terminate-\(item.key)")
            let rowKey = item.key
            button.onArmChange = { [weak self, weak button] armed in
                guard let self, let button else { return }
                if armed {
                    self.disarm(except: button)
                    self.armedKey = rowKey
                } else if self.armedKey == rowKey {
                    self.armedKey = nil
                }
            }
            rowButtons[item.key] = button
        }
        return y + rowHeight
    }

    private func addEmptyState(at y: CGFloat) -> CGFloat {
        let label = NSTextField(labelWithString: L10n.empty)
        label.font = .systemFont(ofSize: 11)
        label.textColor = .tertiaryLabelColor
        label.alignment = .center
        label.frame = NSRect(x: 0, y: y + 14, width: Self.contentWidth, height: 16)
        listView.addSubview(label)
        return y + 44
    }

    // MARK: - Actions

    @objc private func refreshClicked() { onRefresh?() }

    @objc private func settingsClicked() { onOpenSettings?() }

    @objc private func filterChanged() {
        activeFilter = filterButton.selectedItem?.representedObject as? String
        disarmAll()
        armedKey = nil
        onLayoutChange?()
    }

    /// The sort menu: every key both ways, with the current one checked. It
    /// hangs off an icon rather than a popup because the header only has one
    /// row and the filter already took the wide control.
    @objc private func sortClicked() {
        let menu = buildSortMenu()
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sortButton.bounds.height + 2), in: sortButton)
    }

    private func buildSortMenu() -> NSMenu {
        let menu = NSMenu()
        for key in SortKey.allCases {
            for order in [SortOrder.descending, SortOrder.ascending] {
                let mode = SortMode(key: key, order: order)
                let item = NSMenuItem(title: L10n.sortTitle(mode), action: #selector(sortChosen(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = mode.storage
                item.state = mode == sortMode ? .on : .off
                menu.addItem(item)
            }
        }
        return menu
    }

    @objc private func sortChosen(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let mode = SortMode(storage: raw) else { return }
        setSortMode(mode)
        Settings.sortMode = mode
        disarmAll()
        armedKey = nil
        onLayoutChange?()
    }

    /// Drives one item of the real sort menu, so a self-test exercises the
    /// wiring (title, checkmark, target, action) instead of just the setter.
    func performSortItem(matching storage: String) -> Bool {
        let menu = buildSortMenu()
        guard let index = menu.items.firstIndex(where: { ($0.representedObject as? String) == storage })
        else { return false }
        menu.performActionForItem(at: index)
        return true
    }

    /// One line per menu item: title, whether it is checked, whether it has a
    /// target. What a test can look at without a mouse.
    func sortMenuSummary() -> [String] {
        buildSortMenu().items.map {
            "\($0.title)|\($0.state == .on ? "on" : "off")|\($0.target != nil)"
        }
    }

    /// Sets the order without going through the menu (debug entry point).
    func setSortMode(_ mode: SortMode) {
        sortMode = mode
        applySortButton()
    }

    private func applySortButton() {
        sortButton.image = NSImage(systemSymbolName: "arrow.up.arrow.down",
                                   accessibilityDescription: L10n.sortTip)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 11, weight: .medium))
        sortButton.toolTip = L10n.sortCurrentTip(L10n.sortTitle(sortMode))
    }
}

// MARK: - Terminate button

/// Two-step terminate control: the first click arms it (capsule turns red),
/// the second click fires, and it falls back to idle on its own after three
/// seconds. Nothing modal, nothing to dismiss.
final class TerminateButton: NSButton {
    var onArmChange: ((Bool) -> Void)?
    var onFire: ((Bool) -> Void)?

    private let idleTitle: String
    private let armedTitle: String
    private var disarmTimer: Timer?
    private var trackingArea: NSTrackingArea?
    private var hovered = false
    private(set) var armed = false

    init(idle: String, armed: String, frame: NSRect) {
        self.idleTitle = idle
        self.armedTitle = armed
        super.init(frame: frame)
        isBordered = false
        wantsLayer = true
        layer?.cornerRadius = frame.height / 2
        alignment = .center
        target = self
        action = #selector(clicked)
        applyStyle()
    }

    required init?(coder: NSCoder) {
        fatalError("TerminateButton is created in code only")
    }

    func disarm() {
        disarmTimer?.invalidate()
        disarmTimer = nil
        guard armed else { return }
        armed = false
        applyStyle()
        onArmChange?(false)
    }

    /// Arms without a click, so screenshots (and later a keyboard path) can
    /// show the confirmation state.
    func arm(autoDisarmAfter seconds: TimeInterval = 3) {
        guard !armed else { return }
        armed = true
        applyStyle()
        disarmTimer?.invalidate()
        disarmTimer = Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { [weak self] _ in
            self?.disarm()
        }
        onArmChange?(true)
    }

    @objc private func clicked() {
        let force = NSApp.currentEvent?.modifierFlags.contains(.option) ?? false
        if armed {
            disarm()
            onFire?(force)
        } else {
            arm()
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        applyStyle()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyStyle()
    }

    /// Layer colours are CGColors, so they never update on their own; resolve
    /// them against this button's own appearance every time.
    private func applyStyle() {
        effectiveAppearance.performAsCurrentDrawingAppearance { resolveStyle() }
    }

    private func resolveStyle() {
        // One capsule, three surfaces. Red shows up only when the click is
        // actually pending: idle is neutral, hover warms up, armed is a
        // solid red capsule with white type.
        attributedTitle = NSAttributedString(string: armed ? armedTitle : idleTitle, attributes: [
            .font: NSFont.systemFont(ofSize: 11, weight: armed ? .semibold : .medium),
            .foregroundColor: armed ? NSColor.white
                                   : (hovered ? NSColor.labelColor : NSColor.secondaryLabelColor),
        ])
        if armed {
            layer?.backgroundColor = NSColor.systemRed.cgColor
            layer?.borderWidth = 0
        } else {
            layer?.backgroundColor = hovered
                ? NSColor.labelColor.withAlphaComponent(0.07).cgColor
                : NSColor.clear.cgColor
            layer?.borderColor = (hovered
                ? NSColor.labelColor.withAlphaComponent(0.22)
                : NSColor.labelColor.withAlphaComponent(0.12)).cgColor
            layer?.borderWidth = 1
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: bounds,
                                  options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        hovered = true
        applyStyle()
    }

    override func mouseExited(with event: NSEvent) {
        hovered = false
        applyStyle()
    }
}

// MARK: - Row

/// One line: a whole app family, or one of its sockets once the family is
/// open. A child carries no name — the line above it already said which app
/// this belongs to — so the port and the age have the room to themselves.
final class PortRow: FlippedView {
    private(set) var model: PanelRow
    var onKill: ((PanelRow, Bool) -> Void)?
    var onCopy: ((PortEntry) -> Void)?
    var onFilter: ((String) -> Void)?
    var onExpand: ((String) -> Void)?
    private(set) var terminateButton: TerminateButton?
    private(set) var nameButton: NSButton?

    private let dot = NSView()
    private let sideLabel = NSTextField(labelWithString: "")
    private let portButton = NSButton()
    private var trackingArea: NSTrackingArea?

    init(row: PanelRow) {
        self.model = row
        super.init(frame: .zero)
        build()
        toolTip = row.tip
    }

    required init?(coder: NSCoder) {
        fatalError("PortRow is created in code only")
    }

    private var portText: String {
        if model.isExpandable {
            return "\(model.expanded ? "▾" : "▸") \(model.ports.count)"
        }
        return model.ports.first.map(String.init) ?? ""
    }

    private var portColor: NSColor {
        model.isExpandable ? .secondaryLabelColor : .labelColor
    }

    /// The right-hand cell: what the row costs right now for an app (CPU share
    /// and memory), how long a single socket has been up for a child row.
    private var sideText: String {
        model.isGroup ? model.costText : (model.uptimeText ?? "")
    }

    /// The app name, nothing else: the memory column took the space the
    /// running time used to share with it.
    private var nameTitle: NSAttributedString {
        NSAttributedString(string: model.title, attributes: [
            .font: NSFont.systemFont(ofSize: 11.5, weight: .medium),
            .foregroundColor: NSColor.labelColor,
        ])
    }

    /// New numbers for the same row, in place — a rebuild would drop an armed
    /// terminate button and make the list flicker every two seconds.
    func setModel(_ row: PanelRow) {
        model = row
        sideLabel.stringValue = sideText
        terminateButton?.isEnabled = row.canKill
        portButton.toolTip = model.isExpandable
            ? (model.expanded ? L10n.collapseTip : L10n.expandTip)
            : (model.ports.first.map(L10n.copyTip) ?? "")
        toolTip = row.tip
    }

    private func build() {
        wantsLayer = true
        layer?.cornerRadius = 5

        let indent: CGFloat = model.isChild ? 14 : 0

        dot.wantsLayer = true
        dot.layer?.cornerRadius = model.isChild ? 2.5 : 3.5
        dot.layer?.backgroundColor = (model.isChild
            ? NSColor.systemGreen.withAlphaComponent(0.45)
            : NSColor.systemGreen).cgColor
        dot.frame = NSRect(x: 12 + indent,
                           y: model.isChild ? 11 : 9.5,
                           width: model.isChild ? 5 : 7,
                           height: model.isChild ? 5 : 7)
        addSubview(dot)

        portButton.isBordered = false
        portButton.alignment = .left
        portButton.target = self
        portButton.action = #selector(portClicked)
        portButton.frame = NSRect(x: 26 + indent, y: 3, width: 46, height: 20)
        if model.isExpandable {
            portButton.toolTip = model.expanded ? L10n.collapseTip : L10n.expandTip
        } else if let port = model.ports.first {
            portButton.toolTip = L10n.copyTip(port)
        }
        setPortTitle(portText, color: portColor)
        addSubview(portButton)

        sideLabel.font = .monospacedDigitSystemFont(ofSize: 10, weight: .regular)
        sideLabel.textColor = .tertiaryLabelColor
        sideLabel.alignment = .right
        sideLabel.stringValue = sideText
        sideLabel.frame = NSRect(x: 174, y: 6, width: 102, height: 14)
        addSubview(sideLabel)

        if !model.isChild {
            let name = NSButton()
            name.isBordered = false
            name.alignment = .left
            name.lineBreakMode = .byTruncatingTail
            name.target = self
            name.action = #selector(filterClicked)
            name.toolTip = L10n.filterByNameTip(model.filterName)
            name.frame = NSRect(x: 78, y: 5.5, width: 90, height: 16)
            name.attributedTitle = nameTitle
            addSubview(name)
            nameButton = name
        }

        let button = TerminateButton(idle: L10n.terminate, armed: L10n.terminateConfirm,
                                     frame: NSRect(x: PortPanel.contentWidth - 12 - 66, y: 3, width: 66, height: 20))
        button.toolTip = model.isGroup ? L10n.terminateGroupTip : L10n.terminateTip
        button.isEnabled = model.canKill
        button.onFire = { [weak self] force in
            guard let self else { return }
            self.onKill?(self.model, force)
        }
        addSubview(button)
        terminateButton = button
    }

    private func setPortTitle(_ title: String, color: NSColor) {
        portButton.attributedTitle = NSAttributedString(string: title, attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold),
            .foregroundColor: color,
        ])
    }

    @objc private func filterClicked() {
        onFilter?(model.filterName)
    }

    @objc private func portClicked() {
        // A count is a door, not a value: clicking it opens the group.
        if model.isExpandable {
            onExpand?(model.title)
            return
        }
        guard let entry = model.firstEntry else { return }
        onCopy?(entry)
        // The check mark is the only feedback: the popover stays open and
        // there is no room for a toast.
        setPortTitle("✓", color: .systemGreen)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { [weak self] in
            guard let self else { return }
            self.setPortTitle(self.portText, color: self.portColor)
        }
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        if let nameButton { addCursorRect(nameButton.frame, cursor: .pointingHand) }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: bounds,
                                  options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) { highlight(true) }
    override func mouseExited(with event: NSEvent) { highlight(false) }

    private func highlight(_ on: Bool) {
        layer?.backgroundColor = on
            ? NSColor.labelColor.withAlphaComponent(0.06).cgColor
            : NSColor.clear.cgColor
    }
}
