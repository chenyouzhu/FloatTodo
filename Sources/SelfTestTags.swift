import Foundation

/// 待办的类型、紧急标记、分组排序的自检（由 SelfTest.run 调用，只用临时文件夹）。
enum TagSelfTest {
    static func run(root: URL, check: (Bool, String) -> Void) {
        let fm = FileManager.default
        let now = Date(timeIntervalSince1970: 1_796_200_000)
        let clock: () -> Date = { now }
        func show(_ items: [TodoItem]) -> String {
            items.map { ($0.urgent ? "!" : "") + $0.title }.joined(separator: ",")
        }
        func grouped(_ store: TodoStore, _ filter: TodoFilter = .all) -> [String] {
            store.groups(store.pending(filter: filter)).map { ($0.category?.name ?? "未分类") + ":" + show($0.items) }
        }
        func id(_ store: TodoStore, _ title: String) -> UUID { store.items.first { $0.title == title }!.id }
        func item(_ store: TodoStore, _ title: String) -> TodoItem? { store.items.first { $0.title == title } }

        let dir = root.appendingPathComponent("tags", isDirectory: true)
        let store = TodoStore(directory: dir, clock: clock)
        check(store.categories.map { $0.name } == ["实验", "文章"] && store.categories[0].color != store.categories[1].color,
              "类型：默认有「实验」「文章」两种，颜色不同")
        let exp = store.categories[0].id
        let paper = store.categories[1].id
        let cats = store.categories

        // 输入时顺手写的标记
        typealias R = QuickEntry.Result
        check(QuickEntry.parse("跑胶 #实验", categories: cats) == R(title: "跑胶", category: exp, urgent: false),
              "标记：结尾写「#实验」归到实验")
        check(QuickEntry.parse("＃文章 改图 ！！", categories: cats) == R(title: "改图", category: paper, urgent: true),
              "标记：全角的＃和！！也认，开头结尾都可以")
        check(QuickEntry.parse("交报告!!", categories: cats) == R(title: "交报告", category: nil, urgent: true),
              "标记：紧贴着写「!!」标为紧急")
        check(QuickEntry.parse("! 改图", categories: cats) == R(title: "改图", category: nil, urgent: true),
              "标记：单独的一个「!」也算紧急")
        check(QuickEntry.parse("太好了!", categories: cats) == R(title: "太好了!", category: nil, urgent: false),
              "标记：句尾普通的一个感叹号不动")
        check(QuickEntry.parse("看 #实验 的结果", categories: cats) == R(title: "看 #实验 的结果", category: nil, urgent: false),
              "标记：写在句子中间的不算，文字原样保留")
        check(QuickEntry.parse("#组会 讨论", categories: cats) == R(title: "#组会 讨论", category: nil, urgent: false),
              "标记：没有这个类型时不动文字")
        check(QuickEntry.parse(" #实验 ", categories: cats) == R(title: "#实验", category: nil, urgent: false),
              "标记：去掉标记就什么都不剩时，当作普通文字")

        // 添加
        store.add("A")
        store.add("B", category: exp)
        store.add("C #文章")
        store.add("D", category: paper, urgent: true)
        store.add("E !!", category: exp)
        store.add("F", category: "no-such-category")
        check(store.items.map { $0.title } == ["A", "B", "C", "D", "E", "F"], "添加：标记不留在标题里，保存的顺序就是添加的顺序")
        check(item(store, "C")?.category == paper && item(store, "E")?.urgent == true && item(store, "E")?.category == exp
              && item(store, "F")?.category == nil, "添加：类型和紧急都记上了，不存在的类型当作未分类")

        // 显示顺序、分组、筛选
        check(show(store.pending()) == "!D,!E,A,B,C,F", "排序：紧急的排在前面，其余保持原来的顺序")
        check(grouped(store) == ["实验:!E,B", "文章:!D,C", "未分类:A,F"], "分组：按类型分组，组内紧急的在前，未分类放最后：\(grouped(store))")
        check(show(store.pending(filter: .category(exp))) == "!E,B" && show(store.pending(filter: .urgent)) == "!D,!E",
              "筛选：只看某个类型 / 只看紧急")
        check(store.pendingCount(category: paper) == 2 && store.urgentCount == 2 && store.hasCategorizedPending, "筛选条上的数量")

        store.setUrgent(id(store, "A"), true)
        store.setCategory(id(store, "A"), paper)
        check(grouped(store) == ["实验:!E,B", "文章:!A,!D,C", "未分类:F"], "可以给已有的待办改类型、标紧急：\(grouped(store))")

        // 排序只在界面上的同一段里进行
        store.moveDown(id(store, "A"), grouped: true)
        check(grouped(store) == ["实验:!E,B", "文章:!D,!A,C", "未分类:F"], "下移：只和同类型、同样紧急的那几条换位置：\(grouped(store))")
        store.moveDown(id(store, "A"), grouped: true)
        check(grouped(store) == ["实验:!E,B", "文章:!D,!A,C", "未分类:F"], "下移：不会越过紧急 / 不紧急的分界")
        store.move(id(store, "C"), onto: id(store, "B"), grouped: true)
        check(grouped(store) == ["实验:!E,B", "文章:!D,!A,C", "未分类:F"], "分组显示时不能把一条拖进别的类型")
        store.move(id(store, "C"), onto: id(store, "B"))
        check(show(store.pending()) == "!D,!A,!E,C,B,F", "不分组时可以在不紧急的几条之间随意拖：\(show(store.pending()))")
        store.move(id(store, "A"), onto: id(store, "C"))
        check(show(store.pending()) == "!D,!A,!E,C,B,F", "不能把紧急的拖到不紧急的中间")
        store.moveToTop(id(store, "F"))
        check(show(store.pending()) == "!D,!A,!E,F,C,B", "移到最前：移到不紧急那一段的最前：\(show(store.pending()))")

        // 存盘
        let reopened = TodoStore(directory: dir, clock: clock)
        check(reopened.items == store.items && reopened.categories == store.categories, "重新打开后类型、紧急标记都还在")

        store.toggle(id(store, "D"))
        check(show(store.pending()) == "!A,!E,F,C,B" && show(store.finished()) == "!D", "做完的照常移到已完成")
        store.clearCompleted()
        let history = (try? String(contentsOf: store.historyURL, encoding: .utf8)) ?? ""
        check(history.contains("- [x] [文章] D"), "历史记录里带上类型")

        // 类型管理
        let meeting = store.addCategory(name: " #组 会 ")
        check(meeting?.name == "组会" && meeting?.color == "orange", "新建类型：名字去掉空格和 #，自动挑一个没用过的颜色")
        check(store.addCategory(name: "实验") == nil && store.addCategory(name: "  ") == nil, "新建类型：重名或空名字不建")
        let fresh = store.addCategory()
        check(fresh?.name == "新类型" && fresh?.color == "purple", "新建类型：不给名字时先叫「新类型」")
        if let fresh, let meeting {
            check(!store.renameCategory(fresh.id, to: "文章") && store.category(fresh.id)?.name == "新类型", "改名：和别的类型重名时不改")
            check(store.renameCategory(fresh.id, to: "课程") && store.category(fresh.id)?.name == "课程", "改名")
            store.setCategoryColor(fresh.id, "teal")
            store.setCategoryColor(fresh.id, "red")
            check(store.category(fresh.id)?.color == "teal", "换颜色：只能换成调色板里的颜色（红色留给紧急）")
            store.moveCategory(fresh.id, by: -1)
            check(store.categories.map { $0.name } == ["实验", "文章", "课程", "组会"], "类型可以调整先后")
            check(QuickEntry.parse("看文献 #课程", categories: store.categories).category == fresh.id, "新建的类型也能用「#类型名」")

            store.deleteCategory(paper)
            check(store.categories.map { $0.name } == ["实验", "课程", "组会"] && store.items.count == 5,
                  "删除类型：待办一条都不删")
            check(grouped(store) == ["实验:!E,B", "未分类:!A,F,C"], "删除类型：原来属于它的待办变成未分类：\(grouped(store))")

            store.rename(id(store, "B"), to: "B2 #组会 !!")
            check(item(store, "B2")?.category == meeting.id && item(store, "B2")?.urgent == true, "改标题时写标记，可以顺便改类型、标紧急")
            store.rename(id(store, "B2"), to: "B3")
            check(item(store, "B3")?.category == meeting.id && item(store, "B3")?.urgent == true, "只改标题不会丢掉类型和紧急")
        } else {
            check(false, "新建类型成功")
        }
        let again = TodoStore(directory: dir, clock: clock)
        check(again.categories == store.categories && again.items == store.items, "类型的改动都存下来了")

        // 老版本的文件（没有类型、没有紧急）
        let oldDir = root.appendingPathComponent("tags-old", isDirectory: true)
        try? fm.createDirectory(at: oldDir, withIntermediateDirectories: true)
        let day = TodoStore.dayString(now)
        let old = #"{"version":1,"day":"\#(day)","items":[{"title":"旧的一条","done":false,"daily":true}]}"#
        try? old.write(to: oldDir.appendingPathComponent("todos.json"), atomically: true, encoding: .utf8)
        let upgraded = TodoStore(directory: oldDir, clock: clock)
        check(upgraded.items.count == 1 && upgraded.items[0].urgent == false && upgraded.items[0].category == nil
              && upgraded.items[0].daily && upgraded.categories.map { $0.name } == ["实验", "文章"],
              "老版本的数据文件照常读出，待办不变，自动带上默认类型")

        // 手动编辑过的文件
        let handDir = root.appendingPathComponent("tags-hand", isDirectory: true)
        try? fm.createDirectory(at: handDir, withIntermediateDirectories: true)
        let hand = #"{"version":1,"day":"\#(day)","categories":[{"id":"m","name":"会议","color":"pink"},{"name":"怪颜色","color":"chartreuse"}],"items":[{"title":"x","category":"m","urgent":true},{"title":"y","category":"gone"}]}"#
        try? hand.write(to: handDir.appendingPathComponent("todos.json"), atomically: true, encoding: .utf8)
        let edited = TodoStore(directory: handDir, clock: clock)
        check(edited.categories.count == 2 && edited.category(edited.items[0].category)?.name == "会议" && edited.items[0].urgent
              && edited.category(edited.items[1].category) == nil,
              "手动编辑的文件：类型能读出，指向不存在类型的待办当作未分类")
        let emptyDir = root.appendingPathComponent("tags-empty", isDirectory: true)
        try? fm.createDirectory(at: emptyDir, withIntermediateDirectories: true)
        try? #"{"version":1,"day":"\#(day)","categories":[],"items":[]}"#
            .write(to: emptyDir.appendingPathComponent("todos.json"), atomically: true, encoding: .utf8)
        check(TodoStore(directory: emptyDir, clock: clock).categories.isEmpty, "把类型全删光后，不会又冒出默认类型")
    }
}
