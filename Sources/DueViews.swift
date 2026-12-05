import SwiftUI
import AppKit

// 待办的时间：行上的小标签、选日子的菜单、直接在浮窗里改日期和时间的小卡片。
// 时间分两种：「安排」（到那天才出现在清单里）和「截止」（一直显示，倒数到期限）。

/// 正在给谁改时间。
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
        case .now: return .green
        case .upcoming: return .secondary
        }
    }

    static func symbol(_ due: DueDate, kind: DueKind = .plan) -> String {
        if kind == .deadline { return "hourglass" }
        return due.hasTime ? "clock" : "calendar"
    }

    /// 行上的写法。安排在今天、定了几点的只写几点；截止的前面写「截止」。
    static func text(_ due: DueDate, kind: DueKind, state: DueDate.State, now: Date, done: Bool) -> String {
        let label: String
        if kind == .plan, due.dayOffset(from: now) == 0, let time = due.timeText {
            label = time
        } else {
            label = due.label(now: now)
        }
        guard !done else { return kind == .deadline ? "截止 " + label : label }
        switch (kind, state) {
        case (_, .overdue): return "已过期 · " + label
        case (.plan, .now): return (due.endMinuteOfDay == nil ? "到点了 · " : "进行中 · ") + label
        case (.deadline, _): return "截止 " + label
        default: return label
        }
    }
}

/// 行上显示的时间：过期的红色，今天的橙色，正在进行的绿色，以后的灰色。
struct DueLabel: View {
    let due: DueDate
    var kind: DueKind = .plan
    let now: Date
    var done = false

    var body: some View {
        let state = kind == .deadline ? due.state(now) : due.planState(now)
        let text = DueStyle.text(due, kind: kind, state: state, now: now, done: done)
        HStack(spacing: 3) {
            Image(systemName: DueStyle.symbol(due, kind: kind))
                .font(.system(size: 8.5, weight: .semibold))
            Text(text)
                .font(.system(size: 10.5, weight: state == .upcoming || done ? .regular : .medium).monospacedDigit())
                .lineLimit(1)
        }
        .foregroundStyle(done ? Color.secondary.opacity(0.7) : DueStyle.color(state))
        .accessibilityElement(children: .combine)
        .accessibilityLabel((kind == .deadline ? "截止日期：" : "安排的时间：") + text)
    }
}

extension PopupMenu {
    /// 「选一个时间」的菜单项：几个现成的日子、「自定义…」、安排还是截止、「不定时间」。
    static func dueItems(current: DueDate?, kind: DueKind, now: Date,
                         choose: @escaping (DueDate?) -> Void,
                         chooseKind: @escaping (DueKind) -> Void,
                         custom: @escaping () -> Void) -> [NSMenuItem] {
        var items: [NSMenuItem] = DuePresets.list(now: now, keepingTimeOf: current).map { preset in
            ActionMenuItem(preset.title, checked: current.map { $0.sameDay(as: preset.due) } ?? false) {
                choose(preset.due)
            }
        }
        items.append(ActionMenuItem("自定义日期和时间…", handler: custom))
        items.append(.separator())
        items.append(ActionMenuItem("安排在这天：到那天才显示", checked: kind == .plan) { chooseKind(.plan) })
        items.append(ActionMenuItem("截止日期：一直显示", checked: kind == .deadline) { chooseKind(.deadline) })
        items.append(.separator())
        items.append(ActionMenuItem("不定时间", checked: current == nil) { choose(nil) })
        return items
    }
}

/// 右键菜单里的「时间」。
struct DueChoices: View {
    let current: DueDate?
    let kind: DueKind
    let choose: (DueDate?) -> Void
    let chooseKind: (DueKind) -> Void
    let custom: () -> Void

    var body: some View {
        ForEach(DuePresets.list(now: Date(), keepingTimeOf: current), id: \.title) { preset in
            Toggle(preset.title, isOn: Binding(get: { current.map { $0.sameDay(as: preset.due) } ?? false },
                                               set: { _ in choose(preset.due) }))
        }
        Button("自定义日期和时间…", action: custom)
        Divider()
        Toggle("安排在这天：到那天才显示", isOn: Binding(get: { kind == .plan }, set: { _ in chooseKind(.plan) }))
        Toggle("截止日期：一直显示", isOn: Binding(get: { kind == .deadline }, set: { _ in chooseKind(.deadline) }))
        Divider()
        Toggle("不定时间", isOn: Binding(get: { current == nil }, set: { _ in choose(nil) }))
    }
}

