import SwiftUI

extension AITool {
    /// 每个工具一个颜色，方便一眼分清。
    var tint: Color {
        switch self {
        case .claude: return Color(red: 0.85, green: 0.47, blue: 0.34)
        case .codex: return Color(red: 0.10, green: 0.66, blue: 0.52)
        case .antigravity: return Color(red: 0.29, green: 0.56, blue: 0.96)
        }
    }
}

extension AIAlert.Kind {
    var word: String {
        switch self {
        case .finished: return "已结束"
        case .interrupted: return "中断了"
        case .needsInput: return "等你处理"
        }
    }

    var color: Color { self == .finished ? .green : .orange }

    var symbol: String {
        switch self {
        case .finished: return "checkmark.circle.fill"
        case .interrupted: return "exclamationmark.triangle.fill"
        case .needsInput: return "hand.raised.circle.fill"
        }
    }
}

enum AIText {
    /// 已经跑了多久。
    static func elapsed(_ seconds: TimeInterval) -> String {
        let s = max(0, Int(seconds))
        if s < 60 { return "不到 1 分钟" }
        if s < 3600 { return "\(s / 60) 分钟" }
        return "\(s / 3600) 小时 \(s % 3600 / 60) 分"
    }

    /// 多久以前结束的。
    static func ago(_ seconds: TimeInterval) -> String {
        let s = max(0, Int(seconds))
        if s < 60 { return "刚刚" }
        if s < 3600 { return "\(s / 60) 分钟前" }
        return "\(s / 3600) 小时前"
    }
}

// MARK: - 标题栏上的小标记

/// 有没看过的提醒时显示绿色铃铛 + 数量；否则显示进行中的对话数。
struct AIBadge: View {
    @ObservedObject var ai: AIMonitor

    var body: some View {
        if ai.isVisible, ai.alertCount > 0 {
            HStack(spacing: 2) {
                Image(systemName: "bell.fill").font(.system(size: 8, weight: .bold))
                Text("\(ai.alertCount)").font(.system(size: 10, weight: .bold).monospacedDigit())
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(Capsule().fill(ai.latestAlert?.alert?.color ?? .green))
            .allowsHitTesting(false)
        } else if ai.isVisible, ai.runningCount > 0 {
            HStack(spacing: 2) {
                Image(systemName: "sparkles").font(.system(size: 9, weight: .semibold))
                Text("\(ai.runningCount)").font(.system(size: 11, weight: .medium).monospacedDigit())
            }
            .foregroundStyle(.secondary)
            .allowsHitTesting(false)
        }
    }
}

// MARK: - 浮窗里的「AI 对话」一栏

struct AISection: View {
    @ObservedObject var ai: AIMonitor
    @AppStorage("fold.ai") private var folded = false

    /// 折叠后只留下还没看过的提醒。
    private var rows: [AIRow] { folded ? ai.rows.filter { $0.alert != nil } : ai.rows }

    var body: some View {
        VStack(spacing: 0) {
            FoldHeader(title: headerText, folded: $folded) {
                if ai.alertCount > 0 {
                    Button { ai.acknowledgeAll() } label: {
                        Text("知道了")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 4)
                            .frame(height: 14)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("把提醒都标为已看")
                }
            }

            if !folded, !ai.usage.isEmpty {
                // 「几点重置」「已重置」每 30 秒核对一次。
                TimelineView(.periodic(from: .now, by: 30)) { context in
                    AIUsageView(usage: ai.usage, now: context.date)
                }
            }

            if folded && rows.isEmpty {
                EmptyView()
            } else if ai.rows.isEmpty {
                Text("没有进行中的对话")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 5)
            } else {
                // 「3 分钟」「5 分钟前」这些字每 20 秒刷新一次。
                TimelineView(.periodic(from: .now, by: 20)) { context in
                    VStack(spacing: 1) {
                        ForEach(rows) { row in
                            AIRowView(row: row, now: context.date, open: { ai.open(row) })
                        }
                    }
                }
            }
        }
    }

