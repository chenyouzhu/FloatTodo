import Foundation

/// 数据逻辑自检：`FloatTodo --selftest`。全程只用临时文件夹，不碰真实数据。
enum SelfTest {
    static func run() -> Bool {
        var failures = 0
        func check(_ condition: Bool, _ message: String) {
            if condition {
                print("  ok    \(message)")
            } else {
                failures += 1
                print("  FAIL  \(message)")
            }
        }

        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("FloatTodo-selftest-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: root) }

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        func date(_ day: Int, _ hour: Int) -> Date {
            calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour))!
        }
        var now = date(2, 9)
        let clock: () -> Date = { now }
        func titles(_ store: TodoStore) -> [String] { store.items.map { ($0.done ? "✓" : "") + $0.title } }
        func id(_ store: TodoStore, _ title: String) -> UUID { store.items.first { $0.title == title }!.id }

        // 增删改与排序
        let dir = root.appendingPathComponent("a", isDirectory: true)
        let store = TodoStore(directory: dir, clock: clock)
        check(store.items.isEmpty && store.day == "2026-12-02", "新建时是空清单，日期为今天")
        store.add("  A  ")
        store.add("B")
        store.add("C")
        store.add("   ")
        check(titles(store) == ["A", "B", "C"], "添加会去掉首尾空格，并忽略空白输入")

        store.toggle(id(store, "A"))
        check(titles(store) == ["B", "C", "✓A"], "完成的待办排到后面")
        store.toggle(id(store, "B"))
        check(titles(store) == ["C", "✓B", "✓A"], "刚完成的排在已完成的最上面")
        store.toggle(id(store, "A"))
        check(titles(store) == ["C", "A", "✓B"], "取消完成后回到未完成的最后")
        store.add("D")
        check(titles(store) == ["C", "A", "D", "✓B"], "新待办加在未完成的最后、已完成之前")

        store.rename(id(store, "D"), to: " D2 ")
        check(titles(store) == ["C", "A", "D2", "✓B"], "可以改标题")
        store.add("临时")
        store.rename(id(store, "临时"), to: "  ")
        check(titles(store) == ["C", "A", "D2", "✓B"], "标题改成空白等于删除")

        store.move(id(store, "D2"), onto: id(store, "C"))
        check(titles(store) == ["D2", "C", "A", "✓B"], "拖动排序：往上拖")
        store.move(id(store, "D2"), onto: id(store, "A"))
        check(titles(store) == ["C", "A", "D2", "✓B"], "拖动排序：往下拖")
        store.move(id(store, "C"), onto: id(store, "B"))
        check(titles(store) == ["C", "A", "D2", "✓B"], "不能把未完成的拖进已完成那组")
        store.moveDown(id(store, "C"))
        store.moveUp(id(store, "D2"))
        check(titles(store) == ["A", "D2", "C", "✓B"], "上移 / 下移")
        store.moveDown(id(store, "C"))
        check(titles(store) == ["A", "D2", "C", "✓B"], "下移不会越过分组边界")
        store.moveToTop(id(store, "C"))
        check(titles(store) == ["C", "A", "D2", "✓B"], "移到最前")

        // 存盘后重新读取
        let reopened = TodoStore(directory: dir, clock: clock)
        check(reopened.items == store.items, "重新打开后内容和顺序不变")

        // 每日整理
        store.setDaily(id(store, "A"), true)
        store.toggle(id(store, "A"))
        check(titles(store) == ["C", "D2", "✓A", "✓B"], "每天重复的待办今天也能勾掉")
        store.rolloverIfNeeded()
        check(titles(store) == ["C", "D2", "✓A", "✓B"], "同一天内不会触发整理")
        now = date(3, 0)
        store.rolloverIfNeeded()
        check(store.day == "2026-12-03", "过了零点日期更新")
        check(titles(store) == ["C", "D2", "A"], "新的一天：每天重复的恢复未完成，做完的一次性待办移除，没做完的保留")
        check(store.items.first { $0.title == "A" }?.daily == true, "每天重复的标记保留")
        let history = (try? String(contentsOf: store.historyURL, encoding: .utf8)) ?? ""
        check(history.contains("## 2026-12-02") && history.contains("- [x] A（每天）") && history.contains("- [x] B"),
              "昨天完成的事情写进了 history.md")

        // 手动清除
        store.toggle(id(store, "A"))
        store.toggle(id(store, "C"))
        store.clearCompleted()
        check(titles(store) == ["D2", "✓A"], "清除已完成：只清一次性的，每天重复的保留")
        let history2 = (try? String(contentsOf: store.historyURL, encoding: .utf8)) ?? ""
        check(history2.contains("## 2026-12-03\n- [x] C"), "手动清除的也会记进 history.md")

        // 关着应用过了几天再打开
        now = date(6, 8)
        let later = TodoStore(directory: dir, clock: clock)
        check(later.day == "2026-12-06" && titles(later) == ["D2", "A"], "隔几天再打开，启动时自动整理")

        // 文件损坏
        let badDir = root.appendingPathComponent("b", isDirectory: true)
        try? fm.createDirectory(at: badDir, withIntermediateDirectories: true)
        try? "{ 这不是合法的 JSON".write(to: badDir.appendingPathComponent("todos.json"), atomically: true, encoding: .utf8)
        let bad = TodoStore(directory: badDir, clock: clock)
        let leftovers = (try? fm.contentsOfDirectory(atPath: badDir.path)) ?? []
        check(bad.items.isEmpty && leftovers.contains { $0.hasPrefix("todos.corrupt-") },
              "数据文件损坏时不覆盖原文件，而是改名保留")

