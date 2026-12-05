import Foundation

// 每周小结：从 history.md（每天做完了什么）和当前的清单里统计，不需要联网，也不需要 AI。

/// history.md 里的一行：哪天做完了什么。
struct HistoryEntry: Hashable {
    /// yyyy-MM-dd
    var day: String
    var title: String
    /// 类型名（记下来时的名字）；nil 是未分类。
    var category: String?
    var daily: Bool
}

enum History {
    /// 读 history.md 的内容。看不懂的行直接跳过。
    static func parse(_ text: String) -> [HistoryEntry] {
        var day: String?
        var result: [HistoryEntry] = []
        for rawLine in text.split(whereSeparator: { $0.isNewline }) {
            // 缩进的行是子项，只数最外面那一级。
            if rawLine.first == " " || rawLine.first == "\t" { continue }
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("## ") {
                let value = line.dropFirst(3).trimmingCharacters(in: .whitespaces)
                day = value.count == 10 && DueDate(string: value) != nil ? value : nil
                continue
            }
            guard let day, line.hasPrefix("- [x] ") else { continue }
            var body = Substring(line).dropFirst(6)
            var daily = false
            if body.hasSuffix("（每天）") {
                daily = true
                body = body.dropLast(4)
            }
            var category: String?
            if body.hasPrefix("\\[") {
                // 未分类、标题本身以「[」开头的，记的时候前面加了一个反斜杠，免得被当成类型。
                body = body.dropFirst()
            } else if body.hasPrefix("["), let close = body.firstIndex(of: "]") {
                let name = body[body.index(after: body.startIndex)..<close]
                let after = body[body.index(after: close)...]
                if !name.isEmpty, name.count <= TodoStore.maxCategoryName,
                   !name.contains(where: { $0.isWhitespace }), after.hasPrefix(" ") {
                    category = String(name)
                    body = after.dropFirst()
                }
            }
            let title = body.trimmingCharacters(in: .whitespaces)
            guard !title.isEmpty else { continue }
            result.append(HistoryEntry(day: day, title: title, category: category, daily: daily))
        }
        return result
    }
}

/// 一周（周一到周日）做完了什么。
struct WeekSummary {
    struct Segment: Equatable {
        /// 颜色名（TagPalette.keys 里的）；nil 是灰色（未分类，或者已经删掉的类型）。
        var color: String?
        var count: Int
    }

    struct Day: Equatable {
        /// yyyy-MM-dd
        var day: String
        /// 周一 … 周日
        var name: String
        /// 12/1
        var label: String
        var count: Int
        var isToday: Bool
        var isFuture: Bool
        /// 这一天做完的事按类型分成几段（顺序和下面的 sections 一样）。
        var segments: [Segment]
    }

    struct Line: Equatable {
        var title: String
        var count: Int
        /// 哪几天做的（周一、周三…）
        var days: [String]
    }

    struct Section: Equatable {
        var name: String
        var color: String?
        var count: Int
        var lines: [Line]
    }

    /// 清单里现在还没做完的（只有看本周时才有）。
    struct Open: Equatable {
        var pending: Int
        var urgent: Int
        var overdue: Int
    }

    /// 0 是本周，-1 是上周。
    var offset: Int
    var start: DueDate
    var end: DueDate
    var days: [Day]
    var total: Int
    var previousTotal: Int
    var sections: [Section]
    var open: Open?

    static let uncategorized = "未分类"

    var title: String {
        switch offset {
        case 0: return "本周"
        case -1: return "上周"
        default: return "\(-offset) 周前"
        }
    }

    var rangeText: String {
        "\(start.month)月\(start.day)日 – \(end.month)月\(end.day)日"
    }

    var comparison: String {
        let other = offset == 0 ? "上周" : "再前一周"
        if previousTotal == 0 { return total == 0 ? "" : "\(other)没有记录" }
        let delta = total - previousTotal
        if delta == 0 { return "和\(other)一样多" }
        return delta > 0 ? "比\(other)多 \(delta) 件" : "比\(other)少 \(-delta) 件"
    }

    // MARK: 统计

