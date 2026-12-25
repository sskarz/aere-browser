//
//  DeviceTabsView.swift
//  Aere Browser
//
//  (Sync, docs/features/sync-design.md, "Open tabs") Under Today: a line for each of the person's other devices with what is open there in
//  this Space. Its rows unfold beside a line of ink, as a machine's do on the Agents side (`MachineRows`). A press opens the page here; nothing
//  here changes the other device.
//

import AereAgentKit
import AppKit
import Foundation

struct SidebarDevice: Equatable {
    /// How many tabs show before "Show more".
    static let few = 5

    var id: UUID
    var name: String
    var kind: SyncDeviceKind
    /// "3 days ago", when its list isn't of today.
    var age: String?
    var tabs: [SyncTab]
    var isOpen = false
    var showsAll = false
    /// (A preview of a Space) No more rows than can be in sight.
    var most = Int.max

    var hasMore: Bool { tabs.count > Self.few + 1 }
    var shown: ArraySlice<SyncTab> { isOpen ? tabs.prefix(min(most, showsAll || !hasMore ? .max : Self.few)) : [] }
}

/// The devices whose tabs are unfolded, in every window and after a relaunch, and those with their whole list.
@MainActor
enum DeviceFolds {
    static let key = "aere.sync.openDevices"
    private(set) static var full: Set<UUID> = []

    private static var ids: [String] { AereSettings.shared.defaults.stringArray(forKey: key) ?? [] }

    static func isOpen(_ device: UUID) -> Bool { ids.contains(device.uuidString) }

    static func toggle(_ device: UUID) {
        let isOpen = isOpen(device), known = Set((SyncCenter.shared?.others ?? []).map(\.id))
        if isOpen { full.remove(device) }
        AereSettings.shared.defaults.set(ids.filter { $0 != device.uuidString && known.contains($0) } + (isOpen ? [] : [device.uuidString]), forKey: key)
        changed()
    }

    static func toggleRest(_ device: UUID) {
        if full.remove(device) == nil { full.insert(device) }
        changed()
    }

    private static func changed() { NotificationCenter.default.post(name: SyncCenter.othersDidChangeNotification, object: SyncCenter.shared) }
}

final class DeviceTabsView: FlippedView {
    var onFold: ((UUID) -> Void)?
    var onShowMore: ((UUID) -> Void)?
    var onOpen: ((SyncTab) -> Void)?
    /// A site's icon, when this Mac has it.
    var iconProvider: (URL) -> NSImage? = { _ in nil }

    private(set) var devices: [SidebarDevice] = []
    private(set) var headings: [UUID: MachineHeadingView] = [:]
    private(set) var tabRows: [UUID: [AgentsSideRowView]] = [:]
    private(set) var moreRows: [UUID: AgentsSideRowView] = [:]
    private var lines: [ObjectIdentifier: MachineLineView] = [:]
    private var parts: [MachinePart: NSRect] = [:]
    private let curtain = MachineCurtain()
    private var motion: InkSettle?
    private var turning: InkSettle?
    private var iconObserver: NSObjectProtocol?
    private static let rowStep = AgentsSideRowView.height + 2

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        ScribbleLabels.identify(self, "aere.devicesSection", label: "Other devices")
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        iconObserver = NotificationCenter.default.addObserver(forName: FaviconStore.didArriveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.fillIcons() }
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    isolated deinit { iconObserver.map(NotificationCenter.default.removeObserver) }

    // MARK: Content

    /// `settles`: what changes moves. The view gets its new size in here, its place from the sidebar. Returns how far the list has to go
    /// back so that what is in sight stays there (what closed above it).
    @discardableResult
    func apply(_ new: [SidebarDevice], settles: Bool) -> CGFloat {
        guard new != devices else { return 0 }
        let old = devices, will = Self.openParts(new), sight = seen, chevrons = chevrons.mapValues(\.angle), headings = headings
        let cut = settles ? MachineCurtain.gone(parts, will: will).reduce(0) { $0 + min($1.height, max(0, sight.minY - $1.minY)) } : 0
        if settles { curtain.begin(in: self, was: parts, will: will, seen: sight) } else {
            curtain.finish()
            motion?.finish()
        }
        let rolls = settles && !curtain.moving.isEmpty
        let moving = settles ? InkPlaces(places.filter { !rolls || !curtain.covers($0.part) }.map { ($0.id, $0.view) }, in: self, next: Self.placeIDs(new), earlier: motion, moves: rolls) : nil
        devices = new
        rebuild()
        setFrameSize(NSSize(width: bounds.width, height: layout(width: bounds.width)))
        for (id, heading) in self.headings { headings[id].map(heading.takeHover) }
        guard settles, !old.isEmpty || moving != nil else { return cut }
        layoutSubtreeIfNeeded()
        if rolls { curtain.settle(in: self, now: parts, seen: sight) { [weak self] part in self?.places.filter { $0.part == part || part == .body(part.machine) && $0.part?.machine == part.machine }.map(\.view) ?? [] } }
        if let moving {
            motion = moving.settle(places.filter { !rolls || !curtain.covers($0.part) }.map { ($0.id, $0.view) }, way: rolls ? { [curtain] in curtain.way(from: $0, to: $1) } : nil)
        }
        turnChevrons(from: chevrons)
        return cut
    }

