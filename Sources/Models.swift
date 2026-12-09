import Foundation
import Combine

/// 一条待办。
struct TodoItem: Identifiable, Codable, Equatable {
    var id: UUID
    var title: String
    var done: Bool
    /// 每天重复：新的一天开始时自动恢复为未完成。
    var daily: Bool
    /// 属于哪个类型（TodoCategory.id）；nil 表示未分类。
    var category: String?
    /// 紧急：排在同组的最前面，并带一面红旗。
    var urgent: Bool
    /// 时间；nil 表示不定时间的普通待办（一直显示）。
    var due: DueDate?
    /// 时间是「安排在这天做」（到那天才显示）还是「截止日期」（一直显示）。
    var dueKind: DueKind
    var createdAt: Date
    var doneAt: Date?
    /// 下面的子项（子项下面还可以再有一层，连同这一条最多三级）。
    var children: [SubItem]
    /// 把子项收起来，只显示「几/几」。
    var folded: Bool

    init(id: UUID = UUID(), title: String, done: Bool = false, daily: Bool = false,
         category: String? = nil, urgent: Bool = false, due: DueDate? = nil, dueKind: DueKind = .plan,
         createdAt: Date = Date(), doneAt: Date? = nil, children: [SubItem] = [], folded: Bool = false) {
        self.id = id
        self.title = title
        self.done = done
        self.daily = daily
        self.category = category
        self.urgent = urgent
        self.due = due.map { TodoItem.normalized($0, kind: dueKind) }
        self.dueKind = dueKind
        self.createdAt = createdAt
        self.doneAt = doneAt
        self.children = children
        self.folded = folded
    }

    enum CodingKeys: String, CodingKey {
        case id, title, done, daily, category, urgent, due, dueKind, createdAt, doneAt, children, folded
    }

    // 缺字段时用默认值，方便以后给文件加新字段或手动编辑。
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        title = try c.decode(String.self, forKey: .title)
        done = try c.decodeIfPresent(Bool.self, forKey: .done) ?? false
        daily = try c.decodeIfPresent(Bool.self, forKey: .daily) ?? false
        category = try c.decodeIfPresent(String.self, forKey: .category)
        urgent = try c.decodeIfPresent(Bool.self, forKey: .urgent) ?? false
        // 手动改文件时把时间写错了，就当没定时间，不让整个文件读不出来。
        due = ((try? c.decodeIfPresent(String.self, forKey: .due)) ?? nil).flatMap { DueDate(string: $0) }
        // 1.1 版只有「到期时间」，一直显示：老文件里带时间的，照旧当截止日期。
        dueKind = ((try? c.decodeIfPresent(String.self, forKey: .dueKind)) ?? nil).flatMap { DueKind(rawValue: $0) }
            ?? (due == nil ? .plan : .deadline)
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        doneAt = try c.decodeIfPresent(Date.self, forKey: .doneAt)
        // 子项写坏了就当没有，不让整个文件读不出来。
        children = ((try? c.decodeIfPresent([SubItem].self, forKey: .children)) ?? nil) ?? []
        folded = ((try? c.decodeIfPresent(Bool.self, forKey: .folded)) ?? nil) ?? false
    }

    /// 没有子项的不写 children、没收起的不写 folded，文件和以前一样干净。
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(title, forKey: .title)
        try c.encode(done, forKey: .done)
        try c.encode(daily, forKey: .daily)
        try c.encodeIfPresent(category, forKey: .category)
        try c.encode(urgent, forKey: .urgent)
        try c.encodeIfPresent(due, forKey: .due)
        try c.encode(dueKind, forKey: .dueKind)
        try c.encode(createdAt, forKey: .createdAt)
        try c.encodeIfPresent(doneAt, forKey: .doneAt)
        if !children.isEmpty { try c.encode(children, forKey: .children) }
        if folded { try c.encode(folded, forKey: .folded) }
    }

    /// 子项里最末一级的做完了几条、一共几条（「订实验用品 2/5」）。
    var subProgress: (done: Int, total: Int) { SubTree.leafProgress(children) }

    /// 截止日期只有一个时刻，不带「到几点」。
    static func normalized(_ due: DueDate, kind: DueKind) -> DueDate {
        guard kind == .deadline, due.endMinuteOfDay != nil else { return due }
        var result = due
        result.endMinuteOfDay = nil
        return result
    }

    /// 时间的状态：安排的按「那天 / 那段时间」算，截止的按期限算。没定时间是 nil。
    func dueState(_ now: Date, calendar: Calendar = DueDate.calendar) -> DueDate.State? {
        guard let due else { return nil }
        return dueKind == .deadline ? due.state(now, calendar: calendar) : due.planState(now, calendar: calendar)
    }

    /// 还没做完，而且已经过期（安排的：那天或那段时间过去了）。
    func isOverdue(_ now: Date, calendar: Calendar = DueDate.calendar) -> Bool {
        !done && dueState(now, calendar: calendar) == .overdue
    }

    /// 安排在以后某一天的（还没到那天，先不在清单里显示）。
    func isLater(_ now: Date, calendar: Calendar = DueDate.calendar) -> Bool {
        guard dueKind == .plan, let due else { return false }
        return due.dayOffset(from: now, calendar: calendar) > 0
    }

    /// 安排在今天的，或者安排在以前、还没做完的：排在清单最上面的「今天的安排」里。
    func isAgenda(_ now: Date, calendar: Calendar = DueDate.calendar) -> Bool {
        guard dueKind == .plan, let due else { return false }
        return due.dayOffset(from: now, calendar: calendar) <= 0
    }
}

/// 待办下面的一条子项。子项下面还可以再有子项（连同待办本身最多三级，见 SubTree.maxLevel）。
/// 有子项的那一级「做完没有」跟着子项走：子项都勾完了它就勾上；勾它等于把下面的都勾上。
struct SubItem: Identifiable, Codable, Equatable {
    var id: UUID
    var title: String
    var done: Bool
    var children: [SubItem]
    /// 把下面的子项收起来。
    var folded: Bool

