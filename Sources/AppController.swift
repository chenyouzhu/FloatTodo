import AppKit
import SwiftUI
import Combine
import ServiceManagement

final class AppController: NSObject, NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate {
    /// 调试用：把界面渲染成一张图片后退出（不碰真实数据和设置）。
    struct Snapshot {
        var path: String
        var collapsed: Bool
        /// "dark" / "light"；nil 表示跟随系统。
        var appearance: String?
        /// 启动后等多久再截图（秒）。
        var delay: TimeInterval = 0.8
        /// 打开类型设置。
        var editTags = false
        /// 只看一部分待办：类型名，或 "urgent"。
        var filter: String?
        /// 让第几条未完成的待办显示鼠标移上去时的按钮。
        var hoverRow: Int?
        /// 截图的高度（不给就是默认大小）。
        var height: CGFloat?
        /// 打开改到期时间的小卡片："draft" 是输入栏的那一条，数字是第几条未完成的待办。
        var dueEdit: String?
        /// 不截浮窗，改截别的窗口："summary" 每周小结，"hotkey" 快捷键设置。
        var view: String?
        /// 每周小结看哪一周：0 本周，-1 上周。
        var summaryOffset = 0
        /// 「AI 安排」窗口里放一份示例结果。
        var planDemo = false
        /// 打开加子项的输入框：标题以这几个字开头的那条待办（或子项）下面。
        var subCompose: String?
    }

    /// 「AI 安排」用的东西：Key 存在钥匙串的哪个名字下；调试时可以直接给一个 Key、把接口换成本机的模拟服务。
    struct AIOptions {
        var keychainService = AIKeychain.service
        var testKey: String?
        var testEndpoint: String?
    }

    private enum Keys {
        static let collapsed = "collapsed"
        static let pinned = "pinned"
        static let expandedHeight = "expandedHeight"
        static let dueSound = "dueSound"
    }
    /// 记住浮窗位置用的名字。调试、自测时用另一个，不动正在用的那一份。
    private var frameName: String { defaults === UserDefaults.standard ? "FloatTodoPanel" : "FloatTodoPanelDebug" }

    let store: TodoStore
    private let planner: TimePlannerSource
    private let ai: AIMonitor
    private let system: SystemMonitor
    private let snapshot: Snapshot?
    private let uiTest: Bool
    /// 启动时要不要登记全局快捷键（调试、自测时不登记，免得和正在用的那一份抢）。
    private let registerHotKey: Bool
    private let ui = UIState()
    var uiForTest: UIState { ui }
    private let defaults: UserDefaults
    private(set) var panel: FloatingPanel!
    private var statusItem: NSStatusItem?
    private var timer: Timer?
    private var uiTestRunner: UITest?
    private var terminateSignal: DispatchSourceSignal?
    private var dueTimer: Timer?
    private var lastDueCheck = Date()
    private var storeWatch: AnyCancellable?
    private let hotKey = GlobalHotKey()
    /// 用快捷键把浮窗叫出来之前它是什么样子（隐藏着、收起着），用完好恢复。
    private var summonRestore: (hidden: Bool, collapsed: Bool)?
    private var summaryWindow: NSWindow?
    private var summaryModel: SummaryModel?
    private var hotKeyWindow: NSWindow?
    private var hotKeySettings: HotKeySettings?
    private var planWindow: NSWindow?
    private var planSession: PlanSession?
    private var syncWindow: NSWindow?
    /// 同步（没有就是这次运行不同步，比如截图）。
    private let sync: SyncEngine?
    private var syncWatch: AnyCancellable?
    private let aiOptions: AIOptions
    /// 盯着 inbox 文件夹：别的程序（命令行、Claude Code）放进来的待办马上加进清单。
    private var inboxWatch: DispatchSourceFileSystemObject?
    /// 打开小窗口（每周小结、快捷键设置）之前正在用的应用，关掉以后把键盘还给它。
    private var previousApp: NSRunningApplication?

    init(store: TodoStore, planner: TimePlannerSource, ai: AIMonitor, system: SystemMonitor,
         snapshot: Snapshot? = nil, uiTest: Bool = false,
         defaults: UserDefaults = .standard, registerHotKey: Bool = true, aiOptions: AIOptions = AIOptions(),
         sync: SyncEngine? = nil) {
        self.store = store
        self.sync = sync
        self.planner = planner
        self.ai = ai
        self.system = system
        self.snapshot = snapshot
        self.uiTest = uiTest
        self.defaults = defaults
        self.registerHotKey = registerHotKey
        self.aiOptions = aiOptions
        super.init()
    }

