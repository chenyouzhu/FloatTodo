import SwiftUI

// 「AI 对话」一栏顶上的用量：三个工具各一行。
// 只读本机记录：
// - Codex 每一轮都在对话记录里记下 5 小时 / 每周额度用了百分之几、几点重置；
// - Claude 应用每次查用量都在它自己的文件夹里存一笔百分比（plan-usage-history.json），
//   撞到上限时对话记录里还有一笔「几点恢复」（由此推出每周几点重置）；
// - Antigravity 的额度不存文件：开着的时候问它在本机跑的服务（只连 127.0.0.1，只读），记下最近一次的数；
//   另外数今天的对话和步数。

// MARK: - 数据

struct AIUsage: Equatable {
    /// 一个额度窗口（5 小时、每周……）。
    struct Window: Equatable {
        var usedPercent: Double
        var minutes: Int
        var resetsAt: Date?
        /// 不按时长叫的额度（「每周 Opus」「Gemini」）。
        var name: String? = nil
        /// resetsAt 只是「最晚」几点重置（不知道准确时间）。
        var resetIsLatest = false

        /// 过了重置时间，就是从零开始。
        func current(now: Date) -> Window {
            guard let resetsAt, resetsAt <= now else { return self }
            return Window(usedPercent: 0, minutes: minutes, resetsAt: nil, name: name)
        }

        var fraction: Double { min(1, max(0, usedPercent / 100)) }
    }

    struct Codex: Equatable {
        var primary: Window?
        var secondary: Window?
        /// 这些数是什么时候记下的（Codex 上次在这台电脑上运行时）。
        var recorded: Date
    }

    /// Claude 撞到（或快撞到）上限时记下的一笔。
    struct ClaudeLimit: Equatable {
        var status: String
        var kind: String
        var resetsAt: Date
        var recorded: Date

        var isWarning: Bool { status == "allowed_warning" }

        /// 还没到恢复时间。
        func isActive(now: Date) -> Bool {
            (status == "rejected" || isWarning) && resetsAt > now
        }
    }

    /// 某个工具查到的额度：每个额度用了百分之几（最多两个）。
    struct Snapshot: Equatable {
        var windows: [Window]
        /// 是什么时候查的。
        var recorded: Date
    }

    struct Antigravity: Equatable {
        var conversations: Int
        var steps: Int
        /// 第一次用的那天：步数只能从浮窗开始看的时候算起。
        var stepsSince: Date? = nil
    }

    /// 这台电脑上用过 Claude Code / Claude 应用里的 Code。
    var claudePresent = false
    /// 最近一次撞到上限的记录（可能早就恢复了，显示时再判断）。
    var claudeLimit: ClaudeLimit?
    /// Claude 应用最近一次查到的用量；它没存过就是 nil。
    var claudePlan: Snapshot?
    var codex: Codex?
    var antigravity: Antigravity?
    /// Antigravity 最近一次告诉浮窗的额度（它没开过就是 nil）。
    var antigravityPlan: Snapshot?

    var isEmpty: Bool { !claudePresent && codex == nil && antigravity == nil && antigravityPlan == nil }
}

// MARK: - 文字

enum AIUsageText {
    static func windowName(_ minutes: Int) -> String {
        switch minutes {
        case 300: return "5 小时"
        case 10080: return "每周"
        case let m where m > 0 && m % 1440 == 0: return "\(m / 1440) 天"
        case let m where m > 0 && m % 60 == 0: return "\(m / 60) 小时"
        case let m where m > 0: return "\(m) 分钟"
        default: return "额度"
        }
    }

    private static let weekdays = ["周日", "周一", "周二", "周三", "周四", "周五", "周六"]