    init(id: UUID = UUID(), title: String, done: Bool = false, children: [SubItem] = [], folded: Bool = false) {
        self.id = id
        self.title = title
        self.done = done
        self.children = children
        self.folded = folded
    }

    enum CodingKeys: String, CodingKey {
        case id, title, done, children, folded
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decodeIfPresent(UUID.self, forKey: .id)) ?? UUID()
        title = try c.decode(String.self, forKey: .title)
        done = ((try? c.decodeIfPresent(Bool.self, forKey: .done)) ?? nil) ?? false
        children = ((try? c.decodeIfPresent([SubItem].self, forKey: .children)) ?? nil) ?? []
        folded = ((try? c.decodeIfPresent(Bool.self, forKey: .folded)) ?? nil) ?? false
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(title, forKey: .title)
        try c.encode(done, forKey: .done)
        if !children.isEmpty { try c.encode(children, forKey: .children) }
        if folded { try c.encode(folded, forKey: .folded) }
    }
}

/// 子项这棵小树的操作。位置用「路径」表示：[2, 0] 是第 3 个子项下面的第 1 个。
enum SubTree {
    /// 待办本身算第 1 级，子项第 2 级，子项的子项第 3 级。
    static let maxLevel = 3

    static func path(of id: UUID, in list: [SubItem]) -> [Int]? {
        for (i, node) in list.enumerated() {
            if node.id == id { return [i] }
            if let rest = path(of: id, in: node.children) { return [i] + rest }
        }
        return nil
    }

    static func node(at path: [Int], in list: [SubItem]) -> SubItem? {
        guard let first = path.first, list.indices.contains(first) else { return nil }
        return path.count == 1 ? list[first] : node(at: Array(path.dropFirst()), in: list[first].children)
    }

    /// 改某个子项下面的那一串（parent 是空路径时改最上面那一串）。
    static func withList(_ list: inout [SubItem], parent: ArraySlice<Int>, _ body: (inout [SubItem]) -> Void) {
        guard let first = parent.first else { return body(&list) }
        guard list.indices.contains(first) else { return }
        withList(&list[first].children, parent: parent.dropFirst(), body)
    }

    static func setAll(_ list: inout [SubItem], done: Bool) {
        for i in list.indices {
            list[i].done = done
            setAll(&list[i].children, done: done)
        }
    }

    /// 从下往上整理：有子项的那一级，子项都做完了才算做完。
    static func settle(_ list: inout [SubItem]) {
        for i in list.indices where !list[i].children.isEmpty {
            settle(&list[i].children)
            list[i].done = list[i].children.allSatisfy { $0.done }
        }
    }

    /// 最末一级的子项做完了几条、一共几条。
    static func leafProgress(_ list: [SubItem]) -> (done: Int, total: Int) {
        list.reduce((0, 0)) { sum, node in
            if node.children.isEmpty { return (sum.0 + (node.done ? 1 : 0), sum.1 + 1) }
            let inner = leafProgress(node.children)
            return (sum.0 + inner.done, sum.1 + inner.total)
        }
    }

    /// 这一串最深有几层（空的是 0）。
    static func height(_ list: [SubItem]) -> Int {
        list.map { 1 + height($0.children) }.max() ?? 0
    }

    /// 整理好的子项（AI 或命令行给的）换成清单里的子项。超过三级的不丢，摊平放到第三级里。
    static func make(_ steps: [PlannedStep], level: Int = 2) -> [SubItem] {
        var result: [SubItem] = []
        for step in steps {
            let title = clean(step.title)
            guard !title.isEmpty else { continue }
            let children = step.children ?? []
            if level >= maxLevel {
                result.append(SubItem(title: title, done: step.done ?? false))
                result += make(children, level: level)
            } else {
                result.append(SubItem(title: title, done: step.done ?? false, children: make(children, level: level + 1)))
            }
        }
        settle(&result)
        return result
    }

