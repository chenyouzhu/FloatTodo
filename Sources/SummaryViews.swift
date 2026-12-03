import SwiftUI
import AppKit
import Combine

/// 普通的小窗口（每周小结、快捷键设置）：按 ⌘W 或 Esc 关闭。
final class UtilityWindow: NSWindow {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.type == .keyDown,
           event.modifierFlags.intersection([.command, .shift, .option, .control]) == .command,
           event.charactersIgnoringModifiers?.lowercased() == "w" {
            performClose(nil)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func cancelOperation(_ sender: Any?) {
        performClose(nil)
    }

    static func make(title: String, size: NSSize, resizable: Bool) -> UtilityWindow {
        var style: NSWindow.StyleMask = [.titled, .closable]
        if resizable { style.insert(.resizable) }
        let window = UtilityWindow(contentRect: NSRect(origin: .zero, size: size),
                                   styleMask: style, backing: .buffered, defer: false)
        window.title = title
        window.isReleasedWhenClosed = false
        window.center()
        return window
    }
}

// MARK: - 数据

final class SummaryModel: ObservableObject {
    @Published private(set) var summary: WeekSummary
    @Published private(set) var copied = false

    private let store: TodoStore
    private var offset = 0
    private var watch: AnyCancellable?

    init(store: TodoStore) {
        self.store = store
        summary = SummaryModel.load(store: store, offset: 0)
        // 窗口开着的时候勾掉一条待办，小结跟着更新。
        watch = store.$items.receive(on: DispatchQueue.main).sink { [weak self] _ in self?.reload() }
    }

    private static func load(store: TodoStore, offset: Int) -> WeekSummary {
        let text = (try? String(contentsOf: store.historyURL, encoding: .utf8)) ?? ""
        return WeekSummary.build(history: History.parse(text), items: store.items,
                                 categories: store.categories, offset: offset, now: Date())
    }

    func reload() {
        summary = SummaryModel.load(store: store, offset: offset)
    }

    /// 往前（-1）或往后（+1）翻一周；最多翻到本周。
    func step(_ delta: Int) {
        offset = min(0, offset + delta)
        reload()
    }

    func showThisWeek() {
        offset = 0
        reload()
    }

    func copy() {
        let board = NSPasteboard.general
        board.clearContents()
        board.setString(summary.text(), forType: .string)
        copied = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { [weak self] in self?.copied = false }
    }
}

// MARK: - 界面

struct SummaryView: View {
    @ObservedObject var model: SummaryModel

