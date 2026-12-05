import SwiftUI
import AppKit

// 待办下面的子项：最多再分两层（待办 → 子项 → 子项的子项）。
// 勾选子项时上一级显示「几/几」；子项都勾完了，上一级自动勾上。

/// 正在给哪一条（待办或子项）加子项。after：新的一条放在这一条后面（nil 就放在最后）。
struct SubComposerTarget: Equatable {
    var parent: UUID
    var after: UUID?
}

enum SubLayout {
    /// 子项的勾选圆圈：第二级对齐待办的文字，每深一级往里缩 20。
    static func leading(_ level: Int) -> CGFloat { 38 + CGFloat(level - 2) * 20 }
}

extension UIState {
    /// 在 parent 下面开始输入新的子项（after：接在这一条后面）。
    func beginSubItem(under parent: UUID, after: UUID? = nil, store: TodoStore) {
        guard store.canAddChild(to: parent) else { return }
        store.setFolded(parent, false)
        subDraft = ""
        subComposer = SubComposerTarget(parent: parent, after: after)
    }
}

/// 「2/5 ⌄」：子项做完了几条，点一下收起或展开。
struct SubProgressButton: View {
    let done: Int
    let total: Int
    let expanded: Bool
    let toggle: () -> Void

    var body: some View {
        Button(action: toggle) {
            HStack(spacing: 3) {
                Image(systemName: "checklist")
                    .font(.system(size: 8.5, weight: .semibold))
                Text("\(done)/\(total)")
                    .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                Image(systemName: expanded ? "chevron.down" : "chevron.right")
                    .font(.system(size: 7, weight: .bold))
            }
            .foregroundStyle(done == total ? AnyShapeStyle(Color.green) : AnyShapeStyle(.secondary))
            .padding(.horizontal, 5)
            .frame(height: 16)
            .background(Capsule().fill(Color.primary.opacity(0.06)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .help((expanded ? "收起子项" : "展开子项") + "（做完 \(done) 项，共 \(total) 项）")
        .accessibilityLabel(expanded ? "收起子项" : "展开子项")
    }
}

/// 一条待办下面的子项（展开时），以及正在输入新子项的那一行。
struct SubItemList: View {
    let item: TodoItem
    /// 待办的类型颜色，子项的勾选圆圈跟着它。
    let tint: Color?
    /// 展开着没有（已完成的待办默认收起）。
    let expanded: Bool
    let store: TodoStore
    @ObservedObject var ui: UIState

    var body: some View {
        if expanded && (!item.children.isEmpty || ui.subComposer?.parent == item.id) {
            VStack(spacing: 0) {
                nodes(item.children, parent: item.id, level: 2)
            }
            .padding(.bottom, 3)
        }
    }

    private func composer(_ parent: UUID, after: UUID?, level: Int) -> some View {
        Group {
            if let target = ui.subComposer, target.parent == parent, target.after == after {
                SubItemComposer(target: target, level: level, store: store, ui: ui)
            }
        }
    }

    private func nodes(_ list: [SubItem], parent: UUID, level: Int) -> AnyView {
        AnyView(
            VStack(spacing: 0) {
                ForEach(list) { node in
                    SubItemRow(node: node, level: level, tint: tint, locked: item.done, store: store, ui: ui)
                    if !node.children.isEmpty && !node.folded {
                        nodes(node.children, parent: node.id, level: level + 1)
                    } else if ui.subComposer?.parent == node.id {
                        composer(node.id, after: ui.subComposer?.after, level: level + 1)
                    }
                    // 「在下面加一条」：输入框紧跟在这一条（和它的子项）后面。
                    composer(parent, after: node.id, level: level)
                }
                composer(parent, after: nil, level: level)
            }
        )
    }
}

/// 一个子项：勾选、点文字修改、右键或鼠标移上去时的按钮。
struct SubItemRow: View {
    let node: SubItem
    let level: Int
    let tint: Color?
    /// 待办已经勾掉了：子项只能勾选，不能改。
    let locked: Bool
    let store: TodoStore
    let ui: UIState

    @State private var editing = false
    @State private var draft = ""
    @State private var hovering = false
    @FocusState private var focused: Bool

    private var canAdd: Bool { !locked && level < SubTree.maxLevel }
    private var showActions: Bool { hovering && !editing && !locked }

    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            Button {
                withAnimation(.easeInOut(duration: 0.15)) { store.toggleSub(node.id) }
            } label: {
                Image(systemName: node.done ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 12.5))
                    .foregroundStyle(checkStyle)
                    .frame(width: 16, height: 17)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(node.done ? "标记为未完成" : "标记为完成")
            .accessibilityLabel(node.done ? "标记为未完成" : "标记为完成")

            titleView

            if !node.children.isEmpty {
                let progress = SubTree.leafProgress(node.children)
                SubProgressButton(done: progress.done, total: progress.total, expanded: !node.folded) {
                    withAnimation(.easeInOut(duration: 0.15)) { store.setFolded(node.id, !node.folded) }
                }
                .padding(.top, 0.5)
                .opacity(showActions ? 0 : 1)
            }
        }
        .padding(.leading, SubLayout.leading(level))
        .padding(.trailing, 12)
        .padding(.vertical, 2.5)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(Color.primary.opacity(hovering && !locked ? 0.05 : 0))
                .padding(.horizontal, 4)
        )
        .overlay(alignment: .trailing) {
            if showActions { actions }
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .contextMenu { if !locked { menuItems } }
    }

    private var checkStyle: AnyShapeStyle {
        if let tint { return AnyShapeStyle(tint) }
        return node.done ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.secondary)
    }

