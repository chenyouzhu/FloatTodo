import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// 界面状态，以及界面需要调用的窗口级操作（由 AppController 填入）。
final class UIState: ObservableObject {
    @Published var collapsed = false
    @Published var pinned = true
    @Published var launchAtLogin = false

    var toggleCollapsed: () -> Void = {}
    var togglePinned: () -> Void = {}
    var toggleLaunchAtLogin: () -> Void = {}
    var hidePanel: () -> Void = {}
    var openDataFolder: () -> Void = {}
    var quit: () -> Void = {}
    var makeKey: () -> Void = {}
    var releaseKey: () -> Void = {}
    var caretToEnd: () -> Void = {}
    var editServers: () -> Void = {}
    var openSummary: () -> Void = {}
    var openHotKeySettings: () -> Void = {}
    var openSync: () -> Void = {}
    /// 菜单里「同步」后面的状态（没连同步时是空的）。
    @Published var syncLabel = ""
    var toggleDueSound: () -> Void = {}
    /// 打开「AI 安排」窗口；给了文字就直接交给 AI。
    var openPlanner: (String?) -> Void = { _ in }

    // 时间
    /// 现在几点。每分钟、以及有待办到点时更新一次，「今天」「已过期」这些显示跟着它变。
    @Published var now = Date()
    /// 下一条新待办的时间。
    @Published var draftDue: DueDate?
    /// 下一条新待办的时间是安排还是截止。
    @Published var draftKind: DueKind = .plan {
        didSet { draftDue = draftDue.map { TodoItem.normalized($0, kind: draftKind) } }
    }
    /// 正在给哪一条改时间。
    @Published var dueEditing: DueTarget?
    /// 有待办到点了：每次加一，浮窗边框跟着闪。
    @Published var dueFlash = 0
    @Published var dueSound = true

    // 全局快捷键
    /// 每次加一，光标就进到输入栏。
    @Published var focusAdd = 0
    /// 当前的快捷键写法（比如 ⌃⌥⌘T）；没有设就是空的。
    @Published var hotKeyLabel = ""

    // 待办的类型和紧急标记
    /// 只看哪一部分待办。
    @Published var filter: TodoFilter = .all
    /// 下一条新待办默认的类型和紧急标记。
    @Published var draftCategory: String?
    @Published var draftUrgent = false
    /// 是否正在浮窗里改类型（改名、换颜色、新建、删除）。
    @Published var editCategories = false
    /// 调试截图用：让这一条显示鼠标移上去时的按钮。
    var debugHover: UUID?

    // 子项
    /// 正在给哪一条（待办或子项）加子项。
    @Published var subComposer: SubComposerTarget?
    /// 正在输入的子项文字（按 Tab 换位置时带过去）。
    @Published var subDraft = ""
    /// 已完成的待办默认把子项收起来；点开看的记在这里。
    @Published var openDone: Set<UUID> = []

    /// 输入栏上方的一句提示（比如「已安排到周五」），几秒后自己消失。
    @Published private(set) var notice: String?
    private var noticeToken = 0

    func showNotice(_ text: String, seconds: Double = 5) {
        noticeToken += 1
        let token = noticeToken
        notice = text
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
            guard let self, self.noticeToken == token else { return }
            self.notice = nil
        }
    }

    /// 点筛选标签：只看那一部分，新待办也默认归到那里。
    func setFilter(_ value: TodoFilter) {
        filter = value
        switch value {
        case .all:
            draftCategory = nil
            draftUrgent = false
            draftDue = nil
        case .category(let id):
            draftCategory = id
            draftUrgent = false
        case .urgent:
            draftUrgent = true
        case .schedule:
            draftDue = DueDate(Date())
            draftKind = .plan
        }
    }

    /// 类型被删掉后，别再筛选它或把新待办归给它。
    func dropMissingCategories(_ categories: [TodoCategory]) {
        let ids = Set(categories.map { $0.id })
        if case .category(let id) = filter, !ids.contains(id) { filter = .all }
        if let id = draftCategory, !ids.contains(id) { draftCategory = nil }
    }
}

