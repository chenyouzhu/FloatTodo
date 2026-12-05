import Foundation
import Carbon.HIToolbox

/// 到期时间、每周小结、快捷键写法的自检（由 SelfTest.run 调用，只用临时文件夹）。
enum DueSelfTest {
    static func run(root: URL, check: (Bool, String) -> Void) {
        let calendar = DueDate.calendar
        func at(_ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0, year: Int = 2026) -> Date {
            calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
        }
        /// 测试里的「现在」：2026 年 12 月 2 日，周三，上午 10 点。
        var now = at(12, 2, 10)
        func due(_ text: String) -> DueDate { DueDate(string: text)! }

        // 写法和读法
        check(DueDate(string: "2026-12-05")?.string == "2026-12-05" && DueDate(string: "2026-12-05 15:00")?.string == "2026-12-05 15:00"
              && DueDate(string: "2026-12-05T09:05")?.minuteOfDay == 545, "到期：文件里写成「2026-12-05」或「2026-12-05 15:00」")
        check(DueDate(string: "2026-13-01") == nil && DueDate(string: "2026-02-30") == nil && DueDate(string: "明天") == nil
              && DueDate(string: "2026-12-05 25:00") == nil && DueDate(string: "") == nil, "到期：不存在的日期和时间不认")
        let encoder = JSONEncoder()
        let json = String(data: (try? encoder.encode(TodoItem(title: "x", due: due("2026-12-05 15:00")))) ?? Data(), encoding: .utf8) ?? ""
        check(json.contains("\"due\":\"2026-12-05 15:00\""), "到期：存进文件的是一眼能看懂的文字")
        let decoder = JSONDecoder()
        let broken = try? decoder.decode(TodoItem.self, from: Data(#"{"title":"手写的","due":"下礼拜吧"}"#.utf8))
        check(broken?.title == "手写的" && broken?.due == nil, "到期：手动改文件时把日期写错了，只是当作没有期限，待办还在")

        // 过期没有
        check(due("2026-12-02").state(now) == .today && !due("2026-12-02").isOverdue(at(12, 2, 23, 59))
              && due("2026-12-02").isOverdue(at(12, 3)), "到期：没写几点的，当天结束才算过期")
        check(due("2026-12-02 09:00").state(now) == .overdue && due("2026-12-02 15:00").state(now) == .today
              && due("2026-12-02 10:00").isOverdue(now), "到期：写了几点的，到点就算过期")
        check(due("2026-12-03").state(now) == .upcoming && due("2026-12-01").state(now) == .overdue, "到期：明天的还早，昨天的已经过期")

        // 行上的写法
        let labels = ["2026-12-02", "2026-12-03 15:00", "2026-12-04", "2026-12-01", "2026-11-30 09:30", "2026-12-05",
                      "2026-12-08", "2026-12-15", "2027-01-03", "2026-11-20"].map { due($0).label(now: now) }
        check(labels == ["今天", "明天 15:00", "后天", "昨天", "前天 09:30", "周六", "周二", "12月15日", "2027年1月3日", "11月20日"],
              "到期：显示成「今天」「明天 15:00」「周六」「12月15日」：\(labels)")

        // 把输入的写法读成日期
        func read(_ text: String) -> String { DueParser.parse(text, now: now)?.string ?? "-" }
        let days = ["今天", "明天", "后天", "大后天", "周五", "周三", "周一", "下周一", "下周五", "本周一", "星期天", "礼拜二"].map(read)
        check(days == ["2026-12-02", "2026-12-03", "2026-12-04", "2026-12-05", "2026-12-04", "2026-12-02", "2026-12-07",
                       "2026-12-07", "2026-12-11", "2026-11-30", "2026-12-06", "2026-12-08"],
              "读日期：今天、明天、周几、下周几：\(days)")
        let dates = ["12-5", "12/25", "12.31", "12月5日", "1-5", "2027-3-1", "2027年3月1号", "5号", "1号", "2-30", "13-1"].map(read)
        check(dates == ["2026-12-05", "2026-12-25", "2026-12-31", "2026-12-05", "2027-01-05", "2027-03-01", "2027-03-01",
                        "2026-12-05", "2027-01-01", "-", "-"],
              "读日期：几月几号；今年已经过了的算明年，这个月已经过了的算下个月：\(dates)")
        let times = ["15:00", "9:00", "3点", "下午3点", "下午3点半", "晚上8点20", "3pm", "11:30am", "中午12点", "１５：３０", "25:00", "下午"].map(read)
        check(times == ["2026-12-02 15:00", "2026-12-03 09:00", "2026-12-03 03:00", "2026-12-02 15:00", "2026-12-02 15:30",
                        "2026-12-02 20:20", "2026-12-02 15:00", "2026-12-02 11:30", "2026-12-02 12:00", "2026-12-02 15:30", "-", "-"],
              "读时间：只写几点的，今天还没到就是今天，已经过了就是明天：\(times)")
        let both = ["明天15:00", "周五下午3点", "12-515:00", "12-5 15:00", "明天 9点半", "12-25晚上8点", "明天见", "张三", ""].map(read)
        check(both == ["2026-12-03 15:00", "2026-12-04 15:00", "2026-12-05 15:00", "2026-12-05 15:00", "2026-12-03 09:30",
                       "2026-12-25 20:00", "-", "-", "-"],
              "读日期：日期和时间可以连着写，也可以空一格；读不懂的不认：\(both)")

        // 输入时顺手写的「@…」
        let cats = TodoStore.defaultCategories
        func entry(_ text: String) -> String {
            let r = QuickEntry.parse(text, categories: cats, now: now)
            return "\(r.title)|\(r.category ?? "-")|\(r.urgent ? "!" : "-")|\(r.due?.string ?? "-")"
        }
        check(entry("交报告 @明天") == "交报告|-|-|2026-12-03" && entry("＠周五 交报告") == "交报告|-|-|2026-12-04",
              "标记：开头或结尾写「@明天」「@周五」定到期时间")
        check(entry("@周五 15:00 组会") == "组会|-|-|2026-12-04 15:00" && entry("组会 @周五 15:00") == "组会|-|-|2026-12-04 15:00"
              && entry("写总结 @12-5 @16:30") == "写总结|-|-|2026-12-05 16:30",
              "标记：「@周五 15:00」中间空一格也认：\(entry("@周五 15:00 组会")) / \(entry("组会 @周五 15:00"))")
        check(entry("跑胶 #实验 @明天 15:00 !!") == "跑胶|experiment|!|2026-12-03 15:00" && entry("!! @15:00 #文章 改图") == "改图|paper|!|2026-12-02 15:00",
              "标记：类型、紧急、到期时间可以一起写：\(entry("跑胶 #实验 @明天 15:00 !!"))")
        check(entry("发邮件给 @张三") == "发邮件给 @张三|-|-|-" && entry("开会 15:00") == "开会 15:00|-|-|-"
              && entry("@明天") == "@明天|-|-|-" && entry("周五 @ 开会") == "周五 @ 开会|-|-|-",
              "标记：不是日期的「@某某」、没带 @ 的时间都不动")

        // 菜单里现成的几个日子
        let presets = DuePresets.list(now: now, keepingTimeOf: due("2026-12-20 16:00"))
        check(presets.map { $0.title } == ["今天", "明天 · 周四", "后天 · 周五", "下周一 · 12月7日", "一周后 · 12月9日"]
              && presets.map { $0.due.string } == ["2026-12-02 16:00", "2026-12-03 16:00", "2026-12-04 16:00", "2026-12-07 16:00", "2026-12-09 16:00"],
              "菜单：今天、明天、后天、下周一、一周后；原来定了几点的，换日期时几点不变")
        let sunday = DuePresets.list(now: at(12, 6, 10)).map { $0.title }
        check(sunday == ["今天", "明天 · 周一", "后天 · 周二", "一周后 · 12月13日"], "菜单：周日时「下周一」就是明天，不重复列：\(sunday)")

        // 时间段：「14:00-16:00」
        check(due("2026-12-05 14:00-16:00").string == "2026-12-05 14:00-16:00" && due("2026-12-05 14:00-16:00").endMinuteOfDay == 960
              && due("2026-12-05 16:00-14:00").string == "2026-12-05 16:00" && DueDate(string: "2026-12-05 14:00-") == nil,
              "时间段：文件里写成「2026-12-05 14:00-16:00」；结束比开始早的当没写")
        check(due("2026-12-03 14:00-16:00").label(now: now) == "明天 14:00–16:00" && due("2026-12-02 09:00").timeText == "09:00",
              "时间段：显示成「明天 14:00–16:00」")
        let ranges = ["14:00-16:00", "下午2点到4点", "9-11点", "下午2-4点", "14:00~15:30", "15:00-14:00", "3点-5点", "14:00", "明天"]
            .map { DueParser.timeRange($0).map { "\($0.start)-\($0.end.map(String.init) ?? "")" } ?? "x" }
        check(ranges == ["840-960", "840-960", "540-660", "840-960", "840-930", "900-", "180-300", "840-", "x"],
              "时间段：「14:00-16:00」「下午2点到4点」「9-11点」都认：\(ranges)")
        let rangeDays = ["9-11点", "8-9点", "明天14:00-16:00", "周五 下午2点到4点", "12-5 9:00-10:30"].map(read)
        check(rangeDays == ["2026-12-02 09:00-11:00", "2026-12-03 08:00-09:00", "2026-12-03 14:00-16:00",
                            "2026-12-04 14:00-16:00", "2026-12-05 09:00-10:30"],
              "时间段：没写哪天的，这段时间还没过去就是今天，过去了就是明天：\(rangeDays)")

        // 安排的状态：今天还没到点、正在这段时间里、已经过去
        check(due("2026-12-02 14:00-16:00").planState(now) == .today && due("2026-12-02 09:00-11:00").planState(now) == .now
              && due("2026-12-02 08:00-09:30").planState(now) == .overdue && due("2026-12-02 09:00").planState(now) == .now
              && due("2026-12-02").planState(now) == .today && due("2026-12-01").planState(now) == .overdue
              && due("2026-12-03 09:00").planState(now) == .upcoming,
              "安排：今天还没到点、正在进行、已经过去、以后")

        // 输入时写的「@…」：安排和截止
        func kindEntry(_ text: String) -> String {
            let r = QuickEntry.parse(text, categories: cats, now: now)
            return "\(r.title)|\(r.due?.string ?? "-")|\(r.deadline ? "截止" : "安排")"
        }
        let kinds = ["组会 @周四 14:00-16:00", "@明天 下午2点到4点 跑胶", "@周五前 交稿", "交稿 @12-10截止", "写总结 @明天之前", "看 @前天", "@9-11点 上课"]
            .map(kindEntry)
        check(kinds == ["组会|2026-12-03 14:00-16:00|安排", "跑胶|2026-12-03 14:00-16:00|安排", "交稿|2026-12-04|截止",
                        "交稿|2026-12-10|截止", "写总结|2026-12-03|截止", "看 @前天|-|安排", "上课|2026-12-02 09:00-11:00|安排"],
              "标记：「@周四 14:00-16:00」是安排，「@周五前」「@12-10截止」是截止日期：\(kinds)")

        // 清单：今天的安排、普通待办、以后的安排、日程
        let clock: () -> Date = { now }
        func item(_ store: TodoStore, _ title: String) -> TodoItem? { store.items.first { $0.title == title } }
        func id(_ store: TodoStore, _ title: String) -> UUID { store.items.first { $0.title == title }!.id }
        func titles(_ list: [TodoItem]) -> [String] { list.map { $0.title } }
        let dir = root.appendingPathComponent("due", isDirectory: true)
        let store = TodoStore(directory: dir, clock: clock)
        store.add("A")
        store.add("B", due: due("2026-12-02 15:00"))
        store.add("C @明天")
        store.add("D @昨天的事", due: due("2026-12-01"))
        store.add("E @9:00", due: due("2026-12-20"))
        store.add("F", urgent: true, due: due("2026-12-02 09:00"))
        store.add("G", due: due("2026-12-02"))
        store.add("H @周五前")
        store.add("I", due: due("2026-12-01"), dueKind: .deadline)
        store.add("J @14:00-16:00")
        check(item(store, "B")?.due == due("2026-12-02 15:00") && item(store, "C")?.due == due("2026-12-03")
              && item(store, "E")?.due == due("2026-12-03 09:00") && item(store, "H")?.dueKind == .deadline
              && item(store, "C")?.dueKind == .plan && item(store, "J")?.due == due("2026-12-02 14:00-16:00"),
              "清单：添加时可以带上时间；标题里写了「@…」的以写的为准；「@周五前」是截止")
        check(titles(store.agenda()) == ["D @昨天的事", "F", "J", "B", "G"],
              "清单：「今天的安排」按时间排，以前没做完的在最前，没定几点的在最后：\(titles(store.agenda()))")
        check(titles(store.pending()) == ["A", "H", "I"],
              "清单：普通待办是不定时间的和截止的，安排在以后的先不列：\(titles(store.pending()))")
        check(store.laterCount == 2 && !store.isShown(item(store, "C")!) && store.isShown(item(store, "C")!, filter: .schedule)
              && store.isShown(item(store, "H")!) && store.shownItems.count == 8,
              "清单：「C」「E」安排在明天，今天先不显示，在「日程」里看得到")
        let schedule = store.scheduleDays()
        check(schedule.map { $0.id } == ["overdue", "2026-12-02", "2026-12-03", "2026-12-04"]
              && schedule.map { $0.title } == ["已过期", "今天 · 12月2日 周三", "明天 · 12月3日 周四", "后天 · 12月4日 周五"]
              && schedule.map { titles($0.items) } == [["D @昨天的事", "I"], ["F", "J", "B", "G"], ["E", "C"], ["H"]]
              && store.scheduleCount == 9,
              "日程：按日子分开，已经过期的在最前面，每天里按时间排：\(schedule.map { titles($0.items) })")
        check(titles(store.overdue(now)) == ["D @昨天的事", "I"], "清单：已过期的是昨天安排的那条和昨天截止的那条")
        check(item(store, "F")?.dueState(now) == .now && item(store, "J")?.dueState(now) == .today
              && item(store, "J")?.dueState(at(12, 2, 15, 30)) == .now && item(store, "J")?.dueState(at(12, 2, 16, 30)) == .overdue
              && item(store, "H")?.dueState(now) == .upcoming && item(store, "I")?.dueState(now) == .overdue,
              "清单：每一条的状态（正在做、还没到点、已经过去、截止的倒数）")
        check(titles(store.becameDue(after: at(12, 2, 9, 30), upTo: at(12, 2, 15))) == ["B", "J"]
              && store.becameDue(after: at(12, 2, 15), upTo: at(12, 2, 16)).isEmpty
              && store.nextDueMoment(after: now) == at(12, 2, 14),
              "到点提醒：定了几点的到点时提醒一次")
        store.toggle(id(store, "J"))
        check(store.nextDueMoment(after: now) == at(12, 2, 15) && store.scheduleCount == 8, "到点提醒：做完的不再提醒，也不算在「日程」里")
        store.toggle(id(store, "J"))

        store.setDue(id(store, "A"), due("2026-12-10"))
        store.rename(id(store, "G"), to: "G2 @周五 18:00")
        store.rename(id(store, "H"), to: "H2 @12-10截止")
        store.setDue(id(store, "C"), nil)
        store.setDueKind(id(store, "J"), .deadline)
        check(item(store, "A")?.due == due("2026-12-10") && item(store, "A")?.dueKind == .plan
              && item(store, "G2")?.due == due("2026-12-04 18:00") && item(store, "G2")?.dueKind == .plan
              && item(store, "H2")?.due == due("2026-12-10") && item(store, "H2")?.dueKind == .deadline
              && item(store, "C")?.due == nil && item(store, "J")?.due == due("2026-12-02 14:00") && item(store, "J")?.dueKind == .deadline,
              "清单：时间可以改、可以去掉；改成截止时去掉「到几点」；改标题时写「@周五 18:00」「@12-10截止」也能改")
        check(titles(store.agenda()) == ["D @昨天的事", "F", "B"] && titles(store.pending()) == ["C", "H2", "I", "J"] && store.laterCount == 3,
              "清单：改完以后各归各位：\(titles(store.agenda())) / \(titles(store.pending()))")
        let reopened = TodoStore(directory: dir, clock: clock)
        check(reopened.items == store.items, "清单：重新打开后时间和种类不变")

        // 每天重复的：时间跟着挪到当天
        store.setDaily(id(store, "B"), true)
        store.toggle(id(store, "B"))
        now = at(12, 4, 8)
        store.rolloverIfNeeded()
        check(item(store, "B")?.due == due("2026-12-04 15:00") && item(store, "B")?.done == false
              && item(store, "A")?.due == due("2026-12-10") && item(store, "F")?.due == due("2026-12-02 09:00")
              && store.agenda().first?.title == "D @昨天的事",
              "清单：每天重复的，时间每天跟着挪到当天，几点不变；没做完的安排留着，算已过期")

        // 老文件
        let oldDir = root.appendingPathComponent("due-old", isDirectory: true)
        try? FileManager.default.createDirectory(at: oldDir, withIntermediateDirectories: true)
        let old = #"{"version":1,"day":"2026-12-04","items":[{"title":"老的一条","urgent":true},{"title":"带期限的","due":"2026-12-24"},{"title":"新写的","due":"2026-12-24 14:00-15:00","dueKind":"plan"}]}"#
        try? old.write(to: oldDir.appendingPathComponent("todos.json"), atomically: true, encoding: .utf8)
        let loaded = TodoStore(directory: oldDir, clock: clock)
        check(item(loaded, "老的一条")?.due == nil && item(loaded, "老的一条")?.urgent == true
              && item(loaded, "带期限的")?.dueKind == .deadline && item(loaded, "带期限的")?.due == due("2026-12-24")
              && item(loaded, "新写的")?.dueKind == .plan && item(loaded, "新写的")?.due == due("2026-12-24 14:00-15:00")
              && loaded.isShown(item(loaded, "带期限的")!) && !loaded.isShown(item(loaded, "新写的")!),
              "老文件：1.1 版的到期时间照旧当截止日期，一直显示")
        let encoded = String(data: (try? JSONEncoder().encode(TodoItem(title: "x", due: due("2026-12-05 14:00-16:00")))) ?? Data(), encoding: .utf8) ?? ""
        check(encoded.contains("\"dueKind\":\"plan\"") && encoded.contains("\"due\":\"2026-12-05 14:00-16:00\""), "文件：写进去的是一眼能看懂的文字")

        summary(root: root, check: check)
        hotKeys(check: check)
    }

    // MARK: 每周小结

    private static func summary(root: URL, check: (Bool, String) -> Void) {
        let calendar = DueDate.calendar
        // 「现在」是 2026 年 12 月 3 日，周四，上午 10 点。
        let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 3, hour: 10))!
        let text = """
        # 已完成记录

        ## 2026-11-24
        - [x] [实验] 提质粒
        - [x] 订会议室

        ## 2026-11-30
        - [x] [实验] 整理实验记录（每天）
        - [x] [文章] 改摘要
        - [ ] 没做完的不算
        随手写的一行

        ## 2026-12-01
        - [x] [实验] 整理实验记录（每天）
        - [x] [实验] 跑胶
        - [x] [组会] 准备幻灯片
        - [x] [不是 类型] 的标题
        - [x] 报销

        ## 不是日期
        - [x] 这一行没有日期，不算

        ## 2026-12-02
        - [x] [实验] 整理实验记录（每天）
        """
        let history = History.parse(text)
        check(history.count == 10 && history[0] == HistoryEntry(day: "2026-11-24", title: "提质粒", category: "实验", daily: false)
              && history[2] == HistoryEntry(day: "2026-11-30", title: "整理实验记录", category: "实验", daily: true)
              && history[8] == HistoryEntry(day: "2026-12-01", title: "报销", category: nil, daily: false)
              && history[7].title == "[不是 类型] 的标题" && history[7].category == nil,
              "小结：读 history.md，认得日期、类型、「每天」，看不懂的行跳过（读到 \(history.count) 条）")

        let categories = TodoStore.defaultCategories
        var done = TodoItem(title: "今天做完的", done: true, category: "paper")
        done.doneAt = now
        var late = TodoItem(title: "拖着的", urgent: true)
        late.due = DueDate(string: "2026-12-01")
        let items = [TodoItem(title: "还没做"), late, done]

        let week = WeekSummary.build(history: history, items: items, categories: categories, offset: 0, now: now)
        check(week.start.string == "2026-11-30" && week.end.string == "2026-12-06" && week.title == "本周" && week.rangeText == "11月30日 – 12月6日",
              "小结：一周从周一到周日")
        check(week.total == 9 && week.previousTotal == 2 && week.comparison == "比上周多 7 件",
              "小结：本周做完 9 件（含今天勾掉、还没记进历史的），上周 2 件：\(week.total) / \(week.previousTotal)")
        check(week.days.map { $0.count } == [2, 5, 1, 1, 0, 0, 0] && week.days.map { $0.name }.first == "周一"
              && week.days[3].isToday && week.days[4].isFuture && !week.days[2].isFuture,
              "小结：每天做完几件：\(week.days.map { $0.count })")
        check(week.sections.map { "\($0.name):\($0.count)" } == ["实验:4", "文章:2", "组会:1", "未分类:2"]
              && week.sections.map { $0.color ?? "-" } == ["green", "blue", "-", "-"],
              "小结：按类型分开，已经删掉的类型和未分类排在后面、用灰色：\(week.sections.map { "\($0.name):\($0.count)" })")
        let first = week.sections.first?.lines ?? []
        check(first == [WeekSummary.Line(title: "整理实验记录", count: 3, days: ["周一", "周二", "周三"]),
                        WeekSummary.Line(title: "跑胶", count: 1, days: ["周二"])],
              "小结：重复做的事合成一行，写明做了几次、是哪几天")
        check(week.days[1].segments == [WeekSummary.Segment(color: "green", count: 2), WeekSummary.Segment(color: nil, count: 1),
                                        WeekSummary.Segment(color: nil, count: 2)],
              "小结：每天的柱子按类型分段")
        check(week.open == WeekSummary.Open(pending: 2, urgent: 1, overdue: 1)
              && week.openText == "清单里还有 2 件没做完（其中紧急 1 件、已过期 1 件）", "小结：顺便说明清单里还剩多少")
        let output = week.text()
        check(output.contains("# 每周小结：2026-11-30 至 2026-12-06") && output.contains("做完 9 件，比上周多 7 件。")
              && output.contains("每天：周一 2、周二 5、周三 1、周四 1、周五 0、周六 0、周日 0。")
              && output.contains("## 实验（4 件）\n- 整理实验记录 ×3（周一 周二 周三）\n- 跑胶（周二）")
              && output.contains("## 文章（2 件）\n- 改摘要（周一）\n- 今天做完的（周四）"),
              "小结：可以复制成文字")

        let last = WeekSummary.build(history: history, items: items, categories: categories, offset: -1, now: now)
        check(last.title == "上周" && last.total == 2 && last.open == nil && last.days.allSatisfy { !$0.isFuture && !$0.isToday }
              && last.sections.map { $0.name } == ["实验", "未分类"] && last.comparison == "再前一周没有记录",
              "小结：可以翻到上周；今天勾掉的不会算到上周去")
        let empty = WeekSummary.build(history: [], items: [], categories: categories, offset: 0, now: now)
        check(empty.total == 0 && empty.sections.isEmpty && empty.comparison.isEmpty && empty.openText == nil
              && empty.text().contains("做完 0 件。"), "小结：什么记录都没有时也不出错")

        // 清单自己写出来的 history.md，小结能原样读回来
        var clockNow = calendar.date(from: DateComponents(year: 2026, month: 12, day: 1, hour: 9))!
        let store = TodoStore(directory: root.appendingPathComponent("summary", isDirectory: true), clock: { clockNow })
        store.add("跑胶 #实验")
        store.add("[括号开头] 的标题")
        store.add("每天读文献 #文章")
        store.setDaily(store.items[2].id, true)
        store.items.map { $0.id }.forEach { store.toggle($0) }
        clockNow = calendar.date(from: DateComponents(year: 2026, month: 12, day: 2, hour: 9))!
        store.rolloverIfNeeded()
        let written = History.parse((try? String(contentsOf: store.historyURL, encoding: .utf8)) ?? "")
        check(Set(written) == Set([HistoryEntry(day: "2026-12-01", title: "跑胶", category: "实验", daily: false),
                                   HistoryEntry(day: "2026-12-01", title: "[括号开头] 的标题", category: nil, daily: false),
                                   HistoryEntry(day: "2026-12-01", title: "每天读文献", category: "文章", daily: true)]),
              "小结：清单记下的历史能原样读回来：\(written.map { $0.title })")
    }

    // MARK: 快捷键的写法和保存

    private static func hotKeys(check: (Bool, String) -> Void) {
        check(KeyCombo.standard.modifierLabel == "⌃⌥⌘" && KeyCombo.standard.label.hasPrefix("⌃⌥⌘") && KeyCombo.standard.label.count == 4,
              "快捷键：默认是 ⌃⌥⌘ 加一个键：\(KeyCombo.standard.label)")
        check(KeyCombo(keyCode: UInt32(kVK_Space), modifiers: UInt32(shiftKey | cmdKey)).label == "⇧⌘空格"
              && KeyCombo(keyCode: UInt32(kVK_F5), modifiers: 0).label == "F5", "快捷键：空格、功能键的写法")
        check(KeyCombo.standard.isUsable && KeyCombo(keyCode: UInt32(kVK_F5), modifiers: 0).isUsable
              && !KeyCombo(keyCode: UInt32(kVK_ANSI_T), modifiers: 0).isUsable
              && !KeyCombo(keyCode: UInt32(kVK_ANSI_T), modifiers: UInt32(shiftKey)).isUsable,
              "快捷键：普通的键必须带上 ⌘、⌃ 或 ⌥，功能键可以单独用")
        check(KeyCombo.carbonModifiers([.command, .option, .control]) == KeyCombo.standard.modifiers
              && KeyCombo.carbonModifiers([.shift, .capsLock]) == UInt32(shiftKey), "快捷键：修饰键换算对了")

        let suite = "local.floattodo.selftest-\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else { return check(false, "快捷键：能建一份临时设置") }
        defer { defaults.removePersistentDomain(forName: suite) }
        check(KeyCombo.load(defaults) == .standard, "快捷键：没设过时用默认的")
        let custom = KeyCombo(keyCode: UInt32(kVK_ANSI_J), modifiers: UInt32(optionKey | cmdKey))
        KeyCombo.save(custom, to: defaults)
        check(KeyCombo.load(defaults) == custom, "快捷键：改了以后记得住")
        KeyCombo.save(nil, to: defaults)
        check(KeyCombo.load(defaults) == nil, "快捷键：停用以后不再登记")
        KeyCombo.save(.standard, to: defaults)
        check(KeyCombo.load(defaults) == .standard, "快捷键：停用后可以再启用")
    }
}
