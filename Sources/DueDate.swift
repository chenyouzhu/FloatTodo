import Foundation

/// 待办的时间：某一天，可以再具体到几点几分，还可以写到几点结束。记的是本地的「墙上时间」，
/// 在文件里写成 "2026-12-05"、"2026-12-05 15:00" 或 "2026-12-05 14:00-16:00"，方便直接打开文件看和改。
/// 这个时间是「安排在这天做」还是「截止日期」，由待办上的 DueKind 决定。
struct DueDate: Equatable, Codable {
    var year: Int
    var month: Int
    var day: Int
    /// 一天里的第几分钟（15:00 就是 900）；nil 表示当天之内，不限几点。
    var minuteOfDay: Int? {
        didSet { if minuteOfDay == nil { endMinuteOfDay = nil } }
    }
    /// 到几点结束（只在写了几点时才有，而且比开始晚）。
    var endMinuteOfDay: Int?

    /// 算日期统一用公历、本地时区，一周从周一开始。
    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .autoupdatingCurrent
        calendar.firstWeekday = 2
        return calendar
    }()

    enum State {
        /// 已经过期（安排的：那天或那段时间已经过去了，还没做完）
        case overdue
        /// 就是今天，还没到点
        case today
        /// 安排的：正在这段时间里（只写了几点的：已经到点了）
        case now
        /// 以后的
        case upcoming
    }

    init(year: Int, month: Int, day: Int, minuteOfDay: Int? = nil, endMinuteOfDay: Int? = nil) {
        self.year = year
        self.month = month
        self.day = day
        self.minuteOfDay = minuteOfDay
        self.endMinuteOfDay = minuteOfDay == nil ? nil : DueDate.validEnd(endMinuteOfDay, after: minuteOfDay)
    }

    /// 结束时间要比开始晚；不然就当没写。
    static func validEnd(_ end: Int?, after start: Int?) -> Int? {
        guard let end, let start, (0..<24 * 60).contains(end), end > start else { return nil }
        return end
    }

    /// 取这个时刻所在的那一天；time 为真时连几点几分一起记下。
    init(_ date: Date, time: Bool = false, calendar: Calendar = DueDate.calendar) {
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        self.init(year: parts.year ?? 1970, month: parts.month ?? 1, day: parts.day ?? 1,
                  minuteOfDay: time ? (parts.hour ?? 0) * 60 + (parts.minute ?? 0) : nil)
    }

    /// 读 "2026-12-05"、"2026-12-05 15:00" 或 "2026-12-05 14:00-16:00"（日期和时间中间写成 T 也认）。
    init?(string: String) {
        let pieces = string.trimmingCharacters(in: .whitespaces).split(whereSeparator: { $0 == " " || $0 == "T" })
        guard let datePiece = pieces.first, pieces.count <= 2 else { return nil }
        let ymd = datePiece.split(separator: "-", omittingEmptySubsequences: false).map { Int($0) }
        guard ymd.count == 3, let year = ymd[0], let month = ymd[1], let day = ymd[2],
              DueDate.isValid(year: year, month: month, day: day) else { return nil }
        var minute: Int?
        var end: Int?
        if pieces.count == 2 {
            let range = pieces[1].split(separator: "-", omittingEmptySubsequences: false)
            guard range.count <= 2, let start = DueDate.minute(clock: range[0]) else { return nil }
            minute = start
            if range.count == 2 {
                guard let stop = DueDate.minute(clock: range[1]) else { return nil }
                end = stop
            }
        }
        self.init(year: year, month: month, day: day, minuteOfDay: minute, endMinuteOfDay: end)
    }

    /// "15:00" → 900；不是这种写法就是 nil。
    static func minute<S: StringProtocol>(clock text: S) -> Int? {
        let hm = text.split(separator: ":", omittingEmptySubsequences: false).map { Int($0) }
        guard (2...3).contains(hm.count), let hour = hm[0], let min = hm[1],
              (0..<24).contains(hour), (0..<60).contains(min) else { return nil }
        return hour * 60 + min
    }

    static func isValid(year: Int, month: Int, day: Int) -> Bool {
        guard (1...9999).contains(year), (1...12).contains(month), day >= 1,
              let first = calendar.date(from: DateComponents(year: year, month: month, day: 1)),
              let days = calendar.range(of: .day, in: .month, for: first) else { return false }
        return days.contains(day)
    }

    var string: String {
        var text = String(format: "%04d-%02d-%02d", year, month, day)
        if let minute = minuteOfDay {
            text += " " + DueDate.clock(minute)
            if let end = endMinuteOfDay { text += "-" + DueDate.clock(end) }
        }
        return text
    }

    /// "14:00–16:00"、"15:00"；没写几点是 nil。
    var timeText: String? {
        guard let minute = minuteOfDay else { return nil }
        guard let end = endMinuteOfDay else { return DueDate.clock(minute) }
        return DueDate.clock(minute) + "–" + DueDate.clock(end)
    }

    /// 900 → "15:00"
    static func clock(_ minuteOfDay: Int) -> String {
        String(format: "%02d:%02d", minuteOfDay / 60, minuteOfDay % 60)
    }

    init(from decoder: Decoder) throws {
        let text = try decoder.singleValueContainer().decode(String.self)
        guard let value = DueDate(string: text) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                                                    debugDescription: "看不懂的到期时间：\(text)"))
        }
        self = value
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(string)
    }

    // MARK: 换算成时刻

    var hasTime: Bool { minuteOfDay != nil }

    /// 这一天的零点。
    func startOfDay(_ calendar: Calendar = DueDate.calendar) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day)) ?? .distantFuture
    }

    /// 写明的那个时刻；没写几点的按当天零点算。
    func moment(_ calendar: Calendar = DueDate.calendar) -> Date {
        guard let minute = minuteOfDay else { return startOfDay(calendar) }
        return calendar.date(from: DateComponents(year: year, month: month, day: day,
                                                  hour: minute / 60, minute: minute % 60)) ?? .distantFuture
    }

    /// 过了这个时刻就算过期：写了几点的就是那个时刻，没写的是当天结束（第二天零点）。
    func deadline(_ calendar: Calendar = DueDate.calendar) -> Date {
        if hasTime { return moment(calendar) }
        return calendar.date(byAdding: .day, value: 1, to: startOfDay(calendar)) ?? .distantFuture
    }

    func isOverdue(_ now: Date, calendar: Calendar = DueDate.calendar) -> Bool {
        now >= deadline(calendar)
    }

    /// 离今天几天：0 是今天，1 是明天，-1 是昨天。
    func dayOffset(from now: Date, calendar: Calendar = DueDate.calendar) -> Int {
        calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: startOfDay(calendar)).day ?? 0
    }

    /// 当作截止日期看：过了就是过期，今天的还没到点是「今天」，其余是以后。
    func state(_ now: Date, calendar: Calendar = DueDate.calendar) -> State {
        if isOverdue(now, calendar: calendar) { return .overdue }
        return dayOffset(from: now, calendar: calendar) == 0 ? .today : .upcoming
    }

    /// 当作「安排在这天做」看：以后的、今天还没到点的、正在这段时间里的、已经过去的。
    /// 只写了几点没写到几点的，到点以后当天都算「正在做」；过了那天才算过去了。
    func planState(_ now: Date, calendar: Calendar = DueDate.calendar) -> State {
        let offset = dayOffset(from: now, calendar: calendar)
        if offset > 0 { return .upcoming }
        if offset < 0 { return .overdue }
        guard let start = minuteOfDay else { return .today }
        let parts = calendar.dateComponents([.hour, .minute], from: now)
        let current = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
        if current < start { return .today }
        if let end = endMinuteOfDay, current >= end { return .overdue }
        return .now
    }

    /// 结束的时刻；没写到几点的是 nil。
    func endMoment(_ calendar: Calendar = DueDate.calendar) -> Date? {
        guard let end = endMinuteOfDay else { return nil }
        return calendar.date(from: DateComponents(year: year, month: month, day: day, hour: end / 60, minute: end % 60))
    }

    /// 往后（或往前）挪几天，几点几分不变。
    func adding(days: Int, calendar: Calendar = DueDate.calendar) -> DueDate {
        guard let shifted = calendar.date(byAdding: .day, value: days, to: startOfDay(calendar)) else { return self }
        return moved(toDayOf: shifted, calendar: calendar)
    }

    /// 换到另一个日期所在的那一天，几点几分不变。
    func moved(toDayOf date: Date, calendar: Calendar = DueDate.calendar) -> DueDate {
        let day = DueDate(date, calendar: calendar)
        return DueDate(year: day.year, month: day.month, day: day.day,
                       minuteOfDay: minuteOfDay, endMinuteOfDay: endMinuteOfDay)
    }

    func sameDay(as other: DueDate) -> Bool {
        year == other.year && month == other.month && day == other.day
    }

    // MARK: 显示

    private static let weekdayNames = ["周日", "周一", "周二", "周三", "周四", "周五", "周六"]

    /// 周几（"周五"）。
    func weekdayName(_ calendar: Calendar = DueDate.calendar) -> String {
        let weekday = calendar.component(.weekday, from: startOfDay(calendar))
        return DueDate.weekdayNames[(weekday - 1) % 7]
    }

    /// 只说哪一天："今天" "明天" "周五" "12月15日"。
    func dayLabel(now: Date, calendar: Calendar = DueDate.calendar) -> String {
        switch dayOffset(from: now, calendar: calendar) {
        case 0: return "今天"
        case 1: return "明天"
        case 2: return "后天"
        case -1: return "昨天"
        case -2: return "前天"
        case 3...6: return weekdayName(calendar)
        default:
            let thisYear = calendar.component(.year, from: now)
            return year == thisYear ? "\(month)月\(day)日" : "\(year)年\(month)月\(day)日"
        }
    }

    /// 行上显示的写法："今天" "明天 15:00" "周五 14:00–16:00" "12月15日 09:30"。
    func label(now: Date, calendar: Calendar = DueDate.calendar) -> String {
        var text = dayLabel(now: now, calendar: calendar)
        if let time = timeText { text += " " + time }
        return text
    }
}