    /// 「15:20」「明天 08:00」「周三 21:00」「12月20日」。
    static func when(_ date: Date, now: Date, calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.month, .day, .hour, .minute, .weekday], from: date)
        let time = String(format: "%02d:%02d", c.hour ?? 0, c.minute ?? 0)
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: date)).day ?? 0
        switch days {
        case 0: return time
        case 1: return "明天 " + time
        case 2..<7: return weekdays[((c.weekday ?? 1) - 1) % 7] + " " + time
        default: return "\(c.month ?? 0)月\(c.day ?? 0)日"
        }
    }

    static func reset(_ window: AIUsage.Window, now: Date, calendar: Calendar = .current) -> String {
        guard let resetsAt = window.resetsAt, resetsAt > now else { return "已重置" }
        return when(resetsAt, now: now, calendar: calendar) + " 重置"
    }

    static func label(_ window: AIUsage.Window) -> String { window.name ?? windowName(window.minutes) }

    /// 「刚刚」「12 分钟前」「5 小时前」「3 天前」。
    static func age(_ seconds: TimeInterval) -> String {
        if seconds < 60 { return "刚刚" }
        if seconds < 3600 { return "\(Int(seconds / 60)) 分钟前" }
        if seconds < 86400 { return "\(Int(seconds / 3600)) 小时前" }
        return "\(Int(seconds / 86400)) 天前"
    }

    /// Claude、Antigravity 进度条下面的字：几点重置（只知道最晚几点的，写「最晚」）。
    static func resetLine(_ window: AIUsage.Window, now: Date, calendar: Calendar = .current) -> String {
        guard let resetsAt = window.resetsAt else { return "" }
        if resetsAt <= now { return "已重置" }
        return (window.resetIsLatest ? "最晚 " : "") + when(resetsAt, now: now, calendar: calendar) + " 重置"
    }

    /// 数不新鲜了（一小时以前的），就在工具名下面写是多久以前的。
    static func staleNote(_ recorded: Date, now: Date) -> String? {
        let old = now.timeIntervalSince(recorded)
        return old >= 3600 ? age(old) : nil
    }

    /// 「Gemini 还剩 20%，Claude 还剩 100%」。
    static func remaining(_ windows: [AIUsage.Window], now: Date) -> String {
        windows.map { w in
            let left = 100 - w.current(now: now).usedPercent
            return "\(label(w)) 还剩 \(Int(left.rounded()))%"
        }.joined(separator: "，")
    }

    static func claudeKind(_ kind: String) -> String {
        if kind.hasPrefix("five_hour") { return "5 小时额度" }
        if kind.hasPrefix("seven_day_opus") { return "每周 Opus 额度" }
        if kind.hasPrefix("seven_day_sonnet") { return "每周 Sonnet 额度" }
        if kind.hasPrefix("seven_day") { return "每周额度" }
        return "额度"
    }

    static func claude(_ limit: AIUsage.ClaudeLimit?, now: Date, calendar: Calendar = .current) -> (text: String, warn: Bool) {
        guard let limit, limit.isActive(now: now) else { return ("没碰到上限", false) }
        let kind = claudeKind(limit.kind)
        let time = when(limit.resetsAt, now: now, calendar: calendar)
        return limit.isWarning ? ("\(kind)快用完了 · \(time) 重置", true) : ("\(kind)用完了 · \(time) 恢复", true)
    }

    static func antigravity(_ usage: AIUsage.Antigravity, calendar: Calendar = .current) -> String {
        if usage.conversations == 0 && usage.steps == 0 { return "今天还没用" }
        guard let since = usage.stepsSince else { return "今天 \(usage.conversations) 个对话 · \(usage.steps) 步" }
        let c = calendar.dateComponents([.hour, .minute], from: since)
        return "今天 \(usage.conversations) 个对话 · " + String(format: "%02d:%02d", c.hour ?? 0, c.minute ?? 0) + " 以来 \(usage.steps) 步"
    }

    /// 「12月8日 14:05」。
    static func moment(_ date: Date, calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.month, .day, .hour, .minute], from: date)
        return String(format: "%d月%d日 %02d:%02d", c.month ?? 0, c.day ?? 0, c.hour ?? 0, c.minute ?? 0)
    }
}

// MARK: - 读记录（只在 AIMonitor 的后台队列上用）

/// Antigravity 今天走了多少步：记下每天开始时每个对话的步数，现在的减去它。
struct AGDayCounter: Codable, Equatable {
    var day = ""
    var base: [String: Int] = [:]
    var last: [String: Int] = [:]
    /// 第一次用的那天从几点开始数（之前走的步数不知道）；换了一天就没有了。
    var from: Date?

    /// 用最新的步数更新。第一次用：从现在开始算；换了一天：昨天最后看到的就是今天的起点。
    /// 返回 true = 换了一天（要马上存）。
    @discardableResult
    mutating func update(_ counts: [String: Int], today: String, now: Date = Date()) -> Bool {
        var newDay = false
        if day.isEmpty {
            base = counts
            day = today
            from = now
            newDay = true
        } else if day != today {
            base = last
            day = today
            from = nil
            newDay = true
        }
        last = counts
        return newDay
    }

    /// 起点里没有的对话是今天新开的，步数全算今天的。
    func stepsToday(_ counts: [String: Int]) -> Int {
        counts.reduce(0) { $0 + max(0, $1.value - (base[$1.key] ?? 0)) }
    }
}

