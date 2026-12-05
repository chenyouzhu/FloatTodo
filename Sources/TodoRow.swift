import SwiftUI
import AppKit
import UniformTypeIdentifiers

// MARK: - 一行待办

struct RowView: View {
    let item: TodoItem
    /// 这一条的类型（没有就是未分类）。
    let category: TodoCategory?
    /// 行尾要不要写出类型名（按类型分组显示时，标题已经写了，就不用）。
    let showTag: Bool
    /// 排序时是不是只在同一类型里移动（按类型分组显示，或正在只看某一类型时）。
    let grouped: Bool
    let store: TodoStore
    let ui: UIState
    /// 现在几点（时间的显示跟着它变）。
    let now: Date
    @Binding var dragging: UUID?
    /// 能不能手动排序（按时间排的「今天的安排」「日程」里不能）。
    var sortable = true
    /// 子项展开着没有。
    var expanded = true

    @State private var editing = false
    @State private var draft = ""
    @State private var hovering = false
    @FocusState private var focused: Bool

    private var showActions: Bool { (hovering || ui.debugHover == item.id) && !editing }

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Button {
                withAnimation(.easeInOut(duration: 0.18)) { store.toggle(item.id) }
            } label: {
                Image(systemName: item.done ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 15))
                    .foregroundStyle(checkStyle)
                    .frame(width: 18, height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(item.done ? "标记为未完成" : "标记为完成")
            .accessibilityLabel(item.done ? "标记为未完成" : "标记为完成")

            VStack(alignment: .leading, spacing: 1) {
                titleView
                if item.due != nil || !item.children.isEmpty {
                    // 时间和子项进度放一行；放不下就各占一行，时间不被挤成省略号。
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 6) { metaLine }
                        VStack(alignment: .leading, spacing: 2) { metaLine }
                    }
                }
            }
            .padding(.top, 1)

            status
                .frame(minWidth: 40, minHeight: 18, alignment: .trailing)
                .opacity(showActions ? 0 : 1)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .background(alignment: .leading) {
            // 类型的颜色：行最左边的一条色带。
            if let category {
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(category.tint)
                    .frame(width: 3)
                    .padding(.vertical, 2)
                    .padding(.leading, 6)
                    .opacity(item.done ? 0.4 : 1)
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(Color.primary.opacity(hovering ? 0.06 : 0))
                .padding(.horizontal, 4)
        )
        .overlay(alignment: .topTrailing) {
            if showActions { actions }
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .contextMenu { menuItems }
        .onDrag {
            dragging = item.id
            let provider = NSItemProvider()
            let payload = item.id.uuidString.data(using: .utf8)
            provider.registerDataRepresentation(forTypeIdentifier: rowDragType.identifier,
                                                visibility: .ownProcess) { completion in
                completion(payload, nil)
                return nil
            }
            // 顺便带上文字，这样可以把一条待办拖进别的应用。
            provider.registerObject(item.title as NSString, visibility: .all)
            return provider
        }
        .onDrop(of: sortable ? [rowDragType] : [],
                delegate: RowDropDelegate(target: item.id, store: store, grouped: grouped, dragging: $dragging))
    }

    @ViewBuilder
    private var metaLine: some View {
        if let due = item.due {
            Button { showDueMenu() } label: {
                DueLabel(due: due, kind: item.dueKind, now: now, done: item.done)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(item.done)
            .help(item.done ? "" : (item.dueKind == .deadline ? "截止日期，点击更改" : "安排的时间，点击更改"))
        }
        if !item.children.isEmpty {
            let progress = item.subProgress
            SubProgressButton(done: progress.done, total: progress.total, expanded: expanded) { toggleExpanded() }
        }
    }

    /// 勾选圆圈跟着类型的颜色走；未分类的保持原样。
    private var checkStyle: AnyShapeStyle {
        if let category { return AnyShapeStyle(category.tint) }
        return item.done ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.secondary)
    }

    @ViewBuilder
    private var titleView: some View {
        if editing {
            TextField("", text: $draft, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .lineLimit(1...6)
                .focused($focused)
                .onSubmit { commit() }
                .onExitCommand { cancelEdit() }
                .onChange(of: focused) { _, isFocused in
                    if !isFocused { commit() }
                }
                .onAppear {
                    DispatchQueue.main.async {
                        focused = true
                        // 默认会全选文字，一打字就把原来的内容冲掉；改成把光标放到末尾。
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { ui.caretToEnd() }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            Text(item.title)
                .font(.system(size: 13))
                .strikethrough(item.done)
                // 毛玻璃背景上「次要颜色」依然很亮，所以已完成的用透明度压暗，保证一眼能分清。
                .opacity(item.done ? 0.45 : 1)
                .lineLimit(6)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture { beginEdit() }
                .help(item.done ? "" : "点击修改，拖动排序")
        }
    }

    /// 行尾平时显示的状态：类型、紧急、每天重复。
    @ViewBuilder
    private var status: some View {
        HStack(spacing: 2) {
            if showTag, let category {
                CategoryPill(category: category)
                    .opacity(item.done ? 0.5 : 1)
                    .padding(.trailing, 2)
            }
            if item.urgent {
                Image(systemName: "flag.fill")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(TagStyle.urgent)
                    .frame(width: 16, height: 18)
                    .opacity(item.done ? 0.4 : 1)
                    .help("紧急")
                    .accessibilityLabel("紧急")
            }
            if item.daily {
                Image(systemName: "repeat")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 16, height: 18)
                    .help("每天重复")
                    .accessibilityLabel("每天重复")
            }
        }
        .fixedSize()
    }

    /// 鼠标移上来时，盖在行尾的一排按钮。
    private var actions: some View {
        HStack(spacing: 1) {
            if !item.done {
                iconButton("plus", tint: nil, help: "添加子项") { ui.beginSubItem(under: item.id, store: store) }
                iconButton(item.urgent ? "flag.fill" : "flag", tint: item.urgent ? TagStyle.urgent : nil,
                           help: item.urgent ? "取消紧急" : "标为紧急") {
                    withAnimation(.easeInOut(duration: 0.18)) { store.setUrgent(item.id, !item.urgent) }
                }
                iconButton(category == nil ? "tag" : "tag.fill", tint: category?.tint,
                           help: category.map { "类型：\($0.name)，点击更改" } ?? "选择类型") {
                    PopupMenu.show(PopupMenu.categoryItems(store.categories, current: category?.id, choose: { id in
                        withAnimation(.easeInOut(duration: 0.18)) { store.setCategory(item.id, id) }
                    }, manage: { ui.editCategories = true }))
                }
                iconButton(item.due == nil ? "calendar" : "calendar.badge.clock",
                           tint: item.dueState(now).map { DueStyle.color($0) },
                           help: item.due.map { (item.dueKind == .deadline ? "截止：" : "安排在：") + "\($0.label(now: now))，点击更改" }
                               ?? "安排一个时间") {
                    showDueMenu()
                }
            }
            iconButton("repeat", tint: item.daily ? Color.accentColor : nil,
                       help: item.daily ? "取消每天重复" : "设为每天重复") {
                store.setDaily(item.id, !item.daily)
            }
            iconButton("xmark", tint: nil, help: "删除") {
                withAnimation(.easeInOut(duration: 0.18)) { store.delete(item.id) }
            }
        }
        .padding(.horizontal, 3)
        .frame(height: 22)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .windowBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.5))
        .padding(.trailing, 8)
        .padding(.top, 3)
    }

    private func iconButton(_ symbol: String, tint: Color?, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(tint.map { AnyShapeStyle($0) } ?? AnyShapeStyle(.secondary))
                .frame(width: 18, height: 18)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
    }

    @ViewBuilder
    private var menuItems: some View {
        if !item.done {
            Button("添加子项") { ui.beginSubItem(under: item.id, store: store) }
        }
        if !item.children.isEmpty {
            Button(expanded ? "收起子项" : "展开子项") { toggleExpanded() }
        }
        if !item.done || !item.children.isEmpty {
            Divider()
        }
        if !item.done {
            Button(item.urgent ? "取消紧急" : "标为紧急") {
                withAnimation { store.setUrgent(item.id, !item.urgent) }
            }
            Menu("类型") {
                CategoryChoices(categories: store.categories, current: category?.id, choose: { id in
                    withAnimation { store.setCategory(item.id, id) }
                }, manage: { ui.editCategories = true })
            }
            Menu("时间") {
                DueChoices(current: item.due, kind: item.dueKind, choose: { due in
                    withAnimation { store.setDue(item.id, due) }
                }, chooseKind: { kind in
                    withAnimation { store.setDueKind(item.id, kind) }
                }, custom: { editDue() })
            }
        }
        Button(item.daily ? "取消每天重复" : "设为每天重复") { store.setDaily(item.id, !item.daily) }
        Divider()
        if sortable {
            Button("移到最前") { withAnimation { store.moveToTop(item.id, grouped: grouped) } }
            Button("上移") { withAnimation { store.moveUp(item.id, grouped: grouped) } }
            Button("下移") { withAnimation { store.moveDown(item.id, grouped: grouped) } }
            Divider()
        }
        Button("删除", role: .destructive) { withAnimation { store.delete(item.id) } }
    }

    private func toggleExpanded() {
        withAnimation(.easeInOut(duration: 0.18)) {
            if item.done {
                if ui.openDone.contains(item.id) { ui.openDone.remove(item.id) } else { ui.openDone.insert(item.id) }
            } else {
                store.setFolded(item.id, !item.folded)
            }
        }
    }

    private func showDueMenu() {
        PopupMenu.show(PopupMenu.dueItems(current: item.due, kind: item.dueKind, now: Date(), choose: { due in
            withAnimation(.easeInOut(duration: 0.18)) { store.setDue(item.id, due) }
        }, chooseKind: { kind in
            withAnimation(.easeInOut(duration: 0.18)) { store.setDueKind(item.id, kind) }
        }, custom: { editDue() }))
    }

    /// 在这一行下面打开改时间的小卡片。
    private func editDue() {
        if item.due == nil { store.setDue(item.id, DueDate(Date())) }
        withAnimation(.easeInOut(duration: 0.18)) { ui.dueEditing = .item(item.id) }
    }

    private func beginEdit() {
        guard !item.done else { return }
        draft = item.title
        editing = true
        ui.makeKey()
    }

    private func commit() {
        guard editing else { return }
        editing = false
        store.rename(item.id, to: draft)
    }

    private func cancelEdit() {
        editing = false
        ui.releaseKey()
    }
}

/// 拖动排序：拖到哪一行上，就挪到那一行的位置（只在同一段内：同样紧急、分组时同一类型）。
struct RowDropDelegate: DropDelegate {
    let target: UUID
    let store: TodoStore
    let grouped: Bool
    @Binding var dragging: UUID?

    func validateDrop(info: DropInfo) -> Bool { dragging != nil }

    func dropEntered(info: DropInfo) {
        guard let source = dragging, source != target else { return }
        withAnimation(.easeInOut(duration: 0.15)) { store.move(source, onto: target, grouped: grouped) }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }

    func performDrop(info: DropInfo) -> Bool {
        dragging = nil
        return true
    }
}