    static func build(history: [HistoryEntry], items: [TodoItem], categories: [TodoCategory],
                      offset: Int, now: Date, calendar: Calendar = DueDate.calendar) -> WeekSummary {
        let today = DueDate(now, calendar: calendar)
        // 周一是 1，周日是 7。
        let todayIndex = (calendar.component(.weekday, from: now) + 5) % 7 + 1
        let start = today.adding(days: 1 - todayIndex + 7 * offset, calendar: calendar)
        let end = start.adding(days: 6, calendar: calendar)
        let previousStart = start.adding(days: -7, calendar: calendar)

        // 今天勾掉、还没记进 history.md 的，也算进来。
        var entries = history
        for item in items where item.done {
            let name = categories.first { $0.id == item.category }?.name
            entries.append(HistoryEntry(day: today.string, title: item.title, category: name, daily: item.daily))
        }

        let inWeek = entries.filter { $0.day >= start.string && $0.day <= end.string }
        let previousTotal = entries.lazy.filter { $0.day >= previousStart.string && $0.day < start.string }.count

        // 类型的顺序：先按现在的类型列表，再是已经删掉的类型（按出现的先后），最后是未分类。
        func current(_ name: String) -> TodoCategory? {
            categories.first { $0.name.lowercased() == name.lowercased() }
        }
        var order: [String] = categories.map { $0.name }
        for entry in inWeek {
            if let name = entry.category, current(name) == nil, !order.contains(name) { order.append(name) }
        }
        func sectionName(_ entry: HistoryEntry) -> String {
            guard let name = entry.category else { return uncategorized }
            return current(name)?.name ?? name
        }

        var sections: [Section] = []
        for name in order + [uncategorized] {
            let members = inWeek.filter { sectionName($0) == name }
            guard !members.isEmpty else { continue }
            var lines: [Line] = []
            for entry in members.sorted(by: { $0.day < $1.day }) {
                let weekday = DueDate(string: entry.day)?.weekdayName(calendar) ?? ""
                if let index = lines.firstIndex(where: { $0.title == entry.title }) {
                    lines[index].count += 1
                    if !lines[index].days.contains(weekday) { lines[index].days.append(weekday) }
                } else {
                    lines.append(Line(title: entry.title, count: 1, days: [weekday]))
                }
            }
            let color = name == uncategorized ? nil : current(name)?.color
            sections.append(Section(name: name, color: color, count: members.count, lines: lines))
        }

        var days: [Day] = []
        for index in 0..<7 {
            let date = start.adding(days: index, calendar: calendar)
            let members = inWeek.filter { $0.day == date.string }
            let segments = sections.compactMap { section -> Segment? in
                let count = members.lazy.filter { sectionName($0) == section.name }.count
                return count > 0 ? Segment(color: section.color, count: count) : nil
            }
            let ahead = date.dayOffset(from: now, calendar: calendar)
            days.append(Day(day: date.string, name: date.weekdayName(calendar), label: "\(date.month)/\(date.day)",
                            count: members.count, isToday: ahead == 0, isFuture: ahead > 0, segments: segments))
        }

        var open: Open?
        if offset == 0 {
            let pending = items.filter { !$0.done }
            open = Open(pending: pending.count,
                        urgent: pending.lazy.filter { $0.urgent }.count,
                        overdue: pending.lazy.filter { $0.isOverdue(now, calendar: calendar) }.count)
        }

        return WeekSummary(offset: offset, start: start, end: end, days: days, total: inWeek.count,
                           previousTotal: previousTotal, sections: sections, open: open)
    }

    // MARK: 文字版（复制出去用）

    var openText: String? {
        guard let open, open.pending > 0 else { return nil }
        var extras: [String] = []
        if open.urgent > 0 { extras.append("紧急 \(open.urgent) 件") }
        if open.overdue > 0 { extras.append("已过期 \(open.overdue) 件") }
        return "清单里还有 \(open.pending) 件没做完" + (extras.isEmpty ? "" : "（其中" + extras.joined(separator: "、") + "）")
    }

    func text() -> String {
        var lines: [String] = []
        lines.append("# 每周小结：\(start.string) 至 \(end.string)")
        lines.append("")
        var head = "做完 \(total) 件"
        if !comparison.isEmpty { head += "，\(comparison)" }
        lines.append(head + "。")
        if total > 0 {
            lines.append("每天：" + days.map { "\($0.name) \($0.count)" }.joined(separator: "、") + "。")
        }
        for section in sections {
            lines.append("")
            lines.append("## \(section.name)（\(section.count) 件）")
            for line in section.lines {
                let times = line.count > 1 ? " ×\(line.count)" : ""
                lines.append("- \(line.title)\(times)（\(line.days.joined(separator: " "))）")
            }
        }
        if let openText {
            lines.append("")
            lines.append(openText + "。")
        }
        return lines.joined(separator: "\n") + "\n"
    }

    // MARK: 示例数据（调试截图用）

    /// 造一份最近十来天的 history.md。
    static func demoHistory(now: Date, calendar: Calendar = DueDate.calendar) -> String {
        let today = DueDate(now, calendar: calendar)
        let plan: [(Int, [String])] = [
            (-9, ["[实验] 配 10× 电泳缓冲液", "[文章] 画 Figure 2 的示意图", "[实验] 整理今天的实验记录（每天）"]),
            (-8, ["[实验] 提质粒", "[实验] 整理今天的实验记录（每天）", "给课题组订会议室"]),
            (-7, ["[文章] 写方法部分初稿", "[实验] 整理今天的实验记录（每天）"]),
            (-6, ["[实验] 细胞传代", "[文章] 读一篇文献（每天）"]),
            (-5, ["[实验] 跑 PCR 验证克隆", "[实验] 整理今天的实验记录（每天）", "[文章] 读一篇文献（每天）", "报销试剂发票"]),
            (-4, ["[实验] 转染 HEK293", "[实验] 整理今天的实验记录（每天）", "[文章] 改摘要"]),
            (-3, ["[文章] 读一篇文献（每天）"]),
            (-2, ["[实验] 收细胞、提蛋白", "[实验] 整理今天的实验记录（每天）", "[文章] 回复审稿意见第一轮", "[组会] 准备组会幻灯片"]),
            (-1, ["[实验] 跑 Western blot", "[实验] 整理今天的实验记录（每天）", "[文章] 读一篇文献（每天）", "预约下周的流式细胞仪"]),
        ]
        var text = "# 已完成记录\n"
        for (offset, done) in plan {
            text += "\n## \(today.adding(days: offset, calendar: calendar).string)\n"
            for line in done { text += "- [x] \(line)\n" }
        }
        return text
    }
}
