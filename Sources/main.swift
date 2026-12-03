import AppKit

let arguments = CommandLine.arguments
// 和服务器的连接断开时，往管道里写东西不该让整个应用退出。
signal(SIGPIPE, SIG_IGN)

// 调试入口：--selftest 跑数据逻辑自检；--snapshot <png> 把界面渲染成图片。
if arguments.contains("--selftest") {
    exit(SelfTest.run() ? 0 : 1)
}

if let i = arguments.firstIndex(of: "--tp-dump"), arguments.indices.contains(i + 1) {
    let result = TimePlannerSource.read(url: URL(fileURLWithPath: arguments[i + 1]), now: Date())
    print("status: \(result.status)  generatedAt: \(result.generatedAt.map { "\($0)" } ?? "-")  today: \(result.items.count)")
    for item in result.items {
        print("  \(item.completed ? "✓" : "·") \(item.timeLabel)  \(item.title.prefix(10))…  \(item.colorHex ?? "")")
    }
    exit(0)
}

if let i = arguments.firstIndex(of: "--ai-dump") {
    let home = arguments.indices.contains(i + 1) ? URL(fileURLWithPath: arguments[i + 1], isDirectory: true)
        : FileManager.default.homeDirectoryForCurrentUser
    AIMonitor.dump(home: home)
    exit(0)
}

// 调试用：`--hotkey-check [秒数]` 向系统登记默认的全局快捷键，报告有没有登记上；
// 给了秒数就再等这么久，看按下时有没有收到。
if let i = arguments.firstIndex(of: "--hotkey-check") {
    let seconds = arguments.indices.contains(i + 1) ? (TimeInterval(arguments[i + 1]) ?? 0) : 0
    let hotKey = GlobalHotKey()
    var received = 0
    hotKey.onPress = { received += 1 }
    guard hotKey.register(.standard) else {
        print("HOTKEY 登记失败：\(KeyCombo.standard.label)")
        exit(1)
    }
    print("HOTKEY 已登记：\(KeyCombo.standard.label)")
    // 不经过键盘，自己发一个「快捷键被按下」的事件，看接收的路通不通。
    let sent = hotKey.sendPressForTest()
    RunLoop.main.run(until: Date().addingTimeInterval(0.3))
    print(sent && received == 1 ? "HOTKEY 模拟按下：收到了" : "HOTKEY 模拟按下：没有收到（sent=\(sent) received=\(received)）")
    guard sent, received == 1 else { exit(1) }
    guard seconds > 0 else { exit(0) }
    hotKey.onPress = {
        print("HOTKEY PRESSED")
        exit(0)
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + seconds) {
        print("HOTKEY 等了 \(Int(seconds)) 秒，没有收到按键")
        exit(3)
    }
    NSApplication.shared.run()
}

var snapshot: AppController.Snapshot?
let store: TodoStore

if let i = arguments.firstIndex(of: "--snapshot"), arguments.indices.contains(i + 1) {
    snapshot = AppController.Snapshot(path: arguments[i + 1],
                                      collapsed: arguments.contains("--collapsed"),
                                      appearance: arguments.contains("--dark") ? "dark"
                                          : (arguments.contains("--light") ? "light" : nil))
    if let d = arguments.firstIndex(of: "--snapshot-delay"), arguments.indices.contains(d + 1),
       let seconds = TimeInterval(arguments[d + 1]) {
        snapshot?.delay = seconds
    }
    // 待办类型相关的调试选项：--tags-edit 打开类型设置；--filter <类型名|urgent> 只看一部分；
    // --hover-row <n> 让第 n 条显示鼠标移上去时的按钮；--drag-tint 把能拖动窗口的区域涂色。
    snapshot?.editTags = arguments.contains("--tags-edit")
    if let f = arguments.firstIndex(of: "--filter"), arguments.indices.contains(f + 1) {
        snapshot?.filter = arguments[f + 1]
    }
    if let h = arguments.firstIndex(of: "--hover-row"), arguments.indices.contains(h + 1) {
        snapshot?.hoverRow = Int(arguments[h + 1])
    }
    if let h = arguments.firstIndex(of: "--snapshot-height"), arguments.indices.contains(h + 1), let value = Double(arguments[h + 1]) {
        snapshot?.height = CGFloat(value)
    }
    // 到期时间相关：--due-edit <draft|n> 打开改到期时间的小卡片；--filter due 只看到期的；--no-due 示例里不带到期时间。
    if let d = arguments.firstIndex(of: "--due-edit"), arguments.indices.contains(d + 1) {
        snapshot?.dueEdit = arguments[d + 1]
    }
    // 截别的窗口：--view summary（每周小结，--summary-demo 造一份示例历史，--summary-offset -1 看上周）
    // 或 --view hotkey（快捷键设置）。
    if let v = arguments.firstIndex(of: "--view"), arguments.indices.contains(v + 1) {
        snapshot?.view = arguments[v + 1]
    }
    if let o = arguments.firstIndex(of: "--summary-offset"), arguments.indices.contains(o + 1), let value = Int(arguments[o + 1]) {
        snapshot?.summaryOffset = value
    }
    WindowDragArea.debugTint = arguments.contains("--drag-tint")
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("FloatTodo-snapshot-\(UUID().uuidString)", isDirectory: true)
    store = TodoStore(directory: directory)
    if !arguments.contains("--empty") {
        func id(_ prefix: String) -> UUID { store.items.first { $0.title.hasPrefix(prefix) }!.id }
        if arguments.contains("--more-tags") {
            store.addCategory(name: "组会")
            store.addCategory(name: "课程")
            store.addCategory(name: "生活")
        }
        if arguments.contains("--no-tags") {
            store.add("回复导师的邮件")
            store.add("整理今天的实验记录")
            store.add("订购下周要用的试剂，顺便确认一下上次那批抗体到货了没有")
        } else {
            store.add("回复导师的邮件")
            store.add("整理今天的实验记录 #实验")
            store.add("订购下周要用的试剂，顺便确认一下上次那批抗体到货了没有 #实验")
            store.add("回复审稿意见第二轮 #文章")
            store.add("改 Figure 3 的配色 #文章 !!")
            store.add("跑 Western blot，下午三点前上样", category: "experiment", urgent: true)
            if arguments.contains("--more-tags") { store.add("准备周五组会的幻灯片 #组会") }
        }
        store.add("读一篇文献", category: "paper")
        store.add("预约共聚焦显微镜", category: "experiment")
        if !arguments.contains("--no-due") {
            store.setDue(id("回复导师"), DueDate(Date()))
            if !arguments.contains("--no-tags") {
                store.rename(id("跑 Western"), to: "跑 Western blot，下午三点前上样 @明天15:00")
                store.setDue(id("回复审稿"), DueDate(Date()).adding(days: -1))
            }
        }
        store.setDaily(id("整理"), true)
        store.setDaily(id("读一篇"), true)
        store.toggle(id("读一篇"))
        store.toggle(id("预约"))
        if arguments.contains("--summary-demo") {
            try? WeekSummary.demoHistory(now: Date()).write(to: store.historyURL, atomically: true, encoding: .utf8)
        }
    }
} else if let i = arguments.firstIndex(of: "--data-dir"), arguments.indices.contains(i + 1) {
    // 调试用：把数据放在指定文件夹，不碰真实清单。
    store = TodoStore(directory: URL(fileURLWithPath: arguments[i + 1], isDirectory: true))
} else {
    store = TodoStore()
}