/// 只在本应用内部用来拖动排序的数据类型。
let rowDragType = UTType(exportedAs: "local.floattodo.row")

struct ContentView: View {
    @ObservedObject var store: TodoStore
    @ObservedObject var planner: TimePlannerSource
    @ObservedObject var ai: AIMonitor
    @ObservedObject var system: SystemMonitor
    @ObservedObject var ui: UIState

    @AppStorage("todo.grouped") private var groupByCategory = true
    @State private var newTitle = ""
    @State private var dragging: UUID?
    @State private var flashOpacity = 0.0
    @State private var flashColor = Color.green
    @FocusState private var addFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            HeaderView(store: store, planner: planner, ai: ai, system: system, ui: ui)
            if !ui.collapsed {
                progressLine
                list
                if ui.dueEditing == .draft {
                    DueEditor(due: $ui.draftDue, kind: $ui.draftKind) { ui.dueEditing = nil }
                }
                if let notice = ui.notice {
                    Text(notice)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 14)
                        .padding(.top, 4)
                        .transition(.opacity)
                }
                addField
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .overlay(
            // 有 AI 对话结束（或卡住等你）、或者有待办到点时，浮窗边框闪几下。
            RoundedRectangle(cornerRadius: Layout.corner)
                .strokeBorder(flashColor, lineWidth: 2)
                .opacity(flashOpacity)
                .allowsHitTesting(false)
        )
        .onChange(of: ai.flash) { _, _ in
            flashColor = ai.latestAlert?.alert?.color ?? .green
            pulseBorder()
        }
        .onChange(of: ui.dueFlash) { _, _ in
            flashColor = DueStyle.color(.today)
            pulseBorder()
        }
        .onChange(of: ui.focusAdd) { _, _ in
            // 全局快捷键：光标进到输入栏。
            DispatchQueue.main.async { addFocused = true }
        }
        .onChange(of: store.categories) { _, categories in ui.dropMissingCategories(categories) }
        .onChange(of: store.items) { _, items in
            // 正在改到期时间的那一条被删掉或勾掉了，就把小卡片收起来。
            if case .item(let id) = ui.dueEditing, !items.contains(where: { $0.id == id && !$0.done }) {
                ui.dueEditing = nil
            }
            // 正在加子项的那一条被删掉了，输入框也收起来。
            if let target = ui.subComposer, store.level(of: target.parent) == nil {
                ui.subComposer = nil
                ui.subDraft = ""
            }
        }
        .onExitCommand { ui.releaseKey() }
    }

    private func pulseBorder() {
        flashOpacity = 0
        withAnimation(.easeInOut(duration: 0.45).repeatCount(7, autoreverses: true)) { flashOpacity = 1 }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.4) {
            withAnimation(.easeOut(duration: 0.6)) { flashOpacity = 0 }
        }
    }

    /// 待办以外还有没有别的栏目（AI 对话、TimePlanner）。
    private var hasExtraSections: Bool { planner.isVisible || ai.isVisible || system.isVisible }

    /// 进度条把自己的待办（不算安排在以后的）和 TimePlanner 今天的日程算在一起。
    private var fraction: CGFloat {
        let plannerItems = planner.isVisible ? planner.items : []
        let shown = store.shownItems
        let total = shown.count + plannerItems.count
        let done = shown.filter { $0.done }.count + plannerItems.filter { $0.completed }.count
        return total == 0 ? 0 : CGFloat(done) / CGFloat(total)
    }

    private var progressLine: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Rectangle().fill(Color.primary.opacity(0.08))
                Rectangle().fill(Color.accentColor)
                    .frame(width: geo.size.width * fraction)
            }
        }
        .frame(height: 2)
        .animation(.easeInOut(duration: 0.2), value: fraction)
    }

    @ViewBuilder
    private var list: some View {
        if store.items.isEmpty && !hasExtraSections && !ui.editCategories && ui.filter == .all {
            ZStack {
                // 空白处可以按住拖动整个浮窗。
                WindowDragArea()
                VStack(spacing: 6) {
                    Image(systemName: "checklist")
                        .font(.system(size: 26))
                        .foregroundStyle(.tertiary)
                    Text("还没有待办")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                    Text("在下方输入，回车添加")
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                }
                .allowsHitTesting(false)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            GeometryReader { geo in
                ScrollView {
                    VStack(spacing: 0) {
                        if ai.isVisible {
                            AISection(ai: ai)
                        }
                        if system.isVisible {
                            SystemSection(system: system)
                        }
                        if planner.isVisible {
                            PlannerSection(planner: planner)
                        }
                        if hasExtraSections {
                            sectionLabel(store.items.isEmpty ? "我的待办 · 在下方输入添加" : "我的待办")
                        }
                        todos
                        // 清单下面的空白处可以按住拖动整个浮窗；拖一条待办只是排序，不会带着窗口走。
                        WindowDragArea()
                            .frame(maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
                    }
                    .padding(.vertical, 4)
                    .frame(minHeight: geo.size.height, alignment: .top)
                }
            }
        }
    }

    // MARK: 我的待办

    private var filteringByCategory: Bool {
        if case .category = ui.filter { return true }
        return false
    }

    @ViewBuilder
    private var todos: some View {
        if !store.items.isEmpty || ui.filter != .all || ui.editCategories {
            TodoFilterBar(store: store, ui: ui)
        }
        if ui.editCategories {
            CategoryManager(store: store, ui: ui)
        }
        if ui.filter == .schedule {
            scheduleList
        } else {
            mainList
        }
    }

    /// 平时的清单：最上面是今天的安排（按时间排），下面是普通待办（可以按类型分组），最后是做完的。
    @ViewBuilder
    private var mainList: some View {
        let agenda = store.agenda(filter: ui.filter)
        let pending = store.pending(filter: ui.filter)
        let finished = store.finished(filter: ui.filter)
        // 按类型分组：只看某一个类型时不用再分；一条归了类的都没有时也不用。
        let showGroups = groupByCategory && !filteringByCategory
            && pending.contains { store.category($0.category) != nil }

        if !agenda.isEmpty {
            AgendaHeader(count: agenda.count, now: ui.now, items: agenda)
            ForEach(agenda) { item in
                row(item, showTag: !filteringByCategory, grouped: false, sortable: false)
            }
            if !pending.isEmpty && !showGroups {
                sectionLabel("待办")
            }
        }
        if showGroups {
            ForEach(store.groups(pending)) { group in
                TodoGroupHeader(category: group.category, count: group.items.count)
                ForEach(group.items) { item in
                    row(item, showTag: false, grouped: true)
                }
            }
        } else {
            ForEach(pending) { item in
                row(item, showTag: !filteringByCategory, grouped: filteringByCategory)
            }
        }
        if agenda.isEmpty && pending.isEmpty && finished.isEmpty && ui.filter != .all {
            emptyNote(emptyText)
        }
        if store.laterCount > 0 && ui.filter == .all {
            Button { ui.setFilter(.schedule) } label: {
                Text("以后还安排了 \(store.laterCount) 件，到那天会出现在这里 ›")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 14)
            .padding(.top, 6)
            .help("点一下看全部日程")
        }
        if !finished.isEmpty {
            sectionLabel("已完成 \(finished.count)")
            ForEach(finished) { item in
                row(item, showTag: !filteringByCategory, grouped: false)
            }
        }
    }

    /// 「日程」：所有定了时间的，按日子分开，每天里按时间排。
    @ViewBuilder
    private var scheduleList: some View {
        let days = store.scheduleDays()
        let finished = store.finished(filter: .schedule)
        if days.isEmpty {
            emptyNote("还没有安排。给待办定一个日子或时间（输入时写「@明天 14:00」），就会出现在这里。")
        }
        ForEach(days) { day in
            ScheduleDayHeader(day: day)
            ForEach(day.items) { item in
                row(item, showTag: true, grouped: false, sortable: false)
            }
        }
        if !finished.isEmpty {
            sectionLabel("已完成 \(finished.count)")
            ForEach(finished) { item in
                row(item, showTag: true, grouped: false, sortable: false)
            }
        }
    }

    private func emptyNote(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
    }

    private var emptyText: String {
        switch ui.filter {
        case .urgent: return "没有紧急的待办"
        case .schedule: return "还没有安排"
        default: return "这个类型下没有待办"
        }
    }

    /// 子项展开着没有：已完成的待办默认收起，点开过才显示。
    private func expanded(_ item: TodoItem) -> Bool {
        item.done ? ui.openDone.contains(item.id) : !item.folded
    }

    @ViewBuilder
    private func row(_ item: TodoItem, showTag: Bool, grouped: Bool, sortable: Bool = true) -> some View {
        let category = store.category(item.category)
        RowView(item: item, category: category, showTag: showTag, grouped: grouped,
                store: store, ui: ui, now: ui.now, dragging: $dragging, sortable: sortable, expanded: expanded(item))
        SubItemList(item: item, tint: category?.tint, expanded: expanded(item), store: store, ui: ui)
        if ui.dueEditing == .item(item.id) {
            DueEditor(due: Binding(get: { store.items.first { $0.id == item.id }?.due },
                                   set: { store.setDue(item.id, $0) }),
                      kind: Binding(get: { store.items.first { $0.id == item.id }?.dueKind ?? .plan },
                                    set: { store.setDueKind(item.id, $0) })) {
                withAnimation(.easeInOut(duration: 0.18)) { ui.dueEditing = nil }
            }
        }
    }

    private func sectionLabel(_ text: String) -> some View {
        HStack {
            Text(text)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.tertiary)
            Spacer()
        }
        .padding(.horizontal, 14)
        .padding(.top, 8)
        .padding(.bottom, 2)
    }

    // MARK: 输入栏

    /// 下一条新待办会归到哪个类型。
    private var draftCategory: TodoCategory? { store.category(ui.draftCategory) }

    private var addField: some View {
        HStack(spacing: 6) {
            Button {
                PopupMenu.show(PopupMenu.categoryItems(store.categories, current: draftCategory?.id,
                                                       choose: { ui.draftCategory = $0 },
                                                       manage: { ui.editCategories = true }))
            } label: {
                HStack(spacing: 4) {
                    if let category = draftCategory {
                        Circle().fill(category.tint).frame(width: 7, height: 7)
                        Text(category.name)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(Color.primary.opacity(0.8))
                            .lineLimit(1)
                    } else {
                        Image(systemName: "tag")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(minWidth: 14, minHeight: 18)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .fixedSize()
            .help(draftCategory.map { "新待办会归到「\($0.name)」，点击更改" } ?? "给新待办选一个类型")
            .accessibilityLabel("新待办的类型")

            TextField("添加待办，回车确认", text: $newTitle)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .focused($addFocused)
                .onSubmit { submit() }
                .onKeyPress(.return, phases: .down) { press in
                    // ⌘↩：把这句话交给 AI，让它拆成几条、排好时间。
                    guard press.modifiers.contains(.command) else { return .ignored }
                    askAI()
                    return .handled
                }
                .help("开头或结尾写「#类型名」归类、「!!」标为紧急、「@明天 14:00」安排时间、「@周五前」定截止日期。"
                      + "一次说好几件事的话按 ⌘↩ 交给 AI 安排")

            Button { askAI() } label: {
                Image(systemName: "sparkles")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.tertiary)
                    .frame(width: 18, height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("AI 安排：一次说好几件事，让 AI 拆成待办、排好时间（⌘↩）")
            .accessibilityLabel("AI 安排")

            Button {
                PopupMenu.show(PopupMenu.dueItems(current: ui.draftDue, kind: ui.draftKind, now: Date(), choose: { due in
                    ui.draftDue = due.map { TodoItem.normalized($0, kind: ui.draftKind) }
                    if due == nil, ui.dueEditing == .draft { ui.dueEditing = nil }
                }, chooseKind: { kind in
                    ui.draftKind = kind
                }, custom: {
                    if ui.draftDue == nil { ui.draftDue = DueDate(Date()) }
                    ui.dueEditing = .draft
                }))
            } label: {
                HStack(spacing: 3) {
                    if let due = ui.draftDue {
                        Image(systemName: DueStyle.symbol(due, kind: ui.draftKind))
                            .font(.system(size: 9.5, weight: .semibold))
                        Text((ui.draftKind == .deadline ? "截止 " : "") + due.label(now: ui.now))
                            .font(.system(size: 11, weight: .medium))
                            .lineLimit(1)
                    } else {
                        Image(systemName: "calendar")
                            .font(.system(size: 11, weight: .semibold))
                    }
                }
                .foregroundStyle(ui.draftDue == nil ? AnyShapeStyle(.tertiary) : AnyShapeStyle(DueStyle.color(.today)))
                .frame(minWidth: 18, minHeight: 18)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .fixedSize()
            .help(ui.draftDue.map { (ui.draftKind == .deadline ? "新待办的截止日期：" : "新待办安排在：") + "\($0.label(now: ui.now))，点击更改" }
                  ?? "给新待办安排一个时间")
            .accessibilityLabel("新待办的时间")

            Button {
                ui.draftUrgent.toggle()
            } label: {
                Image(systemName: ui.draftUrgent ? "flag.fill" : "flag")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(ui.draftUrgent ? AnyShapeStyle(TagStyle.urgent) : AnyShapeStyle(.tertiary))
                    .frame(width: 18, height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(ui.draftUrgent ? "新待办会标为紧急，点击取消" : "把新待办标为紧急")
            .accessibilityLabel("新待办标为紧急")
        }
        .padding(.leading, 10)
        .padding(.trailing, 7)
        .padding(.vertical, 7)
        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
        .padding(8)
    }

    private func submit() {
        let added = store.add(newTitle, category: draftCategory?.id, urgent: ui.draftUrgent,
                              due: ui.draftDue, dueKind: ui.draftKind)
        newTitle = ""
        addFocused = true
        guard let added else { return }
        // 新加的这条在当前筛选下看不到的话，回到「全部」，免得以为没加上。
        if !store.matches(added, ui.filter) { ui.filter = .all }
        if ui.filter != .urgent { ui.draftUrgent = false }
        // 安排在以后的，现在清单里还看不到：说一声。
        if !store.isShown(added, filter: ui.filter), let due = added.due {
            ui.showNotice("已安排到\(due.label(now: ui.now))，到那天会出现在清单里。点上面的「日程」可以看全部安排。")
        }
        // 时间和小旗一样只管一条；正在看「日程」时，下一条还是默认今天。
        if ui.dueEditing == .draft { ui.dueEditing = nil }
        ui.draftDue = ui.filter == .schedule ? DueDate(Date()) : nil
        ui.draftKind = .plan
    }

    /// 把输入栏里的话交给 AI 安排（没写东西就只打开窗口）。
    private func askAI() {
        let text = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        ui.openPlanner(text.isEmpty ? nil : text)
        if !text.isEmpty { newTitle = "" }
    }
}

// MARK: - 标题栏

struct HeaderView: View {
    @ObservedObject var store: TodoStore
    @ObservedObject var planner: TimePlannerSource
    @ObservedObject var ai: AIMonitor
    @ObservedObject var system: SystemMonitor
    @ObservedObject var ui: UIState
    @AppStorage("todo.grouped") private var groupByCategory = true

    /// 收起时，没看过的 AI 提醒优先显示在标题上。
    private var collapsedAlert: AIRow? { ui.collapsed && ai.isVisible ? ai.latestAlert : nil }
    /// 收起时，已经过期的待办排在其它事情前面显示。
    private var collapsedOverdue: TodoItem? {
        ui.collapsed && collapsedAlert == nil ? store.overdue(ui.now).first : nil
    }
    private var plannerItems: [PlannerItem] { planner.isVisible ? planner.items : [] }
    private var totalCount: Int { store.shownItems.count + plannerItems.count }
    private var doneCount: Int { store.shownItems.filter { $0.done }.count + plannerItems.filter { $0.completed }.count }

    var body: some View {
        HStack(spacing: 6) {
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(collapsedAlert?.alert?.color
                                 ?? (collapsedOverdue == nil ? Color.primary : DueStyle.color(.overdue)))
                .lineLimit(1)
                .truncationMode(.tail)
                .allowsHitTesting(false)
            Spacer(minLength: 4)
            AIBadge(ai: ai)
            Text("\(doneCount)/\(totalCount)")
                .font(.system(size: 11, weight: .medium).monospacedDigit())
                .foregroundStyle(.secondary)
                .allowsHitTesting(false)
            Button { ui.toggleCollapsed() } label: {
                Image(systemName: ui.collapsed ? "chevron.down" : "chevron.up")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(ui.collapsed ? "展开" : "收起")
            .accessibilityLabel(ui.collapsed ? "展开" : "收起")
            Menu {
                Button("清除已完成") { withAnimation { store.clearCompleted() } }
                Toggle("待办按类型分组显示", isOn: $groupByCategory)
                Button(ui.editCategories ? "收起类型设置" : "管理待办类型…") {
                    if ui.collapsed { ui.toggleCollapsed() }
                    ui.editCategories.toggle()
                }
                Toggle("待办到点时响一声", isOn: Binding(get: { ui.dueSound }, set: { _ in ui.toggleDueSound() }))
                Button("每周小结…") { ui.openSummary() }
                Button("AI 安排…") { ui.openPlanner(nil) }
                Button(ui.syncLabel.isEmpty ? "同步（手机、电脑）…" : "同步（\(ui.syncLabel)）…") { ui.openSync() }
                Divider()
                Button(ui.hotKeyLabel.isEmpty ? "全局快捷键…" : "全局快捷键（\(ui.hotKeyLabel)）…") { ui.openHotKeySettings() }
                Toggle("始终置顶", isOn: Binding(get: { ui.pinned }, set: { _ in ui.togglePinned() }))
                Toggle("开机自动启动", isOn: Binding(get: { ui.launchAtLogin }, set: { _ in ui.toggleLaunchAtLogin() }))
                if TimePlannerSource.isInstalled {
                    Toggle("显示 TimePlanner 今日日程", isOn: $planner.enabled)
                }
                if ai.isAvailable {
                    Toggle("显示 AI 对话（Claude / Codex / Antigravity）", isOn: $ai.enabled)
                    Toggle("AI 对话结束时响一声", isOn: $ai.soundEnabled)
                }
                Toggle("显示资源监控（本机和服务器）", isOn: $system.enabled)
                Button("编辑服务器列表…") { ui.editServers() }
                Divider()
                Button("打开数据文件夹") { ui.openDataFolder() }
                Button("隐藏浮窗") { ui.hidePanel() }
                Button("退出浮窗待办") { ui.quit() }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 12, weight: .semibold))
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("更多")
        }
        .padding(.leading, 14)
        .padding(.trailing, 8)
        .frame(height: Layout.headerHeight)
        .background(WindowDragArea(onDoubleClick: { ui.toggleCollapsed() }))
    }

    /// 展开时显示今天的日期；收起时显示下一条要做的事。
    private var title: String {
        if let alert = collapsedAlert, let kind = alert.alert {
            return "\(alert.tool.displayName) \(kind.word)：\(alert.title)"
        }
        if let late = collapsedOverdue { return "已过期：\(late.title)" }
        if ui.collapsed {
            // 今天的安排：正在做的，或者下一件定了几点的。
            let agenda = store.agenda()
            if let current = agenda.first(where: { $0.dueState(ui.now) == .now }) {
                return "现在：\(current.title)"
            }
            if let next = agenda.first(where: { $0.due?.hasTime == true && $0.dueState(ui.now) == .today }),
               let time = next.due?.timeText {
                return "\(time) \(next.title)"
            }
            if let next = plannerItems.first(where: { !$0.completed }) {
                return next.timeLabel == "全天" ? next.title : "\(next.timeLabel) \(next.title)"
            }
            if let next = agenda.first ?? store.pending().first { return next.title }
            if totalCount > 0 { return "全部完成" }
        }
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "M月d日 EEE"
        return f.string(from: Date())
    }
}

// MARK: - TimePlanner 今日日程（只读）

struct PlannerSection: View {
    @ObservedObject var planner: TimePlannerSource
    @AppStorage("fold.planner") private var folded = false

    var body: some View {
        VStack(spacing: 0) {
            FoldHeader(title: headerText, folded: $folded) {
                Button { planner.openApp() } label: {
                    Image(systemName: "arrow.up.forward.app")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.tertiary)
                        .frame(width: 18, height: 14)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("打开 TimePlanner。" + updatedText)
                .accessibilityLabel("打开 TimePlanner")
            }

            if folded {
                EmptyView()
            } else if planner.status == .waiting {
                note("在等系统放行：请在系统弹出的询问里点「允许」，让浮窗待办读取 TimePlanner 的日程。")
            } else if case .unreadable(let reason) = planner.status {
                note(reason + "。不需要这一栏的话，可以在右上角菜单里关掉。")
            } else if planner.items.isEmpty {
                note("今天没有日程")
            } else {
                ForEach(planner.items) { item in
                    PlannerRow(item: item, open: { planner.openApp() })
                }
            }
        }
    }

    private var headerText: String {
        var text = "TimePlanner 今日"
        if !planner.items.isEmpty { text += " · \(planner.doneCount)/\(planner.items.count)" }
        if planner.isStale { text += " · 数据较旧" }
        return text
    }

    private var updatedText: String {
        guard let date = planner.generatedAt else { return "" }
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "M月d日 HH:mm"
        return "数据更新于 \(f.string(from: date))。TimePlanner 开着的时候才会更新。"
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14)
            .padding(.vertical, 5)
    }
}

struct PlannerRow: View {
    let item: PlannerItem
    let open: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: open) {
            HStack(alignment: .top, spacing: 8) {
                // TimePlanner 里这条日程的颜色
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(Color(argbHex: item.colorHex) ?? Color.accentColor)
                    // TimePlanner 的颜色多是很浅的粉彩色，加一圈细边，浅色模式下也看得见。
                    .overlay(RoundedRectangle(cornerRadius: 2).strokeBorder(Color.primary.opacity(0.18), lineWidth: 0.5))
                    .frame(width: 4, height: 14)
                    .frame(width: 18, height: 18)
                Text(item.timeLabel)
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .fixedSize()
                    .frame(minWidth: 34, alignment: .leading)
                    .padding(.top, 2)
                Text(item.title)
                    .font(.system(size: 13))
                    .strikethrough(item.completed)
                    .lineLimit(4)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 1)
                if item.completed {
                    Image(systemName: "checkmark")
                        .font(.system(size: 9, weight: .bold))
                        .frame(width: 14, height: 18)
                }
            }
            .opacity(item.completed ? 0.45 : 1)
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 6)
                    .fill(Color.primary.opacity(hovering ? 0.06 : 0))
                    .padding(.horizontal, 4)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("这是 TimePlanner 里的日程，点一下去 TimePlanner 里查看或勾选")
    }
}

extension Color {
    /// "#AARRGGBB" 或 "#RRGGBB"
    init?(argbHex: String?) {
        guard var hex = argbHex?.trimmingCharacters(in: .whitespaces), hex.hasPrefix("#") else { return nil }
        hex.removeFirst()
        guard hex.count == 6 || hex.count == 8, let value = UInt64(hex, radix: 16) else { return nil }
        let a = hex.count == 8 ? Double((value >> 24) & 0xFF) / 255 : 1
        self.init(.sRGB,
                  red: Double((value >> 16) & 0xFF) / 255,
                  green: Double((value >> 8) & 0xFF) / 255,
                  blue: Double(value & 0xFF) / 255,
                  opacity: a)
    }
}
