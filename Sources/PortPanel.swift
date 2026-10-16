//  Everything inside the popover: toolbar (filter, refresh, terminate-all), a
//  click-to-sort bar, and one row per listening socket that belongs to this
//  user — each row carrying what the process is using right now: CPU, GPU and
//  memory.
//
//  System daemons are not listed at all. Processes of the same project repeat
//  (one dev server per port), so the toolbar carries a filter that narrows the
//  list to a single project or app.
//
//  Laid out with manual frames against a fixed width: the panel is a short
//  fixed-size list and manual frames make the popover height exact, which Auto
//  Layout inside NSScrollView does not give for free. The sort bar and the
//  rows both lay out from PanelLayout, so a label cannot drift away from the
//  column it sorts.

import AppKit

class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

/// Where every column starts and how wide it is, shared by the sort bar and
/// the rows.
enum PanelLayout {
    static let width: CGFloat = 480
    static let toolbarHeight: CGFloat = 32
    static let sortBarHeight: CGFloat = 17
    /// The list starts under the toolbar and the sort bar, below one hairline.
    static let listTop: CGFloat = toolbarHeight + sortBarHeight + 1
    static let rowHeight: CGFloat = 26
    static let listTopPadding: CGFloat = 4
    static let maxListHeight: CGFloat = 420
    static let bottomPadding: CGFloat = 10

    struct Column {
        let x: CGFloat
        let width: CGFloat
    }

    static let dot = NSRect(x: 12, y: 9.5, width: 7, height: 7)
    static let port = Column(x: 26, width: 40)
    /// The name fills whatever is left between the port and the readings.
    static let name = Column(x: 74, width: cpu.x - 8 - 74)
    static let cpu = Column(x: 212, width: 40)
    static let gpu = Column(x: 258, width: 36)
    static let memory = Column(x: 300, width: 44)
    static let uptime = Column(x: 350, width: 46)
    static let kill = Column(x: width - 12 - 62, width: 62)
}

/// What the rows are ordered by. A click on a name in the sort bar picks the
/// key; a click on the key already picked turns the direction around.
enum SortKey: String, CaseIterable {
    case port, name, cpu, gpu, memory, uptime

    var column: PanelLayout.Column {
        switch self {
        case .port: return PanelLayout.port
        case .name: return PanelLayout.name
        case .cpu: return PanelLayout.cpu
        case .gpu: return PanelLayout.gpu
        case .memory: return PanelLayout.memory
        case .uptime: return PanelLayout.uptime
        }
    }

    var title: String {
        switch self {
        case .port: return L10n.columnPort
        case .name: return L10n.columnName
        case .cpu: return L10n.columnCPU
        case .gpu: return L10n.columnGPU
        case .memory: return L10n.columnMemory
        case .uptime: return L10n.columnUptime
        }
    }

    /// Which way a first click sorts: the biggest number, and the process that
    /// has been up longest, are the ones you are looking for.
    var startsDescending: Bool {
        switch self {
        case .port, .name: return false
        default: return true
        }
    }
}

final class PortPanel: FlippedView {

    var onKill: ((PortEntry, Bool) -> Void)?
    var onKillAll: (() -> Void)?
    var onRefresh: (() -> Void)?
    var onCopy: ((PortEntry) -> Void)?
    /// Called after the user changes what they are looking at — another
    /// group, another sort key; the owner re-renders.
    var onViewChange: (() -> Void)?
    var onOpenSettings: (() -> Void)?

    /// nil means every group is shown.
    private(set) var activeFilter: String?
    /// The rows currently on screen, in order — what "terminate all" acts on.
    private(set) var visible: [PortEntry] = []

    private let refreshButton = NSButton()
    private let settingsButton = NSButton()
    private let sortRule = NSBox()
    private let filterButton = NSPopUpButton(frame: .zero, pullsDown: false)
    private let scrollView = NSScrollView()
    private let listView = FlippedView()
    private var rowButtons: [Int: TerminateButton] = [:]
    private var nameButtons: [Int: NSButton] = [:]
    private var rowViews: [Int: PortRow] = [:]
    /// Which row (pid:port) is waiting for its second click. Held here rather
    /// than only inside the button so a row rebuild does not lose it.
    private var armedKey: String?

