import Foundation
import AppKit
import Combine
import SQLite3

// MARK: - 数据

/// 支持的三个 AI 工具。
enum AITool: String, CaseIterable {
    case claude, codex, antigravity

    var displayName: String {
        switch self {
        case .claude: return "Claude"
        case .codex: return "Codex"
        case .antigravity: return "Antigravity"
        }
    }
}

enum AIPhase: Equatable {
    case running      // AI 正在干活
    case needsInput   // 卡在等你确认 / 回答
    case idle         // 这一轮结束了，等你发下一句
}

/// 上一轮是怎么结束的。
enum AIOutcome: Equatable {
    case completed
    case interrupted   // 出错或被打断
    case userStopped   // 你自己点了停止
    case stalled       // 很久没动静，多半是工具中途退出了
    case unknown
}

/// 从磁盘上读到的一条对话此刻的状态。
struct AISessionSnapshot: Equatable {
    var id: String
    var tool: AITool
    var title: String
    var phase: AIPhase
    /// 当前状态是从什么时候开始的：进行中 = 这一轮开始；空闲 = 上一轮结束。
    var since: Date?
    /// 进展提示，比如「第 12 步」「运行命令」。
    var detail: String?
    var outcome: AIOutcome = .unknown
    /// 点这一行时要叫到前台的应用；命令行里跑的对话没有。
    var appBundleID: String?
}

/// 一条还没看过的提醒。
struct AIAlert: Equatable {
    enum Kind: Equatable { case finished, interrupted, needsInput }
    var sessionID: String
    var tool: AITool
    var title: String
    var kind: Kind
    var at: Date
    var appBundleID: String?
    /// 这一轮跑了多久。
    var duration: TimeInterval?
}

/// 浮窗里的一行。
struct AIRow: Identifiable, Equatable {
    var id: String
    var tool: AITool
    var title: String
    var phase: AIPhase
    /// 不为空 = 这一行是一条还没看过的提醒。
    var alert: AIAlert.Kind?
    var since: Date?
    var detail: String?
    var appBundleID: String?
}

// MARK: - 判断「什么时候该提醒」

/// 对比前后两次扫描，找出「刚结束」「刚卡住等你」的对话。纯逻辑，不碰磁盘。
struct AITracker {
    /// 短于这个时长的一轮不提醒（你多半正看着它）。
    static let minimumRun: TimeInterval = 8
    static let alertLifetime: TimeInterval = 6 * 3600
    /// 结束后还在列表里留多久。
    static let recentWindow: TimeInterval = 30 * 60
    static let maxRecent = 3
    static let maxRows = 8

    private(set) var known: [String: AISessionSnapshot] = [:]
    private(set) var alerts: [String: AIAlert] = [:]
    private var runStart: [String: Date] = [:]
    /// 第一次扫描只记录现状，不提醒。
    private var primed = false

    /// 返回这一次新产生的提醒。
    mutating func update(_ snapshots: [AISessionSnapshot], now: Date) -> [AIAlert] {
        var next: [String: AISessionSnapshot] = [:]
        for snapshot in snapshots where next[snapshot.id] == nil { next[snapshot.id] = snapshot }
        var fresh: [AIAlert] = []

        for (id, snapshot) in next {
            let old = known[id]?.phase
            if snapshot.phase == .running, runStart[id] == nil { runStart[id] = snapshot.since ?? now }
            let started = runStart[id]
            if snapshot.phase == .idle { runStart[id] = nil }
            guard primed else { continue }

            var raised: AIAlert.Kind?
            switch (old, snapshot.phase) {
            case (.running?, .idle), (.needsInput?, .idle):
                let longEnough = started.map { now.timeIntervalSince($0) >= Self.minimumRun } ?? true
                switch snapshot.outcome {
                case .stalled, .userStopped:
                    alerts[id] = nil
                case .interrupted:
                    raised = .interrupted
                case .completed, .unknown:
                    if old == .needsInput || longEnough { raised = .finished } else { alerts[id] = nil }
                }
            case (.running?, .needsInput), (.idle?, .needsInput), (nil, .needsInput):
                raised = .needsInput
            case (_, .running):
                // 又开始干活了，之前的提醒作废。
                alerts[id] = nil
            default:
                break
            }
            if let raised {
                let alert = AIAlert(sessionID: id, tool: snapshot.tool, title: snapshot.title, kind: raised, at: now,
                                    appBundleID: snapshot.appBundleID,
                                    duration: started.map { now.timeIntervalSince($0) })
                alerts[id] = alert
                fresh.append(alert)
            }
        }
        for id in known.keys where next[id] == nil { runStart[id] = nil }
        known = next
        primed = true
        alerts = alerts.filter { now.timeIntervalSince($0.value.at) < Self.alertLifetime }
        return fresh.sorted { $0.sessionID < $1.sessionID }
    }

    @discardableResult
    mutating func acknowledge(_ id: String) -> Bool {
        alerts.removeValue(forKey: id) != nil
    }

    /// app 不为空时只清掉这个应用的提醒。
    @discardableResult
    mutating func acknowledgeAll(app bundleID: String? = nil) -> Bool {
        let before = alerts.count
        if let bundleID {
            alerts = alerts.filter { $0.value.appBundleID != bundleID }
        } else {
            alerts.removeAll()
        }
        return alerts.count != before
    }