final class AIUsageReader {
    private let home: URL
    private let stateURL: URL?
    private let fm = FileManager.default
    /// 一次读多少（测试时调小，好测「一行跨两块」）。
    let chunkSize: Int

    init(home: URL, stateURL: URL?, chunkSize: Int = 8 * 1024 * 1024) {
        self.home = home
        self.stateURL = stateURL
        self.chunkSize = chunkSize
        if let stateURL, let data = try? Data(contentsOf: stateURL),
           let saved = try? JSONDecoder().decode(State.self, from: data) {
            state = saved
        }
    }

    /// 存在浮窗自己数据文件夹里的小文件：Antigravity 每天的步数起点、Claude 每周几点重置。
    struct State: Codable, Equatable {
        var antigravity = AGDayCounter()
        var claudeWeeklyReset: Date?
        var antigravityQuota: AGQuota?
    }

    /// Antigravity 的一组额度（几个模型共用一份）。
    struct AGPool: Codable, Equatable {
        var name: String
        var remaining: Double
        var resetsAt: Date?
    }

    struct AGQuota: Codable, Equatable {
        var pools: [AGPool]
        var fetched: Date
    }

    private(set) var state = State()
    var counter: AGDayCounter { state.antigravity }
    private var lastSave = Date.distantPast

    private func saveState(now: Date) {
        guard let stateURL else { return }
        lastSave = now
        if let data = try? JSONEncoder().encode(state) { try? data.write(to: stateURL, options: .atomic) }
    }

    func read(now: Date, antigravity rows: [AIScanner.AGRow]?) -> AIUsage {
        var usage = AIUsage()
        let projects = fm.fileExists(atPath: home.appendingPathComponent(".claude/projects").path)
        if projects {
            scanClaude(now: now)
            usage.claudeLimit = claudeLatest
        }
        usage.claudePlan = readSnapshot(now: now)
        usage.claudePresent = projects || usage.claudePlan != nil
        usage.codex = scanCodex(now: now)
        if let rows { usage.antigravity = countAntigravity(rows, now: now) }
        refreshAntigravityQuota(now: now)
        usage.antigravityPlan = Self.antigravityPlan(state.antigravityQuota)
        return usage
    }

    // MARK: Claude：找最近一笔「撞到上限」的记录

    struct ClaudeFile {
        var offset: UInt64 = 0
        var found = QuotaFound()
    }

    /// 对话记录里撞到上限的记录：最近的一笔，以及最近的「每周」「5 小时」各一笔（推算重置时间用）。
    struct QuotaFound: Equatable {
        var latest: AIUsage.ClaudeLimit?
        var weekly: AIUsage.ClaudeLimit?
        var fiveHour: AIUsage.ClaudeLimit?

        mutating func add(_ limit: AIUsage.ClaudeLimit) {
            func newer(_ old: AIUsage.ClaudeLimit?) -> Bool { old.map { $0.recorded <= limit.recorded } ?? true }
            if newer(latest) { latest = limit }
            if limit.kind.hasPrefix("seven_day"), newer(weekly) { weekly = limit }
            if limit.kind.hasPrefix("five_hour"), newer(fiveHour) { fiveHour = limit }
        }

        mutating func merge(_ other: QuotaFound) {
            [other.latest, other.weekly, other.fiveHour].compactMap { $0 }.forEach { add($0) }
        }
    }

    /// 每周上限最长一周才恢复：更早没动过的对话记录不用看。
    static let claudeLookback: TimeInterval = 8 * 86400
    static let claudeInterval: TimeInterval = 30
    private var claudeFiles: [String: ClaudeFile] = [:]
    private var lastClaudeScan = Date.distantPast
    private(set) var claudeFound = QuotaFound()
    var claudeLatest: AIUsage.ClaudeLimit? { claudeFound.latest }