    private var headerText: String {
        let running = ai.runningCount
        return running > 0 ? "AI 对话 · \(running) 个进行中" : "AI 对话"
    }
}

struct AIRowView: View {
    let row: AIRow
    let now: Date
    let open: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: open) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: symbol)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(symbolColor)
                    .frame(width: 18, height: 18)
                VStack(alignment: .leading, spacing: 1) {
                    Text(row.title)
                        .font(.system(size: 13))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    (Text(row.tool.displayName).foregroundColor(row.tool.tint)
                        + Text(" · " + stateText).foregroundColor(row.alert?.color ?? .secondary))
                        .font(.system(size: 10, weight: .medium))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Text(timeText)
                    .font(.system(size: 10, weight: .medium).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .fixedSize()
                    .padding(.top, 3)
            }
            .opacity(isQuiet ? 0.55 : 1)
            .padding(.horizontal, 12)
            .padding(.vertical, 4)
            .background(
                RoundedRectangle(cornerRadius: 6)
                    .fill(backgroundColor)
                    .padding(.horizontal, 4)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(row.appBundleID == nil ? "点一下标为已看" : "点一下打开 \(row.tool.displayName)")
        .accessibilityLabel("\(row.tool.displayName) \(row.title) \(stateText)")
    }

    /// 已经看过、也结束了的：淡一点。
    private var isQuiet: Bool { row.alert == nil && row.phase == .idle }

    private var symbol: String {
        if let alert = row.alert { return alert.symbol }
        switch row.phase {
        case .running: return "ellipsis.circle.fill"
        case .needsInput: return AIAlert.Kind.needsInput.symbol
        case .idle: return "checkmark.circle"
        }
    }

    private var symbolColor: Color {
        if let alert = row.alert { return alert.color }
        switch row.phase {
        case .running: return .accentColor
        case .needsInput: return .orange
        case .idle: return .secondary
        }
    }

    private var stateText: String {
        if let alert = row.alert { return alert.word }
        switch row.phase {
        case .running: return "进行中" + (row.detail.map { " · " + $0 } ?? "")
        case .needsInput: return AIAlert.Kind.needsInput.word
        case .idle: return AIAlert.Kind.finished.word
        }
    }

    private var timeText: String {
        guard let since = row.since else { return "" }
        let seconds = now.timeIntervalSince(since)
        return row.alert == nil && row.phase == .running ? AIText.elapsed(seconds) : AIText.ago(seconds)
    }

    private var backgroundColor: Color {
        if let alert = row.alert { return alert.color.opacity(hovering ? 0.28 : 0.18) }
        return Color.primary.opacity(hovering ? 0.06 : 0)
    }
}

// MARK: - 调试截图用的示例

extension AIMonitor {
    static func demoRows(now: Date) -> [AIRow] {
        [
            AIRow(id: "d1", tool: .codex, title: "整理测序数据的质控报告", phase: .idle, alert: .finished,
                  since: now.addingTimeInterval(-40), detail: nil, appBundleID: AIScanner.codexApp),
            AIRow(id: "d2", tool: .claude, title: "给浮窗加 AI 对话监控", phase: .needsInput, alert: .needsInput,
                  since: now.addingTimeInterval(-150), detail: nil, appBundleID: AIScanner.claudeApp),
            AIRow(id: "d3", tool: .claude, title: "改写实验方案第三部分，补上对照组的设置说明", phase: .running, alert: nil,
                  since: now.addingTimeInterval(-430), detail: "运行命令", appBundleID: AIScanner.claudeApp),
            AIRow(id: "d4", tool: .antigravity, title: "搭建数据分析流程", phase: .running, alert: nil,
                  since: now.addingTimeInterval(-4000), detail: "第 36 步", appBundleID: AIScanner.antigravityApp),
            AIRow(id: "d5", tool: .codex, title: "画一张流程示意图", phase: .idle, alert: nil,
                  since: now.addingTimeInterval(-900), detail: nil, appBundleID: AIScanner.codexApp),
        ]
    }
}
