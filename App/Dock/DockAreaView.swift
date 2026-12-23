import AppKit
import MVLayout

/// 细分隔线用设计稿的 line 色。
@MainActor
final class DockSplitView: NSSplitView {
    override var dividerColor: NSColor { Theme.line }
    /// 区都收起时不留分隔线。
    var hidesDividers = false { didSet { if hidesDividers != oldValue { adjustSubviews() } } }
    override var dividerThickness: CGFloat { hidesDividers ? 0 : super.dividerThickness }

    /// 正在跟踪分隔线上的鼠标。
    private var isTrackingMouse = false

    override func mouseDown(with event: NSEvent) {
        isTrackingMouse = true
        defer { isTrackingMouse = false }
        super.mouseDown(with: event)
    }

    /// 尺寸变化是否来自用户拖动（或双击）分隔线：分栏自己调整、程序设置位置时都不在跟踪中。
    static func isUserDrag(_ notification: Notification) -> Bool {
        (notification.object as? DockSplitView)?.isTrackingMouse == true
    }
}

/// 一个停靠区的面板栈：标签页形式是一行标签加当前面板；上下分割时每个面板一格，各有标题。
///
/// 标签页行（或分割的第一格标题）右侧是两个按钮：标签页与上下分割互换、隐藏停靠区。
/// 面板视图由 WindowDock 持有，这里按它的布局摆放；同一视图移到别处时 AppKit 会把它从这里摘下。
@MainActor
final class DockAreaView: NSView, NSSplitViewDelegate {
    static let headerHeight: CGFloat = 30

    private struct Item {
        var type: DockPanelType
        var view: NSView
    }

    let edge: DockEdge
    private unowned let dock: WindowDock
    /// 可见的面板，按显示顺序。
    private var items: [Item] = []
    private var tabs: [PanelID: DockTabView] = [:]
    private let split = DockSplitView()
    private var parts: [PanelFrameView] = []
    private let controls = NSStackView()
    /// 区头的 ⋯：当前面板的选项、移动，以及这个区的分割和隐藏。
    private let optionsButton: NSButton
    private let headerLine = CALayer()
    private var needsWeights = false
    /// 程序设置分隔线位置时，通知里也带分隔线序号，不能当作用户拖动。
    private var isApplyingWeights = false

    init(edge: DockEdge, dock: WindowDock) {
        self.edge = edge
        self.dock = dock
        optionsButton = Self.button(symbol: "ellipsis")
        optionsButton.toolTip = String(localized: "面板选项")
        optionsButton.setAccessibilityLabel(optionsButton.toolTip)
        super.init(frame: .zero)
        wantsLayer = true
        layer?.addSublayer(headerLine)
        split.isVertical = false
        split.dividerStyle = .thin
        split.delegate = self
        split.autoresizingMask = [.width, .height]
        controls.orientation = .horizontal
        controls.spacing = 2
        controls.setViews([optionsButton], in: .trailing)
        controls.frame.size = CGSize(width: 22, height: 22)
        optionsButton.target = self
        optionsButton.action = #selector(showOptions(_:))
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        let name = switch edge {
        case .left: String(localized: "左侧停靠区")
        case .right: String(localized: "右侧停靠区")
        case .bottom: String(localized: "底部停靠区")
        }
        setAccessibilityLabel(name)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private static func button(symbol: String) -> NSButton {
        let button = NSButton(image: NSImage(systemSymbolName: symbol, accessibilityDescription: nil) ?? NSImage(), target: nil, action: nil)
        button.isBordered = false
        button.bezelStyle = .accessoryBarAction
        button.symbolConfiguration = .init(pointSize: 11, weight: .regular)
        button.contentTintColor = Theme.text2
        button.frame.size = CGSize(width: 22, height: 22)
        button.widthAnchor.constraint(equalToConstant: 22).isActive = true
        button.heightAnchor.constraint(equalToConstant: 22).isActive = true
        return button
    }

    nonisolated override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.backgroundColor = Theme.ground.cgColor
        headerLine.backgroundColor = Theme.line.cgColor
    }

    func tab(_ panel: PanelID) -> DockTabView? {
        tabs[panel]
    }

    private var area: DockArea { dock.dockLayout[edge] }
    /// 标签页形式下显示的面板。
    private var current: PanelID? { dock.dockLayout.currentTab(in: edge) }

