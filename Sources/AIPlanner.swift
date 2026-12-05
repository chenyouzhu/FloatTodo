import Foundation
import Security

// AI 安排：把一段话交给 Claude / GPT / 兼容 OpenAI 接口的服务（DeepSeek、Kimi、本机的 Ollama 等），
// 让它拆成一条条待办、排好时间，按固定的 JSON 格式交回来；用户在窗口里看过、勾选后再加进清单。
// 只用系统自带的 URLSession 发 HTTP 请求，不需要装别的东西。

enum AIProvider: String, CaseIterable, Identifiable {
    case claude
    case openai
    case compatible

    var id: String { rawValue }

    var title: String {
        switch self {
        case .claude: return "Claude"
        case .openai: return "GPT（OpenAI）"
        case .compatible: return "其他（兼容 OpenAI 的接口）"
        }
    }

    var shortTitle: String {
        switch self {
        case .claude: return "Claude"
        case .openai: return "GPT"
        case .compatible: return "兼容接口"
        }
    }

    var defaultModel: String {
        switch self {
        case .claude: return "claude-opus-5-5"
        case .openai: return "gpt-6.2-sol"
        case .compatible: return "deepseek-chat"
        }
    }

    var defaultBaseURL: String {
        switch self {
        case .claude: return "https://api.anthropic.com"
        case .openai: return "https://api.openai.com/v1"
        case .compatible: return "https://api.deepseek.com"
        }
    }

    /// 去哪里申请 API Key。
    var keyHint: String {
        switch self {
        case .claude: return "在 platform.claude.com 的 API Keys 里新建一个（以 sk-ant- 开头）。"
        case .openai: return "在 platform.openai.com 的 API keys 里新建一个（以 sk- 开头）。"
        case .compatible: return "填那家服务给的 Key；本机的 Ollama 这类不需要 Key，随便填一个就行。"
        }
    }
}

/// 用哪家、哪个模型、什么地址。Key 不放在这里，存在钥匙串里。
struct AISettings: Equatable {
    var provider: AIProvider
    var model: String
    var baseURL: String
    /// 把清单里已有的安排和待办一起发过去，好让 AI 避开已经排了的时间、不重复加。
    var includeContext: Bool

    private enum Keys {
        static let provider = "ai.provider"
        static let includeContext = "ai.includeContext"
        static func model(_ p: AIProvider) -> String { "ai.model.\(p.rawValue)" }
        static func baseURL(_ p: AIProvider) -> String { "ai.baseURL.\(p.rawValue)" }
    }

    static func load(_ defaults: UserDefaults) -> AISettings {
        let provider = defaults.string(forKey: Keys.provider).flatMap(AIProvider.init(rawValue:)) ?? .claude
        return load(provider, defaults: defaults)
    }

    static func load(_ provider: AIProvider, defaults: UserDefaults) -> AISettings {
        func text(_ key: String) -> String? {
            let value = defaults.string(forKey: key)?.trimmingCharacters(in: .whitespacesAndNewlines)
            return value?.isEmpty == false ? value : nil
        }
        return AISettings(provider: provider,
                          model: text(Keys.model(provider)) ?? provider.defaultModel,
                          baseURL: text(Keys.baseURL(provider)) ?? provider.defaultBaseURL,
                          includeContext: defaults.object(forKey: Keys.includeContext) as? Bool ?? true)
    }

    func save(_ defaults: UserDefaults) {
        defaults.set(provider.rawValue, forKey: Keys.provider)
        defaults.set(includeContext, forKey: Keys.includeContext)
        let cleanModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
        defaults.set(cleanModel == provider.defaultModel ? nil : cleanModel, forKey: Keys.model(provider))
        let cleanURL = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        defaults.set(cleanURL == provider.defaultBaseURL ? nil : cleanURL, forKey: Keys.baseURL(provider))
    }
}

/// API Key 存在系统的钥匙串里（「钥匙串访问」里能看到，名字是 service），不写进任何文件。
enum AIKeychain {
    static let service = "local.floattodo.ai"