    /// 子项的标题：一行字，不读「#类型」「@时间」这些标记。
    static func clean(_ raw: String) -> String {
        raw.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// 待办的类型（比如「实验」「文章」）：一个名字加一种颜色。
struct TodoCategory: Identifiable, Codable, Equatable {
    var id: String
    var name: String
    /// 颜色名，取自 TagPalette.keys。
    var color: String

    init(id: String = TodoCategory.newID(), name: String, color: String) {
        self.id = id
        self.name = name
        self.color = color
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? TodoCategory.newID()
        color = try c.decodeIfPresent(String.self, forKey: .color) ?? "gray"
    }

    static func newID() -> String { String(UUID().uuidString.prefix(8)).lowercased() }
}

/// 类型可以选的颜色。红色留给「紧急」，不在这里。
enum TagPalette {
    static let keys = ["green", "blue", "orange", "purple", "pink", "teal", "yellow", "indigo", "brown", "gray"]

    static func name(_ key: String) -> String {
        switch key {
        case "green": return "绿色"
        case "blue": return "蓝色"
        case "orange": return "橙色"
        case "purple": return "紫色"
        case "pink": return "粉色"
        case "teal": return "青色"
        case "yellow": return "黄色"
        case "indigo": return "靛蓝"
        case "brown": return "棕色"
        default: return "灰色"
        }
    }
}

/// 只看哪一部分待办。
enum TodoFilter: Equatable {
    case all
    case category(String)
    case urgent
    /// 日程：所有定了时间的（安排的和截止的），按日子排。
    case schedule
}

/// 按类型分组后的一组待办；category 为 nil 的是「未分类」。
struct TodoGroup: Identifiable {
    var id: String
    var category: TodoCategory?
    var items: [TodoItem]
}

/// 输入时顺手写的标记：开头或结尾的「#类型名」归类，「!!」（或单独的一个「!」）标为紧急，
/// 「@明天」「@周五 14:00-16:00」「@12-5」安排时间，「@周五前」定截止日期。
enum QuickEntry {
    struct Result: Equatable {
        var title: String
        var category: String?
        var urgent: Bool
        var due: DueDate? = nil
        /// 写的是「@周五前」「@周五截止」：截止日期，不是安排在那天。
        var deadline = false
    }

    private static let marks: Set<Character> = ["!", "！"]
    private static let hashes: Set<Character> = ["#", "＃"]
    private static let ats: Set<Character> = ["@", "＠"]
    /// 「@周五前」「@12-5截止」：截止日期。
    private static let deadlineSuffixes = ["截止前", "截止", "之前", "以前", "前"]

    static func parse(_ raw: String, categories: [TodoCategory],
                      now: Date = Date(), calendar: Calendar = DueDate.calendar) -> Result {
        let original = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        var text = Substring(original)
        var category: String?
        var urgent = false
        var dueDay: DueDate?
        var dueMinute: Int?
        var dueEnd: Int?
        var deadline = false

        /// 「@明天」「@15:00」「@周五前」这样的词读成时间（第二项：是不是截止日期）；不是这种词就返回 nil。
        func dueParts(_ word: Substring) -> (parts: DueParser.Parts, deadline: Bool)? {
            guard let first = word.first, ats.contains(first) else { return nil }
            let body = String(word.dropFirst())
            if let parts = DueParser.parts(body, now: now, calendar: calendar) { return (parts, false) }
            for suffix in deadlineSuffixes where body.hasSuffix(suffix) && body.count > suffix.count {
                if let parts = DueParser.parts(String(body.dropLast(suffix.count)), now: now, calendar: calendar) {
                    return (parts, true)
                }
            }
            return nil
        }

        func trim() {
            while let first = text.first, first.isWhitespace { text.removeFirst() }
            while let last = text.last, last.isWhitespace { text.removeLast() }
        }
        /// 这个词是不是标记；是的话记下来。
        func consume(_ word: Substring) -> Bool {
            guard let first = word.first else { return false }
            if word.allSatisfy({ marks.contains($0) }) {
                urgent = true
                return true
            }
            if hashes.contains(first) {
                let name = word.dropFirst().lowercased()
                if let hit = categories.first(where: { $0.name.lowercased() == name }) {
                    category = hit.id
                    return true
                }
            }
            if let found = dueParts(word) {
                if let day = found.parts.date { dueDay = day }
                if let minute = found.parts.minute {
                    dueMinute = minute
                    dueEnd = found.parts.endMinute
                }
                if found.deadline { deadline = true }
                return true
            }
            return false
        }

        // 只看最前和最后的词，中间的文字原样保留。
        var changed = true
        while changed && !text.isEmpty {
            changed = false
            trim()
            let head = text.prefix { !$0.isWhitespace }
            if consume(head) {
                text = text.dropFirst(head.count)
                // 「@明天 15:00 开会」「@周四 14:00-16:00 组会」：日期后面紧跟着的时间也算进来。
                if let found = dueParts(head), found.parts.date != nil, found.parts.minute == nil {
                    trim()
                    let next = text.prefix { !$0.isWhitespace }
                    if let range = DueParser.timeRange(String(next)) {
                        dueMinute = range.start
                        dueEnd = range.end
                        text = text.dropFirst(next.count)
                    }
                }
                changed = true
                continue
            }
            let tailLength = text.reversed().prefix { !$0.isWhitespace }.count
            let tail = text.suffix(tailLength)
            if consume(tail) {
                text = text.dropLast(tailLength)
                changed = true
                continue
            }
            // 结尾是「@明天 15:00」「@周四 14:00-16:00」：时间前面那个词是日期。
            if let range = DueParser.timeRange(String(tail)) {
                var rest = text.dropLast(tailLength)
                while let last = rest.last, last.isWhitespace { rest.removeLast() }
                let previousLength = rest.reversed().prefix { !$0.isWhitespace }.count
                if let found = dueParts(rest.suffix(previousLength)), let day = found.parts.date, found.parts.minute == nil {
                    dueDay = day
                    dueMinute = range.start
                    dueEnd = range.end
                    if found.deadline { deadline = true }
                    text = rest.dropLast(previousLength)
                    changed = true
                }
            }
        }
        trim()
        // 紧贴在文字前后的「!!」。单个感叹号当作普通标点，不动它。
        let leading = text.prefix { marks.contains($0) }.count
        if leading >= 2 {
            text = text.dropFirst(leading)
            urgent = true
        }
        let trailing = text.reversed().prefix { marks.contains($0) }.count
        if trailing >= 2 {
            text = text.dropLast(trailing)
            urgent = true
        }
        trim()
        // 去掉标记后什么都不剩，就当它不是标记，原样保留。
        guard !text.isEmpty else { return Result(title: original, category: nil, urgent: false) }
        let due = DueParser.compose(DueParser.Parts(date: dueDay, minute: dueMinute, endMinute: dueEnd), now: now, calendar: calendar)
        return Result(title: String(text), category: category, urgent: urgent, due: due, deadline: due != nil && deadline)
    }
}

private struct StoreFile: Codable {
    var version: Int
    /// 上一次整理清单的日期（yyyy-MM-dd）。
    var day: String
    /// 类型列表。老版本的文件里没有这一项。
    var categories: [TodoCategory]?
    var items: [TodoItem]
}

/// 待办数据：保存在本地 JSON 文件里，未完成的排在前面，已完成的排在后面。
final class TodoStore: ObservableObject {
    @Published private(set) var items: [TodoItem] = []
    @Published private(set) var categories: [TodoCategory] = TodoStore.defaultCategories
    @Published private(set) var day: String = ""

    let directory: URL
    private let clock: () -> Date

    var fileURL: URL { directory.appendingPathComponent("todos.json") }
    var historyURL: URL { directory.appendingPathComponent("history.md") }

    static var defaultDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("FloatTodo", isDirectory: true)
    }

    static let defaultCategories = [
        TodoCategory(id: "experiment", name: "实验", color: "green"),
        TodoCategory(id: "paper", name: "文章", color: "blue"),
    ]
    static let maxCategories = 12
    static let maxCategoryName = 12

    init(directory: URL = TodoStore.defaultDirectory, clock: @escaping () -> Date = { Date() }) {
        self.directory = directory
        self.clock = clock
        load()
        rolloverIfNeeded()
    }

    var doneCount: Int { items.lazy.filter { $0.done }.count }
    var urgentCount: Int { items.lazy.filter { !$0.done && $0.urgent }.count }

    // MARK: 显示顺序

    func category(_ id: String?) -> TodoCategory? {
        guard let id else { return nil }
        return categories.first { $0.id == id }
    }

    /// 这一条实际归在哪个类型下（类型被删掉的算未分类）。
    private func categoryID(of item: TodoItem) -> String? { category(item.category)?.id }

    func matches(_ item: TodoItem, _ filter: TodoFilter) -> Bool {
        switch filter {
        case .all: return true
        case .urgent: return item.urgent
        case .category(let id): return categoryID(of: item) == id
        case .schedule: return item.due != nil
        }
    }

    /// 这一条现在在不在清单里（安排在以后某天的，到那天才出现；在「日程」里一直看得到）。
    func isShown(_ item: TodoItem, filter: TodoFilter = .all) -> Bool {
        matches(item, filter) && (filter == .schedule || item.done || !item.isLater(clock()))
    }

    /// 按时间先后排（同一时刻的保持原来的顺序）：日子早的在前；同一天里定了几点的按几点排，没定几点的排在后面。
    private func byTime(_ list: [TodoItem]) -> [TodoItem] {
        func key(_ item: TodoItem) -> (Date, Int) {
            guard let due = item.due else { return (.distantFuture, 0) }
            return (due.startOfDay(), due.minuteOfDay ?? 24 * 60)
        }
        return list.enumerated().sorted { a, b in
            let left = key(a.element)
            let right = key(b.element)
            if left != right { return left < right }
            return a.offset < b.offset
        }.map { $0.element }
    }

    /// 清单最上面「今天的安排」：安排在今天的，和以前安排了、还没做完的，按时间先后排。
    func agenda(filter: TodoFilter = .all) -> [TodoItem] {
        guard filter != .schedule else { return [] }
        let now = clock()
        return byTime(items.filter { !$0.done && $0.isAgenda(now) && matches($0, filter) })
    }

    /// 未完成的普通待办（不定时间的和带截止日期的）：紧急的排在前面，其余保持手动排的顺序。
    /// 「今天的安排」另外列，安排在以后的先不列。只看「日程」时列出所有定了时间的，按时间先后排。
    func pending(filter: TodoFilter = .all) -> [TodoItem] {
        if filter == .schedule {
            return byTime(items.filter { !$0.done && matches($0, filter) })
        }
        let open = items.filter { !$0.done && isRegular($0) && matches($0, filter) }
        return open.filter { $0.urgent } + open.filter { !$0.urgent }
    }

    /// 普通待办：不定时间的，或者带截止日期的（安排在某天的不算）。
    private func isRegular(_ item: TodoItem) -> Bool { item.due == nil || item.dueKind == .deadline }

    /// 「日程」里的一天。
    struct ScheduleDay: Identifiable, Equatable {
        /// "overdue"，或者 yyyy-MM-dd
        var id: String
        var title: String
        var overdue: Bool
        var items: [TodoItem]
    }

    /// 「日程」：所有定了时间、还没做完的，按日子分开。已经过期的放在最前面一组。
    func scheduleDays(_ items: [TodoItem]? = nil) -> [ScheduleDay] {
        let now = clock()
        let list = items ?? pending(filter: .schedule)
        var result: [ScheduleDay] = []
        let late = list.filter { $0.isOverdue(now) }
        if !late.isEmpty { result.append(ScheduleDay(id: "overdue", title: "已过期", overdue: true, items: late)) }
        for item in list where !item.isOverdue(now) {
            guard let due = item.due else { continue }
            let key = TodoStore.dayString(due.startOfDay())
            if let i = result.firstIndex(where: { $0.id == key }) {
                result[i].items.append(item)
            } else {
                result.append(ScheduleDay(id: key, title: TodoStore.scheduleTitle(due, now: now), overdue: false, items: [item]))
            }
        }
        return result
    }

    /// 「今天 · 12月3日 周四」「明天 · 12月4日 周五」「12月15日 周二」。
    static func scheduleTitle(_ due: DueDate, now: Date) -> String {
        let date = "\(due.month)月\(due.day)日 \(due.weekdayName())"
        switch due.dayOffset(from: now) {
        case 0: return "今天 · " + date
        case 1: return "明天 · " + date
        case 2: return "后天 · " + date
        default:
            let thisYear = DueDate.calendar.component(.year, from: now)
            return due.year == thisYear ? date : "\(due.year)年" + date
        }
    }

    /// 还没做完、定了时间的有几条（「日程」标签上的数字）。
    var scheduleCount: Int { items.lazy.filter { !$0.done && $0.due != nil }.count }

    /// 安排在以后、现在还没显示出来的有几条。
    var laterCount: Int {
        let now = clock()
        return items.lazy.filter { !$0.done && $0.isLater(now) }.count
    }

    /// 现在清单里看得到的（不算安排在以后的）：进度和「几/几」按这些算。
    var shownItems: [TodoItem] {
        let now = clock()
        return items.filter { $0.done || !$0.isLater(now) }
    }

    /// 还没做完、已经过期的，最早的在前。
    func overdue(_ now: Date) -> [TodoItem] {
        byTime(items.filter { $0.isOverdue(now) })
    }

    /// 写了几点的待办里，在 (after, upTo] 这段时间内到点的（用来在到点时提醒）。
    func becameDue(after: Date, upTo: Date) -> [TodoItem] {
        items.filter { item in
            guard !item.done, let due = item.due, due.hasTime else { return false }
            let moment = due.moment()
            return moment > after && moment <= upTo
        }
    }

    /// 下一个要提醒的时刻：还没做完、写了几点、还没到点的待办里最早的那个。
    func nextDueMoment(after now: Date) -> Date? {
        items.lazy.filter { !$0.done }.compactMap { item -> Date? in
            guard let due = item.due, due.hasTime else { return nil }
            let moment = due.moment()
            return moment > now ? moment : nil
        }.min()
    }

    func finished(filter: TodoFilter = .all) -> [TodoItem] {
        items.filter { $0.done && matches($0, filter) }
    }

    /// 按类型分组：顺序同类型列表，未分类的在最后；没有待办的类型不出现。
    func groups(_ list: [TodoItem]) -> [TodoGroup] {
        var result: [TodoGroup] = []
        for category in categories {
            let members = list.filter { categoryID(of: $0) == category.id }
            if !members.isEmpty {
                result.append(TodoGroup(id: category.id, category: category, items: members))
            }
        }
        let rest = list.filter { categoryID(of: $0) == nil }
        if !rest.isEmpty {
            result.append(TodoGroup(id: "", category: nil, items: rest))
        }
        return result
    }

    func pendingCount(category id: String) -> Int {
        items.lazy.filter { !$0.done && self.categoryID(of: $0) == id }.count
    }

    /// 还没做完的待办里有没有归了类的（都没归类时就不用分组显示）。
    var hasCategorizedPending: Bool {
        items.contains { !$0.done && categoryID(of: $0) != nil }
    }

    // MARK: 编辑

    /// 添加一条。标题里开头或结尾的「#类型名」「!!」「@明天」「@周五前」会被当作标记（见 QuickEntry）。
    @discardableResult
    func add(_ rawTitle: String, category: String? = nil, urgent: Bool = false,
             due: DueDate? = nil, dueKind: DueKind = .plan) -> TodoItem? {
        let parsed = QuickEntry.parse(rawTitle, categories: categories, now: clock())
        guard !parsed.title.isEmpty else { return nil }
        let item = TodoItem(title: parsed.title,
                            category: self.category(parsed.category ?? category)?.id,
                            urgent: parsed.urgent || urgent,
                            due: parsed.due ?? due,
                            dueKind: parsed.due != nil ? (parsed.deadline ? .deadline : .plan) : dueKind,
                            createdAt: clock())
        items.insert(item, at: firstDoneIndex)
        save()
        return item
    }

    /// 一次加好几条已经整理好的待办（AI 安排的、命令行交过来的）。标题原样用，不再读里面的标记。
    @discardableResult
    func add(planned list: [PlannedTask]) -> [TodoItem] {
        let now = clock()
        var added: [TodoItem] = []
        for task in list {
            let title = task.title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty else { continue }
            let resolved = task.resolved(now: now)
            let categoryID = task.category.flatMap { name in
                categories.first { $0.name.lowercased() == name.lowercased() }?.id
            }
            added.append(TodoItem(title: title, daily: task.daily ?? false, category: categoryID,
                                  urgent: task.urgent ?? false, due: resolved.due, dueKind: resolved.kind,
                                  createdAt: now, children: SubTree.make(task.children ?? [])))
        }
        guard !added.isEmpty else { return [] }
        items.insert(contentsOf: added, at: firstDoneIndex)
        save()
        return added
    }

    func toggle(_ id: UUID) {
        guard let i = index(of: id) else { return }
        var item = items.remove(at: i)
        item.done.toggle()
        item.doneAt = item.done ? clock() : nil
        // 勾上一条等于把它的子项都勾上；取消勾选时子项也都恢复成没做完。
        SubTree.setAll(&item.children, done: item.done)
        // 刚完成的放到「已完成」最上面；取消完成的放回「未完成」最后。
        items.insert(item, at: firstDoneIndex)
        save()
    }

    // MARK: 子项

    /// 这一条（待办或子项）在第几级：待办是 1，子项是 2，子项的子项是 3。找不到是 nil。
    func level(of id: UUID) -> Int? {
        if index(of: id) != nil { return 1 }
        return locate(id).map { $0.path.count + 1 }
    }

    /// 这一条下面还能不能加子项（第三级的不能再加）。
    func canAddChild(to id: UUID) -> Bool {
        guard let level = level(of: id) else { return false }
        return level < SubTree.maxLevel
    }

    /// 一条待办或子项下面的子项。
    func subChildren(of id: UUID) -> [SubItem] {
        if let i = index(of: id) { return items[i].children }
        return subItem(id)?.children ?? []
    }

    func subItem(_ id: UUID) -> SubItem? {
        guard case let (i, path)? = locate(id) else { return nil }
        return SubTree.node(at: path, in: items[i].children)
    }

    /// 子项的上一级（待办或子项）。
    func parentID(of id: UUID) -> UUID? {
        guard case let (i, path)? = locate(id) else { return nil }
        if path.count == 1 { return items[i].id }
        return SubTree.node(at: Array(path.dropLast()), in: items[i].children)?.id
    }

    /// 在一条待办或子项下面加一个子项，放在最后（或者 after 那一条的后面）。
    @discardableResult
    func addSubItem(_ rawTitle: String, under parent: UUID, after sibling: UUID? = nil) -> SubItem? {
        let title = SubTree.clean(rawTitle)
        guard !title.isEmpty, canAddChild(to: parent) else { return nil }
        let node = SubItem(title: title)
        if let i = index(of: parent) {
            updateTree(i) { item in
                item.folded = false
                let at = sibling.flatMap { id in item.children.firstIndex { $0.id == id } }.map { $0 + 1 } ?? item.children.count
                item.children.insert(node, at: at)
            }
        } else if case let (i, path)? = locate(parent) {
            updateTree(i) { item in
                SubTree.withList(&item.children, parent: path.dropLast()) { list in
                    let j = path[path.count - 1]
                    list[j].folded = false
                    let at = sibling.flatMap { id in list[j].children.firstIndex { $0.id == id } }.map { $0 + 1 } ?? list[j].children.count
                    list[j].children.insert(node, at: at)
                }
            }
        }
        return node
    }

    /// 勾上或取消一个子项。下面的子项跟着一起变；上面几级跟着重新算（都做完了就自动勾上）。
    func toggleSub(_ id: UUID) {
        guard case let (i, path)? = locate(id) else { return }
        updateTree(i) { item in
            SubTree.withList(&item.children, parent: path.dropLast()) { list in
                let j = path[path.count - 1]
                list[j].done.toggle()
                SubTree.setAll(&list[j].children, done: list[j].done)
            }
        }
    }

    /// 改子项的标题；改成空白等于删除。
    func renameSub(_ id: UUID, to rawTitle: String) {
        let title = SubTree.clean(rawTitle)
        guard !title.isEmpty else { return deleteSub(id) }
        guard case let (i, path)? = locate(id), SubTree.node(at: path, in: items[i].children)?.title != title else { return }
        updateTree(i) { item in
            SubTree.withList(&item.children, parent: path.dropLast()) { list in list[path[path.count - 1]].title = title }
        }
    }

    func deleteSub(_ id: UUID) {
        guard case let (i, path)? = locate(id) else { return }
        updateTree(i) { item in
            SubTree.withList(&item.children, parent: path.dropLast()) { list in _ = list.remove(at: path[path.count - 1]) }
        }
    }

    /// 在同一级里上移（-1）或下移（+1）。
    func moveSub(_ id: UUID, by offset: Int) {
        guard case let (i, path)? = locate(id) else { return }
        let j = path[path.count - 1]
        let siblings = path.count == 1 ? items[i].children
            : (SubTree.node(at: Array(path.dropLast()), in: items[i].children)?.children ?? [])
        guard siblings.indices.contains(j + offset) else { return }
        updateTree(i) { item in
            SubTree.withList(&item.children, parent: path.dropLast()) { list in list.swapAt(j, j + offset) }
        }
    }

    /// 降一级：变成上面那一条（同一级的）的子项，放在它的子项最后。放不下（会超过三级）就不动。
    @discardableResult
    func indentSub(_ id: UUID) -> Bool {
        guard case let (i, path)? = locate(id), let j = path.last, j > 0,
              let node = SubTree.node(at: path, in: items[i].children),
              path.count + 2 + SubTree.height(node.children) <= SubTree.maxLevel else { return false }
        updateTree(i) { item in
            SubTree.withList(&item.children, parent: path.dropLast()) { list in
                let moved = list.remove(at: j)
                list[j - 1].folded = false
                list[j - 1].children.append(moved)
            }
        }
        return true
    }

    /// 升一级：从上一级的子项里拿出来，放在上一级的后面（已经是第二级的不动）。
    @discardableResult
    func outdentSub(_ id: UUID) -> Bool {
        guard case let (i, path)? = locate(id), path.count >= 2 else { return false }
        updateTree(i) { item in
            var moved: SubItem?
            SubTree.withList(&item.children, parent: path.dropLast()) { list in moved = list.remove(at: path[path.count - 1]) }
            guard let moved else { return }
            SubTree.withList(&item.children, parent: path.dropLast(2)) { list in
                list.insert(moved, at: path[path.count - 2] + 1)
            }
        }
        return true
    }

    /// 收起或展开一条待办（或子项）下面的子项。
    func setFolded(_ id: UUID, _ folded: Bool) {
        if let i = index(of: id) {
            guard items[i].folded != folded else { return }
            items[i].folded = folded
            save()
        } else if case let (i, path)? = locate(id) {
            guard SubTree.node(at: path, in: items[i].children)?.folded != folded else { return }
            var item = items[i]
            SubTree.withList(&item.children, parent: path.dropLast()) { list in list[path[path.count - 1]].folded = folded }
            items[i] = item
            save()
        }
    }

    /// 子项在哪一条待办下面、路径是什么。
    private func locate(_ id: UUID) -> (item: Int, path: [Int])? {
        for (i, item) in items.enumerated() {
            if let path = SubTree.path(of: id, in: item.children) { return (i, path) }
        }
        return nil
    }

    /// 改第 i 条的子项，然后重新算「做完没有」：子项都做完了这一条就自动勾上，有没做完的就恢复成没做完。
    private func updateTree(_ i: Int, _ body: (inout TodoItem) -> Void) {
        var item = items[i]
        body(&item)
        SubTree.settle(&item.children)
        let done = item.children.isEmpty ? item.done : item.children.allSatisfy { $0.done }
        if done != item.done {
            item.done = done
            item.doneAt = done ? clock() : nil
            items.remove(at: i)
            items.insert(item, at: firstDoneIndex)
        } else {
            items[i] = item
        }
        save()
    }

    /// 改标题；改成空白等于删除。标题里写了「#类型名」「!!」「@明天」的话顺便改类型、标紧急、定到期时间。
    func rename(_ id: UUID, to rawTitle: String) {
        guard let i = index(of: id) else { return }
        let parsed = QuickEntry.parse(rawTitle, categories: categories, now: clock())
        if parsed.title.isEmpty {
            items.remove(at: i)
        } else {
            var item = items[i]
            item.title = parsed.title
            if let category = parsed.category { item.category = category }
            if parsed.urgent { item.urgent = true }
            if let due = parsed.due {
                item.dueKind = parsed.deadline ? .deadline : .plan
                item.due = TodoItem.normalized(due, kind: item.dueKind)
            }
            guard item != items[i] else { return }
            items[i] = item
        }
        save()
    }

    func setDaily(_ id: UUID, _ daily: Bool) {
        guard let i = index(of: id), items[i].daily != daily else { return }
        items[i].daily = daily
        save()
    }

    func setCategory(_ id: UUID, _ category: String?) {
        guard let i = index(of: id) else { return }
        let value = self.category(category)?.id
        guard items[i].category != value else { return }
        items[i].category = value
        save()
    }

    func setUrgent(_ id: UUID, _ urgent: Bool) {
        guard let i = index(of: id), items[i].urgent != urgent else { return }
        items[i].urgent = urgent
        save()
    }

    func setDue(_ id: UUID, _ due: DueDate?) {
        guard let i = index(of: id) else { return }
        let value = due.map { TodoItem.normalized($0, kind: items[i].dueKind) }
        guard items[i].due != value else { return }
        items[i].due = value
        save()
    }

    /// 改成「安排」或「截止」。改成截止时去掉「到几点」。
    func setDueKind(_ id: UUID, _ kind: DueKind) {
        guard let i = index(of: id), items[i].dueKind != kind else { return }
        items[i].dueKind = kind
        items[i].due = items[i].due.map { TodoItem.normalized($0, kind: kind) }
        save()
    }

    func delete(_ id: UUID) {
        guard let i = index(of: id) else { return }
        items.remove(at: i)
        save()
    }

    /// 把一条拖到另一条的位置上（只在界面上的同一段内移动）。
    func move(_ id: UUID, onto target: UUID, grouped: Bool = false) {
        guard let from = index(of: id), let to = index(of: target), from != to,
              peers(of: from, grouped: grouped).contains(to) else { return }
        let item = items.remove(at: from)
        items.insert(item, at: to)
        save()
    }

    func moveUp(_ id: UUID, grouped: Bool = false) { shift(id, by: -1, grouped: grouped) }
    func moveDown(_ id: UUID, grouped: Bool = false) { shift(id, by: 1, grouped: grouped) }

    func moveToTop(_ id: UUID, grouped: Bool = false) {
        guard let i = index(of: id), let top = peers(of: i, grouped: grouped).first, i != top else { return }
        let item = items.remove(at: i)
        items.insert(item, at: top)
        save()
    }

    /// 清掉已完成的一次性待办（写进历史记录）；每天重复的会保留。
    func clearCompleted() {
        let cleared = items.filter { $0.done && !$0.daily }
        guard !cleared.isEmpty else { return }
        appendHistory(day: day, cleared)
        items.removeAll { $0.done && !$0.daily }
        save()
    }

    // MARK: 类型管理

    /// 新建一个类型。不给名字时先叫「新类型」；名字为空或重名时不建，返回 nil。
    @discardableResult
    func addCategory(name rawName: String? = nil, color: String? = nil) -> TodoCategory? {
        guard categories.count < Self.maxCategories else { return nil }
        let name: String
        if let rawName {
            guard let clean = Self.cleanCategoryName(rawName), !nameTaken(clean, except: nil) else { return nil }
            name = clean
        } else {
            var n = 1
            var candidate = "新类型"
            while nameTaken(candidate, except: nil) {
                n += 1
                candidate = "新类型\(n)"
            }
            name = candidate
        }
        let used = Set(categories.map { $0.color })
        let pick = color.flatMap { TagPalette.keys.contains($0) ? $0 : nil }
            ?? TagPalette.keys.first { !used.contains($0) }
            ?? TagPalette.keys[categories.count % TagPalette.keys.count]
        let category = TodoCategory(name: name, color: pick)
        categories.append(category)
        save()
        return category
    }

    /// 改名；名字为空或和别的类型重名时不改，返回 false。
    @discardableResult
    func renameCategory(_ id: String, to rawName: String) -> Bool {
        guard let i = categories.firstIndex(where: { $0.id == id }),
              let name = Self.cleanCategoryName(rawName), !nameTaken(name, except: id) else { return false }
        if categories[i].name != name {
            categories[i].name = name
            save()
        }
        return true
    }

    func setCategoryColor(_ id: String, _ color: String) {
        guard let i = categories.firstIndex(where: { $0.id == id }),
              TagPalette.keys.contains(color), categories[i].color != color else { return }
        categories[i].color = color
        save()
    }

    /// 删掉一个类型；原来属于它的待办变成未分类，待办本身不删。
    func deleteCategory(_ id: String) {
        guard let i = categories.firstIndex(where: { $0.id == id }) else { return }
        categories.remove(at: i)
        var updated = items
        for j in updated.indices where updated[j].category == id {
            updated[j].category = nil
        }
        items = updated
        save()
    }

    func moveCategory(_ id: String, by offset: Int) {
        guard let i = categories.firstIndex(where: { $0.id == id }) else { return }
        let j = i + offset
        guard categories.indices.contains(j) else { return }
        categories.swapAt(i, j)
        save()
    }

    /// 类型名里不留空格（这样才能用「#类型名」），开头的 # 去掉，最长 12 个字。
    static func cleanCategoryName(_ raw: String) -> String? {
        var name = raw.filter { !$0.isWhitespace }
        while let first = name.first, first == "#" || first == "＃" { name.removeFirst() }
        name = String(name.prefix(maxCategoryName))
        return name.isEmpty ? nil : name
    }

    private func nameTaken(_ name: String, except id: String?) -> Bool {
        categories.contains { $0.id != id && $0.name.lowercased() == name.lowercased() }
    }

    // MARK: 每日整理

    /// 日期变了就整理一次：已完成的记入历史；每天重复的恢复为未完成；
    /// 已完成的一次性待办移除；没做完的留到今天。
    /// 今天才做完的不动（开着同步时，别的设备今天勾掉的可能比这台先到）。
    func rolloverIfNeeded() {
        let now = clock()
        let today = Self.dayString(now)
        guard today != day else { return }
        if !day.isEmpty {
            let startOfToday = Calendar.current.startOfDay(for: now)
            func doneBefore(_ item: TodoItem) -> Bool { item.done && (item.doneAt ?? .distantPast) < startOfToday }
            appendHistory(day: day, items.filter(doneBefore))
            var kept: [TodoItem] = []
            for var item in items {
                if !doneBefore(item) {
                    if item.daily, let due = item.due { item.due = due.moved(toDayOf: now) }
                    kept.append(item)
                } else if item.daily {
                    item.done = false
                    item.doneAt = nil
                    SubTree.setAll(&item.children, done: false)
                    // 每天重复的待办如果定了到期时间，跟着挪到今天（几点不变）。
                    if let due = item.due { item.due = due.moved(toDayOf: now) }
                    kept.append(item)
                }
            }
            items = kept
        }
        day = today
        save()
    }

    static func dayString(_ date: Date) -> String {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: date)
    }

