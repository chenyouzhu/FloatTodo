import Foundation
import SQLite3

/// AI 对话监控的自检：用临时文件夹里的模拟记录，不读真实对话。
enum AISelfTest {
    static func run(root: URL, check: (Bool, String) -> Void) {
        tracker(check)
        claude(root: root.appendingPathComponent("ai-claude", isDirectory: true), check)
        codex(root: root.appendingPathComponent("ai-codex", isDirectory: true), check)
        antigravity(root: root, check)
        usage(root: root.appendingPathComponent("ai-usage", isDirectory: true), check)
    }

    // MARK: 提醒逻辑

    private static func tracker(_ check: (Bool, String) -> Void) {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        func snap(_ id: String, _ phase: AIPhase, _ since: TimeInterval? = nil, outcome: AIOutcome = .completed,
                  tool: AITool = .claude, app: String? = "app.a") -> AISessionSnapshot {
            AISessionSnapshot(id: id, tool: tool, title: "T-" + id, phase: phase,
                              since: since.map { t0.addingTimeInterval($0) }, detail: nil, outcome: outcome, appBundleID: app)
        }
        func at(_ seconds: TimeInterval) -> Date { t0.addingTimeInterval(seconds) }

        var t = AITracker()
        var fresh = t.update([snap("a", .running, -100), snap("b", .idle, -50)], now: t0)
        check(fresh.isEmpty && t.rows(now: t0).map { $0.id } == ["a", "b"], "AI：刚启动时只记录现状，不提醒")

        fresh = t.update([snap("a", .idle, 2), snap("b", .idle, -50)], now: at(2))
        check(fresh.map { $0.sessionID } == ["a"] && fresh.first?.kind == .finished, "AI：进行中 → 结束，产生一条「已结束」提醒")
        let rows = t.rows(now: at(2))
        check(rows.first?.id == "a" && rows.first?.alert == .finished && rows.last?.alert == nil, "AI：没看过的提醒排在最前面")

        check(t.acknowledge("a") && t.rows(now: at(3)).allSatisfy { $0.alert == nil }, "AI：点过以后不再高亮")
        check(t.rows(now: at(3)).contains { $0.id == "a" }, "AI：看过的对话还会在列表里留一会儿")
        check(!t.rows(now: at(3 + AITracker.recentWindow + 60)).contains { $0.id == "a" }, "AI：结束半小时后从列表里退出")

        // 很短的一轮不提醒
        _ = t.update([snap("a", .running, 10)], now: at(10))
        fresh = t.update([snap("a", .idle, 13)], now: at(13))
        check(fresh.isEmpty, "AI：几秒钟就结束的一轮不提醒")

        // 卡住等你 → 继续 → 结束
        _ = t.update([snap("a", .running, 20)], now: at(20))
        fresh = t.update([snap("a", .needsInput, 22)], now: at(22))
        check(fresh.first?.kind == .needsInput, "AI：卡住等你确认时提醒")
        fresh = t.update([snap("a", .running, 24)], now: at(24))
        check(fresh.isEmpty && t.alerts.isEmpty, "AI：你处理完、它继续干活后，提醒自动消失")
        fresh = t.update([snap("a", .idle, 60)], now: at(60))
        check(fresh.first?.kind == .finished && (fresh.first?.duration ?? 0) >= 39, "AI：整轮结束后提醒，并记下这一轮跑了多久")

        // 自己点停止 / 出错中断 / 长时间没动静
        _ = t.update([snap("a", .running, 100), snap("c", .running, 100), snap("d", .running, 100)], now: at(100))
        fresh = t.update([snap("a", .idle, 200, outcome: .userStopped), snap("c", .idle, 200, outcome: .interrupted),
                          snap("d", .idle, 200, outcome: .stalled)], now: at(200))
        check(fresh.map { $0.sessionID } == ["c"] && fresh.first?.kind == .interrupted,
              "AI：自己点停止的不提醒，出错中断的提醒")

        // 进行中的对话直接消失（应用被关掉）
        _ = t.update([snap("e", .running, 300)], now: at(300))
        fresh = t.update([], now: at(320))
        check(fresh.isEmpty, "AI：对话所在的应用被关掉时不误报「已结束」")

        // 切到某个应用后，只清掉这个应用的提醒
        var u = AITracker()
        _ = u.update([snap("x", .running, 0, app: "app.a"), snap("y", .running, 0, tool: .codex, app: "app.b")], now: t0)
        _ = u.update([snap("x", .idle, 30, app: "app.a"), snap("y", .idle, 30, tool: .codex, app: "app.b")], now: at(30))
        check(u.alerts.count == 2 && u.acknowledgeAll(app: "app.a") && Array(u.alerts.keys) == ["y"],
              "AI：切到某个应用后，只把它自己的提醒标为已看")
        check(u.rows(now: at(31)).count <= AITracker.maxRows, "AI：列表行数有上限")

        check(AIScanner.sqlDate("2026-12-03 02:32:18.586287+00:00") == AIScanner.isoDate("2026-12-03T02:32:18Z")
              && AIScanner.sqlDate("2026-12-02 16:44:21.04791+00:00") == AIScanner.isoDate("2026-12-02T16:44:21Z")
              && AIScanner.sqlDate("2026-12-02 20:00:00-06:00") == AIScanner.isoDate("2026-12-03T02:00:00Z")
              && AIScanner.sqlDate("乱写") == nil && AIScanner.sqlDate("0001-01-01 00:00:00+00:00") == nil,
              "AI：Antigravity 的时间格式能读对，占位时间当作没有")
    }

    // MARK: Claude