    /// 浮窗里要显示的行：没看过的提醒 → 进行中的 → 刚结束不久的。
    func rows(now: Date) -> [AIRow] {
        var rows: [AIRow] = []
        let pendingAlerts = alerts.values.sorted { a, b in
            if (a.kind == .needsInput) != (b.kind == .needsInput) { return a.kind == .needsInput }
            if a.at != b.at { return a.at > b.at }
            return a.sessionID < b.sessionID
        }
        for alert in pendingAlerts {
            let live = known[alert.sessionID]
            rows.append(AIRow(id: alert.sessionID, tool: alert.tool, title: live?.title ?? alert.title,
                              phase: live?.phase ?? .idle, alert: alert.kind, since: alert.at,
                              detail: nil, appBundleID: alert.appBundleID))
        }
        let byRecency: (AISessionSnapshot, AISessionSnapshot) -> Bool = { a, b in
            let x = a.since ?? .distantPast, y = b.since ?? .distantPast
            return x != y ? x > y : a.id < b.id
        }
        let active = known.values.filter { $0.phase != .idle && alerts[$0.id] == nil }.sorted(by: byRecency)
        let recent = known.values.filter { snapshot in
            guard snapshot.phase == .idle, alerts[snapshot.id] == nil, let since = snapshot.since else { return false }
            return now.timeIntervalSince(since) < Self.recentWindow
        }.sorted(by: byRecency).prefix(Self.maxRecent)
        for snapshot in active + recent {
            rows.append(AIRow(id: snapshot.id, tool: snapshot.tool, title: snapshot.title, phase: snapshot.phase,
                              alert: nil, since: snapshot.since, detail: snapshot.detail,
                              appBundleID: snapshot.appBundleID))
        }
        return Array(rows.prefix(Self.maxRows))
    }
}

// MARK: - 读三个工具留在本机的记录

/// 文件的大小和修改时间，用来判断「变没变」。
struct FileStamp: Equatable {
    var size: UInt64
    var modified: Date

    init?(_ url: URL) { self.init(path: url.path) }

    init?(path: String) {
        var info = stat()
        guard stat(path, &info) == 0 else { return nil }
        size = UInt64(max(0, info.st_size))
        modified = Date(timeIntervalSince1970: TimeInterval(info.st_mtimespec.tv_sec)
                        + TimeInterval(info.st_mtimespec.tv_nsec) / 1_000_000_000)
    }
}

/// 读 Claude、Codex、Antigravity 各自留在本机的对话记录，整理成统一的状态。
/// 全程只读，不往这些工具的文件夹里写任何东西。只在后台队列上使用。
final class AIScanner {
    private let home: URL
    private let scratch: URL
    private let fm = FileManager.default

    init(home: URL = FileManager.default.homeDirectoryForCurrentUser, scratch: URL? = nil) {
        self.home = home
        self.scratch = scratch ?? FileManager.default.temporaryDirectory
            .appendingPathComponent("FloatTodo-ai-\(getpid())", isDirectory: true)
    }

