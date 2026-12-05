import Foundation

/// 一条整理好的待办：AI 安排出来的，或者别的程序（比如 Claude Code）通过命令行交过来的。
/// 用 JSON 传，字段都是可以看懂的文字：
///   {"title": "组会", "category": "组会", "urgent": false, "kind": "plan",
///    "date": "2026-12-04", "start": "14:00", "end": "16:00", "daily": false,
///    "children": ["准备幻灯片", {"title": "带数据", "children": ["Western 结果"]}]}
struct PlannedTask: Codable, Equatable, Identifiable {
    /// 只在界面上区分每一条，不写进 JSON。
    var id = UUID()
    var title: String
    /// 类型名（「实验」「文章」）；对不上已有类型的当作未分类。
    var category: String?
    var urgent: Bool?
    /// "todo"：不定时间，一直显示；"plan"：安排在某天（某段时间）做，到那天才显示；"deadline"：截止日期，一直显示。
    var kind: String?
    /// "2026-12-04"（也认「明天」「周五」这样的写法）。
    var date: String?
    /// "14:00"
    var start: String?
    /// "16:00"
    var end: String?
    var daily: Bool?
    /// 子项（可以再有一层子项）。
    var children: [PlannedStep]?

    enum CodingKeys: String, CodingKey {
        case title, category, urgent, kind, date, start, end, daily, children
    }
    /// 别的程序可能写成 subtasks，也认。
    private enum AliasKeys: String, CodingKey { case subtasks }

    init(title: String, category: String? = nil, urgent: Bool? = nil, kind: String? = nil,
         date: String? = nil, start: String? = nil, end: String? = nil, daily: Bool? = nil,
         children: [PlannedStep]? = nil) {
        self.title = title
        self.category = category
        self.urgent = urgent
        self.kind = kind
        self.date = date
        self.start = start
        self.end = end
        self.daily = daily
        self.children = children
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        title = try c.decode(String.self, forKey: .title)
        func text(_ key: CodingKeys) -> String? {
            let value = ((try? c.decodeIfPresent(String.self, forKey: key)) ?? nil)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return value?.isEmpty == false ? value : nil
        }
        category = text(.category)
        urgent = (try? c.decodeIfPresent(Bool.self, forKey: .urgent)) ?? nil
        kind = text(.kind)?.lowercased()
        date = text(.date)
        start = text(.start)
        end = text(.end)
        daily = (try? c.decodeIfPresent(Bool.self, forKey: .daily)) ?? nil
        let aliases = try? decoder.container(keyedBy: AliasKeys.self)
        children = ((try? c.decodeIfPresent([PlannedStep].self, forKey: .children)) ?? nil)
            ?? ((try? aliases?.decodeIfPresent([PlannedStep].self, forKey: .subtasks)) ?? nil)
        if children?.isEmpty == true { children = nil }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(title, forKey: .title)
        try c.encodeIfPresent(category, forKey: .category)
        try c.encodeIfPresent(urgent, forKey: .urgent)
        try c.encodeIfPresent(kind, forKey: .kind)
        try c.encodeIfPresent(date, forKey: .date)
        try c.encodeIfPresent(start, forKey: .start)
        try c.encodeIfPresent(end, forKey: .end)
        try c.encodeIfPresent(daily, forKey: .daily)
        if let children, !children.isEmpty { try c.encode(children, forKey: .children) }
    }

    /// 换算成清单里的时间。看不懂的日期、时间就当没写。
    func resolved(now: Date, calendar: Calendar = DueDate.calendar) -> (due: DueDate?, kind: DueKind) {
        let kind: DueKind = self.kind == "deadline" ? .deadline : .plan
        guard self.kind != "todo" else { return (nil, .plan) }
        let day: DueDate? = date.flatMap { raw in
            DueDate(string: raw).map { DueDate(year: $0.year, month: $0.month, day: $0.day) }
                ?? DueParser.parts(raw, now: now, calendar: calendar)?.date
        }
        func minute(_ raw: String?) -> Int? {
            guard let raw else { return nil }
            return DueDate.minute(clock: raw) ?? DueParser.time(raw)
        }
        let startMinute = minute(start)
        let endMinute = startMinute == nil ? nil : minute(end)
        guard day != nil || startMinute != nil else { return (nil, .plan) }
        let due = DueParser.compose(DueParser.Parts(date: day, minute: startMinute, endMinute: endMinute),
                                    now: now, calendar: calendar)
        return (due, kind)
    }

    /// 给人看的一行：「周四 14:00–16:00」「截止 周五」「不定时间」。
    func timeLabel(now: Date) -> String {
        let value = resolved(now: now)
        guard let due = value.due else { return "不定时间" }
        let label = due.label(now: now)
        return value.kind == .deadline ? "截止 " + label : label
    }
}