/// 待办上的时间是什么意思。
enum DueKind: String, Codable, Equatable {
    /// 安排在这天（这段时间）做：到那天才出现在清单里。
    case plan
    /// 截止日期：一直显示，倒数到期限。
    case deadline
}

/// 把「明天」「周五」「12-5」「15:00」「明天下午3点」这样的写法读成到期时间。
enum DueParser {
    /// 读出来的几部分：哪一天、几点、到几点。哪一天和几点至少有一样。
    struct Parts: Equatable {
        var date: DueDate?
        var minute: Int?
        var endMinute: Int? = nil
    }

    static func parse(_ raw: String, now: Date, calendar: Calendar = DueDate.calendar) -> DueDate? {
        guard let parts = parts(raw, now: now, calendar: calendar) else { return nil }
        return compose(parts, now: now, calendar: calendar)
    }

    /// 只写了几点、没写哪一天的：今天这段时间还没过去就是今天，已经过了就是明天。
    static func compose(_ parts: Parts, now: Date, calendar: Calendar = DueDate.calendar) -> DueDate? {
        if let date = parts.date {
            return DueDate(year: date.year, month: date.month, day: date.day,
                           minuteOfDay: parts.minute, endMinuteOfDay: parts.minute == nil ? nil : parts.endMinute)
        }
        guard let minute = parts.minute else { return nil }
        var date = DueDate(now, calendar: calendar)
        date = DueDate(year: date.year, month: date.month, day: date.day, minuteOfDay: minute, endMinuteOfDay: parts.endMinute)
        if (date.endMoment(calendar) ?? date.moment(calendar)) <= now { date = date.adding(days: 1, calendar: calendar) }
        return date
    }