    private func rebuild() {
        // (Not every subview: a motion that isn't over has its pictures in here.)
        headings.values.forEach { $0.removeFromSuperview() }
        for row in tabRows.values.joined() { row.removeFromSuperview() }
        moreRows.values.forEach { $0.removeFromSuperview() }
        lines.values.forEach { $0.removeFromSuperview() }
        (headings, tabRows, moreRows, lines) = ([:], [:], [:], [:])
        for (index, device) in devices.enumerated() {
            let id = device.id, name = "aere.device.\(index)"
            let heading = MachineHeadingView(.init(id: id, name: device.name, isOn: false, status: device.age.map { "\($0) · \(device.tabs.count)" } ?? "\(device.tabs.count)",
                                                   kind: device.kind.machine, projects: [], isFolded: !device.isOpen), identifier: name, isThisMac: true, folds: true)
            heading.setAccessibilityValue([device.isOpen ? "expanded" : "collapsed", SyncText.count(device.tabs.count, "tab"), device.age].compactMap { $0 }.joined(separator: ", "))
            heading.onFold = { [weak self] in self?.onFold?(id) }
            heading.onPress = heading.onFold
            addSubview(heading)
            headings[id] = heading
            tabRows[id] = device.shown.enumerated().map { place, tab in
                let row = AgentsSideRowView(leading: .site(letter: String(tab.shownTitle.prefix(1)).uppercased()), title: tab.shownTitle, identifier: "\(name).tab.\(place)")
                row.favicon = iconProvider(tab.url)
                row.toolTip = "\(tab.shownTitle)\n\(tab.url.absoluteString)"
                row.onSelect = { [weak self] in self?.onOpen?(tab) }
                add(row, seed: tab.url.absoluteString)
                return row
            }
            guard device.isOpen, device.hasMore else { continue }
            let more = AgentsSideRowView(leading: .more(isOpen: device.showsAll), title: device.showsAll ? "Show less" : "Show \(device.tabs.count - SidebarDevice.few) more", faded: true, identifier: name + ".more")
            more.onSelect = { [weak self] in self?.onShowMore?(id) }
            add(more, seed: id.uuidString)
            moreRows[id] = more
        }
    }

    private func add(_ row: AgentsSideRowView, seed: String) {
        let line = MachineLineView(seed: AereTheme.seed(for: seed), isDashed: false)
        addSubview(row)
        addSubview(line)
        lines[ObjectIdentifier(row)] = line
    }

    private func fillIcons() {
        for device in devices { for (tab, row) in zip(device.shown, tabRows[device.id] ?? []) where row.favicon == nil { row.favicon = iconProvider(tab.url) } }
    }

    // MARK: Places

    /// Returns how high it is.
    @discardableResult
    func layout(width: CGFloat) -> CGFloat {
        var y: CGFloat = 0
        parts = [:]
        func stand(_ row: AgentsSideRowView, isLast: Bool) {
            row.frame = NSRect(x: MachineLineView.indent, y: y, width: width - MachineLineView.indent, height: AgentsSideRowView.height)
            lines[ObjectIdentifier(row)]?.stand(at: y, gap: 0, isLast: isLast)
            y += Self.rowStep
        }
        for device in devices {
            headings[device.id]?.frame = NSRect(x: 0, y: y, width: width, height: MachineHeadingView.height)
            y += MachineHeadingView.height + 2
            let rows = tabRows[device.id] ?? [], more = moreRows[device.id], top = y
            for (index, row) in rows.enumerated() { stand(row, isLast: more == nil && index == rows.count - 1) }
            if device.hasMore, rows.count > SidebarDevice.few {
                let height = CGFloat(rows.count - SidebarDevice.few) * Self.rowStep
                parts[.rest(device.id)] = NSRect(x: 0, y: y - height, width: width, height: height)
            }
            if let more { stand(more, isLast: true) }
            if y > top { parts[.body(device.id)] = NSRect(x: 0, y: top, width: width, height: y - top) }
            y += 5
        }
        return y
    }

    private static func openParts(_ devices: [SidebarDevice]) -> Set<MachinePart> {
        Set(devices.filter(\.isOpen).flatMap { [.body($0.id)] + ($0.hasMore && $0.showsAll ? [.rest($0.id)] : []) })
    }

    /// The rows by what they stand for. (A page can be open twice.)
    private static func ids(_ device: SidebarDevice) -> [String] {
        var times: [String: Int] = [:]
        return device.shown.map { tab in
            let address = tab.url.absoluteString
            times[address, default: 0] += 1
            return "\(device.id) \(times[address]!) \(address)"
        }
    }