    /// 按布局摆放可见的面板。
    func render() {
        items = dock.dockLayout.visiblePanels(in: edge).compactMap { id in
            DockPanels.type(id).flatMap { type in dock.panels[id].map { Item(type: type, view: $0.view) } }
        }
        let style = area.style
        let ids = Set(items.map(\.type.id))
        tabs = tabs.filter { ids.contains($0.key) }
        for item in items {
            if let existing = tabs[item.type.id] {
                existing.update(type: item.type)
            } else {
                tabs[item.type.id] = makeTab(item.type)
            }
        }

        subviews.forEach { $0.removeFromSuperview() }
        split.subviews.forEach { $0.removeFromSuperview() }
        parts = []
        switch style {
        case .tabs:
            headerLine.isHidden = false
            for item in items {
                let tab = tabs[item.type.id]!
                tab.isSelected = item.type.id == current
                addSubview(tab)
            }
            addSubview(controls)
            if let item = items.first(where: { $0.type.id == current }) {
                item.view.autoresizingMask = [.width, .height]
                addSubview(item.view)
            }
        case .split:
            headerLine.isHidden = true
            split.frame = bounds
            addSubview(split)
            for (index, item) in items.enumerated() {
                let tab = tabs[item.type.id]!
                tab.isSelected = false
                let part = PanelFrameView(tab: tab, content: item.view, accessory: index == 0 ? controls : nil, isFloating: false)
                parts.append(part)
                split.addSubview(part)
            }
            needsWeights = true
        }
        needsLayout = true
    }

    private func makeTab(_ type: DockPanelType) -> DockTabView {
        let tab = DockTabView(type: type)
        let panel = type.id
        tab.onSelect = { [weak self] in self?.dock.perform { $0.selecting(panel) } }
        tab.onDragBegan = { [weak self] in
            guard let dock = self?.dock else { return }
            dock.coordinator.beginDrag(panel, from: dock)
        }
        tab.onDragEnded = { [weak self] point, accepted, cancelled in
            self?.dock.coordinator.endDrag(panel, at: point, accepted: accepted, cancelled: cancelled)
        }
        tab.contextMenu = { [weak self] in
            guard let dock = self?.dock else { return nil }
            return dock.coordinator.menu(for: panel, in: dock)
        }
        return tab
    }

    override func layout() {
        super.layout()
        switch area.style {
        case .tabs:
            let height = Self.headerHeight
            controls.frame = CGRect(x: bounds.width - 26, y: (height - 22) / 2, width: 22, height: 22)
            // 标签放不下时等分可用宽度。
            let available = max(bounds.width - 34 - 8, 0)
            let wanted = items.map { tabs[$0.type.id]!.fittingWidth }
            let total = wanted.reduce(0, +) + CGFloat(max(items.count - 1, 0)) * 2
            let scale = total > available && total > 0 ? available / total : 1
            var x: CGFloat = 8
            for (item, width) in zip(items, wanted) {
                let tab = tabs[item.type.id]!
                tab.frame = CGRect(x: x, y: 4, width: floor(width * scale), height: 22)
                x = tab.frame.maxX + 2
            }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            headerLine.frame = CGRect(x: 0, y: height - 0.5, width: bounds.width, height: 0.5)
            CATransaction.commit()
            if let item = items.first(where: { $0.type.id == current }) {
                item.view.frame = CGRect(x: 0, y: height, width: bounds.width, height: max(bounds.height - height, 0))
            }
        case .split:
            split.frame = bounds
            if needsWeights, bounds.height > 0 {
                needsWeights = false
                applyWeights()
            }
        }
    }

    /// 按比例设置各格的高度。
    private func applyWeights() {
        isApplyingWeights = true
        defer { isApplyingWeights = false }
        guard parts.count > 1 else { return }
        split.adjustSubviews()
        let values = items.map { area.weights[$0.type.id] ?? 1 }
        let sum = values.reduce(0, +)
        let available = split.bounds.height - split.dividerThickness * CGFloat(parts.count - 1)
        var position: CGFloat = 0
        for index in 0..<(parts.count - 1) {
            position += available * values[index] / sum
            split.setPosition(position, ofDividerAt: index)
            position += split.dividerThickness
        }
    }

    // MARK: 放置

    /// 放到区内某一点时的位置（可见面板中的序号）与指示：标签行上是标签之间的竖线，
    /// 标签页形式的内容区是整个区（放在最后），上下分割时是格与格之间的横线。
    func dropTarget(at point: NSPoint) -> (index: Int, indicator: NSRect, isZone: Bool) {
        switch area.style {
        case .tabs:
            guard point.y < Self.headerHeight else { return (items.count, bounds, true) }
            let frames = items.map { tabs[$0.type.id]!.frame }
            let index = frames.filter { $0.midX < point.x }.count
            let x = index < frames.count ? frames[index].minX - 2 : (frames.last?.maxX ?? 8) + 1
            return (index, CGRect(x: x, y: 4, width: 2, height: 22), false)
        case .split:
            let frames = parts.map(\.frame)
            let index = frames.filter { $0.midY < point.y }.count
            let y = index < frames.count ? frames[index].minY : (frames.last?.maxY ?? 0)
            return (index, CGRect(x: 0, y: min(max(y - 2, 0), bounds.height - 4), width: bounds.width, height: 4), false)
        }
    }

    // MARK: 动作