    /// 这台电脑上有没有这三个工具中任何一个留下的记录。
    static func isAvailable(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> Bool {
        [".claude/sessions", ".codex/sessions", ".gemini/antigravity", ".gemini/antigravity-cli"].contains {
            FileManager.default.fileExists(atPath: home.appendingPathComponent($0).path)
        }
    }

    func scan(now: Date) -> [AISessionSnapshot] {
        scanClaude(now: now) + scanCodex(now: now) + scanAntigravity(now: now)
    }

    // MARK: Claude
    // Claude Code（包括 Claude 桌面应用里的会话）在 ~/.claude/sessions/<进程号>.json 里
    // 实时登记每个打开着的会话：标题、忙碌(busy)/空闲(idle)、是否在等你处理。

    static let claudeApp = "com.anthropic.claudefordesktop"
    private var transcripts: [String: URL] = [:]
    private var transcriptRetry: [String: Date] = [:]
    private var claudeProgress: [String: (stamp: FileStamp, detail: String?)] = [:]

    private func scanClaude(now: Date) -> [AISessionSnapshot] {
        let directory = home.appendingPathComponent(".claude/sessions", isDirectory: true)
        guard let names = try? fm.contentsOfDirectory(atPath: directory.path) else { return [] }
        var best: [String: (snapshot: AISessionSnapshot, stamp: Double)] = [:]

        for name in names where name.hasSuffix(".json") {
            guard let data = try? Data(contentsOf: directory.appendingPathComponent(name)),
                  let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let sessionID = object["sessionId"] as? String, !sessionID.isEmpty,
                  let pid = (object["pid"] as? NSNumber)?.int32Value, Self.processAlive(pid) else { continue }
            // 预先开好、还没分配给任何对话的备用进程，不算对话。
            if let spare = object["spare"], !(spare is NSNull), (spare as? Bool) != false { continue }

            let status = (object["status"] as? String ?? "idle").lowercased()
            let waiting = (object["waitingFor"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            let phase: AIPhase
            switch status {
            case "busy": phase = waiting == nil ? .running : .needsInput
            case "waiting", "blocked": phase = .needsInput
            default: phase = .idle
            }

            let stamp = (object["statusUpdatedAt"] as? NSNumber)?.doubleValue
                ?? (object["updatedAt"] as? NSNumber)?.doubleValue ?? 0
            var title = (object["name"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if title.isEmpty, let cwd = object["cwd"] as? String { title = URL(fileURLWithPath: cwd).lastPathComponent }
            if title.isEmpty { title = "Claude 对话" }

            let snapshot = AISessionSnapshot(
                id: "claude:" + sessionID, tool: .claude, title: title, phase: phase,
                since: stamp > 0 ? Date(timeIntervalSince1970: stamp / 1000) : nil,
                detail: phase == .running ? claudeActivity(sessionID: sessionID, now: now) : nil,
                outcome: .completed,
                appBundleID: (object["entrypoint"] as? String) == "claude-desktop" ? Self.claudeApp : nil)
            // 同一个对话偶尔会有两个进程登记：取状态更新得更晚的那个。
            if let existing = best[snapshot.id], existing.stamp >= stamp { continue }
            best[snapshot.id] = (snapshot, stamp)
        }
        return best.values.map { $0.snapshot }
    }

    static func processAlive(_ pid: Int32) -> Bool {
        guard pid > 0 else { return false }
        if kill(pid, 0) == 0 { return true }
        return errno == EPERM
    }

    /// 进行中的 Claude 对话此刻在做什么：只看对话记录末尾最后一步的类型（工具名），不读内容。
    private func claudeActivity(sessionID: String, now: Date) -> String? {
        guard let url = transcriptURL(sessionID: sessionID, now: now), let stamp = FileStamp(url) else { return nil }
        if let cached = claudeProgress[sessionID], cached.stamp == stamp { return cached.detail }
        let detail = Self.claudeActivity(tail: Self.readTail(url, size: stamp.size, maxBytes: 160_000))
        claudeProgress[sessionID] = (stamp, detail)
        return detail
    }

    private func transcriptURL(sessionID: String, now: Date) -> URL? {
        if let known = transcripts[sessionID] { return known }
        if let retry = transcriptRetry[sessionID], retry > now { return nil }
        let projects = home.appendingPathComponent(".claude/projects", isDirectory: true)
        for name in (try? fm.contentsOfDirectory(atPath: projects.path)) ?? [] {
            let candidate = projects.appendingPathComponent(name).appendingPathComponent(sessionID + ".jsonl")
            if fm.fileExists(atPath: candidate.path) {
                transcripts[sessionID] = candidate
                return candidate
            }
        }
        transcriptRetry[sessionID] = now.addingTimeInterval(30)
        return nil
    }

    static func claudeActivity(tail: Data) -> String? {
        for line in tail.split(separator: 0x0A, omittingEmptySubsequences: true).reversed() {
            guard line.first == UInt8(ascii: "{"),
                  let object = (try? JSONSerialization.jsonObject(with: Data(line))) as? [String: Any],
                  let type = object["type"] as? String else { continue }
            if type == "user" { return "思考中" }   // 刚收到你的话或工具结果，正在想下一步
            guard type == "assistant", let message = object["message"] as? [String: Any],
                  let content = message["content"] as? [[String: Any]], let last = content.last else { continue }
            switch last["type"] as? String {
            case "tool_use": return toolLabel(last["name"] as? String ?? "")
            case "text": return "正在回复"
            default: return "思考中"
            }
        }
        return nil
    }

    static func toolLabel(_ name: String) -> String {
        switch name {
        case "Bash", "BashOutput": return "运行命令"
        case "Read", "Grep", "Glob", "LS": return "查看文件"
        case "Edit", "Write", "MultiEdit", "NotebookEdit": return "修改文件"
        case "WebSearch", "WebFetch": return "查资料"
        case "Agent", "Task", "Workflow": return "分派子任务"
        case "": return "使用工具"
        default:
            if name.hasPrefix("mcp__") { return "使用工具" }
            return "使用 " + name
        }
    }

    // MARK: Codex
    // Codex 把每个对话逐行追加到 ~/.codex/sessions/年/月/日/rollout-….jsonl，
    // 每一轮开始写一条 task_started，结束写 task_complete（被打断是 turn_aborted）。

    static let codexApp = "com.openai.codex"
    static let codexWindow: TimeInterval = 24 * 3600
    /// 「进行中」但这么久没写过一个字：多半是 Codex 中途退出了，不再当它在跑。
    static let stallAfter: TimeInterval = 3 * 3600
    static let tailWindow: UInt64 = 512 * 1024
    static let maxCatchUp: UInt64 = 8 * 1024 * 1024

    struct Rollout {
        var stamp: FileStamp?
        var offset: UInt64 = 0
        var phase: AIPhase = .idle
        var since: Date?
        var outcome: AIOutcome = .unknown
        var steps = 0
        /// 读到过「一轮开始 / 结束」的标记。
        var sawLifecycle = false
        /// 自动审查之类的子任务，不是你的对话，不显示。
        var hidden = false
        var desktop = false
        var cwd: String?
    }

    private var rollouts: [String: Rollout] = [:]
    private var codexFiles: [String: URL] = [:]
    private var lastCodexWalk = Date.distantPast
    private var codexNames: [String: String] = [:]
    private var codexNamesStamp: FileStamp?

    private func scanCodex(now: Date) -> [AISessionSnapshot] {
        let root = home.appendingPathComponent(".codex", isDirectory: true)
        let sessions = root.appendingPathComponent("sessions", isDirectory: true)
        guard fm.fileExists(atPath: sessions.path) else { return [] }
        loadCodexNames(root.appendingPathComponent("session_index.jsonl"))

        if now.timeIntervalSince(lastCodexWalk) >= 20 {
            // 旧对话也可能被接着聊，所以隔一会儿把整个文件夹过一遍，找出最近一天动过的。
            lastCodexWalk = now
            var found: [String: URL] = [:]
            if let walker = fm.enumerator(at: sessions, includingPropertiesForKeys: [.contentModificationDateKey],
                                          options: [.skipsHiddenFiles]) {
                for case let url as URL in walker {
                    let name = url.lastPathComponent
                    guard name.hasPrefix("rollout-"), name.hasSuffix(".jsonl"),
                          let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate,
                          now.timeIntervalSince(modified) < Self.codexWindow else { continue }
                    found[name] = url
                }
            }
            codexFiles = found
            rollouts = rollouts.filter { found[$0.key] != nil }
        } else {
            // 两次全量之间：新对话总是建在今天的文件夹里，只看这一个文件夹。
            let today = sessions.appendingPathComponent(Self.dayPath(now), isDirectory: true)
            for name in (try? fm.contentsOfDirectory(atPath: today.path)) ?? []
            where name.hasPrefix("rollout-") && name.hasSuffix(".jsonl") && codexFiles[name] == nil {
                codexFiles[name] = today.appendingPathComponent(name)
            }
        }

        var result: [AISessionSnapshot] = []
        for (name, url) in codexFiles {
            guard let stamp = FileStamp(url) else {
                codexFiles[name] = nil
                rollouts[name] = nil
                continue
            }
            var state = rollouts[name] ?? Rollout()
            if state.stamp != stamp {
                guard Self.readRollout(url, stamp: stamp, into: &state) else { continue }
                rollouts[name] = state
            }
            let quiet = now.timeIntervalSince(stamp.modified)
            guard !state.hidden, quiet < Self.codexWindow else { continue }

            var phase = state.phase
            var since = state.since
            var outcome = state.outcome
            if !state.sawLifecycle {
                // 末尾没找到开始 / 结束标记（一轮里输出特别多）：退而看文件是不是还在被写。
                phase = quiet < 90 ? .running : .idle
                since = phase == .idle ? stamp.modified : nil
            } else if phase != .idle, quiet > Self.stallAfter {
                phase = .idle
                since = stamp.modified
                outcome = .stalled
            }
            let id = Self.codexID(fileName: name)
            var title = codexNames[id] ?? ""
            if title.isEmpty, let cwd = state.cwd { title = URL(fileURLWithPath: cwd).lastPathComponent }
            if title.isEmpty { title = "Codex 对话" }
            result.append(AISessionSnapshot(
                id: "codex:" + id, tool: .codex, title: title, phase: phase, since: since ?? (phase == .idle ? stamp.modified : nil),
                detail: phase == .running && state.steps > 0 ? "第 \(state.steps) 步" : nil,
                outcome: outcome, appBundleID: state.desktop ? Self.codexApp : nil))
        }
        return result
    }

    /// 对话标题：Codex 自己的索引文件 session_index.jsonl（每行一个 id + 名字，后写的覆盖先写的）。
    private func loadCodexNames(_ url: URL) {
        let stamp = FileStamp(url)
        guard stamp != codexNamesStamp else { return }
        codexNamesStamp = stamp
        guard stamp != nil, let data = try? Data(contentsOf: url) else { return }
        var names: [String: String] = [:]
        for line in data.split(separator: 0x0A, omittingEmptySubsequences: true) {
            guard let object = (try? JSONSerialization.jsonObject(with: Data(line))) as? [String: Any],
                  let id = object["id"] as? String, let name = object["thread_name"] as? String else { continue }
            names[id] = name.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        codexNames = names
    }

    static func codexID(fileName: String) -> String {
        String(fileName.dropLast(".jsonl".count).suffix(36))
    }

    static func dayPath(_ date: Date, calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d/%02d/%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    /// 读一个对话文件里新追加的部分，更新它的状态。返回 false = 文件刚建、头一行还没写完，下次再读。
    static func readRollout(_ url: URL, stamp: FileStamp, into state: inout Rollout) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        var skipPartialLine = false

        if state.stamp == nil || stamp.size < state.offset {
            state = Rollout()
            let head = String(decoding: read(handle, from: 0, count: min(stamp.size, 16_384)), as: UTF8.self)
            if !head.contains("\"source\":"), stamp.size < 16_384 { return false }
            state.hidden = head.contains("\"source\":{\"subagent\"")
                || head.contains("\"thread_source\":\"guardian_review\"")
                || head.contains("\"thread_source\":\"subagent\"")
            state.desktop = head.contains("\"originator\":\"Codex Desktop\"")
            state.cwd = value(after: "\"cwd\":\"", in: head)
            if stamp.size > tailWindow {
                state.offset = stamp.size - tailWindow
                skipPartialLine = true
            }
        } else if stamp.size - state.offset > maxCatchUp {
            state.offset = stamp.size - tailWindow
            skipPartialLine = true
        }
        state.stamp = stamp
        if state.hidden {
            state.offset = stamp.size
            return true
        }
        guard stamp.size > state.offset else { return true }

        let data = read(handle, from: state.offset, count: stamp.size - state.offset)
        var index = data.startIndex
        if skipPartialLine {
            guard let newline = data[index...].firstIndex(of: 0x0A) else { return true }
            index = data.index(after: newline)
        }
        // 只处理完整的行；最后半行留到下次。
        while index < data.endIndex, let newline = data[index...].firstIndex(of: 0x0A) {
            applyCodexLine(data[index..<newline], to: &state)
            index = data.index(after: newline)
        }
        state.offset += UInt64(index - data.startIndex)
        return true
    }

    /// 只看每行开头的事件类型，不读对话内容。
    static func applyCodexLine(_ line: Data, to state: inout Rollout) {
        let prefix = String(decoding: line.prefix(420), as: UTF8.self)
        if let event = value(after: "\"type\":\"event_msg\",\"payload\":{\"type\":\"", in: prefix) {
            let time = value(after: "{\"timestamp\":\"", in: prefix).flatMap(isoDate)
            switch event {
            case "task_started":
                state.phase = .running
                state.since = time
                state.steps = 0
                state.outcome = .unknown
                state.sawLifecycle = true
            case "task_complete":
                state.phase = .idle
                state.since = time
                state.outcome = .completed
                state.sawLifecycle = true
            case "turn_aborted":
                state.phase = .idle
                state.since = time
                // reason 是 interrupted = 你自己点了停止。
                state.outcome = value(after: "\"reason\":\"", in: prefix) == "interrupted" ? .userStopped : .interrupted
                state.sawLifecycle = true
            default:
                break
            }
        } else if let item = value(after: "\"type\":\"response_item\",\"payload\":{\"type\":\"", in: prefix) {
            if item == "function_call" || item == "custom_tool_call" || item == "local_shell_call" { state.steps += 1 }
        }
    }

    // MARK: Antigravity
    // Antigravity 把所有对话的概况放在 ~/.gemini/antigravity/conversation_summaries.db（SQLite）里，
    // 每个对话一行：标题、步数、最后修改时间、运行状态（IDLE / RUNNING / BUSY…）。

    static let antigravityApp = "com.google.antigravity"
    static let antigravityWindow: TimeInterval = 24 * 3600
    /// 状态字段没反映出「进行中」时的后备办法：步数还在涨，就当它在跑；这么久不涨，才算结束。
    static let antigravityQuiet: TimeInterval = 45
    /// 步数上涨要算数，这个对话还得是「刚刚」被改动过的。
    static let antigravityFresh: TimeInterval = 120

    struct AGRow: Equatable {
        var id: String
        var title: String
        var steps: Int
        var modified: Date?
        var lastInput: Date?
        var status: String
        var notFullyIdle: Bool
        var killed: Bool
        var nested: Bool
        var fromCLI: Bool
    }

    private var agCache: [String: (signature: String, rows: [AGRow])] = [:]
    private var agSteps: [String: Int] = [:]
    private var agActiveUntil: [String: Date] = [:]
    /// 见过一次真正的「进行中」状态后，就只信状态字段，不再用步数猜。
    private var agStatusIsLive = false

    private func scanAntigravity(now: Date) -> [AISessionSnapshot] {
        // 同一个对话可能在新旧两个数据库里各有一份：只留最近改动过的那份。
        var best: [String: (snapshot: AISessionSnapshot, modified: Date)] = [:]
        for folder in ["antigravity", "antigravity-cli"] {
            let db = home.appendingPathComponent(".gemini/\(folder)/conversation_summaries.db")
            guard let stamp = FileStamp(db) else { continue }
            let wal = FileStamp(path: db.path + "-wal")
            let signature = "\(stamp.size)/\(stamp.modified.timeIntervalSince1970)/\(wal?.size ?? 0)/\(wal?.modified.timeIntervalSince1970 ?? 0)"
            if agCache[db.path]?.signature != signature {
                // 读失败（正好赶上它在写）就不记签名，下一次再试。
                if let rows = Self.readSummaries(db, scratch: scratch) {
                    agCache[db.path] = (signature, rows)
                }
            }
            for row in agCache[db.path]?.rows ?? [] where !row.nested {
                let key = "antigravity:" + row.id
                // 步数的记录按「哪个数据库里的哪个对话」分开存，两个数据库互不干扰。
                let stateKey = folder + "/" + row.id
                let quiet = row.modified.map { now.timeIntervalSince($0) }
                var live = row.notFullyIdle || ["CASCADE_RUN_STATUS_RUNNING", "CASCADE_RUN_STATUS_BUSY",
                                                "CASCADE_RUN_STATUS_CANCELING"].contains(row.status)
                // 状态写着在跑、却几个小时没动过：多半是上次没正常收尾，不当它在跑。
                var stalled = false
                if live, let quiet, quiet > Self.stallAfter {
                    live = false
                    stalled = true
                }
                if live { agStatusIsLive = true }
                if let previous = agSteps[stateKey], row.steps > previous, !agStatusIsLive,
                   let quiet, quiet < Self.antigravityFresh {
                    agActiveUntil[stateKey] = now.addingTimeInterval(Self.antigravityQuiet)
                }
                agSteps[stateKey] = row.steps
                let guessed = !agStatusIsLive && (agActiveUntil[stateKey].map { $0 > now } ?? false)
                let phase: AIPhase = live || guessed ? .running : .idle
                guard let modified = row.modified else { continue }
                if phase == .idle, now.timeIntervalSince(modified) > Self.antigravityWindow { continue }
                let snapshot = AISessionSnapshot(
                    id: key, tool: .antigravity, title: row.title.isEmpty ? "Antigravity 对话" : row.title, phase: phase,
                    since: phase == .running ? (row.lastInput ?? modified) : modified,
                    detail: phase == .running && row.steps > 0 ? "第 \(row.steps) 步" : nil,
                    outcome: stalled ? .stalled : (row.killed ? .userStopped : .completed),
                    appBundleID: row.fromCLI ? nil : Self.antigravityApp)
                if let existing = best[key], existing.modified >= modified { continue }
                best[key] = (snapshot, modified)
            }
        }
        return best.values.map { $0.snapshot }
    }

    /// 「用量」用：两个数据库里所有对话（包括子对话）各取最近改动过的那份；没有 Antigravity 时是 nil。
    func antigravityRows() -> [AGRow]? {
        guard !agCache.isEmpty else { return nil }
        var best: [String: AGRow] = [:]
        for entry in agCache.values {
            for row in entry.rows {
                if let existing = best[row.id], (existing.modified ?? .distantPast) >= (row.modified ?? .distantPast) { continue }
                best[row.id] = row
            }
        }
        return Array(best.values)
    }

    /// 为了不在 Antigravity 的文件夹里留下任何东西（直接打开数据库会生成附带文件），
    /// 先把数据库拷到自己的临时文件夹，再读这份拷贝。
    static func readSummaries(_ db: URL, scratch: URL) -> [AGRow]? {
        let fm = FileManager.default
        try? fm.createDirectory(at: scratch, withIntermediateDirectories: true)
        let copy = scratch.appendingPathComponent("ag-\(UUID().uuidString).db").path
        defer { for suffix in ["", "-wal", "-shm"] { try? fm.removeItem(atPath: copy + suffix) } }
        // 先拷日志再拷主文件：这个顺序下，即使中途它整理了一次数据库，拷贝也是自洽的。
        if fm.fileExists(atPath: db.path + "-wal") { try? fm.copyItem(atPath: db.path + "-wal", toPath: copy + "-wal") }
        guard (try? fm.copyItem(atPath: db.path, toPath: copy)) != nil else { return nil }

        var opened: OpaquePointer?
        guard sqlite3_open_v2(copy, &opened, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK, let handle = opened else {
            if let opened { sqlite3_close(opened) }
            return nil
        }
        defer { sqlite3_close(handle) }

        var columns = Set<String>()
        guard query(handle, "PRAGMA table_info(conversation_summaries)", { columns.insert(text($0, 1)) }),
              columns.contains("conversation_id") else { return nil }
        let wanted = ["conversation_id", "title", "preview", "step_count", "last_modified_time", "status",
                      "not_fully_idle", "killed", "nesting_depth", "parent_conversation_id",
                      "last_user_input_time", "source"]
        let select = wanted.map { columns.contains($0) ? $0 : "NULL" }.joined(separator: ", ")
        var rows: [AGRow] = []
        let ok = query(handle, "SELECT \(select) FROM conversation_summaries") { s in
            var title = text(s, 1).trimmingCharacters(in: .whitespacesAndNewlines)
            if title.isEmpty { title = String(text(s, 2).trimmingCharacters(in: .whitespacesAndNewlines).prefix(40)) }
            rows.append(AGRow(id: text(s, 0), title: title, steps: Int(sqlite3_column_int64(s, 3)),
                              modified: sqlDate(text(s, 4)), lastInput: sqlDate(text(s, 10)),
                              status: text(s, 5), notFullyIdle: sqlite3_column_int64(s, 6) != 0,
                              killed: sqlite3_column_int64(s, 7) != 0,
                              nested: sqlite3_column_int64(s, 8) > 0 || !text(s, 9).isEmpty,
                              fromCLI: text(s, 11).hasSuffix("_CLI")))
        }
        return ok ? rows.filter { !$0.id.isEmpty } : nil
    }

    private static func query(_ db: OpaquePointer, _ sql: String, _ body: (OpaquePointer) -> Void) -> Bool {
        var prepared: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &prepared, nil) == SQLITE_OK, let statement = prepared else { return false }
        defer { sqlite3_finalize(statement) }
        while true {
            let code = sqlite3_step(statement)
            if code == SQLITE_ROW { body(statement) } else { return code == SQLITE_DONE }
        }
    }

    private static func text(_ statement: OpaquePointer, _ column: Int32) -> String {
        sqlite3_column_text(statement, column).map { String(cString: $0) } ?? ""
    }

    /// 「2026-12-03 02:32:18.586287+00:00」这种时间（小数位数不固定，时区可有可无）。
    static func sqlDate(_ text: String) -> Date? {
        let characters = Array(text.trimmingCharacters(in: .whitespaces))
        guard characters.count >= 19 else { return nil }
        let numbers = String(characters[0..<19]).split(whereSeparator: { "-T: ".contains($0) }).compactMap { Int($0) }
        guard numbers.count == 6 else { return nil }
        var index = 19
        if index < characters.count, characters[index] == "." {
            index += 1
            while index < characters.count, characters[index].isNumber { index += 1 }
        }
        while index < characters.count, characters[index] == " " { index += 1 }
        var offset = 0
        if index < characters.count, characters[index] == "+" || characters[index] == "-" {
            let sign = characters[index] == "-" ? -1 : 1
            let digits = characters[(index + 1)...].prefix { $0.isNumber || $0 == ":" }.filter { $0.isNumber }
            if digits.count >= 4, let hours = Int(String(digits[0..<2])), let minutes = Int(String(digits[2..<4])) {
                offset = sign * (hours * 3600 + minutes * 60)
            }
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
        let components = DateComponents(year: numbers[0], month: numbers[1], day: numbers[2],
                                        hour: numbers[3], minute: numbers[4], second: numbers[5])
        guard numbers[0] >= 2000 else { return nil }   // 「0001-01-01」是「没有」的意思
        return calendar.date(from: components)?.addingTimeInterval(-TimeInterval(offset))
    }

    // MARK: 小工具

    static func read(_ handle: FileHandle, from offset: UInt64, count: UInt64) -> Data {
        guard count > 0, (try? handle.seek(toOffset: offset)) != nil else { return Data() }
        return (try? handle.read(upToCount: Int(count))) ?? Data()
    }

    static func readTail(_ url: URL, size: UInt64, maxBytes: UInt64) -> Data {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return Data() }
        defer { try? handle.close() }
        let count = min(size, maxBytes)
        return read(handle, from: size - count, count: count)
    }

    /// 取出 marker 后面直到下一个引号之前的内容。
    static func value(after marker: String, in text: String) -> String? {
        guard let range = text.range(of: marker) else { return nil }
        let rest = text[range.upperBound...]
        guard let end = rest.firstIndex(of: "\"") else { return nil }
        return String(rest[..<end])
    }

    private static let isoWithFraction: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
    private static let isoPlain = ISO8601DateFormatter()

    static func isoDate(_ text: String) -> Date? {
        isoWithFraction.date(from: text) ?? isoPlain.date(from: text)
    }
}

// MARK: - 给界面用的监控器

/// 每两秒在后台看一眼三个工具的对话状态；有对话结束（或卡住等你）时在浮窗里提醒。
final class AIMonitor: ObservableObject {
    @Published private(set) var rows: [AIRow] = []
    /// 三个工具的额度 / 用量（显示在这一栏顶上）。
    @Published private(set) var usage = AIUsage()
    /// 每来一条新提醒就加一，界面据此闪一下边框。
    @Published private(set) var flash = 0
    @Published var enabled: Bool {
        didSet {
            guard enabled != oldValue else { return }
            onEnabledChange?(enabled)
            if enabled { start() } else { stop() }
        }
    }
    @Published var soundEnabled: Bool {
        didSet { if soundEnabled != oldValue { onSoundChange?(soundEnabled) } }
    }
    var onEnabledChange: ((Bool) -> Void)?
    var onSoundChange: ((Bool) -> Void)?
    /// 行或提醒数量变了（菜单栏图标据此更新）。
    var onRowsChange: (() -> Void)?

    /// 这台电脑上有没有可看的记录；没有就整栏不出现。
    let isAvailable: Bool
    private let scanner: AIScanner?
    private let usageReader: AIUsageReader?
    private var tracker = AITracker()
    private let queue = DispatchQueue(label: "local.floattodo.ai", qos: .utility)
    private var timer: DispatchSourceTimer?
    /// 测试 / 截图时不出声。
    private let silent: Bool
    private var activationObserver: NSObjectProtocol?

    /// usageState：记 Antigravity 每天步数起点的小文件（放在浮窗的数据文件夹里）；nil = 不记。
    init(home: URL = FileManager.default.homeDirectoryForCurrentUser, enabled: Bool, soundEnabled: Bool = true, silent: Bool = false,
         usageState: URL? = nil) {
        self.isAvailable = AIScanner.isAvailable(home: home)
        self.scanner = AIScanner(home: home)
        self.usageReader = AIUsageReader(home: home, stateURL: usageState)
        self.enabled = enabled
        self.soundEnabled = soundEnabled
        self.silent = silent
        if enabled { start() }
        activationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  let bundleID = app.bundleIdentifier else { return }
            self?.applicationActivated(bundleID)
        }
    }

    /// 调试截图用：直接给定要显示的行，不扫描磁盘。
    init(demo rows: [AIRow], usage: AIUsage = AIUsage()) {
        self.isAvailable = true
        self.scanner = nil
        self.usageReader = nil
        self.usage = usage
        self.enabled = true
        self.soundEnabled = false
        self.silent = true
        self.rows = rows
    }

    deinit {
        timer?.cancel()
        if let activationObserver { NSWorkspace.shared.notificationCenter.removeObserver(activationObserver) }
    }

    var isVisible: Bool { enabled && isAvailable }
    var alertCount: Int { rows.lazy.filter { $0.alert != nil }.count }
    var runningCount: Int { rows.lazy.filter { $0.alert == nil && $0.phase != .idle }.count }
    var latestAlert: AIRow? { rows.first { $0.alert != nil } }

    func start() {
        guard timer == nil, isAvailable, let scanner else { return }
        let source = DispatchSource.makeTimerSource(queue: queue)
        source.schedule(deadline: .now(), repeating: .seconds(2), leeway: .milliseconds(400))
        let reader = usageReader
        source.setEventHandler { [weak self] in
            let now = Date()
            let snapshots = scanner.scan(now: now)
            let usage = reader?.read(now: now, antigravity: scanner.antigravityRows())
            DispatchQueue.main.async {
                self?.apply(snapshots, now: now)
                if let usage { self?.applyUsage(usage) }
            }
        }
        source.resume()
        timer = source
    }

    func stop() {
        timer?.cancel()
        timer = nil
        tracker = AITracker()
        if !rows.isEmpty {
            rows = []
            onRowsChange?()
        }
    }

    private func apply(_ snapshots: [AISessionSnapshot], now: Date) {
        guard enabled, timer != nil else { return }
        let fresh = tracker.update(snapshots, now: now)
        publish(now: now)
        guard !fresh.isEmpty else { return }
        flash += 1
        guard soundEnabled, !silent else { return }
        // 你正开着那个应用、而且这一轮很短：多半正看着它，就不响了。
        let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        let worthSound = fresh.contains { alert in
            alert.appBundleID == nil || alert.appBundleID != front || (alert.duration ?? .infinity) >= 30
        }
        if worthSound { NSSound(named: NSSound.Name("Glass"))?.play() }
    }

    private func applyUsage(_ next: AIUsage) {
        guard enabled, timer != nil, next != usage else { return }
        usage = next
    }

    private func publish(now: Date) {
        let next = tracker.rows(now: now)
        guard next != rows else { return }
        rows = next
        onRowsChange?()
    }

    func acknowledge(_ id: String) {
        guard scanner != nil else {
            rows = rows.map { row in
                var row = row
                if row.id == id { row.alert = nil }
                return row
            }
            return
        }
        if tracker.acknowledge(id) { publish(now: Date()) }
    }

    func acknowledgeAll() {
        if tracker.acknowledgeAll() { publish(now: Date()) }
    }

    /// 点某一行：标为已看，并把对应的应用叫到前台。
    func open(_ row: AIRow) {
        acknowledge(row.id)
        guard let bundleID = row.appBundleID,
              let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
    }

    /// 你切到了某个 AI 应用：它的提醒就算看过了。
    private func applicationActivated(_ bundleID: String) {
        if tracker.acknowledgeAll(app: bundleID) { publish(now: Date()) }
    }

    // MARK: 调试

    /// `--ai-dump`：扫描一次并打印结果（标题只打前几个字）。
    static func dump(home: URL) {
        let scanner = AIScanner(home: home)
        var tracker = AITracker()
        var now = Date()
        // 连扫三次：和常驻运行时一样，后面的扫描带着前面的记忆。
        for round in 0..<3 {
            if round > 0 { usleep(700_000) }
            now = Date()
            _ = tracker.update(scanner.scan(now: now), now: now)
        }
        let known = tracker.known.values.sorted { $0.id < $1.id }
        print("sessions: \(known.count)")
        for s in known {
            let age = s.since.map { "\(Int(now.timeIntervalSince($0)))s" } ?? "-"
            print("  \(s.tool.rawValue)  \(s.phase)  since \(age)  \(s.detail ?? "")  app=\(s.appBundleID ?? "-")  [\(s.title.prefix(4))… \(s.title.count) 字]")
        }
        print("rows shown: \(tracker.rows(now: now).count)")
        // 用量：只打数字和时间
        let reader = AIUsageReader(home: home, stateURL: nil)
        let usage = reader.read(now: now, antigravity: scanner.antigravityRows())
        print("usage: claude present=\(usage.claudePresent) limit=\(usage.claudeLimit.map { "\($0.status) \($0.kind) resets \(AIUsageText.moment($0.resetsAt)) recorded \(AIUsageText.moment($0.recorded))" } ?? "-") → \(AIUsageText.claude(usage.claudeLimit, now: now).text)")
        if let plan = usage.claudePlan {
            for window in plan.windows {
                print("  claude plan \(AIUsageText.label(window)) \(window.current(now: now).usedPercent)% \(AIUsageText.resetLine(window, now: now))  (recorded \(AIUsageText.moment(plan.recorded)))")
            }
        } else {
            print("  claude plan: -")
        }
        if let plan = usage.antigravityPlan {
            for window in plan.windows {
                print("  antigravity quota \(AIUsageText.label(window)) used \(String(format: "%.1f", window.current(now: now).usedPercent))% \(AIUsageText.resetLine(window, now: now))  (fetched \(AIUsageText.moment(plan.recorded)))")
            }
        } else {
            print("  antigravity quota: -")
        }
        if let codex = usage.codex {
            for window in [codex.primary, codex.secondary].compactMap({ $0 }) {
                let shown = window.current(now: now)
                print("  codex \(AIUsageText.windowName(window.minutes)) \(shown.usedPercent)% \(AIUsageText.reset(window, now: now))  (recorded \(AIUsageText.moment(codex.recorded)))")
            }
        } else {
            print("  codex: -")
        }
        print("  antigravity: \(usage.antigravity.map { AIUsageText.antigravity($0) } ?? "-")")
    }
}
