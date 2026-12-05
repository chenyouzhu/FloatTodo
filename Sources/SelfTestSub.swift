import Foundation

/// 子项的自检（由 SelfTest.run 调用）：只用临时文件夹。
enum SubItemSelfTest {
    static func run(root: URL, check: (Bool, String) -> Void) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        var now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 7, hour: 9))!
        let dir = root.appendingPathComponent("sub", isDirectory: true)
        let store = TodoStore(directory: dir, clock: { now })

        func item(_ title: String) -> TodoItem { store.items.first { $0.title == title }! }
        func node(_ title: String) -> SubItem? {
            func find(_ list: [SubItem]) -> SubItem? {
                for n in list {
                    if n.title == title { return n }
                    if let hit = find(n.children) { return hit }
                }
                return nil
            }
            for i in store.items { if let hit = find(i.children) { return hit } }
            return nil
        }
        func id(_ title: String) -> UUID { node(title)?.id ?? item(title).id }
        func tree(_ list: [SubItem]) -> String {
            list.map { ($0.done ? "✓" : "") + $0.title + ($0.children.isEmpty ? "" : "(" + tree($0.children) + ")") }
                .joined(separator: ",")
        }
        func titles() -> [String] { store.items.map { ($0.done ? "✓" : "") + $0.title } }

        // 加子项、层级
        store.add("订实验用品 #实验")
        store.add("回邮件")
        let parent = item("订实验用品").id
        store.addSubItem("抗体", under: parent)
        store.addSubItem("枪头", under: parent)
        store.addSubItem("β-actin", under: id("抗体"))
        store.addSubItem("HRP 二抗", under: id("抗体"))
        store.addSubItem("  离心管\n10 ml ", under: parent)
        check(tree(item("订实验用品").children) == "抗体(β-actin,HRP 二抗),枪头,离心管 10 ml",
              "子项：加在待办和子项下面，标题去掉首尾空格、换行变空格：\(tree(item("订实验用品").children))")
        check(store.addSubItem("   ", under: parent) == nil && store.addSubItem("x", under: UUID()) == nil,
              "子项：空标题、找不到上一级时不加")
        check(store.level(of: parent) == 1 && store.level(of: id("抗体")) == 2 && store.level(of: id("β-actin")) == 3
              && !store.canAddChild(to: id("β-actin")) && store.addSubItem("太深", under: id("β-actin")) == nil,
              "子项：连同待办最多三级，第三级下面不能再加")
        store.addSubItem("备用", under: parent, after: id("抗体"))
        check(tree(item("订实验用品").children) == "抗体(β-actin,HRP 二抗),备用,枪头,离心管 10 ml",
              "子项：可以接在某一项后面加")
        store.deleteSub(id("备用"))
        check(store.parentID(of: id("β-actin")) == id("抗体") && store.parentID(of: id("抗体")) == parent
              && store.subChildren(of: id("抗体")).count == 2, "子项：找得到上一级和下一级")
        let progress = item("订实验用品").subProgress
        check(progress.done == 0 && progress.total == 4, "子项：进度只数最末一级（β-actin、HRP 二抗、枪头、离心管）")

        // 勾选：下面跟着变，上面跟着重新算
        store.toggleSub(id("β-actin"))
        check(node("β-actin")?.done == true && node("抗体")?.done == false, "勾选：勾一个子项，上一级还没做完")
        store.toggleSub(id("HRP 二抗"))
        check(node("抗体")?.done == true && !item("订实验用品").done && item("订实验用品").subProgress.done == 2,
              "勾选：子项都勾完了，上一级自动勾上（待办本身还有没做完的）")
        store.toggleSub(id("抗体"))
        check(node("抗体")?.done == false && node("β-actin")?.done == false && node("HRP 二抗")?.done == false,
              "勾选：取消一项，它下面的也都恢复成没做完")
        store.toggleSub(id("抗体"))
        check(node("β-actin")?.done == true && node("HRP 二抗")?.done == true, "勾选：勾上一项，它下面的都勾上")
        store.toggleSub(id("枪头"))
        store.toggleSub(id("离心管 10 ml"))
        check(item("订实验用品").done && item("订实验用品").doneAt == now && titles() == ["回邮件", "✓订实验用品"],
              "勾选：子项全部做完，待办自动勾上，排到已完成里")
        store.toggleSub(id("枪头"))
        check(!item("订实验用品").done && item("订实验用品").doneAt == nil && titles() == ["回邮件", "订实验用品"],
              "勾选：已完成的待办里取消一个子项，待办回到没做完")
        store.toggle(parent)
        check(item("订实验用品").done && item("订实验用品").subProgress.done == 4, "勾选：直接勾待办，子项全部勾上")
        store.toggle(parent)
        check(!item("订实验用品").done && item("订实验用品").subProgress.done == 0, "勾选：取消勾选待办，子项都恢复成没做完")
        store.toggle(parent)
        store.addSubItem("冻存盒", under: parent)
        check(!item("订实验用品").done && item("订实验用品").subProgress.done == 4 && item("订实验用品").subProgress.total == 5,
              "勾选：给已完成的待办加一个子项，待办回到没做完")
        store.deleteSub(id("冻存盒"))
        check(item("订实验用品").done, "勾选：删掉唯一没做完的子项，待办算做完了")
        store.toggle(parent)

        // 排序、层级调整、改名、删除
        store.moveSub(id("枪头"), by: -1)
        check(tree(item("订实验用品").children) == "枪头,抗体(β-actin,HRP 二抗),离心管 10 ml", "调整：上移")
        store.moveSub(id("枪头"), by: -1)
        check(tree(item("订实验用品").children) == "枪头,抗体(β-actin,HRP 二抗),离心管 10 ml", "调整：已经在最上面就不动")
        store.moveSub(id("枪头"), by: 1)
        check(store.indentSub(id("离心管 10 ml")) && tree(item("订实验用品").children) == "抗体(β-actin,HRP 二抗),枪头(离心管 10 ml)",
              "调整：降一级，放到紧挨着的上一项的子项最后：\(tree(item("订实验用品").children))")
        check(!store.indentSub(id("β-actin")), "调整：第三级不能再降")
        store.addSubItem("耗材", under: parent)
        check(store.indentSub(id("耗材")) && tree(item("订实验用品").children) == "抗体(β-actin,HRP 二抗),枪头(离心管 10 ml,耗材)",
              "调整：降一级时排在上一项已有子项的后面")
        _ = store.outdentSub(id("耗材"))
        store.moveSub(id("抗体"), by: 1)
        check(!store.indentSub(id("抗体")) && tree(item("订实验用品").children).hasPrefix("枪头(离心管 10 ml),抗体("),
              "调整：带着子项的放不下（会超过三级）就不动")
        store.moveSub(id("抗体"), by: -1)
        check(store.outdentSub(id("离心管 10 ml")) && tree(item("订实验用品").children) == "抗体(β-actin,HRP 二抗),枪头,离心管 10 ml,耗材",
              "调整：升一级，放在原来上一级的后面：\(tree(item("订实验用品").children))")
        check(!store.outdentSub(id("抗体")), "调整：第二级不能再升")
        store.renameSub(id("离心管 10 ml"), to: "  离心管  ")
        check(node("离心管") != nil, "改名：去掉首尾空格")
        store.renameSub(id("耗材"), to: "  ")
        check(node("耗材") == nil, "改名：改成空白等于删除")
        store.setFolded(id("抗体"), true)
        store.setFolded(parent, true)
        check(node("抗体")?.folded == true && item("订实验用品").folded, "收起：待办和子项都可以收起")

        // 存文件、读回来
        let reloaded = TodoStore(directory: dir, clock: { now })
        let back = reloaded.items.first { $0.title == "订实验用品" }
        check(back?.children == item("订实验用品").children && back?.folded == true, "存文件：子项、收起状态都存下来，读回来一样")
        let raw = (try? String(contentsOf: store.fileURL, encoding: .utf8)) ?? ""
        let other = store.items.first { $0.title == "回邮件" }!
        let otherJSON = String(decoding: (try? JSONEncoder().encode(other)) ?? Data(), as: UTF8.self)
        check(raw.contains("\"children\"") && !otherJSON.contains("children") && !otherJSON.contains("folded"),
              "存文件：没有子项的待办不多写字段")
        let old = Data(#"{"version":1,"day":"2026-12-07","items":[{"id":"6C8E2C3A-1B9F-4C1E-9D7A-1E2F3A4B5C6D","title":"老的一条","done":false}]}"#.utf8)
        let oldDir = root.appendingPathComponent("sub-old", isDirectory: true)
        try? FileManager.default.createDirectory(at: oldDir, withIntermediateDirectories: true)
        try? old.write(to: oldDir.appendingPathComponent("todos.json"))
        let oldStore = TodoStore(directory: oldDir, clock: { now })
        check(oldStore.items.count == 1 && oldStore.items[0].children.isEmpty && !oldStore.items[0].folded,
              "存文件：以前的清单照常读，没有子项")
        let broken = Data(#"{"version":1,"day":"2026-12-07","items":[{"title":"坏子项","children":"不是数组"}]}"#.utf8)
        try? broken.write(to: oldDir.appendingPathComponent("todos.json"))
        let brokenStore = TodoStore(directory: oldDir, clock: { now })
        check(brokenStore.items.map(\.title) == ["坏子项"] && brokenStore.items[0].children.isEmpty,
              "存文件：子项写坏了就当没有，清单照常读")

        // 每天重复、换一天、历史记录、每周小结
        store.setFolded(parent, false)
        store.add("每天的检查")
        let daily = item("每天的检查").id
        store.setDaily(daily, true)
        store.addSubItem("液氮", under: daily)
        store.addSubItem("培养箱", under: daily)
        store.toggleSub(id("液氮"))
        store.toggleSub(id("培养箱"))
        check(item("每天的检查").done, "每天重复：子项都做完就勾上")
        store.toggle(parent)
        now = calendar.date(byAdding: .day, value: 1, to: now)!
        store.rolloverIfNeeded()
        check(!item("每天的检查").done && item("每天的检查").subProgress.done == 0 && store.items.first { $0.title == "订实验用品" } == nil,
              "换一天：每天重复的连子项一起恢复；做完的一次性待办移走")
        let history = (try? String(contentsOf: store.historyURL, encoding: .utf8)) ?? ""
        check(history.contains("- [x] [实验] 订实验用品\n  - [x] 抗体\n    - [x] β-actin\n"),
              "历史记录：子项缩进写在待办下面")
        let entries = History.parse(history)
        check(entries.count == 2 && Set(entries.map(\.title)) == ["订实验用品", "每天的检查"],
              "每周小结：只数最外面的待办，不把子项算进去：\(entries.map(\.title))")

        // JSON：命令行、inbox、AI 安排交过来的子项
        let json = #"""
        {"tasks": [
          {"title": "组会", "kind": "plan", "date": "2026-12-09", "start": "14:00",
           "children": ["准备幻灯片", {"title": "带数据", "children": ["Western", {"title": "qPCR", "done": true}]}]},
          {"title": "别的写法", "subtasks": [{"title": "一", "subtasks": ["二"]}]},
          {"title": "太深", "children": [{"title": "A", "children": [{"title": "B", "children": [{"title": "C", "children": ["D"]}]}]}]}
        ]}
        """#
        let envelope = try? PlanEnvelope.decode(Data(json.utf8))
        check(envelope?.tasks.count == 3 && envelope?.tasks[0].children?.count == 2
              && envelope?.tasks[0].children?[1].children?[1] == PlannedStep(title: "qPCR", done: true)
              && envelope?.tasks[1].children?[0].children?[0].title == "二",
              "JSON：子项可以是一句话或 {title, children}；也认 subtasks")
        let added = store.add(planned: envelope?.tasks ?? [])
        check(added.count == 3 && tree(added[0].children) == "准备幻灯片,带数据(Western,✓qPCR)" && !added[0].done,
              "JSON：加进清单，子项的勾选状态保留：\(added.first.map { tree($0.children) } ?? "-")")
        check(added.count == 3 && tree(added[2].children) == "A(B,C,D)",
              "JSON：超过三级的不丢，摊平放到第三级：\(added.count == 3 ? tree(added[2].children) : "-")")
        let listed = PlannedTask(item: added[0], categoryName: nil)
        let listedJSON = String(decoding: (try? JSONEncoder().encode(listed)) ?? Data(), as: UTF8.self)
        check(listed.children?.count == 2 && listed.children?[1].children?[1].done == true
              && listed.children?[0].done == nil && listedJSON.contains("\"children\""),
              "命令行 list --json：带上子项，做完的写 done: true")
        check(PlannedStep.count(envelope?.tasks[0].children) == 4, "JSON：数得出一共几个子项")

        // 命令行的文字写法：缩进的行是子项
        let categories = store.categories
        let text = "订实验用品 #实验 @明天\n  - 抗体\n      β-actin\n      HRP 二抗\n  - 枪头\n回邮件\n\t离心管\n"
        let parsed = CommandLineTool.parseText(text, categories: categories, now: now)
        check(parsed.count == 2 && parsed[0].title == "订实验用品" && parsed[0].category == "实验" && parsed[0].kind == "plan"
              && parsed[0].children?.map(\.title) == ["抗体", "枪头"]
              && parsed[0].children?[0].children?.map(\.title) == ["β-actin", "HRP 二抗"]
              && parsed[1].children?.map(\.title) == ["离心管"],
              "命令行：往里缩进的行是上一条的子项，行首的「- 」去掉，Tab 也算缩进")
        let flat = CommandLineTool.parseText("  只有缩进\n- 带横线", categories: categories, now: now)
        check(flat.map(\.title) == ["只有缩进", "带横线"] && flat.allSatisfy { $0.children == nil },
              "命令行：第一行就缩进的当普通待办；顶格写的「- 」也去掉")

        // 界面状态：开始输入子项
        let ui = UIState()
        store.setFolded(added[0].id, true)
        ui.beginSubItem(under: added[0].id, store: store)
        check(ui.subComposer == SubComposerTarget(parent: added[0].id, after: nil) && !(store.items.first { $0.id == added[0].id }?.folded ?? true),
              "界面：开始加子项时展开这一条")
        ui.subComposer = nil
        ui.beginSubItem(under: id("Western"), store: store)
        check(ui.subComposer == nil, "界面：第三级的子项下面不打开输入框")
    }
}