    // MARK: 同步

    /// 同步合并好以后整份换掉（顺序、内容都以 local 为准）。
    /// 别的设备清掉了本机还看得到的已完成待办，先记进本机的 history.md，每周小结不漏。
    func replaceAll(_ local: SyncLocal) {
        let keep = Set(local.items.map { $0.id })
        let cleared = items.filter { $0.done && !keep.contains($0.id) }
        if !cleared.isEmpty {
            let byDay = Dictionary(grouping: cleared) { Self.dayString($0.doneAt ?? clock()) }
            for day in byDay.keys.sorted() { appendHistory(day: day, byDay[day]!) }
        }
        items = local.items.filter { !$0.done } + local.items.filter { $0.done }
        var seen = Set<String>()
        categories = local.categories.filter { seen.insert($0.id).inserted }
        save()
    }

    // MARK: 读写

    private var firstDoneIndex: Int { items.firstIndex(where: { $0.done }) ?? items.count }
    private func index(of id: UUID) -> Int? { items.firstIndex(where: { $0.id == id }) }

    /// 界面上和第 i 条排在同一段里的那些：完成状态相同；未完成的还要同样紧急，
    /// 按类型分组显示时还要同一类型。只在这些之间调整顺序，界面上才看得出变化。
    /// 定了日子的「安排」按时间排，不参与手动排序。
    private func peers(of i: Int, grouped: Bool) -> [Int] {
        let item = items[i]
        guard item.done || isRegular(item) else { return [i] }
        return items.indices.filter { j in
            let other = items[j]
            guard other.done == item.done else { return false }
            if item.done { return true }
            guard isRegular(other), other.urgent == item.urgent else { return false }
            return !grouped || categoryID(of: other) == categoryID(of: item)
        }
    }

