import SwiftUI
import AppKit

// 待办的类型和紧急标记：颜色、筛选条、分组标题、类型设置。

extension TagPalette {
    static func nsColor(_ key: String) -> NSColor {
        switch key {
        case "green": return .systemGreen
        case "blue": return .systemBlue
        case "orange": return .systemOrange
        case "purple": return .systemPurple
        case "pink": return .systemPink
        case "teal": return .systemTeal
        case "yellow": return .systemYellow
        case "indigo": return .systemIndigo
        case "brown": return .systemBrown
        default: return .systemGray
        }
    }

    static func color(_ key: String) -> Color { Color(nsColor: nsColor(key)) }

    /// 菜单里用的小色块。
    static func swatch(_ key: String) -> NSImage {
        let image = NSImage(size: NSSize(width: 12, height: 12), flipped: false) { rect in
            nsColor(key).setFill()
            NSBezierPath(ovalIn: rect.insetBy(dx: 1, dy: 1)).fill()
            return true
        }
        image.isTemplate = false
        return image
    }
}

extension TodoCategory {
    var tint: Color { TagPalette.color(color) }
}

enum TagStyle {
    static let urgent = Color.red
    /// 「未分类」用的颜色。
    static let neutral = Color.gray
}

// MARK: - 弹出菜单

/// 带回调的菜单项。
final class ActionMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(_ title: String, image: NSImage? = nil, checked: Bool = false, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(run), keyEquivalent: "")
        target = self
        self.image = image
        state = checked ? .on : .off
    }

    required init(coder: NSCoder) { fatalError("不从归档创建") }

    @objc private func run() { handler() }
}

enum PopupMenu {
    /// 在鼠标所在的位置弹出一个菜单。
    static func show(_ items: [NSMenuItem]) {
        let menu = NSMenu()
        menu.autoenablesItems = false
        items.forEach { menu.addItem($0) }
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }

    /// 「选一个类型」的菜单项：每个类型一项，外加「不分类」和「管理类型…」。
    static func categoryItems(_ categories: [TodoCategory], current: String?,
                              choose: @escaping (String?) -> Void, manage: @escaping () -> Void) -> [NSMenuItem] {
        var items: [NSMenuItem] = categories.map { category in
            ActionMenuItem(category.name, image: TagPalette.swatch(category.color),
                           checked: current == category.id) { choose(category.id) }
        }
        items.append(ActionMenuItem("不分类", checked: current == nil) { choose(nil) })
        items.append(.separator())
        items.append(ActionMenuItem("管理类型…", handler: manage))
        return items
    }
}

/// 右键菜单里的「选一个类型」。
struct CategoryChoices: View {
    let categories: [TodoCategory]
    let current: String?
    let choose: (String?) -> Void
    let manage: () -> Void

    var body: some View {
        ForEach(categories) { category in
            Toggle(isOn: Binding(get: { current == category.id }, set: { _ in choose(category.id) })) {
                Label {
                    Text(category.name)
                } icon: {
                    Image(nsImage: TagPalette.swatch(category.color))
                }
            }
        }
        Toggle("不分类", isOn: Binding(get: { current == nil }, set: { _ in choose(nil) }))
        Divider()
        Button("管理类型…", action: manage)
    }
}

// MARK: - 自动换行的一排

/// 一个挨一个往右排，排不下就换行。
struct FlowLayout: SwiftUI.Layout {
    var spacing: CGFloat = 4
    var lineSpacing: CGFloat = 4

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let result = arrange(width: proposal.width ?? .infinity, subviews: subviews)
        return CGSize(width: proposal.width ?? result.width, height: result.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let result = arrange(width: bounds.width, subviews: subviews)
        for (index, origin) in result.origins.enumerated() {
            subviews[index].place(at: CGPoint(x: bounds.minX + origin.x, y: bounds.minY + origin.y),
                                  proposal: .unspecified)
        }
    }

    private func arrange(width: CGFloat, subviews: Subviews) -> (origins: [CGPoint], width: CGFloat, height: CGFloat) {
        var origins: [CGPoint] = []
        var x: CGFloat = 0
        var y: CGFloat = 0
        var lineHeight: CGFloat = 0
        var widest: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width {
                x = 0
                y += lineHeight + lineSpacing
                lineHeight = 0
            }
            origins.append(CGPoint(x: x, y: y))
            x += size.width + spacing
            lineHeight = max(lineHeight, size.height)
            widest = max(widest, x - spacing)
        }
        return (origins, widest, y + lineHeight)
    }
}