    func scanClaude(now: Date) {
        guard now.timeIntervalSince(lastClaudeScan) >= Self.claudeInterval else { return }
        lastClaudeScan = now
        let projects = home.appendingPathComponent(".claude/projects", isDirectory: true)
        var seen = Set<String>()
        for folder in (try? fm.contentsOfDirectory(atPath: projects.path)) ?? [] {
            let directory = projects.appendingPathComponent(folder, isDirectory: true)
            for name in (try? fm.contentsOfDirectory(atPath: directory.path)) ?? [] where name.hasSuffix(".jsonl") {
                let url = directory.appendingPathComponent(name)
                guard let stamp = FileStamp(url), now.timeIntervalSince(stamp.modified) < Self.claudeLookback else { continue }
                seen.insert(url.path)
                var file = claudeFiles[url.path] ?? ClaudeFile()
                if stamp.size < file.offset { file = ClaudeFile() }   // 文件被重写了：从头再来
                if stamp.size > file.offset {
                    file.offset = Self.scanQuota(url, from: file.offset, to: stamp.size, chunk: chunkSize, found: &file.found)
                }
                claudeFiles[url.path] = file
            }
        }
        claudeFiles = claudeFiles.filter { seen.contains($0.key) }
        var all = QuotaFound()
        claudeFiles.values.forEach { all.merge($0.found) }
        claudeFound = all
        // 记下每周几点重置（对话记录过一阵就不看了，所以存起来）
        if let weekly = all.weekly?.resetsAt, weekly > (state.claudeWeeklyReset ?? .distantPast) {
            state.claudeWeeklyReset = weekly
            saveState(now: now)
        }
    }

    private static let quotaMarker = Array("\"quotaLimits\":".utf8)