    /// What the rows are ordered by, remembered between launches.
    private(set) var sortKey: SortKey = Settings.sortKey
    private(set) var sortDescending: Bool = Settings.sortDescending
    /// The sort bar's clickable labels, one per column.
    private var sortCells: [SortKey: NSButton] = [:]
    /// Identity of the rows on screen (pid, port, name — including their
    /// order). While this is unchanged a scan only refreshes the readings
    /// inside the rows: a rebuild would drop a terminate button that is
    /// waiting for its second click, and the hover under the pointer.
    private var rowShape: [String] = []
    /// Height the rows need, kept between scans so a refresh that does not
    /// rebuild the list still knows the popover's size.
    private var listContentHeight: CGFloat = 0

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

        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.documentView = listView

        for view in [filterButton, refreshButton, settingsButton, killAllButton] { addSubview(view) }

        sortRule.boxType = .separator
        sortRule.frame = NSRect(x: 0, y: PanelLayout.listTop - 1, width: PanelLayout.width, height: 1)
        addSubview(sortRule)
        for key in SortKey.allCases {
            let cell = NSButton()
            cell.isBordered = false
            // The two left columns start at their edge, the readings end at
            // theirs — the label sits where the numbers sit.
            cell.alignment = key.column.x < PanelLayout.cpu.x ? .left : .right
            cell.target = self
            cell.action = #selector(sortClicked)
            cell.tag = SortKey.allCases.firstIndex(of: key) ?? 0
            cell.frame = NSRect(x: key.column.x, y: PanelLayout.toolbarHeight + 1,
                                width: key.column.width, height: PanelLayout.sortBarHeight - 3)
            sortCells[key] = cell
            addSubview(cell)
        }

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

    /// Shows the current list: rebuilds the rows when the list itself changed
    /// (another group, another sort order, a process came or went) and only
    /// refreshes the readings when it did not. Returns the height the popover
    /// needs.
    @discardableResult
    func render(_ entries: [PortEntry]) -> CGFloat {
        let mine = entries.filter { !$0.isSystem }
        let groups = Self.groups(of: mine)
        if let active = activeFilter, !groups.contains(where: { $0.name == active }) {
            activeFilter = nil   // the group left the table, fall back to all
        }
        rebuildFilterMenu(groups, total: mine.count)
        renderSortBar()

        visible = sorted(activeFilter.map { name in mine.filter { $0.displayName == name } } ?? mine)

        let shape = visible.map { key($0) + ":" + $0.displayName }
        if shape != rowShape {
            rowShape = shape
            rebuildRows()
        } else {
            refreshRows()
        }

        if let armedKey, let entry = entries.first(where: { key($0) == armedKey }),
           let button = rowButtons[entry.port] {
            button.arm(autoDisarmAfter: 2.5)
        }

        let listHeight = min(max(listContentHeight, 44), PanelLayout.maxListHeight)
        scrollView.frame = NSRect(x: 0, y: PanelLayout.listTop, width: PanelLayout.width, height: listHeight)

        killAllButton.frame = NSRect(x: PanelLayout.width - 12 - 88, y: 5, width: 88, height: 22)
        settingsButton.frame = NSRect(x: killAllButton.frame.minX - 8 - 20, y: 5, width: 20, height: 22)
        refreshButton.frame = NSRect(x: settingsButton.frame.minX - 6 - 20, y: 5, width: 20, height: 22)
        filterButton.frame = NSRect(x: 12, y: 5, width: refreshButton.frame.minX - 8 - 12, height: 22)

        let height = PanelLayout.listTop + listHeight + PanelLayout.bottomPadding
        /* 只改大小，**不动原点**。面板是 popover 的内容视图，位置由 popover 给：它住在
           NSPopoverFrame（非翻转）里，正确的位置是 (13,13) —— 而 frame 的 origin .zero
           在非翻转的父视图里是**左下角**，正好比该在的位置低/左一个内缩。AppKit 通常会在
           接着的 contentSize 之后把它摆回去，偶尔不摆：那时整块内容往下掉 13pt、最后一行
           被切（用户 2026-10-16 早上那张截图就是这个）。这里不再碰原点，就轮不到它抖。 */
        if frame.size.height != height || frame.size.width != PanelLayout.width {
            frame = NSRect(origin: frame.origin, size: NSSize(width: PanelLayout.width, height: height))
        }
        return height
    }