    static func parts(_ raw: String, now: Date, calendar: Calendar = DueDate.calendar) -> Parts? {
        let words = raw.split(whereSeparator: { $0.isWhitespace }).map { normalize(String($0)) }
        switch words.count {
        case 1:
            let text = words[0]
            // 整个是一段时间（「9-11点」）的，不要读成「9月1日 1点」。
            if let range = timeRange(text), range.end != nil {
                return Parts(date: nil, minute: range.start, endMinute: range.end)
            }
            // 再当「日期 + 可能跟着的时间」读。
            for (date, rest) in leadingDates(text, now: now, calendar: calendar) {
                if rest.isEmpty { return Parts(date: date, minute: nil) }
                if let range = timeRange(rest) { return Parts(date: date, minute: range.start, endMinute: range.end) }
            }
            if let range = timeRange(text) { return Parts(date: nil, minute: range.start, endMinute: range.end) }
            return nil
        case 2:
            // 「12-5 15:00」：前一个词是日期，后一个词是时间（或者时间段）。
            guard let date = leadingDates(words[0], now: now, calendar: calendar).first(where: { $0.rest.isEmpty })?.date,
                  let range = timeRange(words[1]) else { return nil }
            return Parts(date: date, minute: range.start, endMinute: range.end)
        default:
            return nil
        }
    }

    private static let rangeMarks = ["-", "~", "～", "—", "–", "到", "至"]