        // 手动编辑、缺字段的文件
        let sparseDir = root.appendingPathComponent("c", isDirectory: true)
        try? fm.createDirectory(at: sparseDir, withIntermediateDirectories: true)
        let sparse = #"{"version":1,"day":"2026-12-06","items":[{"title":"做完的","done":true},{"title":"手写的一条"}]}"#
        try? sparse.write(to: sparseDir.appendingPathComponent("todos.json"), atomically: true, encoding: .utf8)
        let loaded = TodoStore(directory: sparseDir, clock: clock)
        check(titles(loaded) == ["手写的一条", "✓做完的"], "缺字段的文件也能读，并把未完成的排到前面")

        // TimePlanner 数据解析（用模拟数据，「现在」是 2026-12-02 10:00）
        func event(_ id: String, _ begin: String, _ end: String, allDay: Bool = false, done: Bool = false, key: [Double]) -> String {
            let keys = key.map { String($0) }.joined(separator: ",")
            return """
            {"id":"\(id)","title":"T-\(id)","date":"\(begin.prefix(10))T00:00:00.000","start":0,"end":30,"allDay":\(allDay),\
            "completed":\(done),"kind":"schedule","fullTime":{"begin":"\(begin)","end":"\(end)"},\
            "sortKeys":{"list":{"values":[\(keys)],"beginIndex":2}},"displayBackgroundColor":"#FFEAD3A9"}
            """
        }
        let events = [
            event("a", "2026-12-02T16:00:00.000Z", "2026-12-02T16:30:00.000Z", key: [0, 0, 1600, 3]),
            event("b", "2026-12-02T09:00:00.000Z", "2026-12-02T09:30:00.000Z", key: [0, 0, 900, 0]),
            event("c", "2026-12-02T00:00:00.000Z", "2026-12-02T23:59:59.000Z", allDay: true, done: true, key: [0, 1, 0, 3]),
            event("d", "2026-12-01T09:00:00.000Z", "2026-12-01T09:30:00.000Z", key: [0, 0, -500, 3]),
            event("e", "2026-11-30T16:00:00.000Z", "2026-12-08T16:30:00.000Z", key: [0, 0, -200, 3]),
            event("f", "2026-12-01T20:00:00.000Z", "2026-12-02T02:00:00.000Z", key: [0, 0, -100, 3]),
            event("g", "2026-12-03T09:00:00.000Z", "2026-12-03T09:30:00.000Z", key: [0, 0, 2000, 3]),
            event("h", "2026-12-01T10:00:00.000", "2026-12-02T09:59:59.000", allDay: true, key: [0, 0, -400, 3]),
            #"{"id":"broken","date":"2026-12-02T00:00:00.000"}"#,
            event("i", "2026-11-30T00:00:00.000Z", "2026-12-03T23:59:59.000Z", allDay: true, key: [0, 0, -300, 3]),
            event("j", "2026-12-01T22:00:00.000Z", "2026-12-02T00:00:00.000Z", key: [0, 0, -50, 3]),
        ]
        let exportJSON = #"{"schemaVersion":1,"generatedAt":"2026-12-02T09:58:55.181153","events":["# + events.joined(separator: ",") + "]}"
        let plannerNow = date(2, 10)
        if let parsed = try? TimePlannerSource.parse(Data(exportJSON.utf8), now: plannerNow, calendar: calendar) {
            let summary = parsed.items.map { "\($0.id):\($0.timeLabel)\($0.completed ? "✓" : "")" }
            check(summary == ["i:全天", "e:全天", "f:至 02:00", "b:09:00", "a:16:00", "c:全天✓"],
                  "TimePlanner：只取今天（含跨天日程），按它自己的顺序排，做完的放最后：\(summary)")
            check(parsed.items.first?.title == "T-i" && parsed.items.first?.colorHex == "#FFEAD3A9", "TimePlanner：标题和颜色读对了")
            check(parsed.generatedAt == calendar.date(from: DateComponents(year: 2026, month: 12, day: 2, hour: 9, minute: 58, second: 55)),
                  "TimePlanner：数据生成时间读对了")
        } else {
            check(false, "TimePlanner：模拟数据能解析")
        }
        let tpDir = root.appendingPathComponent("tp", isDirectory: true)
        try? fm.createDirectory(at: tpDir, withIntermediateDirectories: true)
        let tpFile = tpDir.appendingPathComponent("fingertip-widgets-v1.json")
        check(TimePlannerSource.read(url: tpFile, now: plannerNow).status == .notFound, "TimePlanner：没有数据文件时整栏不显示")
        try? "写到一半的文件".write(to: tpFile, atomically: true, encoding: .utf8)
        if case .unreadable = TimePlannerSource.read(url: tpFile, now: plannerNow).status {
            check(true, "TimePlanner：文件读不懂时给出提示而不是崩溃")
        } else {
            check(false, "TimePlanner：文件读不懂时给出提示而不是崩溃")
        }
        try? exportJSON.write(to: tpFile.appendingPathExtension("last-good"), atomically: true, encoding: .utf8)
        let fallback = TimePlannerSource.read(url: tpFile, now: plannerNow)
        check(fallback.status == .ok && fallback.items.count == 6, "TimePlanner：主文件坏了时改用它自己的备份文件")

        TagSelfTest.run(root: root, check: check)
        DueSelfTest.run(root: root, check: check)
        AISelfTest.run(root: root, check: check)
        PlanSelfTest.run(root: root, check: check)
        SystemSelfTest.run(root: root, check: check)
        SubItemSelfTest.run(root: root, check: check)
        MainActor.assumeIsolated { SyncSelfTest.run(root: root, check: check) }

        print(failures == 0 ? "SELFTEST PASS" : "SELFTEST FAILED (\(failures))")
        return failures == 0
    }
}
