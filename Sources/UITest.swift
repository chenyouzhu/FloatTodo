import AppKit

/// 界面自测：`FloatTodo --uitest --data-dir <临时文件夹>`。
/// 往真实的浮窗里投递模拟的鼠标、键盘事件，检查输入、勾选、修改这几条路径，然后退出。
final class UITest {
    private let controller: AppController
    private var steps: [(String, () -> Void)] = []
    private var failures = 0

    private var panel: FloatingPanel { controller.panel }
    private var store: TodoStore { controller.store }

    init(controller: AppController) {
        self.controller = controller
    }

    func run() {
        guard store.items.isEmpty else {
            print("UITEST 需要一个空的 --data-dir")
            exit(2)
        }
        let rowX: CGFloat = 70          // 一行里文字的位置
        let checkX: CGFloat = 21        // 勾选圆圈的位置
        let filterBar: CGFloat = 26     // 待办上方那排筛选标签的高度
        func rowY(_ index: Int) -> CGFloat { panel.frame.height - (44 + filterBar + 28 * CGFloat(index) + 14) }
        func fieldCenter() -> NSPoint? {
            guard let field = self.textFields().first else { return nil }
            return field.convert(NSPoint(x: field.bounds.midX, y: field.bounds.midY), to: nil)
        }

        step("准备") {
            // 上一次自测如果半路中断，可能留在收起的状态。
            if self.controller.isCollapsed { self.controller.setCollapsedForTest(false) }
        }
        step("启动后不抢键盘焦点") {
            self.check(self.panel.isVisible && !self.panel.isKeyWindow, "浮窗可见，且没有抢走键盘焦点")
        }
        step("点击输入框") {
            guard let field = self.textFields().first else { return self.check(false, "找到输入框") }
            self.click(field.convert(NSPoint(x: field.bounds.midX, y: field.bounds.midY), to: nil))
        }
        step("输入并回车") {
            self.check(self.panel.isKeyWindow, "点进输入框后浮窗接管键盘")
            self.check(self.panel.firstResponder is NSTextView, "输入框进入编辑状态")
            self.type("abc")
            self.key(36, "\r")
        }
        step("连续输入第二条") {
            self.check(self.titles() == ["abc"], "回车后添加了第一条：\(self.titles())")
            self.check(self.panel.firstResponder is NSTextView, "添加后光标还在输入框里，可以接着输入")
            self.type("第二条")
            self.key(36, "\r")
        }
        step("按 Esc 交还键盘") {
            self.check(self.titles() == ["abc", "第二条"], "添加了第二条（中文）：\(self.titles())")
            self.key(53, "\u{1b}")
        }
        step("浮窗不是当前窗口时直接点勾选") {
            self.check(!self.panel.isKeyWindow && self.panel.isVisible, "按 Esc 后键盘焦点交还，浮窗仍然显示")
            // 拖一条待办只是排序，不能带着整个浮窗走：窗口只能从标题栏和清单下方的空白处拖动。
            self.check(!self.panel.isMovableByWindowBackground, "不会因为按住任意位置就拖动整个浮窗")
            self.check(!self.isDragArea(NSPoint(x: rowX, y: rowY(0))) && !self.isDragArea(NSPoint(x: rowX, y: rowY(1)))
                       && !self.isDragArea(NSPoint(x: checkX, y: rowY(1))), "待办所在的行不是拖动窗口的区域")
            self.check(self.isDragArea(NSPoint(x: 80, y: self.panel.frame.height - 19)), "标题栏可以拖动浮窗")
            let blankY: CGFloat = 60        // 输入栏上方一点
            if self.panel.frame.height - blankY > 44 + filterBar + 28 * 2 + 12 {
                self.check(self.isDragArea(NSPoint(x: 80, y: blankY)), "清单下方的空白处可以拖动浮窗")
            } else {
                print("  --    浮窗太矮，清单下方没有空白，跳过这一项")
            }
            self.click(NSPoint(x: checkX, y: rowY(0)))
        }
        step("点文字进入修改") {
            self.check(self.titles() == ["第二条", "✓abc"], "第一下点击就勾掉了第一条：\(self.titles())")
            self.check(!self.panel.isKeyWindow, "勾选不会抢键盘焦点")
            self.click(NSPoint(x: rowX, y: rowY(0)))
        }
        step("在末尾补字并回车") {
            self.check(self.panel.isKeyWindow && self.panel.firstResponder is NSTextView, "点文字后进入修改状态")
            self.type("X")
            self.key(36, "\r")
        }
        step("取消勾选") {
            self.check(self.titles() == ["第二条X", "✓abc"], "修改时光标在末尾，原文字保留：\(self.titles())")
            // 已完成那一行在「已完成」小标题下面。
            let doneRowY = self.panel.frame.height - (44 + filterBar + 28 + 24 + 14)
            self.click(NSPoint(x: checkX, y: doneRowY))
        }
        step("点输入栏右边的小旗") {
            self.check(self.titles() == ["第二条X", "abc"], "再点一下取消勾选：\(self.titles())")
            guard let center = fieldCenter() else { return self.check(false, "找到输入框") }
            // 小旗在输入栏的最右边。
            self.click(NSPoint(x: self.panel.frame.width - 24, y: center.y))
        }
        step("点回输入框") {
            guard let center = fieldCenter() else { return self.check(false, "找到输入框") }
            self.click(center)
        }
        step("输入带类型标记的一条") {
            self.type("u1 #实验")
            self.key(36, "\r")
        }
        step("再加一条普通的") {
            let last = self.store.items.last
            self.check(last?.title == "u1" && last?.urgent == true && last?.category == "experiment",
                       "点了小旗的那条是紧急的，「#实验」归到了实验：\(last?.title ?? "-") \(last?.urgent ?? false) \(last?.category ?? "-")")
            self.type("p1")
            self.key(36, "\r")
        }
        step("按 Esc 交还键盘") {
            let last = self.store.items.last
            self.check(last?.title == "p1" && last?.urgent == false && last?.category == nil,
                       "小旗只管一条，下一条恢复普通：\(last?.title ?? "-") \(last?.urgent ?? false)")
            self.key(53, "\u{1b}")
        }

        // 全局快捷键：这里不真的按键盘，直接调用按下快捷键时走的那段逻辑。
        step("按全局快捷键") {
            self.check(!self.panel.isKeyWindow, "按快捷键之前，浮窗没有键盘焦点")
            self.controller.hotKeyPressed()
        }
        step("叫出来以后直接打字") {
            self.check(self.panel.isKeyWindow && self.panel.firstResponder is NSTextView, "按快捷键后光标直接在输入栏里")
            self.type("hk1 @明天")
            self.key(36, "\r")
        }
        step("再按一次快捷键") {
            let last = self.store.items.last
            self.check(last?.title == "hk1" && last?.due == DueDate(Date()).adding(days: 1),
                       "打字、回车加上了一条，「@明天」成了到期时间：\(last?.title ?? "-") \(last?.due?.string ?? "-")")
            self.controller.hotKeyPressed()
        }
        step("先把浮窗收起") {
            self.check(!self.panel.isKeyWindow && self.panel.isVisible && !self.controller.isCollapsed,
                       "再按一次：键盘交还，浮窗还是原来的样子")
            self.controller.setCollapsedForTest(true)
        }
        step("收起时按快捷键") {
            self.check(self.controller.isCollapsed, "浮窗收起了")
            self.controller.hotKeyPressed()
        }
        step("展开后打字") {
            self.check(!self.controller.isCollapsed && self.panel.isKeyWindow && self.panel.firstResponder is NSTextView,
                       "收起时按快捷键：自动展开，光标在输入栏里")
            self.type("hk2")
            self.key(36, "\r")
        }
        step("按 Esc") {
            self.check(self.store.items.last?.title == "hk2", "又加上了一条：\(self.store.items.last?.title ?? "-")")
            self.key(53, "\u{1b}")
        }
        step("把浮窗隐藏") {
            self.check(self.controller.isCollapsed && !self.panel.isKeyWindow && self.panel.isVisible,
                       "按 Esc：键盘交还，浮窗恢复成收起")
            self.panel.orderOut(nil)
        }
        step("隐藏时按快捷键") {
            self.check(!self.panel.isVisible, "浮窗隐藏了")
            self.controller.hotKeyPressed()
        }
        step("再按一次，回到隐藏") {
            self.check(self.panel.isVisible && !self.controller.isCollapsed && self.panel.isKeyWindow
                       && self.panel.firstResponder is NSTextView, "隐藏时按快捷键：浮窗出现并展开，光标在输入栏里")
            self.controller.hotKeyPressed()
        }
        step("恢复原样") {
            self.check(!self.panel.isVisible && self.controller.isCollapsed, "再按一次：浮窗又隐藏了，下次出来还是收起的")
            self.panel.orderFrontRegardless()
            self.controller.setCollapsedForTest(false)
        }
        // 子项：在一条待办下面加子项，回车接着加，Tab 放到上一项下面，⇧Tab 回到上一级，Esc 结束。
        let ui = controller.uiForTest
        var subParent: UUID?
        func subTree(_ list: [SubItem]) -> String {
            list.map { $0.title + ($0.children.isEmpty ? "" : "(" + subTree($0.children) + ")") }.joined(separator: ",")
        }
        func subNow() -> String { subParent.map { subTree(self.store.subChildren(of: $0)) } ?? "-" }
        step("给一条待办加子项") {
            self.check(self.panel.isVisible && !self.controller.isCollapsed && !self.panel.isKeyWindow, "浮窗展开着，不占键盘")
            subParent = self.store.items.first { $0.title == "p1" }?.id
            guard let parent = subParent else { return self.check(false, "找到 p1") }
            ui.beginSubItem(under: parent, store: self.store)
        }
        step("输入第一个子项") {
            self.check(self.panel.isKeyWindow && self.panel.firstResponder is NSTextView, "加子项的输入框拿到了光标")
            self.type("s1")
            self.key(36, "\r")
        }
        step("按 Tab") {
            self.check(subNow() == "s1", "回车加上了子项：\(subNow())")
            self.check(self.panel.firstResponder is NSTextView && ui.subComposer != nil, "加完光标还在输入框里，可以接着输入")
            self.key(48, "\t")
        }
        step("缩进后输入两项") {
            let s1 = self.store.subChildren(of: subParent ?? UUID()).first?.id
            self.check(s1 != nil && ui.subComposer?.parent == s1 && self.panel.firstResponder is NSTextView,
                       "按 Tab：输入框缩进到 s1 下面，光标还在")
            self.type("t1")
            self.key(36, "\r")
            self.type("t2")
            self.key(36, "\r")
        }
        step("按 ⇧Tab") {
            self.check(subNow() == "s1(t1,t2)", "缩进后加的是 s1 的子项：\(subNow())")
            self.key(48, "\u{19}", modifiers: .shift)
        }
        step("回到上一级再加一项") {
            self.check(ui.subComposer?.parent == subParent && self.panel.firstResponder is NSTextView,
                       "按 ⇧Tab：输入框回到上一级")
            self.type("s2")
            self.key(36, "\r")
        }
        step("再按 Tab，缩进到 s2 下面") {
            self.check(subNow() == "s1(t1,t2),s2", "回到上一级后加在 s1 后面：\(subNow())")
            self.key(48, "\u{19}", modifiers: .shift)
            self.key(48, "\t")
        }
        step("加第三级") {
            let s2 = self.store.subChildren(of: subParent ?? UUID()).last?.id
            self.check(s2 != nil && ui.subComposer?.parent == s2, "已经在最上一级时 ⇧Tab 不动；Tab 缩进到 s2 下面")
            self.type("u1")
            self.key(36, "\r")
            self.key(48, "\t")
        }
        step("按 Esc 结束") {
            let s2 = self.store.subChildren(of: subParent ?? UUID()).last?.id
            self.check(subNow() == "s1(t1,t2),s2(u1)" && ui.subComposer?.parent == s2 && self.panel.firstResponder is NSTextView,
                       "第三级下面不能再缩进（连同待办最多三级）：\(subNow())")
            self.key(53, "\u{1b}")
        }
        step("勾掉全部子项") {
            self.check(ui.subComposer == nil && !self.panel.isKeyWindow, "按 Esc：输入框收起，键盘交还")
            let parent = self.store.items.first { $0.id == subParent }
            self.check(parent?.subProgress.total == 3 && parent?.done == false, "待办下面 3 个最末一级的子项，还没做完")
            func leaves(_ list: [SubItem]) -> [UUID] { list.flatMap { $0.children.isEmpty ? [$0.id] : leaves($0.children) } }
            for id in leaves(self.store.subChildren(of: subParent ?? UUID())) { self.store.toggleSub(id) }
        }
        step("恢复") {
            let parent = self.store.items.first { $0.id == subParent }
            self.check(parent?.done == true, "子项都勾完了，待办自动勾上")
            if let parent { self.store.toggle(parent.id) }
        }
        // AI 安排：在输入栏写一段话，按 ⌘↩ 交给「AI 安排」窗口。
        // 启动时给了 --ai-key 和 --ai-endpoint（本机的模拟服务）的话，接着测问 AI、加进清单；没给就只测窗口。
        var countBeforeAI = 0
        step("叫出输入栏") {
            self.check(self.panel.isVisible && !self.controller.isCollapsed && !self.panel.isKeyWindow, "浮窗恢复成展开的，不占键盘")
            countBeforeAI = self.store.items.count
            self.controller.hotKeyPressed()
        }
        step("写一段话，按 ⌘↩") {
            self.check(self.panel.isKeyWindow && self.panel.firstResponder is NSTextView, "光标在输入栏里")
            self.type("明天上午跑胶")
            self.key(36, "\r", modifiers: .command)
        }
        step("「AI 安排」窗口打开了") {
            let window = self.controller.planWindowForTest
            let session = self.controller.planSessionForTest
            self.check(window?.isVisible == true && window?.title == "AI 安排" && self.isFrontmostOrdinaryWindow(window),
                       "按 ⌘↩ 打开了「AI 安排」窗口，排在最前面")
            self.check(session?.text == "明天上午跑胶" && self.store.items.count == countBeforeAI,
                       "写的话带到了窗口里，没有当成一条待办加进清单")
            if session?.canRunForTest == true {
                self.check(session?.isRunning == true || !(session?.drafts.isEmpty ?? true), "有 Key：直接开始问 AI")
            } else {
                self.check(session?.isRunning == false && session?.showSettings == true, "没有 Key：不发请求，展开设置让填 Key")
            }
        }
        wait("等 AI 回答", timeout: 20) {
            guard let session = self.controller.planSessionForTest, session.canRunForTest else { return true }
            return !session.isRunning
        }
        step("加进浮窗") {
            guard let session = self.controller.planSessionForTest, session.canRunForTest else { return }
            self.check(session.drafts.count == 2 && session.note?.isEmpty == false && session.phase == .done,
                       "AI 拆出了 2 条，还有一句说明：\(session.drafts.map(\.task.title)) \(session.phase)")
            if session.drafts.count == 2 { session.drafts[1].include = false }
            session.apply()
            let added = Array(self.store.items.filter { !$0.done }.suffix(1))
            self.check(self.store.items.count == countBeforeAI + 1 && added.first?.title == "跑胶"
                       && added.first?.due?.string.hasSuffix("09:00-11:00") == true && added.first?.isLater(Date()) == true,
                       "只加了勾上的那条，时间是明天 9–11 点：\(added.map { "\($0.title) \($0.due?.string ?? "-")" })")
            self.check(session.drafts.isEmpty && session.text.isEmpty && session.added?.contains("1 条") == true,
                       "加完以后窗口清空，说一声加了几条")
        }
        var opened: NSWindow?
        step("关掉「AI 安排」") {
            opened = self.controller.planWindowForTest
            opened?.performClose(nil)
        }
        // 另外两个小窗口：能打开；关掉以后键盘还给之前在用的应用，不落到浮窗上。
        step("打开每周小结") {
            self.check(opened?.isVisible == false && !NSApp.isActive && !self.panel.isKeyWindow,
                       "关掉「AI 安排」后，键盘还给了之前的应用：active=\(NSApp.isActive) panelKey=\(self.panel.isKeyWindow)")
            opened = self.controller.openWindowForTest("summary")
        }
        step("关掉每周小结") {
            // 系统不一定同意一个后台应用自己切到前台（真的用鼠标点菜单时一般会同意），
            // 所以这里只要求窗口看得见、排在别的应用的窗口前面。
            self.check(opened?.isVisible == true && opened?.title == "每周小结" && self.isFrontmostOrdinaryWindow(opened),
                       "每周小结窗口打开了，排在最前面（应用\(NSApp.isActive ? "已经" : "还没")切到前台）")
            opened?.performClose(nil)
        }
        step("打开快捷键设置") {
            self.check(opened?.isVisible == false && !NSApp.isActive && !self.panel.isKeyWindow,
                       "关掉每周小结后，键盘还给了之前的应用：active=\(NSApp.isActive) panelKey=\(self.panel.isKeyWindow)")
            opened = self.controller.openWindowForTest("hotkey")
        }
        step("按 Esc 关掉快捷键设置") {
            self.check(opened?.isVisible == true && opened?.title == "全局快捷键" && self.isFrontmostOrdinaryWindow(opened),
                       "快捷键设置窗口打开了，排在最前面（应用\(NSApp.isActive ? "已经" : "还没")切到前台）")
            opened?.cancelOperation(nil)
        }
        step("结束") {
            self.check(opened?.isVisible == false && !NSApp.isActive && !self.panel.isKeyWindow,
                       "关掉快捷键设置后，键盘也还回去了：active=\(NSApp.isActive) panelKey=\(self.panel.isKeyWindow)")
            self.check(self.panel.isVisible && !self.controller.isCollapsed, "测完后浮窗是展开的")
        }
        waitUntilUserIdle(deadline: Date().addingTimeInterval(180))
    }

