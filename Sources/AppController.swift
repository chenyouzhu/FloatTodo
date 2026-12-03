import AppKit
import SwiftUI
import ServiceManagement

final class AppController: NSObject, NSApplicationDelegate, NSMenuDelegate {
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
    }

    private enum Keys {
        static let collapsed = "collapsed"
        static let pinned = "pinned"
        static let expandedHeight = "expandedHeight"
    }
    private static let frameName = "FloatTodoPanel"

    let store: TodoStore
    private let planner: TimePlannerSource
    private let ai: AIMonitor
    private let system: SystemMonitor
    private let snapshot: Snapshot?
    private let uiTest: Bool
    private let ui = UIState()
    private let defaults = UserDefaults.standard
    private(set) var panel: FloatingPanel!
    private var statusItem: NSStatusItem?
    private var timer: Timer?
    private var uiTestRunner: UITest?
    private var terminateSignal: DispatchSourceSignal?

    init(store: TodoStore, planner: TimePlannerSource, ai: AIMonitor, system: SystemMonitor,
         snapshot: Snapshot? = nil, uiTest: Bool = false) {
        self.store = store
        self.planner = planner
        self.ai = ai
        self.system = system
        self.snapshot = snapshot
        self.uiTest = uiTest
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
            DispatchQueue.main.asyncAfter(deadline: .now() + snapshot.delay) { [weak self] in
                self?.writeSnapshot(snapshot)
            }
            return
        }
        handleTerminateSignal()
        buildStatusItem()
        ai.onRowsChange = { [weak self] in self?.updateStatusBadge() }
        updateStatusBadge()
        observeEnvironment()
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
        ui.makeKey = { [weak self] in self?.panel.makeKey() }
        ui.releaseKey = { [weak self] in self?.panel.releaseKey() }
        ui.editServers = { [weak self] in self?.editServers(nil) }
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
            } else if let name = snapshot.filter, let hit = store.categories.first(where: { $0.name == name }) {
                ui.setFilter(.category(hit.id))
            }
            let pending = store.pending(filter: ui.filter)
            if let n = snapshot.hoverRow, pending.indices.contains(n) { ui.debugHover = pending[n].id }
        }

        var frame = defaultFrame()
        if let height = snapshot?.height { frame.size.height = min(max(height, Layout.minExpanded.height), Layout.maxSize.height) }
        panel = FloatingPanel(contentRect: frame)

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
            panel.setFrameAutosaveName(Self.frameName)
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
        panel.saveFrame(usingName: Self.frameName)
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
        }
    }

    /// 睡醒后网络要过几秒才恢复，稍等一下再重连服务器。
    @objc private func didWake(_ sender: Any?) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in self?.system.reconnect() }
    }

    @objc private func screensChanged(_ sender: Any?) {
        if panel.isVisible { ensureOnScreen() }
    }

    @objc private func panelFrameChanged(_ sender: Any?) {
        panel.saveFrame(usingName: Self.frameName)
    }

    // MARK: 调试截图

    private func writeSnapshot(_ snapshot: Snapshot) {
        guard let host = panel.contentView?.subviews.first else { exit(2) }
        panel.contentView?.layoutSubtreeIfNeeded()
        let bounds = host.bounds
        guard let rep = host.bitmapImageRepForCachingDisplay(in: bounds) else { exit(2) }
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
        NSBezierPath(roundedRect: bounds, xRadius: Layout.corner, yRadius: Layout.corner).fill()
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
