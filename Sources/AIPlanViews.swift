import SwiftUI
import AppKit

// 「AI 安排」窗口：写一段话 → AI 拆成待办、排好时间 → 看一眼、勾选 → 加进浮窗。

/// AI 拆出来的一条，加一个「要不要」的勾。
struct PlanDraft: Identifiable, Equatable {
    var id = UUID()
    var task: PlannedTask
    var include = true
}

final class PlanSession: ObservableObject {
    enum Phase: Equatable {
        case idle
        case running
        case failed(String)
        case done
    }

    @Published var text = ""
    @Published var settings: AISettings
    @Published private(set) var phase: Phase = .idle
    @Published var drafts: [PlanDraft] = []
    @Published private(set) var note: String?
    /// 加进去以后的一句话（「已加入 3 条」）。
    @Published private(set) var added: String?
    @Published private(set) var hasKey = false
    @Published var showSettings = false
    @Published var keyInput = ""
    @Published private(set) var keyMessage: String?

    let store: TodoStore
    private let defaults: UserDefaults
    private let keychainService: String
    /// 调试用：不读钥匙串，直接用这个 Key；也可以把接口地址换成本机的模拟服务。
    private let testKey: String?
    private let testEndpoint: String?
    private var task: Task<Void, Never>?
    /// 加完以后告诉浮窗（显示一句提示）。
    var onAdded: ([TodoItem]) -> Void = { _ in }

    init(store: TodoStore, defaults: UserDefaults, keychainService: String,
         testKey: String? = nil, testEndpoint: String? = nil) {
        self.store = store
        self.defaults = defaults
        self.keychainService = keychainService
        self.testKey = testKey
        self.testEndpoint = testEndpoint
        settings = AISettings.load(defaults)
        refreshKey()
        showSettings = !hasKey && settings.provider != .compatible
    }

    var isRunning: Bool { phase == .running }
    /// 界面自测用：启动时给了调试用的 Key（--ai-key），可以真的发请求。
    var canRunForTest: Bool { testKey != nil }
    var selectedCount: Int { drafts.filter { $0.include && !$0.task.title.trimmingCharacters(in: .whitespaces).isEmpty }.count }

    private var effectiveSettings: AISettings {
        var value = settings
        if let testEndpoint { value.baseURL = testEndpoint }
        return value
    }

    private func refreshKey() {
        hasKey = testKey != nil || AIKeychain.read(settings.provider, service: keychainService) != nil
    }

    func setProvider(_ provider: AIProvider) {
        guard provider != settings.provider else { return }
        let include = settings.includeContext
        settings = AISettings.load(provider, defaults: defaults)
        settings.includeContext = include
        settings.save(defaults)
        keyInput = ""
        keyMessage = nil
        refreshKey()
    }

    func saveSettings() {
        settings.save(defaults)
    }

    func restoreDefaults() {
        settings.model = settings.provider.defaultModel
        settings.baseURL = settings.provider.defaultBaseURL
        settings.save(defaults)
    }

    func saveKey() {
        let clean = keyInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        if AIKeychain.save(clean, for: settings.provider, service: keychainService) {
            keyInput = ""
            keyMessage = "已存进钥匙串。"
            showSettings = false
        } else {
            keyMessage = "没存上，再试一次。"
        }
        refreshKey()
    }

    func removeKey() {
        AIKeychain.save(nil, for: settings.provider, service: keychainService)
        keyMessage = "已删掉。"
        refreshKey()
    }

    /// 把写的话交给 AI。
    func run() {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, !isRunning else { return }
        settings.save(defaults)
        let settings = effectiveSettings
        let key = testKey ?? AIKeychain.read(settings.provider, service: keychainService)
        let context = PlanContext.from(store, now: Date(), include: settings.includeContext)
        phase = .running
        added = nil
        note = nil
        task = Task { @MainActor [weak self] in
            let outcome: Result<PlanEnvelope, Error>
            do {
                outcome = .success(try await AIPlanner.run(settings: settings, key: key, text: clean, context: context))
            } catch {
                outcome = .failure(error)
            }
            guard !Task.isCancelled else { return }
            self?.finish(outcome)
        }
    }