    /// 测试会让浮窗短暂接管键盘。等用户停下打字几秒再开始，免得吞掉用户正在敲的字。
    private func waitUntilUserIdle(deadline: Date) {
        let sinceKey = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .keyDown)
        if sinceKey >= 4 {
            runNext()
        } else if Date() > deadline {
            print("UITEST SKIPPED：用户一直在打字，没有找到空档")
            exit(3)
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                self?.waitUntilUserIdle(deadline: deadline)
            }
        }
    }

    // MARK: 步骤调度

    private func step(_ name: String, _ body: @escaping () -> Void) {
        steps.append((name, body))
    }

    /// 等到条件成立（最多等 timeout 秒）再走下一步。
    private func wait(_ name: String, timeout: TimeInterval, until condition: @escaping () -> Bool) {
        step(name) { [weak self] in self?.hold = (condition, Date().addingTimeInterval(timeout)) }
    }

    private var hold: (condition: () -> Bool, deadline: Date)?
    private var pausedForUser = false
    private let pauseDeadline = Date().addingTimeInterval(300)

    private func runNext() {
        if let hold {
            guard !hold.condition() && Date() < hold.deadline else {
                if !hold.condition() { check(false, "等了太久，条件还没成立") }
                self.hold = nil
                return runNext()
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in self?.runNext() }
            return
        }
        guard !steps.isEmpty else {
            print(failures == 0 ? "UITEST PASS" : "UITEST FAILED (\(failures))")
            exit(failures == 0 ? 0 : 1)
        }
        // 用户正在打字（真的键盘，不是测试自己发的）：先停一停，免得把用户的字吞进来、测试结果也被打乱。
        let sinceKey = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .keyDown)
        if sinceKey < 2, Date() < pauseDeadline {
            if !pausedForUser { print("  --    用户在打字，等一下再继续") }
            pausedForUser = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.runNext() }
            return
        }
        pausedForUser = false
        let (name, body) = steps.removeFirst()
        print("· \(name)")
        body()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.runNext() }
    }

    private func check(_ condition: Bool, _ message: String) {
        if condition {
            print("  ok    \(message)")
        } else {
            failures += 1
            print("  FAIL  \(message)")
        }
    }

    private func titles() -> [String] {
        store.items.map { ($0.done ? "✓" : "") + $0.title }
    }

    // MARK: 模拟事件

    private func textFields() -> [NSTextField] {
        var found: [NSTextField] = []
        func walk(_ view: NSView) {
            if let field = view as? NSTextField, field.isEditable { found.append(field) }
            view.subviews.forEach(walk)
        }
        if let root = panel.contentView { walk(root) }
        return found
    }

    /// 屏幕上所有应用的普通窗口里，最前面的那个是不是它。
    private func isFrontmostOrdinaryWindow(_ window: NSWindow?) -> Bool {
        guard let window,
              let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
        else { return false }
        // 列表是从前往后排的；第 0 层是普通窗口（浮窗、菜单栏这些在更高的层）。
        let front = list.first { ($0[kCGWindowLayer as String] as? Int) == 0 }
        return (front?[kCGWindowNumber as String] as? Int) == window.windowNumber
    }

    /// 这个位置按下鼠标会不会拖动整个浮窗。
    private func isDragArea(_ pointInWindow: NSPoint) -> Bool {
        panel.contentView?.hitTest(pointInWindow) is WindowDragArea.DragView
    }

    private func click(_ pointInWindow: NSPoint) {
        for (type, pressure) in [(NSEvent.EventType.leftMouseDown, Float(1)), (.leftMouseUp, Float(0))] {
            guard let event = NSEvent.mouseEvent(with: type, location: pointInWindow, modifierFlags: [],
                                                 timestamp: ProcessInfo.processInfo.systemUptime,
                                                 windowNumber: panel.windowNumber, context: nil,
                                                 eventNumber: 0, clickCount: 1, pressure: pressure) else { continue }
            NSApp.postEvent(event, atStart: false)
        }
    }

    private func type(_ text: String) {
        for character in text {
            key(0, String(character))
        }
    }

    private func key(_ keyCode: UInt16, _ characters: String, modifiers: NSEvent.ModifierFlags = []) {
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            guard let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: modifiers,
                                               timestamp: ProcessInfo.processInfo.systemUptime,
                                               windowNumber: panel.windowNumber, context: nil,
                                               characters: characters, charactersIgnoringModifiers: characters,
                                               isARepeat: false, keyCode: keyCode) else { continue }
            NSApp.postEvent(event, atStart: false)
        }
    }
}