    @objc private func showOptions(_ sender: NSButton) {
        optionsMenu().popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 2), in: sender)
    }

    /// 标签页时列出当前面板的选项；上下分割时每个面板一个子菜单。最后是这个区的分割和隐藏。
    func optionsMenu() -> NSMenu {
        let menu = NSMenu()
        for item in dock.coordinator.panelToggles(for: edge, in: dock) { menu.addItem(item) }
        menu.addItem(.separator())
        let shown = area.style == .tabs ? items.filter { $0.type.id == current } : items
        for item in shown {
            guard let panel = dock.panels[item.type.id] else { continue }
            let target: NSMenu
            if area.style == .tabs {
                target = menu
            } else {
                let parent = NSMenuItem(title: item.type.title, action: nil, keyEquivalent: "")
                target = NSMenu()
                parent.submenu = target
                menu.addItem(parent)
            }
            panel.addOptions(to: target)
            target.addItem(.separator())
            for entry in dock.coordinator.menu(for: item.type.id, in: dock).items {
                entry.menu?.removeItem(entry)
                target.addItem(entry)
            }
            if target === menu { menu.addItem(.separator()) }
        }
        if area.style != .tabs { menu.addItem(.separator()) }
        let edge = edge
        let dock = dock
        menu.addItem(MenuAction(area.style == .tabs ? String(localized: "改为上下分割") : String(localized: "改为标签页")) {
            dock.perform { $0.togglingStyle(edge) }
        }.item)
        menu.addItem(MenuAction(String(localized: "隐藏停靠区")) {
            dock.perform { $0.togglingArea(edge) }
        }.item)
        Theme.applyMenuFont(to: menu)
        return menu
    }

    // MARK: NSSplitViewDelegate

    func splitView(_ splitView: NSSplitView, constrainMinCoordinate proposedMinimumPosition: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat {
        splitView.subviews[dividerIndex].frame.minY + PanelFrameView.splitHeaderHeight + 40
    }

    func splitView(_ splitView: NSSplitView, constrainMaxCoordinate proposedMaximumPosition: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat {
        splitView.subviews[dividerIndex + 1].frame.maxY - PanelFrameView.splitHeaderHeight - 40 - splitView.dividerThickness
    }

    func splitViewDidResizeSubviews(_ notification: Notification) {
        // 只记录用户拖动分隔线；程序设置位置时由标志排除。
        guard !isApplyingWeights, DockSplitView.isUserDrag(notification) else { return }
        var values: [PanelID: Double] = [:]
        for (item, part) in zip(items, parts) {
            values[item.type.id] = Double(part.frame.height)
        }
        dock.perform(render: false) { $0.reweighting(edge, values) }
    }
}

/// 带标题条的面板：标题条上是可拖动的标签，右端可以放按钮，下方是面板内容。
///
/// 上下分割的每一格（标签靠左，第一格的右端是停靠区的按钮）和浮动面板（标签居中，右端是“停靠”按钮）都用它。
@MainActor
final class PanelFrameView: NSView {
    static let splitHeaderHeight: CGFloat = 26
    static let floatingHeaderHeight: CGFloat = 30

    private let tab: DockTabView
    private let content: NSView
    /// 按自己的 frame 宽度靠右摆放。
    private let accessory: NSView?
    private let isFloating: Bool
    private let line = CALayer()

    init(tab: DockTabView, content: NSView, accessory: NSView?, isFloating: Bool) {
        self.tab = tab
        self.content = content
        self.accessory = accessory
        self.isFloating = isFloating
        super.init(frame: .zero)
        wantsLayer = true
        layer?.addSublayer(line)
        addSubview(tab)
        content.autoresizingMask = [.width, .height]
        addSubview(content)
        if let accessory { addSubview(accessory) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    nonisolated override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { true }
    override var mouseDownCanMoveWindow: Bool { true }

    override func updateLayer() {
        layer?.backgroundColor = Theme.ground.cgColor
        line.backgroundColor = Theme.line.cgColor
    }

    override func layout() {
        super.layout()
        let height = isFloating ? Self.floatingHeaderHeight : Self.splitHeaderHeight
        let y = (height - 22) / 2
        if isFloating {
            // 左侧是窗口的关闭按钮，标签居中。
            let width = min(tab.fittingWidth, bounds.width - 60)
            tab.frame = CGRect(x: (bounds.width - width) / 2, y: y, width: width, height: 22)
        } else {
            tab.frame = CGRect(x: 6, y: y, width: min(tab.fittingWidth, bounds.width - 64), height: 22)
        }
        if let accessory {
            let width = accessory.frame.width
            accessory.frame = CGRect(x: bounds.width - width - (isFloating ? 8 : 4), y: y, width: width, height: 22)
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        line.frame = CGRect(x: 0, y: height - 0.5, width: bounds.width, height: 0.5)
        CATransaction.commit()
        content.frame = CGRect(x: 0, y: height, width: bounds.width, height: max(bounds.height - height, 0))
    }
}