    private func shift(_ id: UUID, by offset: Int, grouped: Bool) {
        guard let i = index(of: id) else { return }
        let group = peers(of: i, grouped: grouped)
        guard let position = group.firstIndex(of: i), group.indices.contains(position + offset) else { return }
        items.swapAt(i, group[position + offset])
        save()
    }

    /// 只读：看一眼文件夹里的清单和类型，不整理、不保存（命令行用，免得和开着的浮窗抢着写文件）。
    static func peek(directory: URL) -> (items: [TodoItem], categories: [TodoCategory]) {
        let url = directory.appendingPathComponent("todos.json")
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let data = try? Data(contentsOf: url),
              let file = try? decoder.decode(StoreFile.self, from: data) else { return ([], defaultCategories) }
        return (file.items, file.categories ?? defaultCategories)
    }

    private func load() {
        let fm = FileManager.default
        guard fm.fileExists(atPath: fileURL.path) else { return }
        do {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let file = try decoder.decode(StoreFile.self, from: Data(contentsOf: fileURL))
            day = file.day
            // 保证「未完成在前、已完成在后」，组内顺序不变。
            items = file.items.filter { !$0.done } + file.items.filter { $0.done }
            if let saved = file.categories {
                var seen = Set<String>()
                categories = saved.filter { seen.insert($0.id).inserted }
            }
        } catch {
            // 文件坏了也不覆盖它：改个名字留着，再从空清单开始。
            let stamp = Int(clock().timeIntervalSince1970)
            let backup = directory.appendingPathComponent("todos.corrupt-\(stamp).json")
            try? fm.moveItem(at: fileURL, to: backup)
            NSLog("FloatTodo: 读取 todos.json 失败（%@），原文件已改名为 %@",
                  String(describing: error), backup.lastPathComponent)
        }
    }