    private func finish(_ outcome: Result<PlanEnvelope, Error>) {
        task = nil
        switch outcome {
        case .success(let result):
            show(result)
        case .failure(let error):
            phase = .failed((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
            if case AIPlanError.noKey = error { showSettings = true }
        }
    }

    /// 显示 AI 拆出来的结果（截图时也用它放一份示例）。
    func show(_ result: PlanEnvelope) {
        showSettings = false
        drafts = result.tasks.map { PlanDraft(task: $0) }
        note = result.note?.trimmingCharacters(in: .whitespacesAndNewlines)
        phase = .done
        if result.tasks.isEmpty && (note ?? "").isEmpty { note = "AI 没有拆出待办。换个说法再试试。" }
    }

    /// 从浮窗的输入栏打开：带着写好的话，直接开始问。
    func start(with text: String?) {
        guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !isRunning else { return }
        self.text = text
        if hasKey || settings.provider == .compatible || testKey != nil { run() }
    }

    func cancel() {
        task?.cancel()
        task = nil
        if isRunning { phase = .idle }
    }

    /// 把勾上的加进清单。
    func apply() {
        let chosen = drafts.filter { $0.include }.map { $0.task }
        let items = store.add(planned: chosen)
        guard !items.isEmpty else { return }
        let later = items.filter { $0.isLater(Date()) }.count
        added = "已加入 \(items.count) 条" + (later > 0 ? "，其中 \(later) 条安排在以后，到那天才出现在清单里" : "") + "。"
        drafts = []
        note = nil
        text = ""
        phase = .idle
        onAdded(items)
    }

    func clearResult() {
        drafts = []
        note = nil
        phase = .idle
    }
}

extension PlanSession {
    /// 截图用的示例。
    static let demoText = "明天上午跑 Western，下午两点到四点组会；周五前把第二轮审稿意见回了；实验用品快用完了，记得订抗体（β-actin 和 HRP 二抗）、枪头；每天整理实验记录。"

    static func demoResult(now: Date, calendar: Calendar = DueDate.calendar) -> PlanEnvelope {
        func day(_ offset: Int) -> String {
            DueDate(now, calendar: calendar).adding(days: offset).string
        }
        let today = DueDate(now, calendar: calendar)
        let weekday = calendar.component(.weekday, from: today.startOfDay(calendar))
        let toFriday = (6 - weekday + 7) % 7
        return PlanEnvelope(tasks: [
            PlannedTask(title: "跑 Western blot", category: "实验", urgent: false, kind: "plan",
                        date: day(1), start: "09:00", end: "12:00"),
            PlannedTask(title: "组会", category: nil, kind: "plan", date: day(1), start: "14:00", end: "16:00"),
            PlannedTask(title: "回复第二轮审稿意见", category: "文章", urgent: true, kind: "deadline",
                        date: day(toFriday == 0 ? 7 : toFriday)),
            PlannedTask(title: "订实验用品", category: "实验", kind: "todo",
                        children: [PlannedStep(title: "抗体", children: [PlannedStep(title: "β-actin"), PlannedStep(title: "HRP 二抗")]),
                                   PlannedStep(title: "枪头")]),
            PlannedTask(title: "整理实验记录", category: "实验", kind: "todo", daily: true),
        ], note: "明天上午留给 Western，下午是组会；审稿意见按截止日期放着，一直显示；订实验用品不定时间，记得这两天下单。")
    }
}

struct PlanView: View {
    @ObservedObject var session: PlanSession
    @FocusState private var editorFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            input
                .padding(14)
            Divider()
            ScrollView {
                result
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            footer
        }
        .frame(minWidth: 400, idealWidth: 440, maxWidth: 700, minHeight: 420, idealHeight: 560, maxHeight: .infinity)
        .onAppear { DispatchQueue.main.async { editorFocused = true } }
    }

    // MARK: 写要做的事

    private var input: some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack(alignment: .topLeading) {
                TextEditor(text: $session.text)
                    .font(.system(size: 13))
                    .scrollContentBackground(.hidden)
                    .focused($editorFocused)
                    .frame(minHeight: 84, maxHeight: 140)
                    .onKeyPress(.return, phases: .down) { press in
                        guard press.modifiers.contains(.command) else { return .ignored }
                        session.run()
                        return .handled
                    }
                if session.text.isEmpty {
                    Text("说说接下来要做的事，比如：\n明天上午跑 Western，下午两点到四点组会；周五前把第二轮审稿意见回了；每天记得整理实验记录。帮我把明天的事排一下时间。")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.tertiary)
                        .padding(.horizontal, 5)
                        .allowsHitTesting(false)
                }
            }
            .padding(6)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.05)))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5))

            HStack(spacing: 8) {
                Toggle("带上清单里已有的安排", isOn: Binding(get: { session.settings.includeContext },
                                                    set: { session.settings.includeContext = $0; session.saveSettings() }))
                    .toggleStyle(.checkbox)
                    .font(.system(size: 11.5))
                    .help("把已经排了时间的事和还没做完的待办标题一起发给 AI，它就能避开已经占用的时间、不重复加。")
                Spacer()
                if session.isRunning {
                    ProgressView().controlSize(.small)
                    Button("取消") { session.cancel() }
                        .controlSize(.small)
                }
                Button {
                    session.run()
                } label: {
                    Label("让 AI 安排", systemImage: "sparkles")
                }
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(session.isRunning || session.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .help("⌘↩")
            }
        }
    }

    // MARK: AI 的回答

    @ViewBuilder
    private var result: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let added = session.added {
                Label(added, systemImage: "checkmark.circle.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(.green)
            }
            switch session.phase {
            case .idle where session.drafts.isEmpty && session.added == nil:
                Text("AI 会把你说的拆成一条条待办，标好类型、紧急和时间。加进清单之前你可以先看一遍、改标题、去掉不要的。")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            case .running:
                Text("正在问 \(session.settings.provider.shortTitle)（\(session.settings.model)）…")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            case .failed(let message):
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            default:
                EmptyView()
            }
            if let note = session.note, !note.isEmpty {
                Text(note)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !session.drafts.isEmpty {
                VStack(spacing: 2) {
                    ForEach($session.drafts) { $draft in
                        PlanDraftRow(draft: $draft, store: session.store)
                    }
                }
                HStack {
                    Button("去掉这些") { session.clearResult() }
                        .controlSize(.small)
                    Spacer()
                    Button("加进浮窗（\(session.selectedCount) 条）") { session.apply() }
                        .buttonStyle(.borderedProminent)
                        .disabled(session.selectedCount == 0)
                }
                .padding(.top, 4)
            }
        }
    }

    // MARK: 用哪家 AI

    private var footer: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: session.hasKey || session.settings.provider == .compatible ? "checkmark.seal" : "key")
                    .font(.system(size: 11))
                    .foregroundStyle(session.hasKey ? AnyShapeStyle(.green) : AnyShapeStyle(.secondary))
                Text("\(session.settings.provider.shortTitle) · \(session.settings.model)"
                     + (session.hasKey || session.settings.provider == .compatible ? "" : " · 还没填 Key"))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                Button(session.showSettings ? "收起设置" : "设置…") {
                    withAnimation(.easeInOut(duration: 0.15)) { session.showSettings.toggle() }
                }
                .buttonStyle(.plain)
                .font(.system(size: 11))
                .foregroundStyle(Color.accentColor)
            }
            if session.showSettings { settings }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var settings: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("用哪家", selection: Binding(get: { session.settings.provider }, set: { session.setProvider($0) })) {
                ForEach(AIProvider.allCases) { provider in
                    Text(provider.title).tag(provider)
                }
            }
            .pickerStyle(.menu)
            .fixedSize()

            HStack(spacing: 6) {
                SecureField(session.hasKey ? "已存好 Key；要换的话粘贴新的" : "粘贴 API Key", text: $session.keyInput)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { session.saveKey() }
                Button("保存") { session.saveKey() }
                    .disabled(session.keyInput.trimmingCharacters(in: .whitespaces).isEmpty)
                if session.hasKey {
                    Button("删掉") { session.removeKey() }
                }
            }
            .controlSize(.small)
            Text(session.settings.provider.keyHint + " Key 只存在这台 Mac 的钥匙串里。" + (session.keyMessage ?? ""))
                .font(.system(size: 10.5))
                .foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 6) {
                Text("模型").font(.system(size: 11)).frame(width: 30, alignment: .leading)
                TextField(session.settings.provider.defaultModel, text: $session.settings.model)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { session.saveSettings() }
            }
            .controlSize(.small)
            if session.settings.provider != .claude {
                HStack(spacing: 6) {
                    Text("地址").font(.system(size: 11)).frame(width: 30, alignment: .leading)
                    TextField(session.settings.provider.defaultBaseURL, text: $session.settings.baseURL)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { session.saveSettings() }
                }
                .controlSize(.small)
            }
            HStack {
                Text(providerNote)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("恢复默认") { session.restoreDefaults() }
                    .controlSize(.small)
            }
        }
        .onChange(of: session.settings.model) { _, _ in session.saveSettings() }
        .onChange(of: session.settings.baseURL) { _, _ in session.saveSettings() }
    }

    private var providerNote: String {
        let privacy = "会把你写的这段话、类型名"
            + (session.settings.includeContext ? "、清单里已有的安排和待办标题" : "")
            + "发给所选的服务。"
        switch session.settings.provider {
        case .claude:
            return privacy + "想用别的 Claude 模型，把模型改成比如 claude-sonnet-5-5、claude-fable-5-2。"
        case .openai:
            return privacy
        case .compatible:
            return privacy + "DeepSeek、Kimi、通义这类，以及本机的 Ollama（地址填 http://localhost:11434/v1）都可以。"
        }
    }
}