// MARK: - 筛选条

/// 待办上方的一排小标签：全部 / 各个类型 / 紧急 / 日程。点一下只看那一部分，再点一下回到全部。
/// 同时也是颜色图例。
struct TodoFilterBar: View {
    @ObservedObject var store: TodoStore
    @ObservedObject var ui: UIState

    var body: some View {
        FlowLayout(spacing: 4, lineSpacing: 4) {
            FilterChip(title: "全部", count: 0, tint: nil, symbol: nil, selected: ui.filter == .all) {
                ui.setFilter(.all)
            }
            ForEach(store.categories) { category in
                FilterChip(title: category.name, count: store.pendingCount(category: category.id),
                           tint: category.tint, symbol: nil, selected: ui.filter == .category(category.id)) {
                    toggle(.category(category.id))
                }
            }
            if store.urgentCount > 0 || ui.filter == .urgent {
                FilterChip(title: "紧急", count: store.urgentCount, tint: TagStyle.urgent,
                           symbol: "flag.fill", selected: ui.filter == .urgent) {
                    toggle(.urgent)
                }
            }
            // 所有定了时间的（安排的和截止的），按日子排。
            if store.scheduleCount > 0 || ui.filter == .schedule {
                FilterChip(title: "日程", count: store.scheduleCount, tint: DueStyle.color(.today),
                           symbol: "calendar", selected: ui.filter == .schedule,
                           hint: "所有定了时间的待办（包括安排在以后的）") {
                    toggle(.schedule)
                }
            }
            Button {
                ui.editCategories.toggle()
            } label: {
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(ui.editCategories ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.tertiary))
                    .frame(width: 22, height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("管理类型：改名、换颜色、新建、删除")
            .accessibilityLabel("管理类型")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.top, 5)
        .padding(.bottom, 3)
    }

    private func toggle(_ filter: TodoFilter) {
        ui.setFilter(ui.filter == filter ? .all : filter)
    }
}

struct FilterChip: View {
    let title: String
    let count: Int
    let tint: Color?
    let symbol: String?
    let selected: Bool
    /// 鼠标停在上面时的说明里怎么称呼这一部分（不给就用标题）。
    var hint: String? = nil
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 3) {
                if let symbol {
                    Image(systemName: symbol)
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(tint ?? Color.secondary)
                } else if let tint {
                    Circle().fill(tint).frame(width: 6, height: 6)
                }
                Text(title)
                    .font(.system(size: 10.5, weight: selected ? .semibold : .medium))
                    .foregroundStyle(Color.primary.opacity(selected ? 0.95 : 0.7))
                    .lineLimit(1)
                if count > 0 {
                    Text("\(count)")
                        .font(.system(size: 9.5, weight: .medium).monospacedDigit())
                        .foregroundStyle(Color.primary.opacity(0.45))
                }
            }
            .padding(.horizontal, 7)
            .frame(height: 18)
            // 圆角比半高略小一点：正好等于半高的胶囊形在描边时两端会多出一小截竖线。
            .background(RoundedRectangle(cornerRadius: 8).fill(fill))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder((tint ?? Color.primary).opacity(selected ? 0.75 : 0), lineWidth: 1))
            .contentShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .help(selected ? "正在只看\(hint ?? "「\(title)」")，再点一下看全部" : "只看\(hint ?? "「\(title)」")")
        .accessibilityLabel("筛选：\(title)")
    }

    private var fill: Color {
        guard selected else { return Color.primary.opacity(0.07) }
        return tint.map { $0.opacity(0.28) } ?? Color.primary.opacity(0.18)
    }
}

// MARK: - 分组标题

struct TodoGroupHeader: View {
    let category: TodoCategory?
    let count: Int