    private static func query(_ provider: AIProvider, service: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: provider.rawValue]
    }

    static func read(_ provider: AIProvider, service: String = AIKeychain.service) -> String? {
        var q = query(provider, service: service)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data, let key = String(data: data, encoding: .utf8), !key.isEmpty else { return nil }
        return key
    }

    /// 存一个 Key；给 nil 或空字符串就是删掉。返回是否成功。
    @discardableResult
    static func save(_ key: String?, for provider: AIProvider, service: String = AIKeychain.service) -> Bool {
        let q = query(provider, service: service)
        let clean = key?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !clean.isEmpty else {
            let status = SecItemDelete(q as CFDictionary)
            return status == errSecSuccess || status == errSecItemNotFound
        }
        let data = Data(clean.utf8)
        let update = SecItemUpdate(q as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if update == errSecSuccess { return true }
        guard update == errSecItemNotFound else { return false }
        var add = q
        add[kSecValueData as String] = data
        add[kSecAttrLabel as String] = "浮窗待办 · \(provider.shortTitle) API Key"
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }
}

enum AIPlanError: LocalizedError, Equatable {
    case noKey
    case emptyText
    case badURL(String)
    case network(String)
    case http(Int, String)
    case refused(String)
    case truncated
    case badReply(String)

    var errorDescription: String? {
        switch self {
        case .noKey: return "还没有填 API Key。点下面的「设置」填一个。"
        case .emptyText: return "先写几句要做的事。"
        case .badURL(let url): return "接口地址看不懂：\(url)"
        case .network(let text): return "连不上 AI 服务：\(text)"
        case .http(let status, let text):
            switch status {
            case 401, 403: return "API Key 不对或没有权限（\(status)）：\(text)"
            case 404: return "找不到这个模型或地址（404），检查一下模型名：\(text)"
            case 429: return "请求太多或额度用完了（429），过一会儿再试：\(text)"
            default: return "AI 服务返回错误（\(status)）：\(text)"
            }
        case .refused(let text): return "AI 没有接这个请求" + (text.isEmpty ? "。" : "：\(text)")
        case .truncated: return "AI 的回复太长被截断了，少写几件事再试一次。"
        case .badReply(let text): return "AI 的回复看不懂：\(text)"
        }
    }
}

/// 发给 AI 的背景：现在几点、有哪些类型、清单里已经有什么。
struct PlanContext: Equatable {
    var now: Date
    var categories: [String]
    /// 已经排了时间的（今天和以后）："2026-12-04 14:00-16:00 组会"
    var scheduled: [String]
    /// 还没做完的普通待办的标题。
    var pending: [String]

    static func from(_ store: TodoStore, now: Date, include: Bool) -> PlanContext {
        let names = store.categories.map { $0.name }
        guard include else { return PlanContext(now: now, categories: names, scheduled: [], pending: []) }
        let open = store.items.filter { !$0.done }
        let scheduled = open.filter { item in
            guard let due = item.due else { return false }
            return due.dayOffset(from: now) >= 0
        }
        .sorted { ($0.due?.moment() ?? .distantFuture) < ($1.due?.moment() ?? .distantFuture) }
        .prefix(40)
        .map { item -> String in
            let kind = item.dueKind == .deadline ? "（截止）" : ""
            return "\(item.due?.string ?? "") \(item.title)\(kind)"
        }
        let pending = open.filter { $0.due == nil }.prefix(40).map { $0.title }
        return PlanContext(now: now, categories: names, scheduled: Array(scheduled), pending: Array(pending))
    }
}

enum AIPlanner {
    // MARK: 提示词和格式