    @ViewBuilder
    private var titleView: some View {
        if editing {
            TextField("", text: $draft, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5))
                .lineLimit(1...4)
                .focused($focused)
                .onSubmit { commit() }
                .onExitCommand { cancelEdit() }
                .onChange(of: focused) { _, isFocused in
                    if !isFocused { commit() }
                }
                .onAppear {
                    DispatchQueue.main.async {
                        focused = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { ui.caretToEnd() }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            Text(node.title)
                .font(.system(size: 12.5))
                .strikethrough(node.done)
                .opacity(node.done ? 0.45 : 0.9)
                .lineLimit(4)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 0.5)
                .contentShape(Rectangle())
                .onTapGesture { beginEdit() }
                .help(locked ? "" : "点击修改；右键可以加子项、调整层级")
        }
    }

    private var actions: some View {
        HStack(spacing: 1) {
            if canAdd {
                iconButton("plus", help: "在这一项下面加子项") { ui.beginSubItem(under: node.id, store: store) }
            }
            iconButton("xmark", help: "删除这一项") {
                withAnimation(.easeInOut(duration: 0.15)) { store.deleteSub(node.id) }
            }
        }
        .padding(.horizontal, 3)
        .frame(height: 20)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .windowBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.5))
        .padding(.trailing, 8)
    }

    private func iconButton(_ symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 17, height: 17)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
    }

    @ViewBuilder
    private var menuItems: some View {
        if canAdd {
            Button("添加子项") { ui.beginSubItem(under: node.id, store: store) }
        }
        if let parent = store.parentID(of: node.id) {
            Button("在下面加一项") { ui.beginSubItem(under: parent, after: node.id, store: store) }
        }
        Divider()
        Button("上移") { withAnimation { store.moveSub(node.id, by: -1) } }
        Button("下移") { withAnimation { store.moveSub(node.id, by: 1) } }
        if level < SubTree.maxLevel {
            Button("降一级（放到上一项下面）") { withAnimation { _ = store.indentSub(node.id) } }
        }
        if level > 2 {
            Button("升一级") { withAnimation { _ = store.outdentSub(node.id) } }
        }
        Divider()
        Button("删除", role: .destructive) { withAnimation { store.deleteSub(node.id) } }
    }

    private func beginEdit() {
        guard !locked else { return }
        draft = node.title
        editing = true
        ui.makeKey()
    }

    private func commit() {
        guard editing else { return }
        editing = false
        store.renameSub(node.id, to: draft)
    }

    private func cancelEdit() {
        editing = false
        ui.releaseKey()
    }
}

/// 正在输入的新子项：回车加上、接着输下一项；Tab 放到上一项下面；⇧Tab 回到上一级；Esc 结束。
struct SubItemComposer: View {
    let target: SubComposerTarget
    let level: Int
    let store: TodoStore
    @ObservedObject var ui: UIState
    @FocusState private var focused: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: "circle.dashed")
                .font(.system(size: 12.5))
                .foregroundStyle(.tertiary)
                .frame(width: 16, height: 17)
            TextField(level < SubTree.maxLevel ? "子项，回车添加，Tab 缩进" : "子项，回车添加", text: $ui.subDraft)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5))
                .focused($focused)
                .onSubmit { submit() }
                .onExitCommand { close() }
                .onKeyPress(phases: .down) { press in handleTab(press) }
                .onChange(of: focused) { _, isFocused in
                    if !isFocused { blurred() }
                }
                .onAppear {
                    ui.makeKey()
                    DispatchQueue.main.async { focused = true }
                }
                .padding(.top, 0.5)
                .help("回车添加并接着输入下一项；Tab 放到上一项下面，⇧Tab 回到上一级；Esc 结束")
        }
        .padding(.leading, SubLayout.leading(level))
        .padding(.trailing, 12)
        .padding(.vertical, 2.5)
    }

    private func submit() {
        let text = SubTree.clean(ui.subDraft)
        guard !text.isEmpty else { return close() }
        if let node = store.addSubItem(text, under: target.parent, after: target.after), target.after != nil {
            // 接在某一项后面输入时，下一项接在刚加的这一项后面。
            ui.subComposer = SubComposerTarget(parent: target.parent, after: node.id)
        }
        ui.subDraft = ""
        DispatchQueue.main.async { focused = true }
    }

    private func close() {
        ui.subComposer = nil
        ui.subDraft = ""
        ui.releaseKey()
    }

    /// 点到别处：写了字的先加上，再收起输入框。按 Tab 挪到别的位置时不算。
    private func blurred() {
        guard ui.subComposer == target else { return }
        let text = SubTree.clean(ui.subDraft)
        if !text.isEmpty { store.addSubItem(text, under: target.parent, after: target.after) }
        ui.subComposer = nil
        ui.subDraft = ""
    }

    private func handleTab(_ press: KeyPress) -> KeyPress.Result {
        let backtab = press.characters == "\u{19}" || (press.key == .tab && press.modifiers.contains(.shift))
        guard press.key == .tab || backtab else { return .ignored }
        if backtab {
            // 回到上一级，接在原来的上一级后面写。
            guard let up = store.parentID(of: target.parent) else {
                NSSound.beep()
                return .handled
            }
            ui.subComposer = SubComposerTarget(parent: up, after: target.parent)
        } else {
            // 放到上面那一项下面，当它的子项。
            guard let above = itemAbove(), store.canAddChild(to: above) else {
                NSSound.beep()
                return .handled
            }
            store.setFolded(above, false)
            ui.subComposer = SubComposerTarget(parent: above, after: nil)
        }
        return .handled
    }

    /// 输入框上面那一项（同一级的）。
    private func itemAbove() -> UUID? {
        if let after = target.after { return after }
        return store.subChildren(of: target.parent).last?.id
    }
}