/// 一条子项。JSON 里可以直接写一句话（"抗体"），也可以写成 {"title": "抗体", "children": [...], "done": true}。
struct PlannedStep: Codable, Equatable {
    var title: String
    var done: Bool?
    var children: [PlannedStep]?

    init(title: String, done: Bool? = nil, children: [PlannedStep]? = nil) {
        self.title = title
        self.done = done
        self.children = children
    }

    enum CodingKeys: String, CodingKey { case title, done, children }
    private enum AliasKeys: String, CodingKey { case subtasks }

    init(from decoder: Decoder) throws {
        if let text = try? decoder.singleValueContainer().decode(String.self) {
            self.init(title: text)
            return
        }
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let title = try c.decode(String.self, forKey: .title)
        let done = (try? c.decodeIfPresent(Bool.self, forKey: .done)) ?? nil
        let aliases = try? decoder.container(keyedBy: AliasKeys.self)
        let children = ((try? c.decodeIfPresent([PlannedStep].self, forKey: .children)) ?? nil)
            ?? ((try? aliases?.decodeIfPresent([PlannedStep].self, forKey: .subtasks)) ?? nil)
        self.init(title: title, done: done, children: children?.isEmpty == true ? nil : children)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(title, forKey: .title)
        if done == true { try c.encode(true, forKey: .done) }
        if let children, !children.isEmpty { try c.encode(children, forKey: .children) }
    }

    /// 清单里的子项换成这种写法（list --json 用）。
    init(_ node: SubItem) {
        self.init(title: node.title, done: node.done ? true : nil,
                  children: node.children.isEmpty ? nil : node.children.map(PlannedStep.init))
    }

    /// 「抗体、枪头」这样一共几条（算上下面的）。
    static func count(_ list: [PlannedStep]?) -> Int {
        (list ?? []).reduce(0) { $0 + 1 + count($1.children) }
    }
}

/// 一批待办，外加一句说明（AI 说它是怎么安排的）。
struct PlanEnvelope: Codable, Equatable {
    var tasks: [PlannedTask]
    var note: String?

    /// 认两种写法：{"tasks": [...], "note": "..."}，或者直接一个数组 [...]。
    static func decode(_ data: Data) throws -> PlanEnvelope {
        let decoder = JSONDecoder()
        if let envelope = try? decoder.decode(PlanEnvelope.self, from: data) { return envelope }
        if let list = try? decoder.decode([PlannedTask].self, from: data) { return PlanEnvelope(tasks: list, note: nil) }
        if let one = try? decoder.decode(PlannedTask.self, from: data) { return PlanEnvelope(tasks: [one], note: nil) }
        // 都不是的话，用最外层的写法再解一次，好把看得懂的错误报出来。
        return try decoder.decode(PlanEnvelope.self, from: data)
    }
}

/// 别的程序把待办交给浮窗：往数据文件夹的 inbox 里放一个 JSON 文件，浮窗看到以后加进清单、删掉文件。
/// 浮窗没开着也没关系，下次打开时会加进去。
enum PlanInbox {
    static func folder(in directory: URL) -> URL { directory.appendingPathComponent("inbox", isDirectory: true) }

    /// 写一个文件。先写到临时名字再改名，浮窗不会读到写了一半的文件。
    @discardableResult
    static func drop(_ envelope: PlanEnvelope, directory: URL) throws -> URL {
        let folder = folder(in: directory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(envelope)
        let name = "\(Int(Date().timeIntervalSince1970 * 1000))-\(UUID().uuidString.prefix(8))"
        let temporary = folder.appendingPathComponent(".\(name).tmp")
        let final = folder.appendingPathComponent("\(name).json")
        try data.write(to: temporary, options: .atomic)
        try FileManager.default.moveItem(at: temporary, to: final)
        return final
    }

    /// 把 inbox 里的文件都读出来加进清单，读完删掉。看不懂的文件改名成 .bad 留着，不反复报错。
    @discardableResult
    static func collect(into store: TodoStore) -> [TodoItem] {
        let folder = folder(in: store.directory)
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: folder.path) else { return [] }
        var added: [TodoItem] = []
        for name in names.sorted() where name.hasSuffix(".json") && !name.hasPrefix(".") {
            let url = folder.appendingPathComponent(name)
            do {
                let envelope = try PlanEnvelope.decode(Data(contentsOf: url))
                added += store.add(planned: envelope.tasks)
                try? fm.removeItem(at: url)
            } catch {
                NSLog("FloatTodo: 看不懂 inbox 里的 %@：%@", name, String(describing: error))
                try? fm.moveItem(at: url, to: url.appendingPathExtension("bad"))
            }
        }
        return added
    }
}