    var body: some View {
        let tint = category?.tint ?? TagStyle.neutral
        HStack(spacing: 5) {
            Text(category?.name ?? "未分类")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(Color.primary.opacity(0.9))
                .lineLimit(1)
                .padding(.horizontal, 6)
                .frame(height: 16)
                .background(RoundedRectangle(cornerRadius: 4).fill(tint.opacity(0.3)))
            Text("\(count)")
                .font(.system(size: 10, weight: .medium).monospacedDigit())
                .foregroundStyle(.tertiary)
            Rectangle()
                .fill(tint.opacity(0.35))
                .frame(height: 1)
        }
        .padding(.leading, 6)
        .padding(.trailing, 12)
        .padding(.top, 7)
        .padding(.bottom, 2)
        .accessibilityElement(children: .combine)
    }
}

/// 行尾的小类型标签（没有按类型分组时用）。
struct CategoryPill: View {
    let category: TodoCategory

    var body: some View {
        Text(category.name)
            .font(.system(size: 9.5, weight: .medium))
            .foregroundStyle(Color.primary.opacity(0.85))
            .lineLimit(1)
            .padding(.horizontal, 5)
            .frame(height: 15)
            .background(Capsule().fill(category.tint.opacity(0.3)))
            .fixedSize()
    }
}

// MARK: - 类型设置

/// 直接在浮窗里改类型：改名、换颜色、新建、删除。
struct CategoryManager: View {
    @ObservedObject var store: TodoStore
    @ObservedObject var ui: UIState
    @FocusState private var focus: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text("待办类型")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Button("完成") {
                    focus = nil
                    ui.editCategories = false
                    ui.releaseKey()
                }
                .buttonStyle(.plain)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Color.accentColor)
            }
            ForEach(store.categories) { category in
                CategoryEditRow(category: category, store: store, focus: $focus)
            }
            if store.categories.count < TodoStore.maxCategories {
                Button {
                    guard let created = store.addCategory() else { return }
                    ui.makeKey()
                    DispatchQueue.main.async { focus = created.id }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "plus")
                            .font(.system(size: 10, weight: .semibold))
                            .frame(width: 20, height: 20)
                        Text("新类型")
                            .font(.system(size: 12))
                        Spacer()
                    }
                    .foregroundStyle(.secondary)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            Text("添加待办时，在开头或结尾写「#类型名」直接归类，写「!!」标为紧急。")
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 2)
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.06)))
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
    }
}

struct CategoryEditRow: View {
    let category: TodoCategory
    let store: TodoStore
    var focus: FocusState<String?>.Binding

    @State private var draft = ""
    @State private var confirming = false

    var body: some View {
        HStack(spacing: 6) {
            Button {
                PopupMenu.show(TagPalette.keys.map { key in
                    ActionMenuItem(TagPalette.name(key), image: TagPalette.swatch(key),
                                   checked: category.color == key) {
                        store.setCategoryColor(category.id, key)
                    }
                })
            } label: {
                Circle()
                    .fill(category.tint)
                    .frame(width: 12, height: 12)
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("换颜色")
            .accessibilityLabel("\(category.name) 的颜色")

            TextField("类型名", text: $draft)
                .textFieldStyle(.plain)
                .font(.system(size: 12))
                .focused(focus, equals: category.id)
                .onSubmit { commit() }
                .onChange(of: focus.wrappedValue) { old, new in
                    if old == category.id, new != category.id { commit() }
                }

            let used = store.pendingCount(category: category.id)
            if used > 0 && !confirming {
                Text("\(used) 条")
                    .font(.system(size: 10).monospacedDigit())
                    .foregroundStyle(.tertiary)
            }
            if confirming {
                Button("删除？") {
                    withAnimation(.easeInOut(duration: 0.18)) { store.deleteCategory(category.id) }
                }
                .buttonStyle(.plain)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Color.red)
                .help("再点一下确认删除。这个类型下的待办不会被删，只是变成未分类")
            } else {
                Button {
                    confirming = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 3) { confirming = false }
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.tertiary)
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("删除这个类型（待办不会被删，只是变成未分类）")
                .accessibilityLabel("删除类型 \(category.name)")
            }
        }
        .onAppear { draft = category.name }
        .onChange(of: category.name) { _, name in draft = name }
        .contextMenu {
            Button("上移") { withAnimation { store.moveCategory(category.id, by: -1) } }
            Button("下移") { withAnimation { store.moveCategory(category.id, by: 1) } }
        }
    }

    /// 名字为空或和别的类型重名时不改，恢复成原来的名字。
    private func commit() {
        store.renameCategory(category.id, to: draft)
        draft = store.category(category.id)?.name ?? category.name
    }
}
