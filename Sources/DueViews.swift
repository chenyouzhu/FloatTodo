import SwiftUI
import AppKit

// 待办的到期时间：行上的小标签、选日期的菜单、直接在浮窗里改日期和时间的小卡片。

/// 正在给谁改到期时间。
enum DueTarget: Equatable {
    /// 输入栏里还没加进去的那一条
    case draft
    case item(UUID)
}

enum DueStyle {
    static func color(_ state: DueDate.State) -> Color {
        switch state {
        case .overdue: return .red
        case .today: return .orange
        case .upcoming: return .secondary
        }
    }

    static func symbol(_ due: DueDate) -> String { due.hasTime ? "clock" : "calendar" }
}

/// 行上显示的到期时间：过期的红色并写明「已过期」，今天到期的橙色，其余灰色。
struct DueLabel: View {
    let due: DueDate
    let now: Date
    var done = false

    var body: some View {
        let state = due.state(now)
        HStack(spacing: 3) {
            Image(systemName: DueStyle.symbol(due))
                .font(.system(size: 8.5, weight: .semibold))
            Text(text(state))
                .font(.system(size: 10.5, weight: state == .upcoming || done ? .regular : .medium))
                .lineLimit(1)
        }
        .foregroundStyle(done ? Color.secondary.opacity(0.7) : DueStyle.color(state))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("到期时间：" + text(state))
    }

    private func text(_ state: DueDate.State) -> String {
        let label = due.label(now: now)
        return state == .overdue && !done ? "已过期 · \(label)" : label
    }
}

extension PopupMenu {
    /// 「选一个到期时间」的菜单项：几个现成的日子，外加「自定义…」和「不设期限」。
    static func dueItems(current: DueDate?, now: Date,
                         choose: @escaping (DueDate?) -> Void, custom: @escaping () -> Void) -> [NSMenuItem] {
        var items: [NSMenuItem] = DuePresets.list(now: now, keepingTimeOf: current).map { preset in
            ActionMenuItem(preset.title, checked: current.map { $0.sameDay(as: preset.due) } ?? false) {
                choose(preset.due)
            }
        }
        items.append(.separator())
        items.append(ActionMenuItem("自定义日期和时间…", handler: custom))
        items.append(.separator())
        items.append(ActionMenuItem("不设期限", checked: current == nil) { choose(nil) })
        return items
    }
}

/// 右键菜单里的「到期时间」。
struct DueChoices: View {
    let current: DueDate?
    let choose: (DueDate?) -> Void
    let custom: () -> Void

    var body: some View {
        ForEach(DuePresets.list(now: Date(), keepingTimeOf: current), id: \.title) { preset in
            Toggle(preset.title, isOn: Binding(get: { current.map { $0.sameDay(as: preset.due) } ?? false },
                                               set: { _ in choose(preset.due) }))
        }
        Divider()
        Button("自定义日期和时间…", action: custom)
        Divider()
        Toggle("不设期限", isOn: Binding(get: { current == nil }, set: { _ in choose(nil) }))
    }
}

/// 直接在浮窗里改到期的日期和时间。
struct DueEditor: View {
    @Binding var due: DueDate?
    let done: () -> Void

    private var value: DueDate { due ?? DueDate(Date()) }

    private var dateBinding: Binding<Date> {
        Binding(get: { value.moment() }, set: { picked in
            var changed = DueDate(picked)
            changed.minuteOfDay = due?.minuteOfDay
            due = changed
        })
    }

    private var timedBinding: Binding<Bool> {
        Binding(get: { due?.hasTime ?? false }, set: { on in
            var changed = value
            changed.minuteOfDay = on ? DueEditor.defaultMinute(for: changed, now: Date()) : nil
            due = changed
        })
    }

    private var timeBinding: Binding<Date> {
        Binding(get: { value.moment() }, set: { picked in
            var changed = value
            changed.minuteOfDay = DueDate(picked, time: true).minuteOfDay
            due = changed
        })
    }

    /// 刚勾上「定几点」时先给一个合理的时间：今天的话是下一个整点，别的日子是早上九点。
    static func defaultMinute(for due: DueDate, now: Date, calendar: Calendar = DueDate.calendar) -> Int {
        guard due.dayOffset(from: now, calendar: calendar) == 0 else { return 9 * 60 }
        let hour = calendar.component(.hour, from: now)
        return min(hour + 1, 23) * 60
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 10) {
                Text("到期时间")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Button("不设期限") {
                    due = nil
                    done()
                }
                .buttonStyle(.plain)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                Button("完成", action: done)
                    .buttonStyle(.plain)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
            }
            FlowLayout(spacing: 8, lineSpacing: 5) {
                DatePicker("日期", selection: dateBinding, displayedComponents: .date)
                    .datePickerStyle(.stepperField)
                    .labelsHidden()
                    .fixedSize()
                Toggle("定几点", isOn: timedBinding)
                    .toggleStyle(.checkbox)
                    .font(.system(size: 11))
                    .fixedSize()
                if due?.hasTime == true {
                    DatePicker("时间", selection: timeBinding, displayedComponents: .hourAndMinute)
                        .datePickerStyle(.stepperField)
                        .labelsHidden()
                        .fixedSize()
                }
            }
            .controlSize(.small)
            Text("输入待办时也可以直接写「@明天」「@周五 15:00」「@12-5」。")
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.06)))
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
    }
}
