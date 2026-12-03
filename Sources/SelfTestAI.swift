import Foundation
import SQLite3

/// AI 对话监控的自检：用临时文件夹里的模拟记录，不读真实对话。
enum AISelfTest {
    static func run(root: URL, check: (Bool, String) -> Void) {
        tracker(check)
        claude(root: root.appendingPathComponent("ai-claude", isDirectory: true), check)
        codex(root: root.appendingPathComponent("ai-codex", isDirectory: true), check)
        antigravity(root: root, check)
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
}
