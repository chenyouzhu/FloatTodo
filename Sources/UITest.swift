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
        step("结束") {
            let last = self.store.items.last
            self.check(last?.title == "p1" && last?.urgent == false && last?.category == nil,
                       "小旗只管一条，下一条恢复普通：\(last?.title ?? "-") \(last?.urgent ?? false)")
            self.key(53, "\u{1b}")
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

    private func runNext() {
        guard !steps.isEmpty else {
            print(failures == 0 ? "UITEST PASS" : "UITEST FAILED (\(failures))")
            exit(failures == 0 ? 0 : 1)
        }
        let (name, body) = steps.removeFirst()
        print("· \(name)")
        body()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in self?.runNext() }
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

    private func key(_ keyCode: UInt16, _ characters: String) {
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            guard let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [],
                                               timestamp: ProcessInfo.processInfo.systemUptime,
                                               windowNumber: panel.windowNumber, context: nil,
                                               characters: characters, charactersIgnoringModifiers: characters,
                                               isARepeat: false, keyCode: keyCode) else { continue }
            NSApp.postEvent(event, atStart: false)
        }
    }
}