    private static func claude(root: URL, _ check: (Bool, String) -> Void) {
        let fm = FileManager.default
        let sessions = root.appendingPathComponent(".claude/sessions", isDirectory: true)
        let project = root.appendingPathComponent(".claude/projects/-tmp-demo", isDirectory: true)
        try? fm.createDirectory(at: sessions, withIntermediateDirectories: true)
        try? fm.createDirectory(at: project, withIntermediateDirectories: true)
        let now = Date()
        let ms = Int(now.timeIntervalSince1970 * 1000)
        func write(_ name: String, _ fields: [String: Any]) {
            let data = try? JSONSerialization.data(withJSONObject: fields)
            try? data?.write(to: sessions.appendingPathComponent(name))
        }
        let me = Int(getpid())
        write("\(me).json", ["pid": me, "sessionId": "s-live", "cwd": "/tmp/demo", "name": "模拟对话", "status": "busy",
                             "statusUpdatedAt": ms - 90_000, "entrypoint": "claude-desktop"])
        write("99999999.json", ["pid": 99_999_999, "sessionId": "s-dead", "name": "进程已经没了", "status": "busy",
                                "statusUpdatedAt": ms])
        write("spare.json", ["pid": me, "sessionId": "s-spare", "name": "备用", "status": "idle", "spare": true,
                             "statusUpdatedAt": ms])
        try? "不是 JSON".write(to: sessions.appendingPathComponent("broken.json"), atomically: true, encoding: .utf8)
        let transcript = [
            #"{"type":"user","message":{"role":"user","content":"hi"}}"#,
            #"{"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"x"},{"type":"tool_use","name":"Bash","input":{}}]}}"#,
            #"{"type":"last-prompt","lastPrompt":"x"}"#,
        ].joined(separator: "\n") + "\n"
        try? transcript.write(to: project.appendingPathComponent("s-live.jsonl"), atomically: true, encoding: .utf8)

        let scanner = AIScanner(home: root, scratch: root.appendingPathComponent("scratch"))
        var found = scanner.scan(now: now)
        check(found.map { $0.id } == ["claude:s-live"], "AI·Claude：只列出进程还在的对话，跳过备用进程和坏文件：\(found.map { $0.id })")
        check(found.first?.phase == .running && found.first?.title == "模拟对话"
              && found.first?.appBundleID == AIScanner.claudeApp, "AI·Claude：读到标题、进行中状态和所属应用")
        check(found.first?.detail == "运行命令", "AI·Claude：进展提示取自最后一步用的工具：\(found.first?.detail ?? "-")")
        check(abs((found.first?.since ?? .distantPast).timeIntervalSince(now) + 90) < 1, "AI·Claude：读到这一轮是什么时候开始的")

        write("\(me).json", ["pid": me, "sessionId": "s-live", "name": "模拟对话", "status": "busy", "waitingFor": "dialog open",
                             "statusUpdatedAt": ms, "entrypoint": "cli"])
        found = scanner.scan(now: now)
        check(found.first?.phase == .needsInput && found.first?.appBundleID == nil, "AI·Claude：干到一半弹出确认框时显示「等你处理」")

        write("\(me).json", ["pid": me, "sessionId": "s-live", "name": "模拟对话", "status": "idle", "statusUpdatedAt": ms])
        found = scanner.scan(now: now)
        check(found.first?.phase == .idle && found.first?.detail == nil, "AI·Claude：状态变成空闲后识别为已结束")
    }

    // MARK: Codex

