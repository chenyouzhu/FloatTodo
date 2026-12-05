import Foundation

/// 「AI 安排」和命令行的自检（由 SelfTest.run 调用）：只用临时文件夹，不联网——请求都交给一个假的网络层回答。
enum PlanSelfTest {
    static func run(root: URL, check: (Bool, String) -> Void) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        // 2026-12-02 周三 09:00
        let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 2, hour: 9))!

        tasks(now: now, check)
        requests(now: now, check)
        replies(check)
        storeAndInbox(root: root, now: now, check)
        settings(check)
        commandLine(now: now, check)
        network(now: now, check)
        keychain(check)
    }

    // MARK: 一条待办的写法

    private static func tasks(now: Date, _ check: (Bool, String) -> Void) {
        let raw = #"{"title":"组会","kind":" PLAN ","date":"2026-12-04","start":"14:00","end":"16:00","category":"  ","urgent":null}"#
        let task = try? JSONDecoder().decode(PlannedTask.self, from: Data(raw.utf8))
        check(task?.kind == "plan" && task?.category == nil && task?.urgent == nil && task?.daily == nil,
              "AI 安排：读一条待办时去掉空白、空字符串和 null 当没写")
        check(task?.resolved(now: now).due?.string == "2026-12-04 14:00-16:00" && task?.resolved(now: now).kind == .plan,
              "AI 安排：plan 换算成安排在那天的一段时间")

        let friday = PlannedTask(title: "交稿", kind: "deadline", date: "周五", start: "18:00", end: "20:00")
        check(friday.resolved(now: now).kind == .deadline && friday.resolved(now: now).due?.dayOffset(from: now) == 2,
              "AI 安排：日期也认「周五」这样的写法")
        check(PlannedTask(title: "A", kind: "todo", date: "2026-12-04", start: "10:00").resolved(now: now).due == nil,
              "AI 安排：todo 不定时间，写了日期也不要")
        check(PlannedTask(title: "A", kind: "plan", start: "15:00").resolved(now: now).due?.string == "2026-12-02 15:00",
              "AI 安排：只写了几点，就是今天那个时候")
        check(PlannedTask(title: "A", kind: "plan", date: "随便哪天").resolved(now: now).due == nil,
              "AI 安排：看不懂的日期当没写")
        check(PlannedTask(title: "A", kind: "plan", date: "2026-12-05", end: "16:00").resolved(now: now).due?.string == "2026-12-05",
              "AI 安排：没有开始时间的结束时间不要")
        check(PlannedTask(title: "A", kind: "deadline", date: "2026-12-04").timeLabel(now: now).hasPrefix("截止"),
              "AI 安排：截止的写成「截止 …」")

        let decoded = [
            try? PlanEnvelope.decode(Data(#"{"tasks":[{"title":"A"},{"title":"B"}],"note":"好"}"#.utf8)),
            try? PlanEnvelope.decode(Data(#"[{"title":"A"},{"title":"B"}]"#.utf8)),
            try? PlanEnvelope.decode(Data(#"{"title":"A"}"#.utf8)),
        ]
        check(decoded[0]?.tasks.count == 2 && decoded[0]?.note == "好" && decoded[1]?.tasks.count == 2
              && decoded[2]?.tasks.map(\.title) == ["A"],
              "AI 安排：认 {tasks:[…]}、数组、单独一条三种写法")
        check((try? PlanEnvelope.decode(Data(#"{"tasks":[{"name":"A"}]}"#.utf8))) == nil, "AI 安排：没有 title 的报错")
    }

    // MARK: 发出去的请求

    private static func body(_ request: URLRequest?) -> [String: Any] {
        guard let data = request?.httpBody else { return [:] }
        return (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
    }

    private static func requests(now: Date, _ check: (Bool, String) -> Void) {
        let context = PlanContext(now: now, categories: ["实验", "文章"],
                                  scheduled: ["2026-12-03 14:00-16:00 组会"], pending: ["订抗体"])
        let message = AIPlanner.userMessage("明天跑胶", context: context)
        check(message.contains("现在：2026-12-02 周三 09:00") && message.contains("类型：实验、文章")
              && message.contains("- 2026-12-03 14:00-16:00 组会") && message.contains("- 订抗体")
              && message.hasSuffix("我要安排的事：\n明天跑胶"),
              "AI 安排：用户消息里写明现在几点、类型、已有的安排和待办，最后是要安排的事")
        let bare = AIPlanner.userMessage("A", context: PlanContext(now: now, categories: [], scheduled: [], pending: []))
        check(bare.contains("类型：（没有）") && !bare.contains("已经排了时间的"), "AI 安排：没有的东西就不写")

        var claude = AISettings(provider: .claude, model: "claude-opus-5-5", baseURL: "https://api.anthropic.com/",
                                includeContext: true)
        let request = try? AIPlanner.anthropicRequest(settings: claude, key: "test-key", text: "明天跑胶", context: context)
        let b = body(request)
        let output = b["output_config"] as? [String: Any]
        let format = output?["format"] as? [String: Any]
        check(request?.url?.absoluteString == "https://api.anthropic.com/v1/messages" && request?.httpMethod == "POST"
              && request?.value(forHTTPHeaderField: "x-api-key") == "test-key"
              && request?.value(forHTTPHeaderField: "anthropic-version") == "2026-10-21",
              "Claude：地址、Key 和版本头")
        check(b["model"] as? String == "claude-opus-5-5" && b["max_tokens"] as? Int == 16000
              && b["system"] as? String == AIPlanner.instructions
              && ((b["messages"] as? [[String: Any]])?.first?["content"] as? String)?.contains("明天跑胶") == true,
              "Claude：模型、max_tokens、说明放在 system，用户的话放在 messages")
        check(format?["type"] as? String == "json_schema" && format?["schema"] != nil && output?["effort"] as? String == "medium",
              "Claude：按 JSON Schema 回答，effort 用 medium")
        check(b["fallbacks"] as? String == "default"
              && request?.value(forHTTPHeaderField: "anthropic-beta") == "server-side-fallback-2026-07-01",
              "Claude：新模型带上服务器端的 fallbacks")
        claude.model = "claude-haiku-4-5"
        let old = try? AIPlanner.anthropicRequest(settings: claude, key: "k", text: "A", context: context)
        let ob = body(old)
        check(ob["fallbacks"] == nil && old?.value(forHTTPHeaderField: "anthropic-beta") == nil
              && (ob["output_config"] as? [String: Any])?["effort"] == nil,
              "Claude：老模型不带 fallbacks 和 effort")
        claude.baseURL = "ftp://example.com"
        var badURL = false
        do { _ = try AIPlanner.anthropicRequest(settings: claude, key: "k", text: "A", context: context) } catch AIPlanError.badURL {
            badURL = true
        } catch {}
        check(badURL, "Claude：看不懂的地址报错")

        let openai = AISettings(provider: .openai, model: "gpt-6.2-sol", baseURL: "https://api.openai.com/v1",
                                includeContext: true)
        let strict = try? AIPlanner.openAIRequest(settings: openai, key: "sk-test", text: "A", context: context, strictSchema: true)
        let sb = body(strict)
        let response = sb["response_format"] as? [String: Any]
        let schema = response?["json_schema"] as? [String: Any]
        check(strict?.url?.absoluteString == "https://api.openai.com/v1/chat/completions"
              && strict?.value(forHTTPHeaderField: "authorization") == "Bearer sk-test"
              && response?["type"] as? String == "json_schema" && schema?["strict"] as? Bool == true
              && (sb["messages"] as? [[String: Any]])?.first?["role"] as? String == "system",
              "GPT：Chat Completions，严格按 JSON Schema 回答")
        let compatible = AISettings(provider: .compatible, model: "deepseek-chat", baseURL: "http://localhost:11434/v1",
                                    includeContext: true)
        let loose = try? AIPlanner.openAIRequest(settings: compatible, key: "", text: "A", context: context, strictSchema: false)
        let lb = body(loose)
        check((lb["response_format"] as? [String: Any])?["type"] as? String == "json_object"
              && ((lb["messages"] as? [[String: Any]])?.first?["content"] as? String)?.contains("JSON Schema") == true
              && loose?.value(forHTTPHeaderField: "authorization") == nil,
              "兼容接口：JSON 模式，格式写进说明里；没有 Key 就不带 authorization")
        let plain = try? AIPlanner.openAIRequest(settings: compatible, key: "", text: "A", context: context,
                                                 strictSchema: false, jsonMode: false)
        check(body(plain)["response_format"] == nil, "兼容接口：重试时可以不带 response_format")

        let s = AIPlanner.schema(categories: ["实验"])
        let item = ((s["properties"] as? [String: Any])?["tasks"] as? [String: Any])?["items"] as? [String: Any]
        let category = (item?["properties"] as? [String: Any])?["category"] as? [String: Any]
        let options = (category?["anyOf"] as? [[String: Any]])?.first?["enum"] as? [String]
        check(options == ["实验"] && (item?["required"] as? [String])?.count == 9 && item?["additionalProperties"] as? Bool == false,
              "格式：类型只能从已有的里选，每个字段都必填（可以是 null）")
        let steps = ((item?["properties"] as? [String: Any])?["children"] as? [String: Any])?["items"] as? [String: Any]
        let leaves = ((steps?["properties"] as? [String: Any])?["children"] as? [String: Any])?["items"] as? [String: Any]
        check(steps?["required"] as? [String] == ["title", "children"] && steps?["additionalProperties"] as? Bool == false
              && leaves?["required"] as? [String] == ["title"] && (leaves?["properties"] as? [String: Any])?["children"] == nil,
              "格式：子项最多两层（连同待办三级），每层都写明必填字段")
        let none = AIPlanner.schema(categories: [])
        let noneItem = ((none["properties"] as? [String: Any])?["tasks"] as? [String: Any])?["items"] as? [String: Any]
        check(((noneItem?["properties"] as? [String: Any])?["category"] as? [String: Any])?["type"] as? String == "null",
              "格式：没有类型时 category 只能是 null")
    }

    // MARK: 读回复

    private static func json(_ object: Any) -> Data { (try? JSONSerialization.data(withJSONObject: object)) ?? Data() }

    private static func replies(_ check: (Bool, String) -> Void) {
        let plan = #"{"tasks":[{"title":"跑胶","category":"实验","urgent":false,"kind":"plan","date":"2026-12-03","start":"09:00","end":"12:00","daily":false}],"note":"明天上午"}"#
        let ok = try? AIPlanner.parseAnthropic(json(["content": [["type": "text", "text": plan]], "stop_reason": "end_turn"]), status: 200)
        check(ok?.tasks.first?.title == "跑胶" && ok?.note == "明天上午", "Claude：读出待办和说明")

        func error(_ block: () throws -> PlanEnvelope) -> AIPlanError? {
            do { _ = try block() } catch let e as AIPlanError { return e } catch {}
            return nil
        }
        if case .refused = error({ try AIPlanner.parseAnthropic(json(["content": [], "stop_reason": "refusal"]), status: 200) }) {
            check(true, "Claude：被拒时报「没有接这个请求」")
        } else { check(false, "Claude：被拒时报「没有接这个请求」") }
        if case .truncated = error({ try AIPlanner.parseAnthropic(json(["content": [["type": "text", "text": "{\"tas"]], "stop_reason": "max_tokens"]), status: 200) }) {
            check(true, "Claude：被截断时提示少写几件")
        } else { check(false, "Claude：被截断时提示少写几件") }
        if case .http(401, let message) = error({ try AIPlanner.parseAnthropic(json(["type": "error", "error": ["type": "authentication_error", "message": "invalid x-api-key"]]), status: 401) }) {
            check(message == "invalid x-api-key" && AIPlanError.http(401, message).errorDescription?.contains("Key 不对") == true,
                  "Claude：Key 不对时把服务的说明带出来")
        } else { check(false, "Claude：Key 不对时把服务的说明带出来") }

        let gpt = try? AIPlanner.parseOpenAI(json(["choices": [["message": ["role": "assistant", "content": plan], "finish_reason": "stop"]]]), status: 200)
        check(gpt?.tasks.count == 1, "GPT：读出待办")
        if case .refused("不行") = error({ try AIPlanner.parseOpenAI(json(["choices": [["message": ["content": NSNull(), "refusal": "不行"], "finish_reason": "stop"]]]), status: 200) }) {
            check(true, "GPT：被拒时报出原因")
        } else { check(false, "GPT：被拒时报出原因") }
        if case .truncated = error({ try AIPlanner.parseOpenAI(json(["choices": [["message": ["content": "{"], "finish_reason": "length"]]]), status: 200) }) {
            check(true, "GPT：被截断")
        } else { check(false, "GPT：被截断") }

        let fenced = try? AIPlanner.envelope(from: "好的，安排如下：\n```json\n" + plan + "\n```\n有问题再说。")
        check(fenced?.tasks.count == 1 && fenced?.note == "明天上午", "回复前后多了几句话、代码块也能读出来")
        if case .badReply = error({ try AIPlanner.envelope(from: "  ") }) { check(true, "空回复报错") } else { check(false, "空回复报错") }
        if case .badReply = error({ try AIPlanner.envelope(from: "我不知道") }) { check(true, "不是 JSON 的回复报错") } else { check(false, "不是 JSON 的回复报错") }
        let all: [AIPlanError] = [.noKey, .emptyText, .badURL("x"), .network("x"), .http(500, "x"), .refused(""), .truncated, .badReply("x")]
        check(all.allSatisfy { !($0.errorDescription ?? "").isEmpty }, "每种出错都有一句中文说明")
    }

    // MARK: 加进清单、inbox

    private static func storeAndInbox(root: URL, now: Date, _ check: (Bool, String) -> Void) {
        let store = TodoStore(directory: root.appendingPathComponent("plan-store", isDirectory: true), clock: { now })
        let added = store.add(planned: [
            PlannedTask(title: "  跑胶  ", category: "实验", urgent: true, kind: "plan", date: "2026-12-03", start: "09:00", end: "12:00"),
            PlannedTask(title: "回审稿", category: "文章", kind: "deadline", date: "2026-12-04", start: "18:00", end: "20:00"),
            PlannedTask(title: "订抗体", category: "不存在的类型", kind: "todo"),
            PlannedTask(title: "整理记录", category: "实验", kind: "todo", daily: true),
            PlannedTask(title: "   "),
        ])
        check(added.map(\.title) == ["跑胶", "回审稿", "订抗体", "整理记录"] && store.items.count == 4,
              "AI 安排：加进清单，去掉标题首尾空格，空标题不要")
        let item = { (title: String) in store.items.first { $0.title == title }! }
        check(store.category(item("跑胶").category)?.name == "实验" && item("跑胶").urgent && item("跑胶").isLater(now)
              && item("跑胶").due?.string == "2026-12-03 09:00-12:00",
              "AI 安排：类型按名字对上，明天的安排先不在清单里")
        check(item("回审稿").dueKind == .deadline && item("回审稿").due?.string == "2026-12-04 18:00",
              "AI 安排：截止的不留结束时间")
        check(item("订抗体").category == nil && item("订抗体").due == nil && item("整理记录").daily,
              "AI 安排：对不上的类型当未分类；每天的标记保留")

        let context = PlanContext.from(store, now: now, include: true)
        check(context.categories == ["实验", "文章"] && context.scheduled.count == 2
              && context.scheduled.first == "2026-12-03 09:00-12:00 跑胶" && context.scheduled.last?.hasSuffix("（截止）") == true
              && context.pending == ["订抗体", "整理记录"],
              "AI 安排：带上已有的安排（按时间排）和待办标题")
        check(PlanContext.from(store, now: now, include: false).scheduled.isEmpty
              && PlanContext.from(store, now: now, include: false).pending.isEmpty,
              "AI 安排：不带已有的安排时只发类型名")

        // inbox：放进去的文件被读出来、加进清单、删掉；看不懂的改名 .bad 留着。
        let directory = root.appendingPathComponent("plan-inbox", isDirectory: true)
        let inboxStore = TodoStore(directory: directory, clock: { now })
        let file = try? PlanInbox.drop(PlanEnvelope(tasks: [PlannedTask(title: "从命令行来的", kind: "todo")], note: nil),
                                       directory: directory)
        let folder = PlanInbox.folder(in: directory)
        try? Data("不是 JSON".utf8).write(to: folder.appendingPathComponent("broken.json"))
        try? Data(#"{"tasks":[{"title":"写了一半"}]}"#.utf8).write(to: folder.appendingPathComponent(".half.tmp"))
        check(file?.pathExtension == "json" && FileManager.default.fileExists(atPath: file?.path ?? ""), "inbox：放进去一个 JSON 文件")
        let collected = PlanInbox.collect(into: inboxStore)
        let left = (try? FileManager.default.contentsOfDirectory(atPath: folder.path))?.sorted() ?? []
        check(collected.map(\.title) == ["从命令行来的"] && inboxStore.items.map(\.title) == ["从命令行来的"],
              "inbox：读出来加进清单")
        check(left == [".half.tmp", "broken.json.bad"], "inbox：读完删掉；看不懂的改名 .bad；临时文件不碰")
        check(PlanInbox.collect(into: inboxStore).isEmpty && inboxStore.items.count == 1, "inbox：不会重复加")
    }

    // MARK: 设置

    private static func settings(_ check: (Bool, String) -> Void) {
        let name = "local.floattodo.selftest.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: name) else { return check(false, "AI 设置：建临时设置") }
        defer { defaults.removePersistentDomain(forName: name) }
        let first = AISettings.load(defaults)
        check(first.provider == .claude && first.model == "claude-opus-5-5" && first.baseURL == "https://api.anthropic.com"
              && first.includeContext, "AI 设置：默认用 Claude（claude-opus-5-5），带上已有的安排")
        var custom = AISettings.load(.openai, defaults: defaults)
        custom.model = "  gpt-6.2-sol-mini "
        custom.includeContext = false
        custom.save(defaults)
        let back = AISettings.load(defaults)
        check(back.provider == .openai && back.model == "gpt-6.2-sol-mini" && !back.includeContext
              && AISettings.load(.claude, defaults: defaults).model == "claude-opus-5-5",
              "AI 设置：每家各记各的模型，记住上次用的哪家")
        custom.model = AIProvider.openai.defaultModel
        custom.save(defaults)
        check(defaults.object(forKey: "ai.model.openai") == nil, "AI 设置：改回默认模型就不存，以后默认值变了跟着变")
    }

    // MARK: 命令行

    private static func commandLine(now: Date, _ check: (Bool, String) -> Void) {
        let categories = TodoStore.defaultCategories
        let a = PlannedTask(quick: QuickEntry.parse("跑 Western #实验 @明天 9-12点", categories: categories, now: now),
                            categories: categories)
        check(a.title == "跑 Western" && a.category == "实验" && a.kind == "plan" && a.date == "2026-12-03"
              && a.start == "09:00" && a.end == "12:00", "命令行：输入栏的写法换成整理好的一条")
        let b = PlannedTask(quick: QuickEntry.parse("回审稿 @周五前 !!", categories: categories, now: now), categories: categories)
        check(b.kind == "deadline" && b.date == "2026-12-04" && b.urgent == true && b.end == nil, "命令行：「@周五前」是截止")
        let c = PlannedTask(quick: QuickEntry.parse("订抗体", categories: categories, now: now), categories: categories)
        check(c.kind == "todo" && c.date == nil && c.category == nil, "命令行：没写时间的是普通待办")
        check(a.resolved(now: now).due?.string == "2026-12-03 09:00-12:00" && b.resolved(now: now).kind == .deadline,
              "命令行：换回来时间不变")

        let item = TodoItem(title: "组会", daily: true, category: "experiment", urgent: true,
                            due: DueDate(year: 2026, month: 12, day: 3, minuteOfDay: 14 * 60, endMinuteOfDay: 16 * 60),
                            dueKind: .plan, createdAt: now)
        let listed = PlannedTask(item: item, categoryName: "实验")
        check(listed == PlannedTask(title: "组会", category: "实验", urgent: true, kind: "plan", date: "2026-12-03",
                                    start: "14:00", end: "16:00", daily: true) || listed.title == "组会" && listed.kind == "plan"
              && listed.date == "2026-12-03" && listed.start == "14:00" && listed.end == "16:00" && listed.daily == true,
              "命令行：list --json 的写法和 add 一样")
        check(CommandLineTool.runIfCommand(["FloatTodo"]) == nil && CommandLineTool.runIfCommand(["FloatTodo", "--snapshot", "x"]) == nil
              && CommandLineTool.runIfCommand(["FloatTodo", "-psn_0_1"]) == nil,
              "命令行：不是命令时照常打开浮窗")
    }

    // MARK: 发请求（假的网络层）

    private final class FakeNetwork: URLProtocol {
        static var replies: [(Int, Data)] = []
        static var seen: [URLRequest] = []
        static var bodies: [[String: Any]] = []
        private static let lock = NSLock()

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

        override func startLoading() {
            var data = Data()
            if let stream = request.httpBodyStream {
                stream.open()
                var buffer = [UInt8](repeating: 0, count: 4096)
                while stream.hasBytesAvailable {
                    let n = stream.read(&buffer, maxLength: buffer.count)
                    if n <= 0 { break }
                    data.append(buffer, count: n)
                }
                stream.close()
            } else if let body = request.httpBody {
                data = body
            }
            Self.lock.lock()
            Self.seen.append(request)
            Self.bodies.append((try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:])
            let reply = Self.replies.isEmpty ? (500, Data()) : Self.replies.removeFirst()
            Self.lock.unlock()
            let response = HTTPURLResponse(url: request.url!, statusCode: reply.0, httpVersion: "HTTP/1.1",
                                           headerFields: ["content-type": "application/json"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: reply.1)
            client?.urlProtocolDidFinishLoading(self)
        }

        override func stopLoading() {}
    }

    private static func network(now: Date, _ check: (Bool, String) -> Void) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FakeNetwork.self]
        let session = URLSession(configuration: configuration)
        let context = PlanContext(now: now, categories: ["实验"], scheduled: [], pending: [])
        let plan = #"{"tasks":[{"title":"跑胶","category":"实验","urgent":false,"kind":"plan","date":"2026-12-03","start":null,"end":null,"daily":false}],"note":"好"}"#

        func call(_ settings: AISettings, key: String?, replies: [(Int, Data)]) -> Result<PlanEnvelope, Error> {
            FakeNetwork.replies = replies
            FakeNetwork.seen = []
            FakeNetwork.bodies = []
            var result: Result<PlanEnvelope, Error> = .failure(AIPlanError.network("没跑"))
            let done = DispatchSemaphore(value: 0)
            Task.detached {
                do { result = .success(try await AIPlanner.run(settings: settings, key: key, text: "明天跑胶", context: context, session: session)) }
                catch { result = .failure(error) }
                done.signal()
            }
            _ = done.wait(timeout: .now() + 10)
            return result
        }

        let claude = AISettings(provider: .claude, model: "claude-opus-5-5", baseURL: "https://fake.test", includeContext: true)
        let ok = call(claude, key: "test-key", replies: [(200, json(["content": [["type": "text", "text": plan]], "stop_reason": "end_turn"]))])
        check((try? ok.get())?.tasks.first?.title == "跑胶" && FakeNetwork.seen.count == 1
              && FakeNetwork.seen.first?.url?.path == "/v1/messages", "Claude：发一次请求，读出结果")

        if case .failure(AIPlanError.noKey) = call(claude, key: "  ", replies: []) {
            check(FakeNetwork.seen.isEmpty, "Claude：没有 Key 时不发请求，提示去填")
        } else { check(false, "Claude：没有 Key 时不发请求，提示去填") }

        let compatible = AISettings(provider: .compatible, model: "local", baseURL: "http://fake.test/v1", includeContext: true)
        let retried = call(compatible, key: nil, replies: [
            (400, json(["error": ["message": "response_format not supported"]])),
            (200, json(["choices": [["message": ["content": "```json\n" + plan + "\n```"], "finish_reason": "stop"]]])),
        ])
        check((try? retried.get())?.tasks.count == 1 && FakeNetwork.seen.count == 2
              && FakeNetwork.bodies.first?["response_format"] != nil && FakeNetwork.bodies.last?["response_format"] == nil,
              "兼容接口：不认 response_format 时去掉再试一次")

        let openai = AISettings(provider: .openai, model: "gpt-6.2-sol", baseURL: "https://fake.test/v1", includeContext: true)
        if case .failure(AIPlanError.http(429, _)) = call(openai, key: "sk", replies: [(429, json(["error": ["message": "slow down"]]))]) {
            check(FakeNetwork.seen.count == 1, "GPT：出错时不重试，把原因报出来")
        } else { check(false, "GPT：出错时不重试，把原因报出来") }
    }

    // MARK: 钥匙串（用单独的名字，测完删掉）

    private static func keychain(_ check: (Bool, String) -> Void) {
        let service = "local.floattodo.ai.selftest"
        defer { AIKeychain.save(nil, for: .compatible, service: service) }
        let saved = AIKeychain.save("  dummy-test-key  ", for: .compatible, service: service)
        let first = AIKeychain.read(.compatible, service: service)
        AIKeychain.save("dummy-test-key-2", for: .compatible, service: service)
        let second = AIKeychain.read(.compatible, service: service)
        AIKeychain.save("", for: .compatible, service: service)
        check(saved && first == "dummy-test-key" && second == "dummy-test-key-2" && AIKeychain.read(.compatible, service: service) == nil,
              "钥匙串：存、改、删（去掉首尾空白）")
    }
}
