import AppKit

// 命令行：让别的程序（终端、脚本、Claude Code 这类 AI 助手）往浮窗里加待办、读清单。
//
//   FloatTodo add '{"tasks":[{"title":"组会","kind":"plan","date":"2026-12-04","start":"14:00","end":"16:00"}]}'
//   FloatTodo add "跑 Western #实验 @明天 9-12点" "回审稿意见 @周五前 !!"
//   echo '...' | FloatTodo add
//   FloatTodo list [--json]
//
// 加的待办不直接写进清单文件，而是放进数据文件夹的 inbox：开着的浮窗马上加进去；没开的话下次打开时加。
// 这样就不会和正在用的浮窗抢着写同一个文件。

enum CommandLineTool {
    static let commands: Set<String> = ["add", "list", "help", "--help", "-h"]

    /// 第一个参数是命令时，按命令行工具跑，返回退出码；不是的话返回 nil，照常打开浮窗。
    static func runIfCommand(_ arguments: [String]) -> Int32? {
        guard let command = arguments.dropFirst().first, commands.contains(command) else { return nil }
        var rest = Array(arguments.dropFirst(2))
        var directory = TodoStore.defaultDirectory
        if let i = rest.firstIndex(of: "--data-dir"), rest.indices.contains(i + 1) {
            directory = URL(fileURLWithPath: rest[i + 1], isDirectory: true)
            rest.removeSubrange(i...(i + 1))
        }
        switch command {
        case "add": return add(rest, directory: directory)
        case "list": return list(json: rest.contains("--json"), directory: directory)
        default:
            print(usage)
            return 0
        }
    }

    static let usage = """
    浮窗待办 · 命令行

    用法：
      FloatTodo add '<JSON>'          加一批整理好的待办（格式见下）
      FloatTodo add "文字" ["文字"…]   一条一条加，写法和浮窗输入栏一样：#类型 !! @明天 14:00-16:00 @周五前
      FloatTodo add                   从标准输入读（JSON，或每行一条文字；往里缩进的行是上一条的子项）
      FloatTodo list [--json]         看清单（--json 给程序读）

    JSON 格式（可以是 {"tasks":[…]}、一个数组，或者单独一条）：
      {"tasks": [
        {"title": "组会", "kind": "plan", "date": "2026-12-04", "start": "14:00", "end": "16:00"},
        {"title": "回复审稿意见", "kind": "deadline", "date": "2026-12-05", "category": "文章", "urgent": true},
        {"title": "订实验用品", "kind": "todo", "category": "实验",
         "children": [{"title": "抗体", "children": ["β-actin", "HRP 二抗"]}, "枪头", "离心管"]},
        {"title": "整理实验记录", "kind": "todo", "daily": true}
      ]}
      kind：todo 不定时间，一直显示；plan 安排在那天（那段时间）做，到那天才出现；deadline 截止日期，一直显示。
      date 写 yyyy-MM-dd（也认「明天」「周五」）；start / end 写 HH:mm；category 写已有的类型名。
      children 是子项：一句话，或者 {"title": …, "children": […]}；连同待办本身最多三级，再深的放到第三级。

    文字的写法里，往里缩进（空格或 Tab，前面可以带「- 」）的行是上一条的子项，再缩进一层是子项的子项：
      订实验用品 #实验 @明天
        - 抗体
          - β-actin
        - 枪头

    加的待办先放进数据文件夹的 inbox，浮窗开着时马上出现，没开的话下次打开时加进去。
    选项：--data-dir <文件夹> 用另一份数据（调试用）。
    """

    // MARK: add

