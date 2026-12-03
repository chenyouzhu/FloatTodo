import SwiftUI
import AppKit
import Carbon.HIToolbox

/// 快捷键设置窗口背后的状态。真正的登记和保存由 AppController 做（apply）。
final class HotKeySettings: ObservableObject {
    /// 当前生效的快捷键；nil 是停用。
    @Published private(set) var combo: KeyCombo?
    @Published private(set) var recording = false
    @Published private(set) var message: String?
    @Published private(set) var isError = false

    /// 换成这个快捷键（nil 是停用）并保存；返回是否登记成功。
    var apply: (KeyCombo?) -> Bool = { _ in true }
    /// 录新快捷键时先把现在的撤掉，这样按现在的组合也能录进去。
    var suspend: () -> Void = {}

    private var monitor: Any?

    init(combo: KeyCombo?) {
        self.combo = combo
    }

    func startRecording() {
        guard !recording else { return }
        recording = true
        show("按下想用的组合键。按 Esc 取消。")
        suspend()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.recording else { return event }
            self.handle(event)
            return nil
        }
    }

    /// 取消录制，恢复原来的快捷键。
    func cancelRecording() {
        guard recording else { return }
        finishRecording()
        _ = apply(combo)
        message = nil
    }

    private func finishRecording() {
        recording = false
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    private func handle(_ event: NSEvent) {
        let candidate = KeyCombo(event: event)
        if Int(candidate.keyCode) == kVK_Escape && candidate.modifiers == 0 {
            cancelRecording()
            return
        }
        guard candidate.isUsable else {
            show("要带上 ⌘、⌃、⌥ 里的至少一个，不然平时打字就会触发。再按一次。", error: true)
            return
        }
        finishRecording()
        set(candidate)
    }

    func restoreDefault() {
        if recording { finishRecording() }
        set(.standard)
    }

    func disable() {
        if recording { finishRecording() }
        _ = apply(nil)
        combo = nil
        show("已停用。点上面的框可以重新设一个。")
    }

    private func set(_ candidate: KeyCombo) {
        if apply(candidate) {
            combo = candidate
            show("已设为 \(candidate.label)。")
        } else {
            // 没登记上：恢复原来的。
            _ = apply(combo)
            show("「\(candidate.label)」没有登记上，可能被别的应用占用了，换一个试试。", error: true)
        }
    }

    private func show(_ text: String, error: Bool = false) {
        message = text
        isError = error
    }
}

struct HotKeySettingsView: View {
    @ObservedObject var settings: HotKeySettings

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("在任何应用里按下它：浮窗出现，光标直接进到输入栏，打字、回车就加一条待办。再按一次或按 Esc，浮窗回到刚才的样子（原来是收起的就收起，原来是隐藏的就隐藏）。")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Button {
                if settings.recording { settings.cancelRecording() } else { settings.startRecording() }
            } label: {
                Text(boxText)
                    .font(.system(size: settings.recording || settings.combo == nil ? 13 : 20, weight: .medium))
                    .kerning(settings.recording || settings.combo == nil ? 0 : 3)
                    .foregroundStyle(settings.recording || settings.combo == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
                    .frame(maxWidth: .infinity)
                    .frame(height: 44)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.06)))
                    .overlay(RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(settings.recording ? Color.accentColor : Color.primary.opacity(0.15),
                                      lineWidth: settings.recording ? 2 : 1))
                    .contentShape(RoundedRectangle(cornerRadius: 8))
            }
            .buttonStyle(.plain)
            .help("点一下，然后按下新的组合键")
            .accessibilityLabel("快捷键：\(settings.combo?.label ?? "未设置")。点击后按下新的组合键")

            HStack(spacing: 8) {
                Button("恢复默认（\(KeyCombo.standard.label)）") { settings.restoreDefault() }
                    .disabled(settings.combo == .standard && !settings.recording)
                Button("停用") { settings.disable() }
                    .disabled(settings.combo == nil && !settings.recording)
                Spacer()
            }
            .controlSize(.small)

            Text(settings.message ?? " ")
                .font(.system(size: 11.5))
                .foregroundStyle(settings.isError ? AnyShapeStyle(Color.red) : AnyShapeStyle(.secondary))
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, minHeight: 30, alignment: .topLeading)
        }
        .padding(16)
        .frame(width: 360)
    }

    private var boxText: String {
        if settings.recording { return "请按下新的快捷键…" }
        return settings.combo?.label ?? "未设置，点这里设一个"
    }
}