    /// 固定不变的说明（放在 system 里）。
    static let instructions = """
    你是 macOS 待办小工具「浮窗待办」里的安排助手。用户会用一段话说接下来要做的几件事，你把它们拆成一条条待办交回来。

    每一条的字段：
    - title：简短的待办标题，用用户的语言。日期、时间、紧急这些已经单独填了的信息不要再写进标题。
    - category：从用户给的「类型」里选一个最合适的名字；都不合适或没有类型时填 null。不要自己造类型。
    - urgent：只有用户明确说紧急、很急、尽快、马上时才是 true。
    - kind：
      - "plan"：安排在某一天（或某个时间段）去做的事。到那天才会出现在用户的清单里。
      - "deadline"：要在某天（某个时刻）之前完成的事，比如「周五前交稿」。会一直显示，倒数到期限。
      - "todo"：没有具体日子、随时要做的事。会一直显示。
    - date：YYYY-MM-DD。「今天」「明天」「周五」「下周一」都按下面给的「现在」换算成具体日期。kind 是 "todo" 时填 null。
    - start、end：24 小时制 HH:MM。用户说了几点就填 start；说了到几点或者多长时间就填 end；没说时间就都填 null。截止的事不填 end。
    - daily：每天都要做的事才是 true。
    - children：这件事下面要一样一样做或准备的子项（比如「订实验用品」下面的「抗体」「枪头」），每个子项可以再分一层 children。只有用户提到了具体的几样、或者明确让你拆成步骤时才填；没有就填 []，不要为了拆而拆。子项只写简短的标题。

    安排时：
    - 用户让你帮忙排时间（比如「帮我排一下」「安排一下时间」）时，给每件事在合适的日子里排一个合理的时间段：一般在 9:00 到 18:00 之间，避开「已经排了时间的」那些，事和事之间留点空。用户没让你排、也没说时间的，就不要自己加时间。
    - 不要重复加「清单里还没做完的」已经有的事。
    - 一句话里有几件事就拆成几条；只是补充说明的话不要单独成一条。

    note：用一两句话（用户的语言）告诉用户你是怎么安排的，或者哪里拿不准需要他确认。没什么要说的就写一句简短的总结。
    """

    /// 要求 AI 按这个格式回答（JSON Schema）。类型名做成枚举，免得它自己造。
    static func schema(categories: [String]) -> [String: Any] {
        let nullable: (Any) -> [String: Any] = { ["anyOf": [$0, ["type": "null"]]] }
        let category: [String: Any] = categories.isEmpty
            ? ["type": "null", "description": "没有类型，填 null"]
            : nullable(["type": "string", "enum": categories])
        // 子项最多两层（连同待办本身三级）。
        let leaf: [String: Any] = [
            "type": "object",
            "properties": ["title": ["type": "string"]] as [String: Any],
            "required": ["title"],
            "additionalProperties": false,
        ]
        let step: [String: Any] = [
            "type": "object",
            "properties": [
                "title": ["type": "string"],
                "children": ["type": "array", "items": leaf],
            ] as [String: Any],
            "required": ["title", "children"],
            "additionalProperties": false,
        ]
        let task: [String: Any] = [
            "type": "object",
            "properties": [
                "title": ["type": "string", "description": "简短的待办标题"],
                "category": category,
                "urgent": ["type": "boolean"],
                "kind": ["type": "string", "enum": ["plan", "deadline", "todo"]],
                "date": nullable(["type": "string", "description": "YYYY-MM-DD"]),
                "start": nullable(["type": "string", "description": "HH:MM，24 小时制"]),
                "end": nullable(["type": "string", "description": "HH:MM，24 小时制"]),
                "daily": ["type": "boolean"],
                "children": ["type": "array", "items": step, "description": "子项；没有就是空数组"],
            ] as [String: Any],
            "required": ["title", "category", "urgent", "kind", "date", "start", "end", "daily", "children"],
            "additionalProperties": false,
        ]
        return [
            "type": "object",
            "properties": [
                "tasks": ["type": "array", "items": task],
                "note": ["type": "string"],
            ] as [String: Any],
            "required": ["tasks", "note"],
            "additionalProperties": false,
        ]
    }

    private static let weekdays = ["周日", "周一", "周二", "周三", "周四", "周五", "周六"]