    // MARK: 启动

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let forced = snapshot?.appearance {
            NSApp.appearance = NSAppearance(named: forced == "dark" ? .darkAqua : .aqua)
        }
        buildMainMenu()
        wireActions()
        buildPanel()
        if let snapshot {
            // 截别的窗口时，先把它建在屏幕外面。
            var extra: NSWindow?
            if snapshot.view == "summary" {
                extra = makeSummaryWindow()
                summaryModel?.step(snapshot.summaryOffset)
            } else if snapshot.view == "hotkey" {
                extra = makeHotKeyWindow()
            } else if snapshot.view == "sync" {
                extra = makeSyncWindow()
            } else if snapshot.view == "plan" {
                extra = makePlanWindow()
                if snapshot.planDemo {
                    planSession?.text = PlanSession.demoText
                    planSession?.show(PlanSession.demoResult(now: Date()))
                }
            }
            extra?.setFrameOrigin(NSPoint(x: -20000, y: -20000))
            extra?.orderFrontRegardless()
            DispatchQueue.main.asyncAfter(deadline: .now() + snapshot.delay) { [weak self] in
                self?.writeSnapshot(snapshot, window: extra)
            }
            return
        }
        handleTerminateSignal()
        setUpHotKey()
        buildStatusItem()
        ai.onRowsChange = { [weak self] in self?.updateStatusBadge() }
        updateStatusBadge()
        observeEnvironment()
        watchDueTimes()
        watchInbox()
        startSync()
        if uiTest {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
                guard let self else { return }
                let runner = UITest(controller: self)
                self.uiTestRunner = runner
                runner.run()
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// 退出前断开和服务器的连接（服务器那头的小脚本会随之结束）。
    func applicationWillTerminate(_ notification: Notification) {
        system.stop()
        MainActor.assumeIsolated { sync?.stop() }
    }

    /// 被 `kill` 结束时也走正常的退出流程。
    private func handleTerminateSignal() {
        signal(SIGTERM, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        source.setEventHandler { NSApp.terminate(nil) }
        source.resume()
        terminateSignal = source
    }

    /// 应用已在运行时再次打开它（比如从启动台点图标）：把浮窗叫出来。
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showPanel()
        return false
    }

    private func wireActions() {
        ui.toggleCollapsed = { [weak self] in
            guard let self else { return }
            self.setCollapsed(!self.ui.collapsed)
        }
        ui.togglePinned = { [weak self] in self?.togglePinned(nil) }
        ui.toggleLaunchAtLogin = { [weak self] in self?.toggleLaunchAtLogin(nil) }
        ui.hidePanel = { [weak self] in self?.panel.orderOut(nil) }
        ui.openDataFolder = { [weak self] in self?.openDataFolder(nil) }
        ui.quit = { NSApp.terminate(nil) }
        // 截图时不接管键盘：用户可能正在别处打字。
        ui.makeKey = snapshot != nil ? {} : { [weak self] in self?.panel.makeKey() }
        ui.releaseKey = { [weak self] in self?.endSummon() }
        ui.openSummary = { [weak self] in self?.openSummary(nil) }
        ui.openHotKeySettings = { [weak self] in self?.openHotKeySettings(nil) }
        ui.openSync = { [weak self] in self?.openSync(nil) }
        ui.editServers = { [weak self] in self?.editServers(nil) }
        ui.toggleDueSound = { [weak self] in self?.toggleDueSound(nil) }
        ui.openPlanner = { [weak self] text in self?.openPlanner(text: text) }
        ui.caretToEnd = { [weak self] in
            guard let editor = self?.panel.firstResponder as? NSTextView else { return }
            editor.setSelectedRange(NSRange(location: (editor.string as NSString).length, length: 0))
        }
    }

    // MARK: 浮窗

    private func buildPanel() {
        let live = snapshot == nil
        ui.pinned = live ? (defaults.object(forKey: Keys.pinned) as? Bool ?? true) : true
        ui.collapsed = live ? defaults.bool(forKey: Keys.collapsed) : (snapshot?.collapsed ?? false)
        ui.launchAtLogin = live ? (SMAppService.mainApp.status == .enabled) : false

        if let snapshot {
            ui.editCategories = snapshot.editTags
            if snapshot.filter == "urgent" {
                ui.setFilter(.urgent)
            } else if snapshot.filter == "schedule" || snapshot.filter == "due" {
                ui.setFilter(.schedule)
            } else if let name = snapshot.filter, let hit = store.categories.first(where: { $0.name == name }) {
                ui.setFilter(.category(hit.id))
            }
            let pending = store.pending(filter: ui.filter)
            if let n = snapshot.hoverRow, pending.indices.contains(n) { ui.debugHover = pending[n].id }
            if snapshot.dueEdit == "draft" {
                var due = DueDate(Date()).adding(days: 1)
                due.minuteOfDay = 14 * 60
                due.endMinuteOfDay = 16 * 60
                ui.draftDue = due
                ui.dueEditing = .draft
            } else if let n = snapshot.dueEdit.flatMap({ Int($0) }), pending.indices.contains(n) {
                if pending[n].due == nil { store.setDue(pending[n].id, DueDate(Date())) }
                ui.dueEditing = .item(pending[n].id)
            }
            if let prefix = snapshot.subCompose {
                func find(_ list: [SubItem]) -> UUID? {
                    for node in list {
                        if node.title.hasPrefix(prefix) { return node.id }
                        if let hit = find(node.children) { return hit }
                    }
                    return nil
                }
                let target = store.items.first { $0.title.hasPrefix(prefix) }?.id
                    ?? store.items.lazy.compactMap { find($0.children) }.first
                if let target {
                    ui.beginSubItem(under: target, store: store)
                    ui.subDraft = "Marker"
                }
            }
        }

        var frame = defaultFrame()
        if let height = snapshot?.height { frame.size.height = min(max(height, Layout.minExpanded.height), Layout.maxSize.height) }
        panel = FloatingPanel(contentRect: frame)
        panel.onCancel = { [weak self] in self?.endSummon() }

        let background: NSView
        if live {
            // 毛玻璃背景，圆角。
            let effect = NSVisualEffectView(frame: NSRect(origin: .zero, size: frame.size))
            effect.material = .popover
            effect.blendingMode = .behindWindow
            effect.state = .active
            effect.maskImage = FloatingPanel.roundedMask(radius: Layout.corner)
            background = effect
        } else {
            // 毛玻璃在离屏截图里画不出来，调试截图用纯色背景代替。
            background = NSView(frame: NSRect(origin: .zero, size: frame.size))
        }

        let host = FirstMouseHostingView(rootView: ContentView(store: store, planner: planner, ai: ai, system: system, ui: ui))
        host.sizingOptions = []
        host.frame = background.bounds
        host.autoresizingMask = [.width, .height]
        background.addSubview(host)
        panel.contentView = background

        panel.level = ui.pinned ? .floating : .normal
        applySizeLimits()

        if live {
            // 记住上次的位置和大小。
            panel.setFrameAutosaveName(frameName)
            fitHeightToState()
            ensureOnScreen()
        } else {
            fitHeightToState()
            panel.setFrameOrigin(NSPoint(x: -20000, y: -20000))
        }
        panel.orderFrontRegardless()
    }

    private func defaultFrame() -> NSRect {
        let visible = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let size = Layout.defaultSize
        return NSRect(x: visible.maxX - size.width - 24,
                      y: visible.maxY - size.height - 24,
                      width: size.width, height: size.height)
    }

    /// 让窗口高度和「收起/展开」状态一致，保持上边缘不动。
    private func fitHeightToState() {
        var frame = panel.frame
        let top = frame.maxY
        if ui.collapsed {
            frame.size.height = Layout.headerHeight
        } else if frame.height < Layout.minExpanded.height {
            frame.size.height = expandedHeight()
        }
        frame.size.width = max(frame.width, ui.collapsed ? Layout.minCollapsedWidth : Layout.minExpanded.width)
        frame.origin.y = top - frame.height
        panel.setFrame(frame, display: true)
    }

    private func expandedHeight() -> CGFloat {
        let saved = CGFloat(defaults.double(forKey: Keys.expandedHeight))
        return saved >= Layout.minExpanded.height ? min(saved, Layout.maxSize.height) : Layout.defaultSize.height
    }

    private func applySizeLimits() {
        if ui.collapsed {
            panel.minSize = NSSize(width: Layout.minCollapsedWidth, height: Layout.headerHeight)
            panel.maxSize = NSSize(width: Layout.maxSize.width, height: Layout.headerHeight)
        } else {
            panel.minSize = Layout.minExpanded
            panel.maxSize = Layout.maxSize
        }
    }

    private func setCollapsed(_ collapsed: Bool) {
        guard collapsed != ui.collapsed else { return }
        var frame = panel.frame
        let top = frame.maxY
        if collapsed {
            defaults.set(Double(frame.height), forKey: Keys.expandedHeight)
            frame.size.height = Layout.headerHeight
        } else {
            frame.size.height = expandedHeight()
            frame.size.width = max(frame.width, Layout.minExpanded.width)
        }
        frame.origin.y = top - frame.height
        // 展开时如果下边会伸出屏幕，就整体往上挪一点。
        if !collapsed, let visible = (panel.screen ?? NSScreen.main)?.visibleFrame, frame.minY < visible.minY {
            frame.origin.y = min(visible.minY, visible.maxY - frame.height)
        }
        ui.collapsed = collapsed
        defaults.set(collapsed, forKey: Keys.collapsed)
        applySizeLimits()
        panel.setFrame(frame, display: true, animate: snapshot == nil)
        panel.saveFrame(usingName: frameName)
    }

    /// 浮窗如果跑到了所有屏幕外面（比如拔掉了外接显示器），就放回主屏右上角。
    private func ensureOnScreen() {
        let frame = panel.frame
        let reachable = NSScreen.screens.contains { screen in
            let overlap = screen.visibleFrame.intersection(frame)
            return overlap.width >= 60 && overlap.height >= 24
        }
        guard !reachable else { return }
        var fallback = defaultFrame()
        fallback.size.width = frame.width
        fallback.origin.x = ((NSScreen.main ?? NSScreen.screens.first)?.visibleFrame.maxX ?? 1440) - fallback.width - 24
        let top = fallback.maxY
        fallback.size.height = frame.height
        fallback.origin.y = top - fallback.height
        panel.setFrame(fallback, display: true)
    }

    private func showPanel() {
        ensureOnScreen()
        panel.orderFrontRegardless()
    }

    // MARK: 菜单栏图标

    private func buildStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            let image = NSImage(systemSymbolName: "checklist", accessibilityDescription: "浮窗待办")
            image?.isTemplate = true
            button.image = image
            button.imagePosition = .imageLeading
            button.toolTip = "浮窗待办"
        }
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        statusItem = item
    }

    /// 浮窗被隐藏时也能看到：菜单栏图标旁边显示还没看过的 AI 提醒数量。
    private func updateStatusBadge() {
        let count = ai.isVisible ? ai.alertCount : 0
        statusItem?.button?.title = count > 0 ? " \(count)" : ""
        statusItem?.button?.toolTip = count > 0 ? "浮窗待办：\(count) 个 AI 对话有新进展" : "浮窗待办"
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        add(menu, panel.isVisible ? "隐藏浮窗" : "显示浮窗", #selector(togglePanel(_:)))
        add(menu, ui.collapsed ? "展开" : "收起", #selector(toggleCollapsedFromMenu(_:)))
        menu.addItem(.separator())
        add(menu, "始终置顶", #selector(togglePinned(_:))).state = ui.pinned ? .on : .off
        add(menu, "开机自动启动", #selector(toggleLaunchAtLogin(_:))).state = ui.launchAtLogin ? .on : .off
        if TimePlannerSource.isInstalled {
            add(menu, "显示 TimePlanner 今日日程", #selector(togglePlanner(_:))).state = planner.enabled ? .on : .off
        }
        if ai.isAvailable {
            add(menu, "显示 AI 对话", #selector(toggleAI(_:))).state = ai.enabled ? .on : .off
            add(menu, "AI 对话结束时响一声", #selector(toggleAISound(_:))).state = ai.soundEnabled ? .on : .off
        }
        add(menu, "显示资源监控", #selector(toggleSystem(_:))).state = system.enabled ? .on : .off
        add(menu, "编辑服务器列表…", #selector(editServers(_:)))
        menu.addItem(.separator())
        add(menu, "AI 安排…", #selector(openPlannerFromMenu(_:)))
        add(menu, "每周小结…", #selector(openSummary(_:)))
        add(menu, ui.hotKeyLabel.isEmpty ? "全局快捷键…" : "全局快捷键（\(ui.hotKeyLabel)）…", #selector(openHotKeySettings(_:)))
        add(menu, "待办到点时响一声", #selector(toggleDueSound(_:))).state = ui.dueSound ? .on : .off
        menu.addItem(.separator())
        add(menu, "清除已完成", #selector(clearCompleted(_:)))
        add(menu, "打开数据文件夹", #selector(openDataFolder(_:)))
        menu.addItem(.separator())
        add(menu, "退出浮窗待办", #selector(quit(_:)))
    }

    @discardableResult
    private func add(_ menu: NSMenu, _ title: String, _ action: Selector) -> NSMenuItem {
        let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
        item.target = self
        return item
    }

    @objc private func togglePanel(_ sender: Any?) {
        if panel.isVisible { panel.orderOut(nil) } else { showPanel() }
    }

    @objc private func toggleCollapsedFromMenu(_ sender: Any?) {
        if !panel.isVisible { showPanel() }
        setCollapsed(!ui.collapsed)
    }

    @objc private func togglePinned(_ sender: Any?) {
        ui.pinned.toggle()
        defaults.set(ui.pinned, forKey: Keys.pinned)
        panel.level = ui.pinned ? .floating : .normal
    }

    @objc private func toggleLaunchAtLogin(_ sender: Any?) {
        let service = SMAppService.mainApp
        do {
            if service.status == .enabled {
                try service.unregister()
            } else {
                try service.register()
            }
        } catch {
            let alert = NSAlert()
            alert.messageText = "无法更改开机自动启动"
            alert.informativeText = "\(error.localizedDescription)\n\n也可以在「系统设置 → 通用 → 登录项」里手动添加「浮窗待办」。"
            NSApp.activate(ignoringOtherApps: true)
            alert.runModal()
        }
        ui.launchAtLogin = service.status == .enabled
    }

    @objc private func togglePlanner(_ sender: Any?) {
        planner.enabled.toggle()
    }

    @objc private func toggleAI(_ sender: Any?) {
        ai.enabled.toggle()
    }

    @objc private func toggleAISound(_ sender: Any?) {
        ai.soundEnabled.toggle()
    }

    @objc private func toggleSystem(_ sender: Any?) {
        system.enabled.toggle()
    }

    @objc private func toggleDueSound(_ sender: Any?) {
        ui.dueSound.toggle()
        defaults.set(ui.dueSound, forKey: Keys.dueSound)
    }

    /// 服务器列表是数据文件夹里的 servers.json：每台一个名字加一个 ssh 主机名。改完重新打开浮窗待办生效。
    @objc private func editServers(_ sender: Any?) {
        _ = SystemMonitor.loadServers(directory: store.directory)   // 文件不存在时先生成默认的
        SystemMonitor.writeServersGuide(directory: store.directory)
        let files = [SystemMonitor.serversGuideFile(in: store.directory), SystemMonitor.serversFile(in: store.directory)]
        let editor = URL(fileURLWithPath: "/System/Applications/TextEdit.app")
        NSWorkspace.shared.open(files, withApplicationAt: editor, configuration: NSWorkspace.OpenConfiguration())
    }

    @objc private func clearCompleted(_ sender: Any?) {
        store.clearCompleted()
    }

    @objc private func openDataFolder(_ sender: Any?) {
        try? FileManager.default.createDirectory(at: store.directory, withIntermediateDirectories: true)
        NSWorkspace.shared.open(store.directory)
    }

    @objc private func quit(_ sender: Any?) {
        NSApp.terminate(nil)
    }

    // MARK: 全局快捷键

    private func setUpHotKey() {
        hotKey.onPress = { [weak self] in self?.hotKeyPressed() }
        NotificationCenter.default.addObserver(self, selector: #selector(panelLostKey(_:)),
                                               name: NSWindow.didResignKeyNotification, object: panel)
        guard registerHotKey, let combo = KeyCombo.load(defaults) else { return }
        if hotKey.register(combo) {
            ui.hotKeyLabel = combo.label
        } else {
            NSLog("FloatTodo: 全局快捷键 %@ 没有登记上（可能被别的应用占用了）", combo.label)
        }
    }

    /// 按下全局快捷键：把浮窗叫出来，光标放进输入栏；已经在浮窗里打字时再按一次，回到刚才的样子。
    func hotKeyPressed() {
        if panel.isVisible && panel.isKeyWindow {
            endSummon()
        } else {
            summon()
        }
    }

    private func summon() {
        if summonRestore == nil {
            summonRestore = (hidden: !panel.isVisible, collapsed: ui.collapsed)
        }
        let restore = summonRestore
        if !panel.isVisible { showPanel() }
        if ui.collapsed { setCollapsed(false) }
        // 浮窗是「不激活应用」的面板：可以直接接管键盘，正在用的应用还留在前台。
        panel.orderFrontRegardless()
        panel.makeKey()
        summonRestore = restore
        ui.focusAdd += 1
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self, self.panel.isKeyWindow, !(self.panel.firstResponder is NSTextView) else { return }
            self.ui.focusAdd += 1
        }
    }

    /// 把键盘还给之前的应用；如果浮窗是用快捷键叫出来的，恢复它之前的样子。
    private func endSummon() {
        let restore = summonRestore
        summonRestore = nil
        panel.releaseKey()
        guard let restore else { return }
        if restore.collapsed { setCollapsed(true) }
        if restore.hidden { panel.orderOut(nil) }
    }

    /// 用鼠标点到别处去了：浮窗就保持现在的样子，不再恢复。
    @objc private func panelLostKey(_ sender: Any?) {
        summonRestore = nil
    }

    /// 换一个快捷键并保存；nil 是停用。登记不上时返回 false，什么都不改。
    private func applyHotKey(_ combo: KeyCombo?) -> Bool {
        guard let combo else {
            hotKey.unregister()
            KeyCombo.save(nil, to: defaults)
            ui.hotKeyLabel = ""
            return true
        }
        guard hotKey.register(combo) else { return false }
        KeyCombo.save(combo, to: defaults)
        ui.hotKeyLabel = combo.label
        return true
    }

    private func makeHotKeyWindow() -> NSWindow {
        if let hotKeyWindow { return hotKeyWindow }
        let settings = HotKeySettings(combo: snapshot == nil ? hotKey.combo : .standard)
        settings.apply = { [weak self] combo in self?.applyHotKey(combo) ?? false }
        settings.suspend = { [weak self] in self?.hotKey.unregister() }
        let window = UtilityWindow.make(title: "全局快捷键", size: NSSize(width: 360, height: 230), resizable: false)
        let host = NSHostingView(rootView: HotKeySettingsView(settings: settings))
        window.contentView = host
        window.setContentSize(host.fittingSize)
        window.center()
        window.delegate = self
        hotKeySettings = settings
        hotKeyWindow = window
        return window
    }

    @objc private func openHotKeySettings(_ sender: Any?) {
        present(makeHotKeyWindow())
    }

    func windowWillClose(_ notification: Notification) {
        guard let closing = notification.object as? NSWindow else { return }
        // 快捷键窗口关掉时，如果正录到一半，就恢复原来的快捷键。
        if closing === hotKeyWindow { hotKeySettings?.cancelRecording() }
        // 小窗口都关掉以后，把键盘还给之前在用的应用（不然焦点会落到浮窗上）。
        if closing === planWindow { planSession?.cancel() }
        if closing === syncWindow { MainActor.assumeIsolated { sync?.closePairing() } }
        let stillOpen = [summaryWindow, hotKeyWindow, planWindow, syncWindow].contains { $0 != nil && $0 !== closing && $0?.isVisible == true }
        guard !stillOpen else { return }
        DispatchQueue.main.async { [weak self] in self?.returnToPreviousApp() }
    }

    private func present(_ window: NSWindow) {
        if !NSApp.isActive { previousApp = NSWorkspace.shared.frontmostApplication }
        // 系统不一定马上同意把这个应用切到前台，所以先保证窗口本身排到最前面看得见；
        // 就算没切过来，点一下窗口也就过来了。
        window.orderFrontRegardless()
        NSApp.activate(ignoringOtherApps: true)
        window.makeKey()
    }

    private func returnToPreviousApp() {
        let previous = previousApp
        previousApp = nil
        if panel.isKeyWindow { panel.releaseKey() }
        if let previous, !previous.isTerminated, previous != NSRunningApplication.current {
            NSApp.yieldActivation(to: previous)
            previous.activate()
        } else {
            NSApp.deactivate()
        }
    }

    // MARK: 每周小结

    private func makeSummaryWindow() -> NSWindow {
        if let summaryWindow { return summaryWindow }
        let model = SummaryModel(store: store)
        let window = UtilityWindow.make(title: "每周小结", size: NSSize(width: 380, height: 580), resizable: true)
        let host = NSHostingView(rootView: SummaryView(model: model))
        host.sizingOptions = [.minSize, .maxSize]
        window.contentView = host
        window.setContentSize(NSSize(width: 380, height: 580))
        window.center()
        window.delegate = self
        summaryModel = model
        summaryWindow = window
        return window
    }

    @objc private func openSummary(_ sender: Any?) {
        let window = makeSummaryWindow()
        if !window.isVisible { summaryModel?.showThisWeek() }
        present(window)
    }

    // MARK: AI 安排

    private func makePlanWindow() -> NSWindow {
        if let planWindow { return planWindow }
        let session = PlanSession(store: store, defaults: defaults, keychainService: aiOptions.keychainService,
                                  testKey: aiOptions.testKey, testEndpoint: aiOptions.testEndpoint)
        session.onAdded = { [weak self] items in self?.plannedItemsAdded(items, source: nil) }
        let window = UtilityWindow.make(title: "AI 安排", size: NSSize(width: 440, height: 600), resizable: true)
        let host = NSHostingView(rootView: PlanView(session: session))
        host.sizingOptions = [.minSize, .maxSize]
        window.contentView = host
        window.setContentSize(NSSize(width: 440, height: 600))
        window.center()
        window.delegate = self
        planSession = session
        planWindow = window
        return window
    }

    /// 打开「AI 安排」窗口；从输入栏带了一段话过来的话，直接开始问。
    func openPlanner(text: String?) {
        let window = makePlanWindow()
        present(window)
        planSession?.start(with: text)
    }

    @objc private func openPlannerFromMenu(_ sender: Any?) {
        openPlanner(text: nil)
    }

    /// 新加了一批待办（AI 安排的，或者 inbox 里来的）：在浮窗上说一声。
    private func plannedItemsAdded(_ items: [TodoItem], source: String?) {
        guard !items.isEmpty else { return }
        let now = Date()
        let later = items.filter { $0.isLater(now) }.count
        var text = (source.map { "\($0)加了" } ?? "加了") + " \(items.count) 条待办"
        if later > 0 { text += "，其中 \(later) 条安排在以后（点「日程」可以看）" }
        ui.showNotice(text + "。", seconds: 6)
    }

    // MARK: 别的程序交过来的待办

    private func watchInbox() {
        collectInbox()
        let folder = PlanInbox.folder(in: store.directory)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let fd = open(folder.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename], queue: .main)
        source.setEventHandler { [weak self] in
            // 文件可能还在改名，稍等一下再读。
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { self?.collectInbox() }
        }
        source.setCancelHandler { close(fd) }
        source.resume()
        inboxWatch = source
    }

    private func collectInbox() {
        let added = PlanInbox.collect(into: store)
        if !added.isEmpty { plannedItemsAdded(added, source: "从命令行") }
    }

    // MARK: 主菜单（只为了让输入框里的复制粘贴快捷键可用）

    private func buildMainMenu() {
        let main = NSMenu()
        let appItem = NSMenuItem()
        appItem.submenu = NSMenu()
        main.addItem(appItem)

        let editItem = NSMenuItem()
        let edit = NSMenu(title: "编辑")
        edit.addItem(withTitle: "撤销", action: Selector(("undo:")), keyEquivalent: "z")
        let redo = edit.addItem(withTitle: "重做", action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(.separator())
        edit.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "拷贝", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit
        main.addItem(editItem)
        NSApp.mainMenu = main
    }

    // MARK: 日期变化、屏幕变化

    private func observeEnvironment() {
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(dayMayHaveChanged(_:)),
                           name: .NSCalendarDayChanged, object: nil)
        center.addObserver(self, selector: #selector(screensChanged(_:)),
                           name: NSApplication.didChangeScreenParametersNotification, object: nil)
        center.addObserver(self, selector: #selector(panelFrameChanged(_:)),
                           name: NSWindow.didMoveNotification, object: panel)
        center.addObserver(self, selector: #selector(panelFrameChanged(_:)),
                           name: NSWindow.didEndLiveResizeNotification, object: panel)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(dayMayHaveChanged(_:)),
                                                          name: NSWorkspace.didWakeNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(didWake(_:)),
                                                          name: NSWorkspace.didWakeNotification, object: nil)
        timer = Timer.scheduledTimer(timeInterval: 60, target: self,
                                     selector: #selector(dayMayHaveChanged(_:)), userInfo: nil, repeats: true)
        timer?.tolerance = 10
    }

    @objc private func dayMayHaveChanged(_ sender: Any?) {
        DispatchQueue.main.async { [weak self] in
            self?.store.rolloverIfNeeded()
            self?.planner.reload()
            self?.checkDue()
            if self?.inboxWatch != nil { self?.collectInbox() }
        }
    }

    // MARK: 待办到点提醒

    /// 写了几点的待办：到点时浮窗边框闪几下，可以响一声。除了每分钟查一次，还在最近的那个时刻准点查。
    private func watchDueTimes() {
        ui.dueSound = defaults.object(forKey: Keys.dueSound) as? Bool ?? true
        lastDueCheck = Date()
        storeWatch = store.$items.receive(on: DispatchQueue.main).sink { [weak self] _ in
            self?.scheduleDueTimer()
        }
        scheduleDueTimer()
    }

    private func scheduleDueTimer() {
        dueTimer?.invalidate()
        dueTimer = nil
        guard let next = store.nextDueMoment(after: Date()) else { return }
        let timer = Timer(fire: next.addingTimeInterval(0.2), interval: 0, repeats: false) { [weak self] _ in
            self?.checkDue()
        }
        timer.tolerance = 1
        RunLoop.main.add(timer, forMode: .common)
        dueTimer = timer
    }

    private func checkDue() {
        let now = Date()
        let fired = store.becameDue(after: lastDueCheck, upTo: now)
        lastDueCheck = now
        ui.now = now
        if !fired.isEmpty {
            NSLog("FloatTodo: 有 %d 条待办到点了", fired.count)
            ui.dueFlash += 1
            if ui.dueSound && !uiTest { NSSound(named: NSSound.Name("Ping"))?.play() }
        }
        scheduleDueTimer()
    }

    /// 睡醒后网络要过几秒才恢复，稍等一下再重连服务器。
    @objc private func didWake(_ sender: Any?) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
            self?.system.reconnect()
            MainActor.assumeIsolated { self?.sync?.syncNow() }
        }
    }

    // MARK: 同步

    /// 连着同步的话开始工作；菜单里「同步」后面显示现在的状态。
    private func startSync() {
        guard let sync else { return }
        MainActor.assumeIsolated {
            syncWatch = sync.$phase.combineLatest(sync.$config).receive(on: DispatchQueue.main).sink { [weak self] phase, config in
                MainActor.assumeIsolated {
                    self?.ui.syncLabel = config == nil ? "" : SyncEngine.shortLabel(phase)
                }
            }
            if !uiTest { sync.start() }
        }
    }

    private func makeSyncWindow() -> NSWindow? {
        if let syncWindow { return syncWindow }
        guard let sync else { return nil }
        let window = UtilityWindow.make(title: "同步", size: NSSize(width: 440, height: 420), resizable: false)
        let host = NSHostingController(rootView: SyncSettingsView(sync: sync))
        host.sizingOptions = [.preferredContentSize]
        window.contentViewController = host
        window.center()
        window.delegate = self
        syncWindow = window
        return window
    }

    @objc private func openSync(_ sender: Any?) {
        guard let window = makeSyncWindow() else { return }
        present(window)
    }

    @objc private func screensChanged(_ sender: Any?) {
        if panel.isVisible { ensureOnScreen() }
    }

    @objc private func panelFrameChanged(_ sender: Any?) {
        panel.saveFrame(usingName: frameName)
    }

    // MARK: 界面自测用

    var isCollapsed: Bool { ui.collapsed }
    var planWindowForTest: NSWindow? { planWindow }
    var planSessionForTest: PlanSession? { planSession }
    func setCollapsedForTest(_ collapsed: Bool) { setCollapsed(collapsed) }

    /// 像从菜单里点开一样，打开「每周小结」（"summary"）、「AI 安排」（"plan"）或「全局快捷键」（"hotkey"）窗口。
    func openWindowForTest(_ name: String) -> NSWindow? {
        if name == "summary" {
            openSummary(nil)
            return summaryWindow
        }
        if name == "plan" {
            openPlanner(text: nil)
            return planWindow
        }
        if name == "sync" {
            openSync(nil)
            return syncWindow
        }
        openHotKeySettings(nil)
        return hotKeyWindow
    }

    // MARK: 调试截图

    private func writeSnapshot(_ snapshot: Snapshot, window: NSWindow? = nil) {
        // 默认截浮窗；给了别的窗口就截那个窗口的内容（没有圆角）。
        guard let host = window?.contentView ?? panel.contentView?.subviews.first else { exit(2) }
        let corner: CGFloat = window == nil ? Layout.corner : 0
        (window?.contentView ?? panel.contentView)?.layoutSubtreeIfNeeded()
        let bounds = host.bounds
        // 不管现在用的是什么屏幕，都按 Retina（2 倍）渲染，截图在高分屏上也清楚。
        let scale: CGFloat = 2
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil,
                                         pixelsWide: Int(bounds.width * scale), pixelsHigh: Int(bounds.height * scale),
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { exit(2) }
        rep.size = bounds.size
        if let bitmap = rep.bitmapData {
            memset(bitmap, 0, rep.bytesPerRow * rep.pixelsHigh)
        }
        host.effectiveAppearance.performAsCurrentDrawingAppearance {
            host.cacheDisplay(in: bounds, to: rep)
        }

        guard let canvas = NSBitmapImageRep(bitmapDataPlanes: nil,
                                            pixelsWide: rep.pixelsWide, pixelsHigh: rep.pixelsHigh,
                                            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { exit(2) }
        canvas.size = bounds.size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: canvas)
        let isDark = host.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        (isDark ? NSColor(white: 0.16, alpha: 1) : NSColor(white: 0.95, alpha: 1)).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: corner, yRadius: corner).fill()
        rep.draw(in: bounds, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        NSGraphicsContext.restoreGraphicsState()

        guard let data = canvas.representation(using: .png, properties: [:]) else { exit(2) }
        do {
            try data.write(to: URL(fileURLWithPath: snapshot.path))
            print("snapshot \(rep.pixelsWide)x\(rep.pixelsHigh) -> \(snapshot.path)")
            exit(0)
        } catch {
            print("snapshot failed: \(error)")
            exit(2)
        }
    }
}