    private static func codex(root: URL, _ check: (Bool, String) -> Void) {
        let fm = FileManager.default
        let now = Date()
        let day = root.appendingPathComponent(".codex/sessions/" + AIScanner.dayPath(now), isDirectory: true)
        try? fm.createDirectory(at: day, withIntermediateDirectories: true)
        let main = "01a23854-8dbc-7e43-9a58-ae647468bdb3"
        let sub = "01a23858-a90d-7162-9b68-36da470085d7"
        let late = "01a23860-0000-7000-8000-000000000001"
        func file(_ id: String) -> URL { day.appendingPathComponent("rollout-2026-12-02T13-56-35-\(id).jsonl") }
        func append(_ url: URL, _ text: String) {
            if let handle = try? FileHandle(forWritingTo: url) {
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: Data(text.utf8))
                try? handle.close()
            } else {
                try? Data(text.utf8).write(to: url)
            }
        }
        func line(_ ordinal: Int, _ type: String, _ payload: String, time: String = "2026-12-02T20:16:22.027Z") -> String {
            #"{"timestamp":"\#(time)","ordinal":\#(ordinal),"type":"\#(type)","payload":\#(payload)}"# + "\n"
        }
        func meta(_ id: String, source: String, thread: String) -> String {
            line(0, "session_meta", #"{"id":"\#(id)","timestamp":"2026-12-02T19:56:35.134Z","cwd":"/Users/x/Documents/Codex/demo-folder","originator":"Codex Desktop","cli_version":"0.1","source":\#(source),"thread_source":"\#(thread)","base_instructions":{"text":"…"}}"#)
        }
        append(file(main), meta(main, source: #""vscode""#, thread: "user")
               + line(1, "event_msg", #"{"type":"task_complete","turn_id":"t0","last_agent_message":"x"}"#, time: "2026-12-02T20:00:00.000Z")
               + line(2, "event_msg", #"{"type":"task_started","turn_id":"t1"}"#)
               + line(3, "response_item", #"{"type":"reasoning","id":"r"}"#)
               + line(4, "response_item", #"{"type":"function_call","status":"completed","name":"js","arguments":"{}"}"#)
               + line(5, "response_item", #"{"type":"function_call_output","id":"o","output":"\"type\":\"event_msg\",\"payload\":{\"type\":\"task_complete\""}"#)
               + line(6, "response_item", #"{"type":"custom_tool_call","status":"completed","name":"apply_patch"}"#))
        append(file(sub), meta(sub, source: #"{"subagent":{"other":"guardian"}}"#, thread: "guardian_review")
               + line(1, "event_msg", #"{"type":"task_started","turn_id":"t1"}"#))
        let index = root.appendingPathComponent(".codex/session_index.jsonl")
        append(index, #"{"id":"\#(main)","thread_name":"旧名字","updated_at":"2026-12-02T19:56:37Z"}"# + "\n"
               + #"{"id":"\#(main)","thread_name":"模拟的 Codex 对话","updated_at":"2026-12-02T19:57:00Z"}"# + "\n")

        let scanner = AIScanner(home: root, scratch: root.appendingPathComponent("scratch"))
        var found = scanner.scan(now: now)
        check(found.map { $0.id } == ["codex:" + main], "AI·Codex：只列出你自己的对话，不列自动审查的子任务：\(found.map { $0.id })")
        check(found.first?.phase == .running && found.first?.title == "模拟的 Codex 对话" && found.first?.detail == "第 2 步",
              "AI·Codex：一轮开始后显示进行中、标题和步数：\(found.first?.detail ?? "-")")
        check(found.first?.since == AIScanner.isoDate("2026-12-02T20:16:22.027Z") && found.first?.appBundleID == AIScanner.codexApp,
              "AI·Codex：读到这一轮的开始时间和所属应用")

        // 结束标记只写了半行：还不算结束；换行写完才算。
        append(file(main), #"{"timestamp":"2026-12-02T20:18:40.395Z","ordinal":7,"type":"event_msg","payload":{"type":"task_complete","turn_id":"t1"}}"#)
        found = scanner.scan(now: now)
        check(found.first?.phase == .running, "AI·Codex：结束标记只写了半行时先不下结论")
        append(file(main), "\n")
        found = scanner.scan(now: now)
        check(found.first?.phase == .idle && found.first?.outcome == .completed
              && found.first?.since == AIScanner.isoDate("2026-12-02T20:18:40.395Z"), "AI·Codex：写入结束标记后识别为已结束")

        append(file(main), line(8, "event_msg", #"{"type":"task_started","turn_id":"t2"}"#)
               + line(9, "event_msg", #"{"type":"turn_aborted","root_turn_id":"t2","turn_id":"t2","reason":"interrupted"}"#))
        found = scanner.scan(now: now)
        check(found.first?.phase == .idle && found.first?.outcome == .userStopped, "AI·Codex：你点了停止的一轮记为「自己停的」")

        // 启动之后才新建的对话（没有名字时用文件夹名）
        append(file(late), meta(late, source: #""vscode""#, thread: "user") + line(1, "event_msg", #"{"type":"task_started","turn_id":"t1"}"#))
        found = scanner.scan(now: now).sorted { $0.id < $1.id }
        check(found.count == 2 && found.last?.phase == .running && found.last?.title == "demo-folder",
              "AI·Codex：运行期间新建的对话也能发现：\(found.map { $0.title })")
        check(scanner.scan(now: now.addingTimeInterval(AIScanner.stallAfter + 60)).allSatisfy { $0.phase == .idle },
              "AI·Codex：进行中却几小时没动静的对话不再算进行中")
    }

    // MARK: Antigravity

    private static func antigravity(root: URL, _ check: (Bool, String) -> Void) {
        let fm = FileManager.default
        let now = Date()
        func stamp(_ offset: TimeInterval) -> String {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
            return formatter.string(from: now.addingTimeInterval(offset)) + ".586287+00:00"
        }
        func exec(_ db: URL, _ sql: String) -> Bool {
            var handle: OpaquePointer?
            guard sqlite3_open(db.path, &handle) == SQLITE_OK else { return false }
            defer { sqlite3_close(handle) }
            return sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK
        }
        func makeHome(_ name: String, folder folderName: String = "antigravity") -> (home: URL, db: URL) {
            let home = root.appendingPathComponent(name, isDirectory: true)
            let folder = home.appendingPathComponent(".gemini/" + folderName, isDirectory: true)
            try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
            let db = folder.appendingPathComponent("conversation_summaries.db")
            _ = exec(db, """
                CREATE TABLE conversation_summaries (conversation_id TEXT, title TEXT, preview TEXT, step_count INTEGER,
                  last_modified_time datetime, status TEXT, source TEXT, parent_conversation_id TEXT, nesting_depth INTEGER,
                  not_fully_idle numeric, killed numeric, last_user_input_time datetime);
                INSERT INTO conversation_summaries VALUES
                  ('c-run', '在跑的对话', '', 12, '\(stamp(-5))', 'CASCADE_RUN_STATUS_RUNNING', '', '', 0, 0, 0, '\(stamp(-300))'),
                  ('c-done', '', '用预览当标题', 40, '\(stamp(-600))', 'CASCADE_RUN_STATUS_IDLE', 'CORTEX_TRAJECTORY_SOURCE_CLI', '', 0, 0, 0, '\(stamp(-900))'),
                  ('c-sub', '子对话', '', 3, '\(stamp(-5))', 'CASCADE_RUN_STATUS_RUNNING', '', 'c-run', 1, 0, 0, '\(stamp(-5))'),
                  ('c-old', '两天前的', '', 9, '\(stamp(-2 * 86400))', 'CASCADE_RUN_STATUS_IDLE', '', '', 0, 0, 0, '\(stamp(-2 * 86400))');
                """)
            return (home, db)
        }
        func sideFiles(_ db: URL) -> [String] {
            ((try? fm.contentsOfDirectory(atPath: db.deletingLastPathComponent().path)) ?? []).filter { $0 != db.lastPathComponent }
        }

        // 状态字段直接可用的情况
        let a = makeHome("ai-ag")
        let scanner = AIScanner(home: a.home, scratch: root.appendingPathComponent("scratch"))
        var found = scanner.scan(now: now).sorted { $0.id < $1.id }
        check(found.map { $0.id } == ["antigravity:c-done", "antigravity:c-run"],
              "AI·Antigravity：列出最近的顶层对话，不列子对话和很久以前的：\(found.map { $0.id })")
        check(found.last?.phase == .running && found.last?.detail == "第 12 步" && found.last?.appBundleID == AIScanner.antigravityApp,
              "AI·Antigravity：状态是 RUNNING 时显示进行中和步数")
        check(found.first?.phase == .idle && found.first?.title == "用预览当标题" && found.first?.appBundleID == nil,
              "AI·Antigravity：没有标题时用预览；命令行里的对话不关联应用")
        check(sideFiles(a.db).isEmpty, "AI·Antigravity：读数据库时不在它的文件夹里留下任何文件：\(sideFiles(a.db))")
        check(scanner.antigravityRows()?.count == 4, "AI·用量：Antigravity 的所有对话（包括子对话、以前的）都交给用量去数")
        _ = exec(a.db, "UPDATE conversation_summaries SET status = 'CASCADE_RUN_STATUS_IDLE', step_count = 15 WHERE conversation_id = 'c-run'")
        found = scanner.scan(now: now).sorted { $0.id < $1.id }
        check(found.last?.phase == .idle, "AI·Antigravity：状态回到 IDLE 后识别为已结束")

        // 状态字段一直是 IDLE 的情况：退而看步数有没有在涨
        let b = makeHome("ai-ag2")
        _ = exec(b.db, "UPDATE conversation_summaries SET status = 'CASCADE_RUN_STATUS_IDLE'")
        let fallback = AIScanner(home: b.home, scratch: root.appendingPathComponent("scratch"))
        check(fallback.scan(now: now).allSatisfy { $0.phase == .idle }, "AI·Antigravity：步数没变时不乱猜")
        _ = exec(b.db, "UPDATE conversation_summaries SET step_count = 41 WHERE conversation_id = 'c-done'")
        check(fallback.scan(now: now).allSatisfy { $0.phase == .idle }, "AI·Antigravity：很久没动过的对话，步数变了也不当作进行中")
        _ = exec(b.db, "UPDATE conversation_summaries SET step_count = 13 WHERE conversation_id = 'c-run'")
        check(fallback.scan(now: now).first { $0.id == "antigravity:c-run" }?.phase == .running,
              "AI·Antigravity：状态没更新但步数在涨时，也当作进行中")
        check(fallback.scan(now: now.addingTimeInterval(AIScanner.antigravityQuiet + 5)).first { $0.id == "antigravity:c-run" }?.phase == .idle,
              "AI·Antigravity：步数停了一阵后算作结束")

        // 同一个对话在新旧两个数据库里各有一份（步数不同、都早就结束了）：反复扫描也不能把它当成进行中
        let c = makeHome("ai-ag3")
        let old = makeHome("ai-ag3", folder: "antigravity-cli")
        _ = exec(c.db, "UPDATE conversation_summaries SET status = 'CASCADE_RUN_STATUS_IDLE', last_modified_time = '\(stamp(-7200))'")
        _ = exec(old.db, "UPDATE conversation_summaries SET status = '', step_count = 3, last_modified_time = '\(stamp(-9000))', last_user_input_time = '0001-01-01 00:00:00+00:00'")
        let twin = AIScanner(home: c.home, scratch: root.appendingPathComponent("scratch"))
        var twinPhases: [[AIPhase]] = []
        for round in 0..<4 { twinPhases.append(twin.scan(now: now.addingTimeInterval(Double(round) * 2)).map { $0.phase }) }
        check(twinPhases.allSatisfy { $0.allSatisfy { $0 == .idle } },
              "AI·Antigravity：新旧两个数据库里的同一个对话不会被反复误判成进行中：\(twinPhases)")
        check(Set(twin.scan(now: now).map { $0.id }).count == twin.scan(now: now).count, "AI·Antigravity：同一个对话只列一次")

        // 状态一直写着 RUNNING、却几个小时没动过
        let d = makeHome("ai-ag4")
        _ = exec(d.db, "UPDATE conversation_summaries SET last_modified_time = '\(stamp(-5 * 3600))' WHERE conversation_id = 'c-run'")
        let stale = AIScanner(home: d.home, scratch: root.appendingPathComponent("scratch")).scan(now: now).first { $0.id == "antigravity:c-run" }
        check(stale?.phase == .idle && stale?.outcome == .stalled, "AI·Antigravity：状态卡在 RUNNING 却几小时没动过的，不算进行中")
    }

    // MARK: 用量

    private static func usage(root: URL, _ check: (Bool, String) -> Void) {
        let fm = FileManager.default
        try? fm.createDirectory(at: root, withIntermediateDirectories: true)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Chicago") ?? .current
        func local(_ y: Int, _ m: Int, _ d: Int, _ h: Int, _ min: Int) -> Date {
            calendar.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: min)) ?? Date()
        }
        let t0 = local(2026, 12, 8, 10, 0)   // 周二上午

        // 文字
        check(AIUsageText.windowName(300) == "5 小时" && AIUsageText.windowName(10080) == "每周" && AIUsageText.windowName(1440) == "1 天",
              "AI·用量：额度窗口的叫法")
        let whens = [local(2026, 12, 8, 15, 20), local(2026, 12, 9, 8, 0), local(2026, 12, 11, 21, 5), local(2026, 12, 20, 9, 0)]
            .map { AIUsageText.when($0, now: t0, calendar: calendar) }
        check(whens == ["15:20", "明天 08:00", "周五 21:05", "12月20日"], "AI·用量：重置时间写成今天 / 明天 / 周几 / 几月几日：\(whens)")
        let passed = AIUsage.Window(usedPercent: 64, minutes: 300, resetsAt: t0.addingTimeInterval(-60))
        check(passed.current(now: t0).usedPercent == 0 && AIUsageText.reset(passed, now: t0, calendar: calendar) == "已重置",
              "AI·用量：过了重置时间就从零开始")
        let weekly = AIUsage.ClaudeLimit(status: "rejected", kind: "seven_day_overage_included", resetsAt: local(2026, 12, 10, 21, 0), recorded: t0)
        check(AIUsageText.claude(weekly, now: t0, calendar: calendar).text == "每周额度用完了 · 周四 21:00 恢复"
              && AIUsageText.claude(weekly, now: local(2026, 12, 10, 21, 1), calendar: calendar).text == "没碰到上限"
              && AIUsageText.claude(nil, now: t0).warn == false,
              "AI·用量：Claude 撞到每周上限时写几点恢复，过了恢复时间就不再提")
        let warning = AIUsage.ClaudeLimit(status: "allowed_warning", kind: "five_hour", resetsAt: local(2026, 12, 8, 13, 0), recorded: t0)
        check(AIUsageText.claude(warning, now: t0, calendar: calendar).text == "5 小时额度快用完了 · 13:00 重置", "AI·用量：Claude 快到上限时提醒")

        // Codex：最后一条带额度的 token_count
        let home = root.appendingPathComponent("home", isDirectory: true)
        let sessions = home.appendingPathComponent(".codex/sessions/2026/12/08", isDirectory: true)
        let archived = home.appendingPathComponent(".codex/archived_sessions", isDirectory: true)
        try? fm.createDirectory(at: sessions, withIntermediateDirectories: true)
        try? fm.createDirectory(at: archived, withIntermediateDirectories: true)
        let r1 = Int(t0.addingTimeInterval(2 * 3600).timeIntervalSince1970)
        let r2 = Int(t0.addingTimeInterval(3 * 86400).timeIntervalSince1970)
        let rollout = [
            #"{"timestamp":"2026-12-08T15:50:00.000Z","type":"session_meta","payload":{"id":"x","source":"cli"}}"#,
            #"{"timestamp":"2026-12-08T15:55:00.000Z","type":"event_msg","payload":{"type":"token_count","info":null,"rate_limits":{"limit_id":"codex","primary":{"used_percent":3.0,"window_minutes":300,"resets_at":1},"secondary":null}}}"#,
            #"{"timestamp":"2026-12-08T15:58:00.000Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":10}},"rate_limits":{"limit_id":"codex","primary":{"used_percent":8.0,"window_minutes":300,"resets_at":\#(r1)},"secondary":{"used_percent":10.0,"window_minutes":10080,"resets_at":\#(r2)},"credits":{"has_credits":false}}}}"#,
            #"{"timestamp":"2026-12-08T15:59:00.000Z","type":"response_item","payload":{"type":"message","content":"像 \"token_count\" 和 \"rate_limits\":{ 这样的字"}}"#,
            #"{"timestamp":"2026-12-08T16:00:00.000Z","type":"event_msg","payload":{"type":"token_count","info":null,"rate_limits":null}}"#,
        ].joined(separator: "\n") + "\n"
        try? rollout.write(to: sessions.appendingPathComponent("rollout-2026-12-08T09-50-00-aaaa.jsonl"), atomically: true, encoding: .utf8)
        let old = #"{"timestamp":"2026-12-01T10:00:00.000Z","type":"event_msg","payload":{"type":"token_count","rate_limits":{"primary":{"used_percent":90.0,"window_minutes":300,"resets_in_seconds":600}}}}"# + "\n"
        let oldURL = archived.appendingPathComponent("rollout-2026-12-01T04-00-00-bbbb.jsonl")
        try? old.write(to: oldURL, atomically: true, encoding: .utf8)
        try? fm.setAttributes([.modificationDate: t0.addingTimeInterval(-7 * 86400)], ofItemAtPath: oldURL.path)

        let legacy = AIUsageReader.codexLimits(in: Data(old.utf8))
        check(legacy?.primary?.resetsAt == AIScanner.isoDate("2026-12-01T10:10:00Z"), "AI·用量：旧版 Codex 记的「还有几秒重置」也认得")

        let reader = AIUsageReader(home: home, stateURL: root.appendingPathComponent("ai-usage.json"), chunkSize: 1024)
        var result = reader.read(now: t0, antigravity: nil)
        check(result.codex?.primary == AIUsage.Window(usedPercent: 8, minutes: 300, resetsAt: Date(timeIntervalSince1970: TimeInterval(r1)))
              && result.codex?.secondary?.usedPercent == 10 && result.codex?.secondary?.minutes == 10080
              && result.codex?.recorded == AIScanner.isoDate("2026-12-08T15:58:00Z"),
              "AI·用量：Codex 取最近一次记下的 5 小时和每周额度（跳过没有额度的记录、对话里的字、更早的文件）")
        check(result.antigravity == nil && !result.claudePresent && !result.isEmpty, "AI·用量：没装的工具不显示")

        // Claude：找撞到上限的那一行（文件按 1 KB 一块读，有一行比一块还长）
        let project = home.appendingPathComponent(".claude/projects/-tmp-demo", isDirectory: true)
        try? fm.createDirectory(at: project, withIntermediateDirectories: true)
        func quota(_ time: String, _ status: String, _ kind: String, _ resets: Date) -> String {
            #"{"type":"assistant","timestamp":"\#(time)","isApiErrorMessage":true,"message":{"role":"assistant","content":[{"type":"text","text":"limit"}]},"quotaLimits":{"status":"\#(status)","resetsAt":\#(Int(resets.timeIntervalSince1970)),"rateLimitType":"\#(kind)","isUsingOverage":false}}"#
        }
        let filler = #"{"type":"user","message":{"role":"user","content":"\#(String(repeating: "长", count: 300))"}}"#
        let huge = #"{"type":"user","message":{"role":"user","content":"\#(String(repeating: "x", count: 3000)) 说到 \"quotaLimits\":{ 也不算"}}"#
        let lines = [filler, filler, huge, quota("2026-12-08T14:00:00.000Z", "rejected", "seven_day_overage_included", local(2026, 12, 10, 21, 0)), filler,
                     quota("2026-12-01T14:00:00.000Z", "rejected", "five_hour", local(2026, 12, 1, 13, 0))]
        let transcript = project.appendingPathComponent("s1.jsonl")
        try? (lines.joined(separator: "\n") + "\n").write(to: transcript, atomically: true, encoding: .utf8)
        let stale = project.appendingPathComponent("s0.jsonl")
        try? (quota("2026-11-20T14:00:00.000Z", "rejected", "five_hour", local(2026, 12, 30, 0, 0)) + "\n").write(to: stale, atomically: true, encoding: .utf8)
        try? fm.setAttributes([.modificationDate: t0.addingTimeInterval(-10 * 86400)], ofItemAtPath: stale.path)

        result = reader.read(now: t0, antigravity: nil)
        check(result.claudePresent && result.claudeLimit?.kind == "seven_day_overage_included" && result.claudeLimit?.recorded == AIScanner.isoDate("2026-12-08T14:00:00Z"),
              "AI·用量：Claude 找到最近一次撞到上限的记录（跨块的行、超长的行、十天没动的文件都处理对了）：\(result.claudeLimit?.kind ?? "-")")
        check(AIUsageText.claude(result.claudeLimit, now: t0, calendar: calendar).text == "每周额度用完了 · 周四 21:00 恢复", "AI·用量：Claude 那一行写着几点恢复")

        // 追加一笔新的：只读新加的部分（30 秒看一次）
        let handle = try? FileHandle(forWritingTo: transcript)
        _ = try? handle?.seekToEnd()
        handle?.write(Data((filler + "\n" + quota("2026-12-08T16:00:00.000Z", "allowed_warning", "five_hour", local(2026, 12, 8, 13, 0)) + "\n").utf8))
        try? handle?.close()
        result = reader.read(now: t0.addingTimeInterval(10), antigravity: nil)
        check(result.claudeLimit?.kind == "seven_day_overage_included", "AI·用量：Claude 的记录 30 秒才重新看一次")
        result = reader.read(now: t0.addingTimeInterval(31), antigravity: nil)
        check(result.claudeLimit?.status == "allowed_warning" && result.claudeLimit?.kind == "five_hour", "AI·用量：Claude 追加的新记录也读到")

        // Claude 应用自己存的用量（百分比）
        check(result.claudePlan == nil, "AI·用量：Claude 应用没存过用量时不显示进度条")
        let appFolder = home.appendingPathComponent("Library/Application Support/Claude", isDirectory: true)
        try? fm.createDirectory(at: appFolder, withIntermediateDirectories: true)
        func ms(_ date: Date) -> Int { Int(date.timeIntervalSince1970 * 1000) }
        let history = #"{"version":2,"samples":[{"t":\#(ms(t0.addingTimeInterval(-86400))),"org":"a","u":{"sd":40}},"#
            + #"{"t":\#(ms(t0.addingTimeInterval(-3 * 3600))),"org":"b","u":{"fh":12,"oa":0,"cw":1}},"#
            + #"{"t":\#(ms(t0.addingTimeInterval(-2 * 3600))),"org":"a","u":{"sd":63,"xu":0}}]}"#
        try? history.write(to: appFolder.appendingPathComponent("plan-usage-history.json"), atomically: true, encoding: .utf8)
        result = reader.read(now: t0.addingTimeInterval(32), antigravity: nil)
        let plan = result.claudePlan
        check(plan?.recorded == t0.addingTimeInterval(-2 * 3600)
              && plan?.windows == [AIUsage.Window(usedPercent: 63, minutes: 10080, resetsAt: local(2026, 12, 10, 21, 0))],
              "AI·用量：Claude 取 Claude 应用最近一次查到的每周用量；每周几点重置从撞上限的记录推出来：\(String(describing: plan))")
        check(plan.map { AIUsageText.resetLine($0.windows[0], now: t0, calendar: calendar) } == "周四 21:00 重置"
              && plan.flatMap { AIUsageText.staleNote($0.recorded, now: t0) } == "2 小时前"
              && AIUsageText.staleNote(t0.addingTimeInterval(-600), now: t0) == nil
              && AIUsageText.resetLine(AIUsage.Window(usedPercent: 5, minutes: 10080, resetsAt: t0.addingTimeInterval(-1)), now: t0) == "已重置"
              && AIUsageText.resetLine(AIUsage.Window(usedPercent: 5, minutes: 10080, resetsAt: local(2026, 12, 13, 3, 0), resetIsLatest: true), now: t0, calendar: calendar) == "最晚 周日 03:00 重置",
              "AI·用量：进度条下面写几点重置（只知道最晚几点的写「最晚」）；数是一小时以前的，在工具名下面写多久以前")
        check(AIUsageReader.nextWeekly(after: local(2026, 12, 8, 10, 0), anchor: local(2026, 12, 6, 3, 0)) == local(2026, 12, 13, 3, 0)
              && AIUsageReader.nextWeekly(after: local(2026, 12, 13, 3, 0), anchor: local(2026, 12, 6, 3, 0)) == local(2026, 12, 20, 3, 0)
              && AIUsageReader.nextWeekly(after: local(2026, 11, 30, 0, 0), anchor: local(2026, 12, 6, 3, 0)) == local(2026, 12, 6, 3, 0),
              "AI·用量：每周额度每 7 天同一时间重置，往前往后都推得对")
        let sample = AIUsageReader.PlanSample(time: t0, values: ["fh": 30, "sd": 50, "so": 10])
        let soon = t0.addingTimeInterval(600), later = t0.addingTimeInterval(5 * 3600 + 1)
        let fresh = AIUsageReader.claudePlan(sample, now: soon, weeklyReset: nil, fiveHour: nil)
        let expired = AIUsageReader.claudePlan(sample, now: later, weeklyReset: nil, fiveHour: nil)
        check(fresh?.windows.map(\.minutes) == [300, 10080] && fresh?.windows.allSatisfy({ $0.resetIsLatest }) == true
              && fresh?.windows.map(\.resetsAt) == [t0.addingTimeInterval(5 * 3600), t0.addingTimeInterval(7 * 86400)]
              && fresh.map { AIUsageText.resetLine($0.windows[0], now: soon, calendar: calendar) } == "最晚 15:00 重置"
              && expired?.windows[0].current(now: later).usedPercent == 0
              && expired.map { AIUsageText.resetLine($0.windows[0], now: later) } == "已重置",
              "AI·用量：Claude 不知道几点重置时写「最晚」几点（查完再过一个窗口那么久）；过了就算重置了；最多两个进度条")
        let exact = AIUsage.ClaudeLimit(status: "allowed_warning", kind: "five_hour", resetsAt: t0.addingTimeInterval(3600), recorded: t0)
        check(AIUsageReader.claudePlan(sample, now: soon, weeklyReset: nil, fiveHour: exact)?.windows[0].resetsAt == t0.addingTimeInterval(3600)
              && AIUsageReader.claudePlan(sample, now: soon, weeklyReset: nil, fiveHour: exact)?.windows[0].resetIsLatest == false
              && AIUsageText.label(AIUsageReader.claudePlan(.init(time: t0, values: ["so": 10]), now: soon, weeklyReset: nil, fiveHour: nil)!.windows[0]) == "每周 Opus",
              "AI·用量：撞过 5 小时上限的话用准确的重置时间；Opus 额度单独叫")
        check(AIUsageReader.latestPlanSample(Data(#"{"version":1,"samples":[{"t":1000,"fh":5,"sd":null}]}"#.utf8)) == .init(time: Date(timeIntervalSince1970: 1), values: ["fh": 5])
              && AIUsageReader.latestPlanSample(Data("坏了".utf8)) == nil,
              "AI·用量：Claude 应用旧版的用量记录也认得；文件坏了不出错")
        let chatOnly = root.appendingPathComponent("chat-only", isDirectory: true)
        let chatFolder = chatOnly.appendingPathComponent("Library/Application Support/Claude", isDirectory: true)
        try? fm.createDirectory(at: chatFolder, withIntermediateDirectories: true)
        try? #"{"version":2,"samples":[{"t":\#(ms(t0)),"org":"a","u":{"fh":7,"sd":20}}]}"#.write(to: chatFolder.appendingPathComponent("plan-usage-history.json"), atomically: true, encoding: .utf8)
        let chatUsage = AIUsageReader(home: chatOnly, stateURL: nil).read(now: soon, antigravity: nil)
        check(chatUsage.claudePresent && chatUsage.claudeLimit == nil && chatUsage.claudePlan?.windows.count == 2,
              "AI·用量：只用 Claude 应用、没用过 Claude Code，也显示 Claude 的用量")

        // Antigravity 的额度：问它在本机跑的服务（这里换成假的回答）
        let agHome = root.appendingPathComponent("ag-home", isDirectory: true)
        let daemon = agHome.appendingPathComponent(".gemini/antigravity/daemon", isDirectory: true)
        try? fm.createDirectory(at: daemon, withIntermediateDirectories: true)
        let me = ProcessInfo.processInfo.processIdentifier
        try? #"{"csrfToken":"old-token","httpPort":40001,"httpsPort":40002,"lsVersion":"1","pid":999999}"#
            .write(to: daemon.appendingPathComponent("hub_999999.json"), atomically: true, encoding: .utf8)
        let agState = root.appendingPathComponent("ag-usage.json")
        let agReader = AIUsageReader(home: agHome, stateURL: agState)
        check(agReader.liveHub() == nil, "AI·用量：Antigravity 关着（进程已经不在）时不去问")
        try? #"{"csrfToken":"live-token","httpPort":40011,"httpsPort":40012,"lsVersion":"1","pid":\#(me)}"#
            .write(to: daemon.appendingPathComponent("hub_\(me).json"), atomically: true, encoding: .utf8)
        check(agReader.liveHub() == AIUsageReader.AGHub(port: 40011, token: "live-token"), "AI·用量：找到还开着的 Antigravity 的本机服务")
        let reset1 = "2026-12-09T21:51:41Z", reset2 = "2026-12-08T23:02:11Z"
        let status = #"{"userStatus":{"email":"x","cascadeModelConfigData":{"clientModelConfigs":["#
            + #"{"label":"Gemini 4 Neon (High)","quotaInfo":{"remainingFraction":0.2,"resetTime":"\#(reset1)"}},"#
            + #"{"label":"Orchestrator (Neon)","quotaInfo":{"remainingFraction":0.2,"resetTime":"\#(reset1)"}},"#
            + #"{"label":"Gemini 4 Carbon (Low)","quotaInfo":{"remainingFraction":0.2,"resetTime":"\#(reset1)"}},"#
            + #"{"label":"Claude Opus 5.5 (Low)","quotaInfo":{"resetTime":"\#(reset2)"}},"#
            + #"{"label":"Tab","modelOrAlias":{}}]}}}"#
        var requests: [URLRequest] = []
        agReader.agFetch = { request in requests.append(request); return Data(status.utf8) }
        var agUsage = agReader.read(now: t0, antigravity: nil)
        let sent = requests.first
        check(requests.count == 1 && sent?.url?.absoluteString == "http://127.0.0.1:40011/exa.language_server_pb.LanguageServerService/GetUserStatus"
              && sent?.httpMethod == "POST" && sent?.value(forHTTPHeaderField: "X-Codeium-Csrf-Token") == "live-token",
              "AI·用量：只问本机 127.0.0.1 上的 Antigravity 服务，带上它自己的访问令牌")
        let agWindows = agUsage.antigravityPlan?.windows ?? []
        check(agWindows.map { "\($0.name ?? "") \(Int($0.usedPercent.rounded()))" } == ["Claude 100", "Gemini 80"]
              && agWindows.map(\.resetsAt) == [AIScanner.isoDate(reset2), AIScanner.isoDate(reset1)]
              && agUsage.antigravityPlan?.recorded == t0 && !agUsage.isEmpty
              && AIUsageText.remaining(agWindows, now: t0) == "Claude 还剩 0%，Gemini 还剩 20%",
              "AI·用量：Antigravity 共用一份额度的模型算一组，用系列名叫（不算 Orchestrator）；用完的那组（不写剩多少）算用了 100%；用得多的排前面：\(agWindows.map { "\($0.name ?? "") \($0.usedPercent)" })")
        let unused = AIUsageReader.antigravityPlan(.init(pools: [.init(name: "Claude", remaining: 1, resetsAt: t0.addingTimeInterval(5 * 3600))], fetched: t0))
        check(unused?.windows.first?.resetsAt == nil && unused?.windows.first?.usedPercent == 0,
              "AI·用量：Antigravity 一点没用的那组不写重置时间（它给的只是从现在算起）")
        agUsage = agReader.read(now: t0.addingTimeInterval(30), antigravity: nil)
        agReader.agFetch = { _ in nil }
        let failed = agReader.read(now: t0.addingTimeInterval(61), antigravity: nil)
        check(requests.count == 1 && failed.antigravityPlan?.recorded == t0 && AIUsageReader.agPools(from: Data("坏了".utf8)) == nil,
              "AI·用量：Antigravity 的额度一分钟问一次；问不到时留着上次的数")
        let cached = AIUsageReader(home: root.appendingPathComponent("nobody"), stateURL: agState).read(now: t0.addingTimeInterval(2 * 3600), antigravity: nil)
        let afterReset = AIScanner.isoDate(reset2)!.addingTimeInterval(1)
        check(cached.antigravityPlan?.windows.map { $0.name ?? "" } == ["Claude", "Gemini"] && cached.antigravityPlan?.recorded == t0
              && cached.antigravityPlan.map { AIUsageText.staleNote($0.recorded, now: t0.addingTimeInterval(2 * 3600)) } == "2 小时前"
              && cached.antigravityPlan?.windows[0].current(now: afterReset).usedPercent == 0
              && cached.antigravityPlan.map { AIUsageText.resetLine($0.windows[0], now: afterReset) } == "已重置",
              "AI·用量：Antigravity 关掉以后（或重新打开浮窗）还显示上次的额度，注明是多久以前的；过了重置时间算从零开始")

        // Antigravity：今天的对话数和步数
        func row(_ id: String, _ steps: Int, _ modified: Date, nested: Bool = false) -> AIScanner.AGRow {
            AIScanner.AGRow(id: id, title: "", steps: steps, modified: modified, lastInput: nil, status: "", notFullyIdle: false,
                            killed: false, nested: nested, fromCLI: false)
        }
        var counter = AGDayCounter()
        counter.update(["a": 10, "b": 4], today: "2026-12-08")
        check(counter.stepsToday(["a": 10, "b": 4]) == 0, "AI·用量：第一次打开时，Antigravity 的步数从现在开始算")
        counter.update(["a": 15, "b": 4, "c": 7], today: "2026-12-08")
        check(counter.stepsToday(["a": 15, "b": 4, "c": 7]) == 12, "AI·用量：涨的步数 + 今天新开的对话的步数")
        counter.update(["a": 16, "b": 4, "c": 7], today: "2026-12-09")
        check(counter.stepsToday(["a": 16, "b": 4, "c": 7]) == 1 && counter.base == ["a": 15, "b": 4, "c": 7],
              "AI·用量：换了一天，从昨天最后看到的步数重新算（新的一天里走的 1 步）")

        let morning = local(2026, 12, 8, 9, 0)
        let rows = [row("x", 20, morning), row("y", 5, morning.addingTimeInterval(-86400)), row("sub", 3, morning, nested: true)]
        let state = root.appendingPathComponent("ai-usage.json")
        var ag = reader.countAntigravity(rows, now: t0, calendar: calendar)
        check(ag == AIUsage.Antigravity(conversations: 1, steps: 0, stepsSince: t0) && fm.fileExists(atPath: state.path),
              "AI·用量：今天动过的顶层对话算 1 个；起点存进浮窗自己的数据文件夹")
        check(AIUsageText.antigravity(ag, calendar: calendar) == "今天 1 个对话 · 10:00 以来 0 步", "AI·用量：第一天写明步数从几点算起")
        ag = reader.countAntigravity([row("x", 26, t0), row("y", 5, morning.addingTimeInterval(-86400)), row("sub", 5, t0, nested: true),
                                      row("new", 4, t0)], now: t0.addingTimeInterval(5), calendar: calendar)
        check(ag.conversations == 2 && ag.steps == 12, "AI·用量：Antigravity 今天 2 个对话、12 步（子对话的步数也算）：\(ag)")
        let reopened = AIUsageReader(home: home, stateURL: state)
        check(reopened.counter.day == "2026-12-08" && reopened.counter.base["x"] == 20 && reopened.counter.from == t0
              && reopened.state.claudeWeeklyReset == local(2026, 12, 10, 21, 0), "AI·用量：重新打开浮窗，今天的起点和 Claude 每周几点重置都还在")
        var next = reopened.counter
        next.update(["x": 30], today: "2026-12-09")
        check(next.from == nil && AIUsageText.antigravity(.init(conversations: 2, steps: 12)) == "今天 2 个对话 · 12 步"
              && AIUsageText.antigravity(.init(conversations: 0, steps: 0)) == "今天还没用",
              "AI·用量：Antigravity 那一行的写法")
    }
}