/// 子项摊成一行一行（带缩进几层）。
private func stepLines(_ list: [PlannedStep], depth: Int) -> [(title: String, depth: Int)] {
    list.flatMap { [($0.title, depth)] + stepLines($0.children ?? [], depth: depth + 1) }
}

/// 预览里的一条：勾选、可以改的标题、类型、时间、紧急，下面列出子项。
struct PlanDraftRow: View {
    @Binding var draft: PlanDraft
    let store: TodoStore

    private var category: TodoCategory? {
        draft.task.category.flatMap { name in store.categories.first { $0.name.lowercased() == name.lowercased() } }
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Toggle("", isOn: $draft.include)
                .toggleStyle(.checkbox)
                .labelsHidden()
            VStack(alignment: .leading, spacing: 2) {
                TextField("标题", text: $draft.task.title, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .lineLimit(1...3)
                HStack(spacing: 6) {
                    let resolved = draft.task.resolved(now: Date())
                    Label(draft.task.timeLabel(now: Date()),
                          systemImage: resolved.due.map { DueStyle.symbol($0, kind: resolved.kind) } ?? "tray")
                        .font(.system(size: 10.5).monospacedDigit())
                        .foregroundStyle(resolved.due == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(Color.orange))
                    if let category {
                        CategoryPill(category: category)
                    } else if let name = draft.task.category {
                        Text(name + "（没有这个类型）")
                            .font(.system(size: 10))
                            .foregroundStyle(.tertiary)
                    }
                    if draft.task.urgent == true {
                        Image(systemName: "flag.fill")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(TagStyle.urgent)
                    }
                    if draft.task.daily == true {
                        Image(systemName: "repeat")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(Color.accentColor)
                    }
                }
                // 子项：加进去以后在浮窗里还能改。
                ForEach(Array(stepLines(draft.task.children ?? [], depth: 0).enumerated()), id: \.offset) { _, line in
                    Text("◦ " + line.title)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .padding(.leading, CGFloat(line.depth) * 14)
                }
            }
            .opacity(draft.include ? 1 : 0.45)
        }
        .padding(.vertical, 4)
        .padding(.horizontal, 6)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.04)))
    }
}