    /// 从 offset 读到 end，一块一块地找带 quotaLimits 的行；返回读到哪儿了（最后一个完整行之后）。
    static func scanQuota(_ url: URL, from start: UInt64, to end: UInt64, chunk: Int,
                          found: inout QuotaFound) -> UInt64 {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return start }
        defer { try? handle.close() }
        var offset = start
        while offset < end {
            let count = min(UInt64(chunk), end - offset)
            let data = AIScanner.read(handle, from: offset, count: count)
            guard !data.isEmpty else { break }
            guard let newline = data.lastIndex(of: 0x0A) else {
                // 一整块都没有换行：要么是文件末尾没写完的半行（下次再读），
                // 要么是一行特别长的内容（撞上限的记录都很短，不会是它），跳过。
                if count < UInt64(chunk) { break }
                offset += count
                continue
            }
            let complete = data.prefix(upTo: newline + 1)
            for hit in offsets(of: quotaMarker, in: complete) {
                var lineStart = hit
                while lineStart > 0, complete[lineStart - 1] != 0x0A { lineStart -= 1 }
                var lineEnd = hit
                while lineEnd < complete.count, complete[lineEnd] != 0x0A { lineEnd += 1 }
                if let limit = claudeQuota(line: complete.subdata(in: lineStart..<lineEnd)) {
                    found.add(limit)
                }
            }
            offset += UInt64(newline + 1)
        }
        return offset
    }

    static func claudeQuota(line: Data) -> AIUsage.ClaudeLimit? {
        guard let object = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any],
              let quota = object["quotaLimits"] as? [String: Any],
              let status = quota["status"] as? String,
              let resets = (quota["resetsAt"] as? NSNumber)?.doubleValue else { return nil }
        let recorded = (object["timestamp"] as? String).flatMap(AIScanner.isoDate) ?? .distantPast
        return AIUsage.ClaudeLimit(status: status, kind: quota["rateLimitType"] as? String ?? "",
                                   resetsAt: Date(timeIntervalSince1970: resets), recorded: recorded)
    }

    /// data 里所有 marker 出现的位置（data 从 0 开始编号）。
    static func offsets(of marker: [UInt8], in data: Data) -> [Int] {
        data.withUnsafeBytes { raw -> [Int] in
            guard let base = raw.baseAddress, raw.count >= marker.count else { return [] }
            var result: [Int] = []
            var position = 0
            marker.withUnsafeBufferPointer { pattern in
                while position <= raw.count - marker.count,
                      let found = memmem(base + position, raw.count - position, pattern.baseAddress, marker.count) {
                    let index = base.distance(to: UnsafeRawPointer(found))
                    result.append(index)
                    position = index + marker.count
                }
            }
            return result
        }
    }

    // MARK: Claude 应用自己查到的用量

    /// Claude 应用每次查用量都往这里追加一笔（同一个账户最多 4.5 分钟一笔，留 30 天）。
    var planURL: URL { home.appendingPathComponent("Library/Application Support/Claude/plan-usage-history.json") }

    struct PlanSample: Equatable {
        var time: Date
        var values: [String: Double]
    }

    /// 文件里的键 → 哪个额度（其他的键是别的产品的额度，不显示）。
    static let planKeys: [(key: String, minutes: Int, name: String?)] = [
        ("fh", 300, nil), ("sd", 10080, nil), ("so", 10080, "每周 Opus"), ("sn", 10080, "每周 Sonnet"),
    ]

    private var planStamp: FileStamp?
    private var planSample: PlanSample?

    func readSnapshot(now: Date) -> AIUsage.Snapshot? {
        let stamp = FileStamp(planURL)
        if stamp != planStamp {
            planStamp = stamp
            planSample = stamp == nil ? nil : (try? Data(contentsOf: planURL)).flatMap(Self.latestPlanSample)
        }
        guard let planSample else { return nil }
        return Self.claudePlan(planSample, now: now, weeklyReset: state.claudeWeeklyReset, fiveHour: claudeFound.fiveHour)
    }

    /// 最近的一笔（就是现在登录的账户的）。新格式 {version: 2, samples: [{t, org, u: {fh, sd…}}]}，旧格式 samples: [{t, fh, sd}]。
    static func latestPlanSample(_ data: Data) -> PlanSample? {
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let samples = object["samples"] as? [[String: Any]] else { return nil }
        var best: PlanSample?
        for sample in samples {
            guard let t = (sample["t"] as? NSNumber)?.doubleValue else { continue }
            let time = Date(timeIntervalSince1970: t / 1000)
            guard best.map({ $0.time <= time }) ?? true else { continue }
            let source = sample["u"] as? [String: Any] ?? sample
            var values: [String: Double] = [:]
            for key in planKeys.map(\.key) {
                if let value = (source[key] as? NSNumber)?.doubleValue { values[key] = value }
            }
            best = PlanSample(time: time, values: values)
        }
        return best
    }

    static func claudePlan(_ sample: PlanSample, now: Date, weeklyReset: Date?, fiveHour: AIUsage.ClaudeLimit?) -> AIUsage.Snapshot? {
        var windows: [AIUsage.Window] = []
        for (key, minutes, name) in planKeys {
            guard let used = sample.values[key] else { continue }
            // 窗口在查之前就开始了：最晚查完一个窗口那么久以后重置。
            // 每周的从撞上限的记录推出准确时间；5 小时的撞过上限才知道准确时间。
            var resets = sample.time.addingTimeInterval(TimeInterval(minutes * 60))
            var isLatest = true
            if minutes == 10080, let weeklyReset {
                resets = nextWeekly(after: sample.time, anchor: weeklyReset)
                isLatest = false
            } else if minutes == 300, let exact = fiveHour?.resetsAt, exact > sample.time, exact <= resets {
                resets = exact
                isLatest = false
            }
            windows.append(AIUsage.Window(usedPercent: used, minutes: minutes, resetsAt: resets, name: name, resetIsLatest: isLatest))
        }
        guard !windows.isEmpty else { return nil }
        return AIUsage.Snapshot(windows: Array(windows.prefix(2)), recorded: sample.time)
    }

    /// 每周额度每 7 天在同一时间重置：从记下的某一次重置时间，推出 date 之后的下一次。
    static func nextWeekly(after date: Date, anchor: Date) -> Date {
        let week: TimeInterval = 7 * 86400
        return anchor.addingTimeInterval((floor(date.timeIntervalSince(anchor) / week) + 1) * week)
    }

    // MARK: Antigravity 的额度：问它在本机跑的服务（只连 127.0.0.1，只读）

    static let agQuotaInterval: TimeInterval = 60
    private var lastAGFetch = Date.distantPast
    /// 发请求（测试时换成假的）：成功返回响应内容。
    var agFetch: (URLRequest) -> Data? = AIUsageReader.fetch

    struct AGHub: Equatable {
        var port: Int
        var token: String
    }

    /// Antigravity 开着时，它的本机服务把端口和访问令牌写在 ~/.gemini/antigravity/daemon/hub_<pid>.json 里；
    /// 只认进程还在的那个（关掉以后文件会留下）。
    func liveHub() -> AGHub? {
        let folder = home.appendingPathComponent(".gemini/antigravity/daemon", isDirectory: true)
        var best: (hub: AGHub, modified: Date)?
        for name in (try? fm.contentsOfDirectory(atPath: folder.path)) ?? [] where name.hasPrefix("hub_") && name.hasSuffix(".json") {
            let url = folder.appendingPathComponent(name)
            guard let stamp = FileStamp(url), let data = try? Data(contentsOf: url),
                  let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let pid = (object["pid"] as? NSNumber)?.int32Value, pid > 0,
                  let port = (object["httpPort"] as? NSNumber)?.intValue, port > 0,
                  let token = object["csrfToken"] as? String, !token.isEmpty,
                  kill(pid, 0) == 0 || errno == EPERM else { continue }
            if best.map({ $0.modified < stamp.modified }) ?? true { best = (AGHub(port: port, token: token), stamp.modified) }
        }
        return best?.hub
    }

    func refreshAntigravityQuota(now: Date) {
        guard now.timeIntervalSince(lastAGFetch) >= Self.agQuotaInterval, let hub = liveHub(),
              let url = URL(string: "http://127.0.0.1:\(hub.port)/exa.language_server_pb.LanguageServerService/GetUserStatus") else { return }
        lastAGFetch = now
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 3)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("1", forHTTPHeaderField: "Connect-Protocol-Version")
        request.setValue(hub.token, forHTTPHeaderField: "X-Codeium-Csrf-Token")
        request.httpBody = Data(#"{"metadata":{"ideName":"antigravity","extensionName":"antigravity","locale":"zh"}}"#.utf8)
        guard let data = agFetch(request), let pools = Self.agPools(from: data) else { return }
        let changed = state.antigravityQuota?.pools != pools
        state.antigravityQuota = AGQuota(pools: pools, fetched: now)
        if changed || now.timeIntervalSince(lastSave) >= 600 { saveState(now: now) }
    }

    /// 在后台队列上同步地发一次请求（最多等 4 秒）。
    static func fetch(_ request: URLRequest) -> Data? {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.connectionProxyDictionary = [:]   // 本机地址不走代理
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        let done = DispatchSemaphore(value: 0)
        final class Box: @unchecked Sendable { var data: Data? }
        let box = Box()
        session.dataTask(with: request) { data, response, _ in
            if (response as? HTTPURLResponse)?.statusCode == 200 { box.data = data }
            done.signal()
        }.resume()
        _ = done.wait(timeout: .now() + 4)
        return box.data
    }

    /// 几个模型共用一份额度：剩的比例和重置时间都一样的算一组，用模型的系列名（Gemini、Claude）叫它。
    /// 额度用完时 remainingFraction 是 0，按 protobuf 的规矩不写出来。
    static func agPools(from data: Data) -> [AGPool]? {
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let status = object["userStatus"] as? [String: Any],
              let models = status["cascadeModelConfigData"] as? [String: Any],
              let configs = models["clientModelConfigs"] as? [[String: Any]] else { return nil }
        struct Key: Hashable { var remaining: Double; var reset: String }
        var order: [Key] = []
        var families: [Key: [String]] = [:]
        for config in configs {
            guard let quota = config["quotaInfo"] as? [String: Any] else { continue }
            let key = Key(remaining: (quota["remainingFraction"] as? NSNumber)?.doubleValue ?? 0, reset: quota["resetTime"] as? String ?? "")
            if families[key] == nil { order.append(key); families[key] = [] }
            let family = (config["label"] as? String ?? "").split(separator: " ").first.map(String.init) ?? ""
            if !family.isEmpty, family != "Orchestrator", families[key]?.contains(family) == false { families[key]?.append(family) }
        }
        return order.map { key in
            let names = families[key] ?? []
            return AGPool(name: names.isEmpty ? "模型" : names.joined(separator: "/"), remaining: min(1, max(0, key.remaining)),
                          resetsAt: AIScanner.isoDate(key.reset))
        }
    }

    /// 用得最多的两组。一点没用的那组，Antigravity 给的重置时间只是「从现在算起」，每次问都往后挪，不显示。
    static func antigravityPlan(_ quota: AGQuota?) -> AIUsage.Snapshot? {
        guard let quota, !quota.pools.isEmpty else { return nil }
        let windows = quota.pools.sorted { $0.remaining < $1.remaining }.prefix(2).map {
            AIUsage.Window(usedPercent: (1 - $0.remaining) * 100, minutes: 0, resetsAt: $0.remaining >= 1 ? nil : $0.resetsAt, name: $0.name)
        }
        return AIUsage.Snapshot(windows: Array(windows), recorded: quota.fetched)
    }

    // MARK: Codex：最近写过的对话记录里，最后一条带额度的 token_count

    static let codexInterval: TimeInterval = 30
    private var codexCandidates: [URL] = []
    private var lastCodexWalk = Date.distantPast
    private var codexCache: [String: (stamp: FileStamp, limits: AIUsage.Codex?)] = [:]

    func scanCodex(now: Date) -> AIUsage.Codex? {
        let root = home.appendingPathComponent(".codex", isDirectory: true)
        if now.timeIntervalSince(lastCodexWalk) >= Self.codexInterval {
            lastCodexWalk = now
            var files: [(url: URL, modified: Date)] = []
            for folder in ["sessions", "archived_sessions"] {
                guard let walker = fm.enumerator(at: root.appendingPathComponent(folder, isDirectory: true),
                                                 includingPropertiesForKeys: [.contentModificationDateKey],
                                                 options: [.skipsHiddenFiles]) else { continue }
                for case let url as URL in walker {
                    let name = url.lastPathComponent
                    guard name.hasPrefix("rollout-"), name.hasSuffix(".jsonl"),
                          let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
                    else { continue }
                    files.append((url, modified))
                }
            }
            codexCandidates = files.sorted { $0.modified > $1.modified }.prefix(4).map { $0.url }
            codexCache = codexCache.filter { key, _ in codexCandidates.contains { $0.path == key } }
        }
        var best: AIUsage.Codex?
        for url in codexCandidates {
            guard let stamp = FileStamp(url) else { continue }
            if codexCache[url.path]?.stamp != stamp {
                let tail = AIScanner.readTail(url, size: stamp.size, maxBytes: AIScanner.tailWindow)
                codexCache[url.path] = (stamp, Self.codexLimits(in: tail))
            }
            if let limits = codexCache[url.path]?.limits, best.map({ $0.recorded < limits.recorded }) ?? true {
                best = limits
            }
        }
        return best
    }

    private static let tokenMarker = Data("\"token_count\"".utf8)
    private static let limitsMarker = Data("\"rate_limits\":{".utf8)

    /// 从后往前找最后一条带额度的 token_count（只读额度那几个数，不读对话内容）。
    static func codexLimits(in data: Data) -> AIUsage.Codex? {
        for line in data.split(separator: 0x0A, omittingEmptySubsequences: true).reversed() {
            guard line.count < 64_000, line.range(of: tokenMarker) != nil, line.range(of: limitsMarker) != nil,
                  let object = (try? JSONSerialization.jsonObject(with: Data(line))) as? [String: Any],
                  let payload = object["payload"] as? [String: Any], payload["type"] as? String == "token_count",
                  let limits = payload["rate_limits"] as? [String: Any] else { continue }
            let recorded = (object["timestamp"] as? String).flatMap(AIScanner.isoDate) ?? .distantPast
            func window(_ key: String) -> AIUsage.Window? {
                guard let w = limits[key] as? [String: Any],
                      let used = (w["used_percent"] as? NSNumber)?.doubleValue else { return nil }
                var resets = (w["resets_at"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) }
                if resets == nil, let seconds = (w["resets_in_seconds"] as? NSNumber)?.doubleValue, recorded != .distantPast {
                    resets = recorded.addingTimeInterval(seconds)   // 旧版 Codex 记的是「还有几秒」
                }
                return AIUsage.Window(usedPercent: used, minutes: (w["window_minutes"] as? NSNumber)?.intValue ?? 0, resetsAt: resets)
            }
            let primary = window("primary"), secondary = window("secondary")
            guard primary != nil || secondary != nil else { continue }
            return AIUsage.Codex(primary: primary, secondary: secondary, recorded: recorded)
        }
        return nil
    }

    // MARK: Antigravity：今天的对话数和步数

    func countAntigravity(_ rows: [AIScanner.AGRow], now: Date, calendar: Calendar = .current) -> AIUsage.Antigravity {
        let start = calendar.startOfDay(for: now)
        let c = calendar.dateComponents([.year, .month, .day], from: now)
        let today = String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
        var counts: [String: Int] = [:]
        for row in rows { counts[row.id] = row.steps }
        let before = state.antigravity
        let newDay = state.antigravity.update(counts, today: today, now: now)
        if state.antigravity != before, newDay || now.timeIntervalSince(lastSave) >= 60 { saveState(now: now) }
        let conversations = rows.filter { !$0.nested && ($0.modified.map { $0 >= start } ?? false) }.count
        return AIUsage.Antigravity(conversations: conversations, steps: state.antigravity.stepsToday(counts), stepsSince: state.antigravity.from)
    }
}