    /// Tears every row down and builds them again, in the order they are to be
    /// read.
    private func rebuildRows() {
        rowButtons.removeAll()
        nameButtons.removeAll()
        rowViews.removeAll()
        for view in listView.subviews { view.removeFromSuperview() }

        var y: CGFloat = PanelLayout.listTopPadding
        for entry in visible {
            y = addRow(entry, at: y)
        }
        if visible.isEmpty {
            y = addEmptyState(at: 0)
        }
        listContentHeight = y
        listView.frame = NSRect(x: 0, y: 0, width: PanelLayout.width, height: y)
    }

    /// Same rows, new numbers — what a two-second refresh normally does.
    private func refreshRows() {
        var byKey: [String: PortEntry] = [:]
        for entry in visible { byKey[key(entry)] = entry }
        for case let row as PortRow in listView.subviews {
            guard let entry = byKey[key(row.entry)] else { continue }
            row.update(entry)
        }
    }

    // MARK: - Sorting

    /// Rows in the order the sort bar asks for. A missing reading counts as
    /// the smallest number, so "by CPU, biggest first" does not push processes
    /// whose reading is unavailable into the middle of the list.
    private func sorted(_ list: [PortEntry]) -> [PortEntry] {
        let descending = sortDescending
        return list.sorted { first, second in
            let result = compare(first, second, by: sortKey)
            if result == .orderedSame { return first.port < second.port }
            return descending ? result == .orderedDescending : result == .orderedAscending
        }
    }

    private func compare(_ first: PortEntry, _ second: PortEntry, by key: SortKey) -> ComparisonResult {
        switch key {
        case .port:
            if first.port == second.port { return .orderedSame }
            return first.port < second.port ? .orderedAscending : .orderedDescending
        case .name:
            return first.displayName.localizedStandardCompare(second.displayName)
        case .cpu:
            return order(first.metrics.cpu, second.metrics.cpu)
        case .gpu:
            return order(first.metrics.gpu, second.metrics.gpu)
        case .memory:
            return order(first.metrics.memory.map(Double.init), second.metrics.memory.map(Double.init))
        case .uptime:
            return order(first.uptime, second.uptime)
        }
    }

    private func order(_ first: Double?, _ second: Double?) -> ComparisonResult {
        let a = first ?? -1
        let b = second ?? -1
        if a == b { return .orderedSame }
        return a < b ? .orderedAscending : .orderedDescending
    }

    private func renderSortBar() {
        for (key, cell) in sortCells {
            let active = key == sortKey
            let title = active ? key.title + (sortDescending ? " ▾" : " ▴") : key.title
            cell.attributedTitle = NSAttributedString(string: title, attributes: [
                .font: NSFont.systemFont(ofSize: 10, weight: active ? .semibold : .regular),
                .foregroundColor: active ? NSColor.labelColor : NSColor.tertiaryLabelColor,
            ])
            cell.toolTip = active ? L10n.sortTipActive(key.title)
                                  : L10n.sortTip(key.title, descending: key.startsDescending)
        }
    }

    @objc private func sortClicked(_ sender: NSButton) {
        let keys = SortKey.allCases
        guard sender.tag >= 0, sender.tag < keys.count else { return }
        let key = keys[sender.tag]
        if key == sortKey {
            sortDescending.toggle()
        } else {
            sortKey = key
            sortDescending = key.startsDescending
        }
        Settings.sortKey = sortKey
        Settings.sortDescending = sortDescending
        disarmAll()
        armedKey = nil
        onViewChange?()
    }

    func sortCell(for key: SortKey) -> NSButton? { sortCells[key] }

    /// The groups a filter can pick: one per project or app name, in list
    /// order, which is port order.
    private static func groups(of entries: [PortEntry]) -> [(name: String, count: Int)] {
        var order: [String] = []
        var counts: [String: Int] = [:]
        for entry in entries {
            let name = entry.displayName
            if counts[name] == nil { order.append(name) }
            counts[name, default: 0] += 1
        }
        return order.map { (name: $0, count: counts[$0] ?? 0) }
    }