    /// 每次都不一样的部分（放在用户消息里）：现在几点、类型、清单里已有的，最后是用户的话。
    static func userMessage(_ text: String, context: PlanContext, calendar: Calendar = DueDate.calendar) -> String {
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .weekday], from: context.now)
        let now = String(format: "%04d-%02d-%02d %@ %02d:%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0,
                         weekdays[((parts.weekday ?? 1) - 1) % 7], parts.hour ?? 0, parts.minute ?? 0)
        var lines = ["现在：\(now)（时区 \(calendar.timeZone.identifier)）"]
        lines.append("类型：" + (context.categories.isEmpty ? "（没有）" : context.categories.joined(separator: "、")))
        if !context.scheduled.isEmpty {
            lines.append("已经排了时间的：")
            lines += context.scheduled.map { "- " + $0 }
        }
        if !context.pending.isEmpty {
            lines.append("清单里还没做完的：")
            lines += context.pending.map { "- " + $0 }
        }
        lines.append("")
        lines.append("我要安排的事：")
        lines.append(text)
        return lines.joined(separator: "\n")
    }

    // MARK: 请求

    /// 这些模型支持服务器端的「被拒时换一个模型重试」（fallbacks）。
    private static let fallbackModels: Set<String> = [
        "claude-opus-5-5", "claude-opus-5", "claude-fable-5-2", "claude-fable-5-1", "claude-sonnet-5-5",
    ]

    /// 老一些的模型不认 effort 参数。
    static func supportsEffort(_ model: String) -> Bool {
        !["claude-3", "haiku-4", "sonnet-4-5", "sonnet-4-0", "opus-4-0", "opus-4-1", "sonnet-4-2", "opus-4-2"]
            .contains { model.contains($0) }
    }

    static func anthropicRequest(settings: AISettings, key: String, text: String, context: PlanContext) throws -> URLRequest {
        let base = settings.baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        guard let url = URL(string: base + "/v1/messages"), url.scheme?.hasPrefix("http") == true else {
            throw AIPlanError.badURL(settings.baseURL)
        }
        let model = settings.model.trimmingCharacters(in: .whitespacesAndNewlines)
        var output: [String: Any] = ["format": ["type": "json_schema", "schema": schema(categories: context.categories)]]
        if supportsEffort(model) { output["effort"] = "medium" }
        var body: [String: Any] = [
            "model": model,
            "max_tokens": 16000,
            "system": instructions,
            "messages": [["role": "user", "content": userMessage(text, context: context)]],
            "output_config": output,
        ]
        var request = URLRequest(url: url, timeoutInterval: 180)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.setValue(key, forHTTPHeaderField: "x-api-key")
        request.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version")
        if fallbackModels.contains(model) {
            // 万一被安全检查拒了，由服务器换一个模型接着做，不用我们再发一次。
            body["fallbacks"] = "default"
            request.setValue("server-side-fallback-2026-07-01", forHTTPHeaderField: "anthropic-beta")
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        return request
    }

    static func openAIRequest(settings: AISettings, key: String, text: String, context: PlanContext,
                              strictSchema: Bool, jsonMode: Bool = true) throws -> URLRequest {
        let base = settings.baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        guard let url = URL(string: base + "/chat/completions"), url.scheme?.hasPrefix("http") == true else {
            throw AIPlanError.badURL(settings.baseURL)
        }
        var system = instructions
        if !strictSchema {
            // 兼容接口不一定支持按 JSON Schema 回答：把格式写进说明里。
            let data = (try? JSONSerialization.data(withJSONObject: schema(categories: context.categories),
                                                    options: [.sortedKeys])) ?? Data()
            system += "\n\n只回答一个 JSON 对象（不要别的文字），格式符合这个 JSON Schema：\n"
                + (String(data: data, encoding: .utf8) ?? "")
        }
        var body: [String: Any] = [
            "model": settings.model.trimmingCharacters(in: .whitespacesAndNewlines),
            "messages": [
                ["role": "system", "content": system],
                ["role": "user", "content": userMessage(text, context: context)],
            ],
        ]
        if strictSchema {
            body["response_format"] = ["type": "json_schema",
                                       "json_schema": ["name": "todo_plan", "strict": true,
                                                       "schema": schema(categories: context.categories)]]
        } else if jsonMode {
            body["response_format"] = ["type": "json_object"]
        }
        var request = URLRequest(url: url, timeoutInterval: 180)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        if !key.isEmpty { request.setValue("Bearer \(key)", forHTTPHeaderField: "authorization") }
        request.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        return request
    }

    // MARK: 读回复

    /// 出错时服务返回的说明（两家的格式都是 {"error": {"message": ...}}）。
    static func errorMessage(_ data: Data) -> String {
        if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let error = object["error"] as? [String: Any], let message = error["message"] as? String { return message }
            if let message = object["error"] as? String { return message }
            if let message = object["message"] as? String { return message }
        }
        return String(String(data: data, encoding: .utf8)?.prefix(300) ?? "")
    }

    static func parseAnthropic(_ data: Data, status: Int) throws -> PlanEnvelope {
        guard (200..<300).contains(status) else { throw AIPlanError.http(status, errorMessage(data)) }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw AIPlanError.badReply("不是 JSON")
        }
        let stop = object["stop_reason"] as? String
        if stop == "refusal" {
            let details = (object["stop_details"] as? [String: Any])?["explanation"] as? String
            throw AIPlanError.refused(details ?? "")
        }
        if stop == "max_tokens" { throw AIPlanError.truncated }
        let blocks = object["content"] as? [[String: Any]] ?? []
        let text = blocks.filter { $0["type"] as? String == "text" }.compactMap { $0["text"] as? String }.joined()
        return try envelope(from: text)
    }

    static func parseOpenAI(_ data: Data, status: Int) throws -> PlanEnvelope {
        guard (200..<300).contains(status) else { throw AIPlanError.http(status, errorMessage(data)) }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choice = (object["choices"] as? [[String: Any]])?.first,
              let message = choice["message"] as? [String: Any] else {
            throw AIPlanError.badReply("没有找到回复内容")
        }
        if let refusal = message["refusal"] as? String, !refusal.isEmpty { throw AIPlanError.refused(refusal) }
        if choice["finish_reason"] as? String == "length" { throw AIPlanError.truncated }
        return try envelope(from: message["content"] as? String ?? "")
    }

    /// 从回复的文字里取出 JSON：容忍前后多了几句话或 ```json 代码块。
    static func envelope(from text: String) throws -> PlanEnvelope {
        var body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let open = body.firstIndex(where: { $0 == "{" || $0 == "[" }),
           let close = body.lastIndex(where: { $0 == "}" || $0 == "]" }), open < close {
            body = String(body[open...close])
        }
        guard !body.isEmpty else { throw AIPlanError.badReply("回复是空的") }
        do {
            return try PlanEnvelope.decode(Data(body.utf8))
        } catch {
            throw AIPlanError.badReply(String(body.prefix(200)))
        }
    }

    // MARK: 发出去

    static func run(settings: AISettings, key: String?, text: String, context: PlanContext,
                    session: URLSession = .shared) async throws -> PlanEnvelope {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { throw AIPlanError.emptyText }
        let apiKey = key?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if settings.provider != .compatible && apiKey.isEmpty { throw AIPlanError.noKey }

        func send(_ request: URLRequest) async throws -> (Data, Int) {
            do {
                let (data, response) = try await session.data(for: request)
                return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
            } catch {
                throw AIPlanError.network(error.localizedDescription)
            }
        }

        switch settings.provider {
        case .claude:
            let (data, status) = try await send(anthropicRequest(settings: settings, key: apiKey, text: clean, context: context))
            return try parseAnthropic(data, status: status)
        case .openai:
            let (data, status) = try await send(openAIRequest(settings: settings, key: apiKey, text: clean,
                                                              context: context, strictSchema: true))
            return try parseOpenAI(data, status: status)
        case .compatible:
            let (data, status) = try await send(openAIRequest(settings: settings, key: apiKey, text: clean,
                                                              context: context, strictSchema: false))
            // 有的服务不认 response_format：去掉它再试一次。
            if status == 400 || status == 422 {
                let (retry, retryStatus) = try await send(openAIRequest(settings: settings, key: apiKey, text: clean,
                                                                        context: context, strictSchema: false, jsonMode: false))
                return try parseOpenAI(retry, status: retryStatus)
            }
            return try parseOpenAI(data, status: status)
        }
    }
}