// MARK: - 界面

struct AIUsageView: View {
    let usage: AIUsage
    let now: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            if usage.claudePresent {
                let claude = AIUsageText.claude(usage.claudeLimit, now: now)
                if !claude.warn, let plan = usage.claudePlan {
                    line(.claude, note: AIUsageText.staleNote(plan.recorded, now: now)) {
                        HStack(alignment: .top, spacing: 12) {
                            gauge(plan.windows.first, resetLine: true)
                            gauge(plan.windows.dropFirst().first, resetLine: true)
                        }
                    }
                    .help("Claude 应用在 \(AIUsageText.moment(plan.recorded)) 查到的用量。它只在你 24 小时内点开过菜单栏里的 Claude 图标时，才每 15 分钟自己查一次；点一下那个图标就会更新")
                } else {
                    line(.claude) {
                        Text(claude.text)
                            .foregroundStyle(claude.warn ? Color.orange : Color.secondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                    .help(claude.warn
                          ? "Claude 在 \(AIUsageText.moment(usage.claudeLimit?.recorded ?? now)) 撞到上限时记下的恢复时间"
                          : "Claude 应用还没在这台电脑上存过用量：点一下菜单栏里的 Claude 图标，它就会查一次")
                }
            }
            if let codex = usage.codex {
                line(.codex, note: AIUsageText.staleNote(codex.recorded, now: now)) {
                    HStack(alignment: .top, spacing: 12) {
                        gauge(codex.primary)
                        gauge(codex.secondary)
                    }
                }
                .help("Codex 上次在这台电脑上运行时（\(AIUsageText.moment(codex.recorded))）记下的数；在别的电脑上用掉的，要等这台再用一次才更新")
            }
            if let plan = usage.antigravityPlan {
                line(.antigravity, note: AIUsageText.staleNote(plan.recorded, now: now)) {
                    HStack(alignment: .top, spacing: 12) {
                        gauge(plan.windows.first, resetLine: true)
                        gauge(plan.windows.dropFirst().first, resetLine: true)
                    }
                }
                .help("Antigravity 在 \(AIUsageText.moment(plan.recorded)) 告诉浮窗的额度：\(AIUsageText.remaining(plan.windows, now: now))。它开着时每分钟更新一次"
                      + (usage.antigravity.map { "；" + AIUsageText.antigravity($0) } ?? ""))
            } else if let antigravity = usage.antigravity {
                line(.antigravity) {
                    Text(AIUsageText.antigravity(antigravity))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .help("今天动过的 Antigravity 对话和走的步数。额度要等 Antigravity 开着时才问得到")
            }
        }
        .font(.system(size: 10, weight: .medium).monospacedDigit())
        .padding(.horizontal, 14)
        .padding(.top, 3)
        .padding(.bottom, 6)
    }

    private func line<Content: View>(_ tool: AITool, note: String? = nil, @ViewBuilder content: () -> Content) -> some View {
        HStack(alignment: .top, spacing: 6) {
            VStack(alignment: .leading, spacing: 1) {
                Text(tool.displayName)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(tool.tint)
                    .lineLimit(1)
                if let note {
                    Text(note)
                        .font(.system(size: 9, weight: .regular).monospacedDigit())
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
            }
            .frame(width: 68, alignment: .leading)
            content()
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 1)
        }
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private func gauge(_ window: AIUsage.Window?, resetLine: Bool = false) -> some View {
        if let window {
            let shown = window.current(now: now)
            VStack(alignment: .leading, spacing: 2) {
                MiniGauge(label: AIUsageText.label(shown), value: shown.fraction)
                Text(resetLine ? AIUsageText.resetLine(window, now: now) : AIUsageText.reset(window, now: now))
                    .font(.system(size: 9, weight: .regular).monospacedDigit())
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            Color.clear.frame(maxWidth: .infinity, maxHeight: 1)
        }
    }
}

// MARK: - 调试截图用的示例

extension AIUsage {
    static func demo(now: Date, claudeLimited: Bool = false) -> AIUsage {
        AIUsage(
            claudePresent: true,
            claudeLimit: claudeLimited
                ? ClaudeLimit(status: "rejected", kind: "seven_day", resetsAt: now.addingTimeInterval(2 * 86400 + 3600), recorded: now.addingTimeInterval(-600))
                : nil,
            claudePlan: Snapshot(windows: [Window(usedPercent: 22, minutes: 300, resetsAt: now.addingTimeInterval(3 * 3600 + 1200)),
                                             Window(usedPercent: 46, minutes: 10080, resetsAt: now.addingTimeInterval(4 * 86400 + 5 * 3600))],
                                   recorded: now.addingTimeInterval(-420)),
            codex: Codex(primary: Window(usedPercent: 38, minutes: 300, resetsAt: now.addingTimeInterval(2 * 3600 + 900)),
                         secondary: Window(usedPercent: 81, minutes: 10080, resetsAt: now.addingTimeInterval(3 * 86400)),
                         recorded: now.addingTimeInterval(-5 * 3600 - 300)),
            antigravity: Antigravity(conversations: 3, steps: 126),
            antigravityPlan: Snapshot(windows: [Window(usedPercent: 64, minutes: 0, resetsAt: now.addingTimeInterval(20 * 3600), name: "Gemini"),
                                                Window(usedPercent: 12, minutes: 0, resetsAt: now.addingTimeInterval(5 * 3600 + 600), name: "Claude")],
                                      recorded: now.addingTimeInterval(-40)))
    }
}