    private func rebuildFilterMenu(_ groups: [(name: String, count: Int)], total: Int) {
        let menu = NSMenu()
        let all = NSMenuItem(title: "\(L10n.filterAll) · \(total)", action: nil, keyEquivalent: "")
        all.representedObject = nil
        menu.addItem(all)
        for group in groups {
            let item = NSMenuItem(title: "\(group.name) · \(group.count)", action: nil, keyEquivalent: "")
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

    func terminateButton(port: Int) -> TerminateButton? { rowButtons[port] }

    /// Identity of the row view for one port. Used by `--selftest-sort` to
    /// prove a refresh updates the numbers in place instead of rebuilding the
    /// list (a rebuild would drop the hover and the armed terminate button).
    func rowIdentity(port: Int) -> ObjectIdentifier? {
        rowViews[port].map(ObjectIdentifier.init)
    }

    func nameButton(port: Int) -> NSButton? { nameButtons[port] }

    /// Sets the filter without going through the menu (debug entry point).
    func applyFilter(_ name: String?) {
        activeFilter = name
    }

    /// Sets the sort without going through the bar (debug entry point, also
    /// used by `--sort` before a screenshot). Deliberately not persisted: only
    /// a click in the bar changes what the panel remembers.
    func applySort(_ key: SortKey, descending: Bool) {
        sortKey = key
        sortDescending = descending
    }

    func disarmAll() {
        killAllButton.disarm()
        for button in rowButtons.values { button.disarm() }
    }

    private func key(_ entry: PortEntry) -> String { "\(entry.pid):\(entry.port)" }

    private func disarm(except keep: TerminateButton) {
        if killAllButton !== keep { killAllButton.disarm() }
        for button in rowButtons.values where button !== keep { button.disarm() }
    }

    private func addRow(_ entry: PortEntry, at y: CGFloat) -> CGFloat {
        let row = PortRow(entry: entry)
        row.frame = NSRect(x: 0, y: y, width: PanelLayout.width, height: PanelLayout.rowHeight)
        row.onKill = { [weak self] entry, force in self?.onKill?(entry, force) }
        row.onCopy = { [weak self] entry in self?.onCopy?(entry) }
        // Clicking a name filters to it; clicking the same name again clears
        // the filter, so the way out is always under the pointer.
        row.onFilter = { [weak self] name in
            guard let self else { return }
            self.activeFilter = self.activeFilter == name ? nil : name
            self.disarmAll()
            self.armedKey = nil
            self.onViewChange?()
        }
        listView.addSubview(row)
        if let button = row.nameButton { nameButtons[entry.port] = button }
        if let button = row.terminateButton {
            button.identifier = NSUserInterfaceItemIdentifier("terminate-\(entry.port)")
            let entryKey = key(entry)
            button.onArmChange = { [weak self, weak button] armed in
                guard let self, let button else { return }
                if armed {
                    self.disarm(except: button)
                    self.armedKey = entryKey
                } else if self.armedKey == entryKey {
                    self.armedKey = nil
                }
            }
            rowButtons[entry.port] = button
        }
        rowViews[entry.port] = row
        return y + PanelLayout.rowHeight
    }

    private func addEmptyState(at y: CGFloat) -> CGFloat {
        let label = NSTextField(labelWithString: L10n.empty)
        label.font = .systemFont(ofSize: 11)
        label.textColor = .tertiaryLabelColor
        label.alignment = .center
        label.frame = NSRect(x: 0, y: y + 14, width: PanelLayout.width, height: 16)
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
        onViewChange?()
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

final class PortRow: FlippedView {
    private(set) var entry: PortEntry
    var onKill: ((PortEntry, Bool) -> Void)?
    var onCopy: ((PortEntry) -> Void)?
    var onFilter: ((String) -> Void)?
    private(set) var terminateButton: TerminateButton?
    private(set) var nameButton: NSButton?

    private let dot = NSView()
    private let uptimeLabel = NSTextField(labelWithString: "")
    private let cpuLabel = NSTextField(labelWithString: "")
    private let gpuLabel = NSTextField(labelWithString: "")
    private let memoryLabel = NSTextField(labelWithString: "")
    private let portButton = NSButton()
    private var trackingArea: NSTrackingArea?

    init(entry: PortEntry) {
        self.entry = entry
        super.init(frame: .zero)
        build()
        toolTip = L10n.rowTip(entry)
    }

    required init?(coder: NSCoder) {
        fatalError("PortRow is created in code only")
    }

    /// New readings for the same process: the row keeps its place, its
    /// buttons and its hover, only the numbers change. Called on every scan —
    /// this is what a two-second refresh does, and it must stay cheap and
    /// quiet.
    func update(_ entry: PortEntry) {
        self.entry = entry
        toolTip = L10n.rowTip(entry)
        renderReadings()
    }

    private func build() {
        wantsLayer = true
        layer?.cornerRadius = 5

        dot.wantsLayer = true
        dot.layer?.cornerRadius = 3.5
        dot.layer?.backgroundColor = NSColor.systemGreen.cgColor
        dot.frame = PanelLayout.dot
        addSubview(dot)

        portButton.isBordered = false
        portButton.alignment = .left
        portButton.target = self
        portButton.action = #selector(copyClicked)
        portButton.toolTip = L10n.copyTip(entry.port)
        portButton.frame = NSRect(x: PanelLayout.port.x, y: 3, width: PanelLayout.port.width, height: 20)
        setPortTitle(String(entry.port), color: .labelColor)

        let name = NSButton()
        name.isBordered = false
        name.alignment = .left
        name.lineBreakMode = .byTruncatingTail
        name.target = self
        name.action = #selector(filterClicked)
        name.toolTip = L10n.filterByNameTip(entry.displayName)
        name.frame = NSRect(x: PanelLayout.name.x, y: 5.5,
                            width: PanelLayout.name.width, height: 16)
        name.attributedTitle = NSAttributedString(string: entry.displayName, attributes: [
            .font: NSFont.systemFont(ofSize: 11.5, weight: .medium),
            .foregroundColor: NSColor.labelColor,
        ])

        for (label, column) in [(cpuLabel, PanelLayout.cpu), (gpuLabel, PanelLayout.gpu),
                                (memoryLabel, PanelLayout.memory), (uptimeLabel, PanelLayout.uptime)] {
            label.alignment = .right
            label.frame = NSRect(x: column.x, y: 6, width: column.width, height: 14)
            addSubview(label)
        }
        renderReadings()

        addSubview(portButton)
        addSubview(name)
        nameButton = name

        let button = TerminateButton(idle: L10n.terminate, armed: L10n.terminateConfirm,
                                     frame: NSRect(x: PanelLayout.kill.x, y: 3,
                                                   width: PanelLayout.kill.width, height: 20))
        button.toolTip = L10n.terminateTip
        button.onFire = { [weak self] force in
            guard let self else { return }
            self.onKill?(self.entry, force)
        }
        addSubview(button)
        terminateButton = button
    }

    /// CPU, GPU, memory, running time — the four readings, right-aligned in
    /// their columns. A process using half a core or half the GPU is printed
    /// at full contrast; everything else stays quiet, so the busy row is the
    /// one the eye lands on. The uptime column keeps its old quiet tone.
    private func renderReadings() {
        let readings = entry.metrics
        set(cpuLabel, text: readings.cpu.map(L10n.percent) ?? L10n.noReading,
            busy: (readings.cpu ?? 0) >= 0.5)
        set(gpuLabel, text: readings.gpu.map(L10n.percent) ?? L10n.noReading,
            busy: (readings.gpu ?? 0) >= 0.5)
        set(memoryLabel, text: readings.memory.map(L10n.bytes) ?? L10n.noReading, busy: false)
        uptimeLabel.stringValue = entry.uptime.map(L10n.uptime) ?? ""
        uptimeLabel.font = .monospacedDigitSystemFont(ofSize: 10.5, weight: .regular)
        uptimeLabel.textColor = .tertiaryLabelColor
    }

    private func set(_ label: NSTextField, text: String, busy: Bool) {
        label.stringValue = text
        label.font = .monospacedDigitSystemFont(ofSize: 10.5, weight: busy ? .medium : .regular)
        label.textColor = busy ? .labelColor : .secondaryLabelColor
    }

    private func setPortTitle(_ title: String, color: NSColor) {
        portButton.attributedTitle = NSAttributedString(string: title, attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold),
            .foregroundColor: color,
        ])
    }

    @objc private func filterClicked() {
        onFilter?(entry.displayName)
    }

    @objc private func copyClicked() {
        onCopy?(entry)
        // The check mark is the only feedback: the popover stays open and
        // there is no room for a toast.
        setPortTitle("✓", color: .systemGreen)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { [weak self] in
            guard let self else { return }
            self.setPortTitle(String(self.entry.port), color: .labelColor)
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