    private func save() {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(StoreFile(version: 1, day: day, categories: categories, items: items))
            try data.write(to: fileURL, options: .atomic)
        } catch {
            NSLog("FloatTodo: 保存失败：%@", String(describing: error))
        }
    }

    private func appendHistory(day: String, _ finished: [TodoItem]) {
        guard !finished.isEmpty else { return }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            var text = (try? String(contentsOf: historyURL, encoding: .utf8)) ?? "# 已完成记录\n"
            let header = "## \(day)"
            let lastHeader = text.split(separator: "\n").last(where: { $0.hasPrefix("## ") })
            if lastHeader.map(String.init) != header {
                if !text.hasSuffix("\n") { text += "\n" }
                text += "\n\(header)\n"
            } else if !text.hasSuffix("\n") {
                text += "\n"
            }
            for item in finished {
                var line = item.title.replacingOccurrences(of: "\n", with: " ")
                let tag = category(item.category).map { "[\($0.name)] " } ?? ""
                // 未分类、标题本身以「[」开头的，前面加一个反斜杠，免得读回来时被当成类型。
                if tag.isEmpty && line.hasPrefix("[") { line = "\\" + line }
                text += "- [x] \(tag)\(line)\(item.daily ? "（每天）" : "")\n"
                // 子项缩进写在下面（每周小结只数最外面那一级）。
                func write(_ list: [SubItem], depth: Int) {
                    for node in list {
                        text += String(repeating: "  ", count: depth) + "- [\(node.done ? "x" : " ")] "
                            + node.title.replacingOccurrences(of: "\n", with: " ") + "\n"
                        write(node.children, depth: depth + 1)
                    }
                }
                write(item.children, depth: 1)
            }
            try text.write(to: historyURL, atomically: true, encoding: .utf8)
        } catch {
            NSLog("FloatTodo: 写入历史记录失败：%@", String(describing: error))
        }
    }
}