/// 直接在浮窗里改时间：安排还是截止、哪天、几点、到几点。
struct DueEditor: View {
    @Binding var due: DueDate?
    @Binding var kind: DueKind
    let done: () -> Void

    private var value: DueDate { due ?? DueDate(Date()) }

    private var dateBinding: Binding<Date> {
        Binding(get: { value.startOfDay() }, set: { picked in
            due = value.moved(toDayOf: picked)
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
            let start = DueDate(picked, time: true).minuteOfDay ?? 0
            // 改开始时间时，结束时间跟着挪，时长不变。
            let length = value.endMinuteOfDay.flatMap { end in value.minuteOfDay.map { end - $0 } }
            due = DueDate(year: value.year, month: value.month, day: value.day, minuteOfDay: start,
                          endMinuteOfDay: length.map { min(start + $0, 24 * 60 - 1) })
        })
    }

    private var rangedBinding: Binding<Bool> {
        Binding(get: { due?.endMinuteOfDay != nil }, set: { on in
            var changed = value
            let start = changed.minuteOfDay ?? 9 * 60
            changed.endMinuteOfDay = on ? DueDate.validEnd(min(start + 60, 24 * 60 - 1), after: start) : nil
            due = changed
        })
    }

    private var endBinding: Binding<Date> {
        Binding(get: { value.endMoment() ?? value.moment() }, set: { picked in
            var changed = value
            changed.endMinuteOfDay = DueDate.validEnd(DueDate(picked, time: true).minuteOfDay, after: changed.minuteOfDay)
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
            HStack(spacing: 8) {
                Picker("", selection: $kind) {
                    Text("安排").tag(DueKind.plan)
                    Text("截止").tag(DueKind.deadline)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .help("安排：到那天才出现在清单里。截止：一直显示，倒数到期限。")
                Spacer()
                Button("不定时间") {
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
                    if kind == .plan {
                        Toggle("到", isOn: rangedBinding)
                            .toggleStyle(.checkbox)
                            .font(.system(size: 11))
                            .fixedSize()
                        if due?.endMinuteOfDay != nil {
                            DatePicker("结束", selection: endBinding, displayedComponents: .hourAndMinute)
                                .datePickerStyle(.stepperField)
                                .labelsHidden()
                                .fixedSize()
                        }
                    }
                }
            }
            .controlSize(.small)
            Text(kind == .plan
                 ? "到那天才出现在清单里。输入时也可以直接写「@明天」「@周四 14:00-16:00」。"
                 : "一直显示，倒数到期限。输入时也可以直接写「@周五前」。")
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

/// 「今天的安排」那一栏的标题：几件，下一件几点。
struct AgendaHeader: View {
    let count: Int
    let now: Date
    let items: [TodoItem]

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: "clock")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(.secondary)
            Text("今天的安排")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(Color.primary.opacity(0.85))
            Text("\(count)")
                .font(.system(size: 10, weight: .medium).monospacedDigit())
                .foregroundStyle(.tertiary)
            Rectangle()
                .fill(Color.primary.opacity(0.12))
                .frame(height: 1)
        }
        .padding(.leading, 12)
        .padding(.trailing, 12)
        .padding(.top, 7)
        .padding(.bottom, 2)
        .accessibilityElement(children: .combine)
    }
}

/// 「日程」里每一天的标题。
struct ScheduleDayHeader: View {
    let day: TodoStore.ScheduleDay

    var body: some View {
        HStack(spacing: 5) {
            Text(day.title)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(day.overdue ? AnyShapeStyle(DueStyle.color(.overdue)) : AnyShapeStyle(Color.primary.opacity(0.85)))
                .lineLimit(1)
            Text("\(day.items.count)")
                .font(.system(size: 10, weight: .medium).monospacedDigit())
                .foregroundStyle(.tertiary)
            Rectangle()
                .fill((day.overdue ? DueStyle.color(.overdue) : Color.primary).opacity(0.15))
                .frame(height: 1)
        }
        .padding(.horizontal, 12)
        .padding(.top, 7)
        .padding(.bottom, 2)
        .accessibilityElement(children: .combine)
    }
}