    /// 读「15:00」这样的一个时间，或者「14:00-16:00」「下午2点到4点」「9-11点」这样的一段时间。
    static func timeRange(_ raw: String) -> (start: Int, end: Int?)? {
        let text = normalize(raw)
        if let single = time(text) { return (single, nil) }
        for mark in rangeMarks {
            let pieces = text.components(separatedBy: mark)
            guard pieces.count == 2, !pieces[0].isEmpty, !pieces[1].isEmpty,
                  var end = time(pieces[1]) else { continue }
            // 「9-11点」「下午2-4点」：前半没写「点」的，借后半的。
            guard let start = time(pieces[0]) ?? time(pieces[0] + "点") else { continue }
            // 「下午2点到4点」：后半没写上午下午、读出来比开始早的，按下午算。
            if end <= start && end < 12 * 60 { end += 12 * 60 }
            return (start, DueDate.validEnd(end, after: start))
        }
        return nil
    }

    /// 全角的数字和符号换成半角，去掉空格。
    private static func normalize(_ raw: String) -> String {
        var text = ""
        for scalar in raw.unicodeScalars {
            switch scalar.value {
            case 0xFF01...0xFF5E:   // 全角的 ！到 ～
                text.unicodeScalars.append(Unicode.Scalar(scalar.value - 0xFEE0) ?? scalar)
            case 0x3000, 0x20:
                continue
            default:
                text.unicodeScalars.append(scalar)
            }
        }
        return text
    }

    // MARK: 日期

    private static let dayWords: [(String, Int)] = [
        ("大后天", 3), ("后天", 2), ("明天", 1), ("明日", 1), ("今天", 0), ("今日", 0),
    ]
    /// 「下周」这类前缀：第二项是往后数几周；nil 表示「最近的那个周几」（今天也算）。
    private static let weekWords: [(String, Int?)] = [
        ("下周", 1), ("下星期", 1), ("下礼拜", 1),
        ("本周", 0), ("这周", 0), ("本星期", 0), ("这星期", 0), ("这礼拜", 0),
        ("周", nil), ("星期", nil), ("礼拜", nil),
    ]
    private static let weekdayIndex: [Character: Int] = [
        "一": 1, "二": 2, "三": 3, "四": 4, "五": 5, "六": 6, "日": 7, "天": 7,
        "1": 1, "2": 2, "3": 3, "4": 4, "5": 5, "6": 6, "7": 7,
    ]

    /// 开头能读成日期的所有读法（比如「12-515:00」里的日子可以是 51 也可以是 5），连同剩下的文字。
    private static func leadingDates(_ text: String, now: Date, calendar: Calendar) -> [(date: DueDate, rest: String)] {
        let today = DueDate(now, calendar: calendar)

        for (word, offset) in dayWords where text.hasPrefix(word) {
            return [(today.adding(days: offset, calendar: calendar), String(text.dropFirst(word.count)))]
        }

        for (word, weeks) in weekWords where text.hasPrefix(word) {
            let after = text.dropFirst(word.count)
            guard let mark = after.first, let target = weekdayIndex[mark] else { continue }
            // 周一是 1，周日是 7。
            let todayIndex = (calendar.component(.weekday, from: now) + 5) % 7 + 1
            let offset: Int
            if let weeks {
                offset = (target - todayIndex) + 7 * weeks
            } else {
                offset = (target - todayIndex + 7) % 7
            }
            return [(today.adding(days: offset, calendar: calendar), String(after.dropFirst()))]
        }

        var results: [(DueDate, String)] = []
        // 日子先按两位数读，读不通再按一位数读。
        for dayDigits in ["\\d{2}", "\\d"] {
            if let m = match("^(\\d{4})[-/.年](\\d{1,2})[-/.月](\(dayDigits))[日号]?", text),
               let year = Int(m.groups[0]), let month = Int(m.groups[1]), let day = Int(m.groups[2]),
               DueDate.isValid(year: year, month: month, day: day) {
                results.append((DueDate(year: year, month: month, day: day), m.rest))
            }
        }
        for dayDigits in ["\\d{2}", "\\d"] {
            if let m = match("^(\\d{1,2})[-/.月](\(dayDigits))[日号]?", text),
               let month = Int(m.groups[0]), let day = Int(m.groups[1]) {
                // 没写年份：今年的这一天已经过了，就是明年的。
                var year = today.year
                if (month, day) < (today.month, today.day) { year += 1 }
                if DueDate.isValid(year: year, month: month, day: day) {
                    results.append((DueDate(year: year, month: month, day: day), m.rest))
                }
            }
        }
        if let m = match("^(\\d{1,2})[日号]", text), let day = Int(m.groups[0]) {
            // 只写了几号：这个月的这一天已经过了，就是下个月的。
            var year = today.year
            var month = today.month
            if day < today.day {
                month += 1
                if month > 12 {
                    month = 1
                    year += 1
                }
            }
            if DueDate.isValid(year: year, month: month, day: day) {
                results.append((DueDate(year: year, month: month, day: day), m.rest))
            }
        }
        return results
    }