// TimePlanner 连接。调试时可以用 --tp-file 指向一份模拟数据；截图和界面自测默认不连。
let showPlannerKey = "showTimePlanner"
let isTestRun = snapshot != nil || arguments.contains("--uitest") || arguments.contains("--data-dir")
let planner: TimePlannerSource
if let i = arguments.firstIndex(of: "--tp-file"), arguments.indices.contains(i + 1) {
    planner = TimePlannerSource(fileURL: URL(fileURLWithPath: arguments[i + 1]), enabled: true)
} else if isTestRun {
    planner = TimePlannerSource(enabled: false)
} else {
    let enabled = UserDefaults.standard.object(forKey: showPlannerKey) as? Bool ?? true
    planner = TimePlannerSource(enabled: enabled)
    planner.onEnabledChange = { UserDefaults.standard.set($0, forKey: showPlannerKey) }
}

// AI 对话监控（Claude / Codex / Antigravity）。截图和界面自测默认不开；调试时：
//   --ai-demo 显示几行示例；--ai-home <目录> 读一份模拟的用户目录；--ai-live 读真实记录。
let showAIKey = "showAISessions"
let aiSoundKey = "aiSessionSound"
let ai: AIMonitor
if arguments.contains("--ai-demo") {
    ai = AIMonitor(demo: AIMonitor.demoRows(now: Date()))
} else if let i = arguments.firstIndex(of: "--ai-home"), arguments.indices.contains(i + 1) {
    ai = AIMonitor(home: URL(fileURLWithPath: arguments[i + 1], isDirectory: true), enabled: true, soundEnabled: false, silent: true)
} else if isTestRun {
    ai = AIMonitor(enabled: arguments.contains("--ai-live"), soundEnabled: false, silent: true)
} else {
    ai = AIMonitor(enabled: UserDefaults.standard.object(forKey: showAIKey) as? Bool ?? true,
                   soundEnabled: UserDefaults.standard.object(forKey: aiSoundKey) as? Bool ?? true)
    ai.onEnabledChange = { UserDefaults.standard.set($0, forKey: showAIKey) }
    ai.onSoundChange = { UserDefaults.standard.set($0, forKey: aiSoundKey) }
}

// 资源监控：本机 CPU / 内存 / 磁盘 + 服务器。截图和界面自测默认不开；调试时：
//   --sys-demo 显示示例；--sys-local 只看本机；--sys-live 连真实的服务器。
let showSystemKey = "showSystemMonitor"
let system: SystemMonitor
if arguments.contains("--sys-demo") {
    system = SystemMonitor(demo: SystemMonitor.demoMachines(now: Date()))
} else if isTestRun {
    let live = arguments.contains("--sys-live")
    system = SystemMonitor(servers: live ? SystemMonitor.loadServers(directory: TodoStore.defaultDirectory) : [],
                           enabled: live || arguments.contains("--sys-local"))
} else {
    system = SystemMonitor(servers: SystemMonitor.loadServers(directory: store.directory),
                           enabled: UserDefaults.standard.object(forKey: showSystemKey) as? Bool ?? true)
    system.onEnabledChange = { UserDefaults.standard.set($0, forKey: showSystemKey) }
}

system.debugExpandAll = arguments.contains("--sys-expand")

let app = NSApplication.shared
// 调试、自测时用另一份设置，也不登记全局快捷键（--hotkey-live 除外），免得影响正在用的那一份。
let controller = AppController(store: store, planner: planner, ai: ai, system: system,
                               snapshot: snapshot, uiTest: arguments.contains("--uitest"),
                               defaults: isTestRun ? (UserDefaults(suiteName: "local.floattodo.debug") ?? .standard) : .standard,
                               registerHotKey: !isTestRun || arguments.contains("--hotkey-live"))
app.delegate = controller
// 平时不占程序坞；--regular 仅调试用（让自动化测试工具能找到这个应用）。
app.setActivationPolicy(arguments.contains("--regular") ? .regular : .accessory)
app.run()