    private static func add(_ args: [String], directory: URL) -> Int32 {
        var inputs = args.filter { $0 != "-" }
        if inputs.isEmpty {
            guard args.contains("-") || isatty(STDIN_FILENO) == 0 else {
                FileHandle.standardError.write(Data("没有要加的内容。\n\n\(usage)\n".utf8))
                return 2
            }
            let data = FileHandle.standardInput.readDataToEndOfFile()
            inputs = [String(decoding: data, as: UTF8.self)]
        }
        let categories = TodoStore.peek(directory: directory).categories
        var tasks: [PlannedTask] = []
        var note: String?
        for input in inputs {
            let clean = input.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty else { continue }
            if clean.hasPrefix("{") || clean.hasPrefix("[") {
                do {
                    let envelope = try PlanEnvelope.decode(Data(clean.utf8))
                    tasks += envelope.tasks
                    note = note ?? envelope.note
                } catch {
                    FileHandle.standardError.write(Data("看不懂这段 JSON：\(describe(error))\n".utf8))
                    return 2
                }
            } else {
                tasks += parseText(input, categories: categories)
            }
        }
        tasks = tasks.filter { !$0.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard !tasks.isEmpty else {
            FileHandle.standardError.write(Data("没有要加的待办（标题都是空的）。\n".utf8))
            return 2
        }
        do {
            try PlanInbox.drop(PlanEnvelope(tasks: tasks, note: note), directory: directory)
        } catch {
            FileHandle.standardError.write(Data("没能交给浮窗：\(error.localizedDescription)\n".utf8))
            return 1
        }
        let now = Date()
        print("已交给浮窗 \(tasks.count) 条：")
        for task in tasks {
            var line = "  · \(task.title)  [\(task.timeLabel(now: now))]"
            if let category = task.category { line += " #\(category)" }
            if task.urgent == true { line += " !!" }
            if task.daily == true { line += " 每天" }
            print(line)
            printSteps(SubTree.make(task.children ?? []), depth: 2)
        }
        if directory.standardizedFileURL != TodoStore.defaultDirectory.standardizedFileURL {
            print("放在 \(PlanInbox.folder(in: directory).path)，用这个数据文件夹的浮窗打开时会加进去。")
        } else {
            print(isAppRunning ? "浮窗开着，马上就会出现。" : "浮窗没开，下次打开时加进去。")
        }
        return 0
    }

    /// 一行一条的文字。往里缩进的行是上一条的子项（缩进得更多是子项的子项）；行首的「- 」「* 」「• 」可写可不写。
    static func parseText(_ text: String, categories: [TodoCategory], now: Date = Date()) -> [PlannedTask] {
        var tasks: [PlannedTask] = []
        // 当前这条待办下面的子项：每一行的缩进和文字，最后再拼成树。
        var steps: [(indent: Int, title: String)] = []
        func flush() {
            guard !tasks.isEmpty, !steps.isEmpty else { return }
            tasks[tasks.count - 1].children = tree(steps[...])
            steps = []
        }
        for raw in text.split(whereSeparator: \.isNewline) {
            var indent = 0
            var body = Substring(raw)
            while let c = body.first, c == " " || c == "\t" || c == "\u{3000}" {
                indent += c == "\t" ? 4 : (c == "\u{3000}" ? 2 : 1)
                body = body.dropFirst()
            }
            for bullet in ["- ", "* ", "• ", "· ", "+ "] where body.hasPrefix(bullet) {
                body = body.dropFirst(bullet.count)
                break
            }
            let line = body.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }
            if indent > 0 && !tasks.isEmpty {
                steps.append((indent, line))
                continue
            }
            flush()
            let parsed = QuickEntry.parse(line, categories: categories, now: now)
            guard !parsed.title.isEmpty else { continue }
            tasks.append(PlannedTask(quick: parsed, categories: categories))
        }
        flush()
        return tasks
    }

    /// 按缩进把几行拼成子项：比第一行缩进得多的，算前一行的子项。
    private static func tree(_ lines: ArraySlice<(indent: Int, title: String)>) -> [PlannedStep] {
        var result: [PlannedStep] = []
        var rest = lines
        while let first = rest.first {
            rest = rest.dropFirst()
            let inner = rest.prefix { $0.indent > first.indent }
            rest = rest.dropFirst(inner.count)
            result.append(PlannedStep(title: first.title, children: inner.isEmpty ? nil : tree(inner)))
        }
        return result
    }

    private static func printSteps(_ list: [SubItem], depth: Int) {
        for node in list {
            print(String(repeating: "  ", count: depth) + (node.done ? "☑ " : "☐ ") + node.title)
            printSteps(node.children, depth: depth + 1)
        }
    }

    private static var isAppRunning: Bool {
        let me = ProcessInfo.processInfo.processIdentifier
        let id = Bundle.main.bundleIdentifier ?? "local.floattodo"
        return NSRunningApplication.runningApplications(withBundleIdentifier: id)
            .contains { $0.processIdentifier != me && !$0.isTerminated }
    }