    // MARK: 时间

    private enum Period {
        case morning, noon, evening
    }

    private static let periodWords: [(String, Period)] = [
        ("凌晨", .morning), ("早上", .morning), ("早晨", .morning), ("上午", .morning),
        ("中午", .noon), ("下午", .evening), ("傍晚", .evening), ("晚上", .evening),
    ]

    /// 读「15:00」「3点」「3点半」「下午3点20」「3pm」，返回一天里的第几分钟。
    static func time(_ raw: String) -> Int? {
        var text = normalize(raw).lowercased()
        var period: Period?
        for (word, value) in periodWords where text.hasPrefix(word) {
            period = value
            text = String(text.dropFirst(word.count))
            break
        }
        for (suffix, value) in [("am", Period.morning), ("pm", Period.evening)] where period == nil && text.hasSuffix(suffix) {
            period = value
            text = String(text.dropLast(suffix.count))
            // 「3pm」这种只有钟点的，补成「3点」。
            if !text.contains(":") && !text.contains("点") { text += "点" }
        }

        var hour: Int
        var minute = 0
        if let m = match("^(\\d{1,2}):(\\d{2})$", text), let h = Int(m.groups[0]), let min = Int(m.groups[1]) {
            hour = h
            minute = min
        } else if let m = match("^(\\d{1,2})点(半|\\d{1,2})?分?$", text), let h = Int(m.groups[0]) {
            hour = h
            if m.groups[1] == "半" {
                minute = 30
            } else if !m.groups[1].isEmpty {
                guard let min = Int(m.groups[1]) else { return nil }
                minute = min
            }
        } else {
            return nil
        }

        switch period {
        case .evening: if hour < 12 { hour += 12 }
        case .noon: if hour < 11 { hour += 12 }
        case .morning: if hour == 12 { hour = 0 }
        case nil: break
        }
        guard (0..<24).contains(hour), (0..<60).contains(minute) else { return nil }
        return hour * 60 + minute
    }

    // MARK: 小工具

    private static var cache: [String: NSRegularExpression] = [:]

    /// 用正则从开头匹配，返回各个括号里的内容（没匹配上的括号是空字符串）和剩下的文字。
    private static func match(_ pattern: String, _ text: String) -> (groups: [String], rest: String)? {
        let regex: NSRegularExpression
        if let cached = cache[pattern] {
            regex = cached
        } else {
            guard let made = try? NSRegularExpression(pattern: pattern) else { return nil }
            cache[pattern] = made
            regex = made
        }
        let whole = NSRange(text.startIndex..., in: text)
        guard let found = regex.firstMatch(in: text, range: whole), found.range.location == 0 else { return nil }
        var groups: [String] = []
        for index in 1..<found.numberOfRanges {
            if let range = Range(found.range(at: index), in: text) {
                groups.append(String(text[range]))
            } else {
                groups.append("")
            }
        }
        let rest = Range(found.range, in: text).map { String(text[$0.upperBound...]) } ?? ""
        return (groups, rest)
    }
}

/// 菜单里那几个现成的选项：今天、明天、后天、下周一、一周后。
enum DuePresets {
    struct Preset: Equatable {
        var title: String
        var due: DueDate
    }

    /// current 已经定了几点的话，换日期时几点不变。
    static func list(now: Date, keepingTimeOf current: DueDate? = nil,
                     calendar: Calendar = DueDate.calendar) -> [Preset] {
        let date = DueDate(now, calendar: calendar)
        let today = DueDate(year: date.year, month: date.month, day: date.day,
                            minuteOfDay: current?.minuteOfDay, endMinuteOfDay: current?.endMinuteOfDay)
        func day(_ offset: Int) -> DueDate { today.adding(days: offset, calendar: calendar) }

        var result = [
            Preset(title: "今天", due: today),
            Preset(title: "明天 · \(day(1).weekdayName(calendar))", due: day(1)),
            Preset(title: "后天 · \(day(2).weekdayName(calendar))", due: day(2)),
        ]
        // 周一是 1，周日是 7。
        let todayIndex = (calendar.component(.weekday, from: now) + 5) % 7 + 1
        let toMonday = 8 - todayIndex
        if toMonday > 2 {
            let monday = day(toMonday)
            result.append(Preset(title: "下周一 · \(monday.month)月\(monday.day)日", due: monday))
        }
        let week = day(7)
        if toMonday != 7 {
            result.append(Preset(title: "一周后 · \(week.month)月\(week.day)日", due: week))
        }
        return result
    }
}