    private static func placeIDs(_ devices: [SidebarDevice]) -> [AnyHashable] {
        devices.flatMap { device -> [AnyHashable] in
            let rows = ids(device) + (device.isOpen && device.hasMore ? ["\(device.id) more"] : [])
            return [device.id as AnyHashable] + rows.flatMap { [$0, ["line", $0]] as [AnyHashable] }
        }
    }

    private var places: [(id: AnyHashable, view: NSView, part: MachinePart?)] {
        var places: [(id: AnyHashable, view: NSView, part: MachinePart?)] = []
        func add(_ id: String, _ row: AgentsSideRowView, _ part: MachinePart) {
            places.append((id, row, part))
            if let line = lines[ObjectIdentifier(row)] { places.append((["line", id], line, part)) }
        }
        for device in devices {
            if let heading = headings[device.id] { places.append((device.id, heading, nil)) }
            for (index, (id, row)) in zip(Self.ids(device), tabRows[device.id] ?? []).enumerated() {
                add(id, row, device.hasMore && index >= SidebarDevice.few ? .rest(device.id) : .body(device.id))
            }
            if let more = moreRows[device.id] { add("\(device.id) more", more, .body(device.id)) }
        }
        return places
    }

    /// What of the section is in sight, or will be once it is longer.
    private var seen: NSRect { enclosingScrollView.map { convert($0.contentView.bounds, from: $0.contentView) } ?? bounds }

    private var chevrons: [MachinePart: InkChevronView] {
        var chevrons: [MachinePart: InkChevronView] = [:]
        for (id, heading) in headings { chevrons[.body(id)] = heading.chevron }
        for (id, row) in moreRows { chevrons[.rest(id)] = row.chevron }
        return chevrons
    }

    private func turnChevrons(from angles: [MachinePart: CGFloat]) {
        guard !angles.isEmpty, let run = InkSettle(in: self) else { return }
        for (part, chevron) in chevrons { angles[part].map { chevron.turn(from: $0, in: run) } }
        turning?.finish()
        turning = run
        run.start()
    }
}

extension SyncDeviceKind {
    var machine: RemoteMachineKind {
        switch self {
        case .laptop: .macBook
        case .desktop: .mac
        case .phone: .phone
        }
    }
}

// MARK: - In a window

extension BrowserWindowController {
    /// What the other devices have open in `space`.
    func sidebarDevices(in space: Space) -> [SidebarDevice] {
        guard !isIncognito, let center = SyncCenter.shared, center.workspace === workspace else { return [] }
        return center.others.open(in: space.id.uuidString, of: workspace.visibleSpaces.map(\.id.uuidString)).compactMap { device in
            UUID(uuidString: device.id).map { id in
                SidebarDevice(id: id, name: device.name, kind: device.kind, age: device.age(now: Date()), tabs: device.tabs, isOpen: DeviceFolds.isOpen(id), showsAll: DeviceFolds.full.contains(id))
            }
        }
    }

    func setUpSidebarDevices() {
        let section = rootView.sidebar.devicesSection
        section.onFold = { DeviceFolds.toggle($0) }
        section.onShowMore = { DeviceFolds.toggleRest($0) }
        section.onOpen = { [weak self] in self?.openElsewhere($0) }
        section.iconProvider = { [weak self] url in self.flatMap { $0.siteIcon(url, in: $0.currentSpace) } }
        NotificationCenter.default.addObserver(self, selector: #selector(otherDevicesDidChange), name: SyncCenter.othersDidChangeNotification, object: nil)
    }

    @objc private func otherDevicesDidChange() {
        rootView.sidebar.apply(devices: sidebarDevices(in: currentSpace))
        // (What is ready for a swipe shows them, too.)
        spaceSlide.schedulePreviewPreparation()
    }

    /// The icon of `url`'s site, when this Mac has it.
    func siteIcon(_ url: URL, in space: Space) -> NSImage? {
        workspace.profile(space.profileID).flatMap { workspace.engine.favicon(for: url, profile: $0.tabProfile) }
    }

    /// Opens a page another device has open: the tab that shows it here already, or a new one.
    func openElsewhere(_ tab: SyncTab) {
        let key = HistorySuggestions.pageKey(tab.url)
        let same = workspace.todayItems(in: currentSpace).first { item in
            guard item.kind == .tab, let url = item.tab?.state.url ?? item.url else { return false }
            return url == tab.url || tab.url.fragment == nil && HistorySuggestions.pageKey(url) == key
        }
        if let same { jumpToTab(id: same.id) } else { openTab(url: tab.url) }
        focusSelectedContent()
    }

    /// For the Command Bar: on another device, in a Space of this window's profile, and not the page in front.
    var commandBarElsewhere: [(device: String, tab: SyncTab)] {
        guard commandBar.mode != .splitPane else { return [] }
        let shown = selectedTab?.state.url.map(HistorySuggestions.pageKey)
        return workspace.visibleSpaces.filter { $0.profileID == currentSpace.profileID }.flatMap { sidebarDevices(in: $0) }
            .flatMap { device in device.tabs.filter { HistorySuggestions.pageKey($0.url) != shown }.map { (device.name, $0) } }
    }
}