    private var summary: WeekSummary { model.summary }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    totals
                    DayBars(days: summary.days)
                    if summary.total == 0 {
                        emptyNote
                    } else {
                        typeBars
                        details
                    }
                    if let open = summary.openText {
                        Text(open)
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(16)
            }
        }
        .frame(minWidth: 340, idealWidth: 380, maxWidth: 560, minHeight: 320, idealHeight: 560, maxHeight: .infinity)
    }

    private var header: some View {
        HStack(spacing: 6) {
            arrow("chevron.left", help: "前一周") { model.step(-1) }
            VStack(alignment: .leading, spacing: 1) {
                Text(summary.title)
                    .font(.system(size: 14, weight: .semibold))
                Text(summary.rangeText)
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .fixedSize()
            .frame(minWidth: 110, alignment: .leading)
            arrow("chevron.right", help: "后一周") { model.step(1) }
                .disabled(summary.offset >= 0)
                .opacity(summary.offset >= 0 ? 0.3 : 1)
            if summary.offset < 0 {
                Button("回到本周") { model.showThisWeek() }
                    .buttonStyle(.plain)
                    .font(.system(size: 11))
                    .foregroundStyle(Color.accentColor)
            }
            Spacer()
            Button(model.copied ? "已复制" : "复制文字") { model.copy() }
                .controlSize(.small)
                .help("把这一周的小结复制成文字，可以贴进周报或笔记里")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    private func arrow(_ symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
    }

    private var totals: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text("\(summary.total)")
                .font(.system(size: 34, weight: .semibold, design: .rounded).monospacedDigit())
            Text("件做完了")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
            Spacer()
            Text(summary.comparison)
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
        }
    }

    private var emptyNote: some View {
        Text("这一周还没有做完的记录。\n勾掉的待办会算在当天；每天零点整理清单时记进 history.md，小结就是从那里统计的。")
            .font(.system(size: 11.5))
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// 每个类型做完了几件，按比例画一条。
    private var typeBars: some View {
        let most = max(summary.sections.map { $0.count }.max() ?? 1, 1)
        return VStack(alignment: .leading, spacing: 6) {
            sectionTitle("按类型")
            ForEach(summary.sections, id: \.name) { section in
                HStack(spacing: 8) {
                    Circle().fill(SummaryStyle.color(section.color)).frame(width: 8, height: 8)
                    Text(section.name)
                        .font(.system(size: 12))
                        .lineLimit(1)
                        .frame(width: 76, alignment: .leading)
                    GeometryReader { geo in
                        RoundedRectangle(cornerRadius: 3)
                            .fill(SummaryStyle.color(section.color).opacity(0.75))
                            .frame(width: max(4, geo.size.width * CGFloat(section.count) / CGFloat(most)))
                    }
                    .frame(height: 8)
                    Text("\(section.count)")
                        .font(.system(size: 12, weight: .medium).monospacedDigit())
                        .frame(width: 24, alignment: .trailing)
                }
            }
        }
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("做完的事")
            ForEach(summary.sections, id: \.name) { section in
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 5) {
                        Text(section.name)
                            .font(.system(size: 11, weight: .semibold))
                            .padding(.horizontal, 6)
                            .frame(height: 17)
                            .background(RoundedRectangle(cornerRadius: 4).fill(SummaryStyle.color(section.color).opacity(0.3)))
                        Text("\(section.count)")
                            .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                            .foregroundStyle(.tertiary)
                    }
                    ForEach(section.lines, id: \.title) { line in
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(line.title)
                                .font(.system(size: 12.5))
                                .fixedSize(horizontal: false, vertical: true)
                            if line.count > 1 {
                                Text("×\(line.count)")
                                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 8)
                            Text(line.days.count > 3 ? "\(line.days.count) 天" : line.days.joined(separator: " "))
                                .font(.system(size: 10.5))
                                .foregroundStyle(.tertiary)
                                .fixedSize()
                                .help(line.days.joined(separator: " "))
                        }
                        .padding(.leading, 4)
                    }
                }
            }
        }
    }

    private func sectionTitle(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 10.5, weight: .medium))
            .foregroundStyle(.tertiary)
    }
}

enum SummaryStyle {
    static func color(_ key: String?) -> Color {
        key.map { TagPalette.color($0) } ?? TagStyle.neutral
    }
}

/// 周一到周日每天做完了几件，一天一根柱子，按类型的颜色分段。
struct DayBars: View {
    let days: [WeekSummary.Day]
    private let barHeight: CGFloat = 72

    var body: some View {
        let most = max(days.map { $0.count }.max() ?? 1, 1)
        HStack(alignment: .bottom, spacing: 8) {
            ForEach(days, id: \.day) { day in
                VStack(spacing: 3) {
                    Text(day.count > 0 ? "\(day.count)" : " ")
                        .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                        .foregroundStyle(.secondary)
                    VStack(spacing: 1) {
                        // 段的顺序自上而下和「按类型」那一栏相反，这样第一种类型在最下面。
                        ForEach(Array(day.segments.enumerated().reversed()), id: \.offset) { _, segment in
                            Rectangle()
                                .fill(SummaryStyle.color(segment.color).opacity(0.8))
                                .frame(height: max(2, barHeight * CGFloat(segment.count) / CGFloat(most) - 1))
                        }
                        if day.count == 0 {
                            Rectangle()
                                .fill(Color.primary.opacity(day.isFuture ? 0.05 : 0.12))
                                .frame(height: 2)
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 3))
                    .frame(maxWidth: .infinity)
                    Text(day.name)
                        .font(.system(size: 10.5, weight: day.isToday ? .bold : .regular))
                        .foregroundStyle(day.isToday ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.secondary))
                    Text(day.label)
                        .font(.system(size: 9).monospacedDigit())
                        .foregroundStyle(.tertiary)
                }
                .frame(maxWidth: .infinity)
                .opacity(day.isFuture ? 0.45 : 1)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(day.name) 做完 \(day.count) 件")
            }
        }
        .frame(height: barHeight + 48, alignment: .bottom)
    }
}