    private static func describe(_ error: Error) -> String {
        switch error {
        case DecodingError.keyNotFound(let key, _): return "少了「\(key.stringValue)」"
        case DecodingError.typeMismatch(_, let context), DecodingError.valueNotFound(_, let context),
             DecodingError.dataCorrupted(let context):
            let path = context.codingPath.map(\.stringValue).joined(separator: ".")
            return (path.isEmpty ? "" : "\(path)：") + context.debugDescription
        default: return error.localizedDescription
        }
    }

    // MARK: list

    private static func list(json: Bool, directory: URL) -> Int32 {
        let (items, categories) = TodoStore.peek(directory: directory)
        let now = Date()
        let open = items.filter { !$0.done }
        func name(_ item: TodoItem) -> String? { categories.first { $0.id == item.category }?.name }
        func byTime(_ a: TodoItem, _ b: TodoItem) -> Bool {
            (a.due?.moment() ?? .distantFuture) < (b.due?.moment() ?? .distantFuture)
        }
        let agenda = open.filter { $0.isAgenda(now) }.sorted(by: byTime)
        let later = open.filter { $0.isLater(now) }.sorted(by: byTime)
        let regular = open.filter { !$0.isAgenda(now) && !$0.isLater(now) }

        if json {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            let tasks = (agenda + regular + later).map { PlannedTask(item: $0, categoryName: name($0)) }
            guard let data = try? encoder.encode(PlanEnvelope(tasks: tasks, note: nil)) else { return 1 }
            print(String(decoding: data, as: UTF8.self))
            return 0
        }

        func line(_ item: TodoItem) -> String {
            var text = "  ☐ \(item.title)"
            if let due = item.due {
                text += "  [" + DueStyle.text(due, kind: item.dueKind, state: item.dueState(now) ?? .upcoming,
                                              now: now, done: false) + "]"
            }
            if let category = name(item) { text += " #\(category)" }
            if item.urgent { text += " !!" }
            if item.daily { text += " 每天" }
            return text
        }
        func show(_ item: TodoItem) {
            var text = line(item)
            let progress = item.subProgress
            if progress.total > 0 { text += "  （子项 \(progress.done)/\(progress.total)）" }
            print(text)
            printSteps(item.children, depth: 3)
        }
        if open.isEmpty { print("清单是空的。") }
        if !agenda.isEmpty {
            print("今天的安排（\(agenda.count)）")
            agenda.forEach(show)
        }
        if !regular.isEmpty {
            print("待办（\(regular.count)）")
            regular.forEach(show)
        }
        if !later.isEmpty {
            print("以后的安排（\(later.count)）")
            later.forEach(show)
        }
        let done = items.count - open.count
        if done > 0 { print("已完成 \(done) 条") }
        return 0
    }
}

extension PlannedTask {
    /// 浮窗输入栏的写法（「跑 Western #实验 @明天 9-12点」）换成一条整理好的待办。
    init(quick parsed: QuickEntry.Result, categories: [TodoCategory]) {
        self.init(title: parsed.title,
                  category: parsed.category.flatMap { id in categories.first { $0.id == id }?.name },
                  urgent: parsed.urgent ? true : nil)
        guard let due = parsed.due else {
            kind = "todo"
            return
        }
        Self.fill(&self, due: due, deadline: parsed.deadline)
    }

    /// 清单里的一条，换成同样的写法（list --json 用）。
    init(item: TodoItem, categoryName: String?) {
        self.init(title: item.title, category: categoryName, urgent: item.urgent ? true : nil,
                  daily: item.daily ? true : nil,
                  children: item.children.isEmpty ? nil : item.children.map(PlannedStep.init))
        guard let due = item.due else {
            kind = "todo"
            return
        }
        Self.fill(&self, due: due, deadline: item.dueKind == .deadline)
    }

    private static func fill(_ task: inout PlannedTask, due: DueDate, deadline: Bool) {
        task.kind = deadline ? "deadline" : "plan"
        task.date = String(format: "%04d-%02d-%02d", due.year, due.month, due.day)
        task.start = due.minuteOfDay.map(DueDate.clock)
        task.end = deadline ? nil : due.endMinuteOfDay.map(DueDate.clock)
    }
}
