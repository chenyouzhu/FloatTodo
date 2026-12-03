import AppKit
import SwiftUI

enum Layout {
    static let headerHeight: CGFloat = 38
    static let corner: CGFloat = 12
    static let defaultSize = NSSize(width: 280, height: 360)
    static let minExpanded = NSSize(width: 220, height: 160)
    static let minCollapsedWidth: CGFloat = 170
    static let maxSize = NSSize(width: 640, height: 1400)
}

/// 浮窗本体：无边框、浮在所有窗口之上、出现在所有桌面（包括全屏应用上面），
/// 点击它不会把当前正在用的应用切到后台。
final class FloatingPanel: NSPanel {
    init(contentRect: NSRect) {
        super.init(contentRect: contentRect,
                   styleMask: [.borderless, .nonactivatingPanel, .resizable],
                   backing: .buffered, defer: false)
        isFloatingPanel = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        hidesOnDeactivate = false
        // 不能让「按住背景任意处」都拖动窗口：那样拖一条待办排序时，整个浮窗也会跟着走。
        // 窗口只通过 WindowDragArea（标题栏、清单下方的空白处）拖动。
        isMovableByWindowBackground = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        // 只有点进输入框时才接管键盘；勾选、拖动都不抢键盘焦点。
        becomesKeyOnlyIfNeeded = true
        isReleasedWhenClosed = false
        animationBehavior = .none
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    /// 把键盘焦点还给之前的应用。
    func releaseKey() {
        makeFirstResponder(nil)
        guard isKeyWindow else { return }
        orderOut(nil)
        orderFrontRegardless()
    }

    /// 按 Esc 时做什么（不给就只是交还键盘）。
    var onCancel: (() -> Void)?

    override func cancelOperation(_ sender: Any?) {
        if let onCancel { onCancel() } else { releaseKey() }
    }

    // 应用不在前台时主菜单的快捷键不一定生效，这里兜底处理输入框里的 ⌘X/C/V/A/Z。
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if super.performKeyEquivalent(with: event) { return true }
        guard event.type == .keyDown else { return false }
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        guard let key = event.charactersIgnoringModifiers?.lowercased() else { return false }
        var action: Selector?
        if flags == .command {
            switch key {
            case "x": action = #selector(NSText.cut(_:))
            case "c": action = #selector(NSText.copy(_:))
            case "v": action = #selector(NSText.paste(_:))
            case "a": action = #selector(NSText.selectAll(_:))
            case "z": action = Selector(("undo:"))
            default: break
            }
        } else if flags == [.command, .shift], key == "z" {
            action = Selector(("redo:"))
        }
        guard let action else { return false }
        return NSApp.sendAction(action, to: nil, from: self)
    }

    /// 给毛玻璃背景用的圆角遮罩（可拉伸）。
    static func roundedMask(radius: CGFloat) -> NSImage {
        let edge = radius * 2 + 1
        let image = NSImage(size: NSSize(width: edge, height: edge), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        image.resizingMode = .stretch
        return image
    }
}

/// 让浮窗在不是当前窗口时，第一下点击就能点中按钮（否则第一下只会被用来“激活”窗口）。
final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    /// 在内容上按住鼠标不拖动窗口（拖动待办是排序，不是挪窗口）。
    override var mouseDownCanMoveWindow: Bool { false }
}

/// 可以拖动整个浮窗的区域：标题栏（双击收起/展开）和清单下方的空白处。
struct WindowDragArea: NSViewRepresentable {
    /// 调试用：把所有拖动区域涂上颜色，截图时能看清它们在哪。
    static var debugTint = false

    var onDoubleClick: () -> Void = {}

    func makeNSView(context: Context) -> DragView {
        let view = DragView()
        view.onDoubleClick = onDoubleClick
        return view
    }

    func updateNSView(_ nsView: DragView, context: Context) {
        nsView.onDoubleClick = onDoubleClick
    }

    final class DragView: NSView {
        var onDoubleClick: () -> Void = {}

        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func draw(_ dirtyRect: NSRect) {
            guard WindowDragArea.debugTint else { return }
            NSColor.systemPink.withAlphaComponent(0.35).setFill()
            bounds.fill()
        }

        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2 {
                onDoubleClick()
            } else {
                window?.performDrag(with: event)
            }
        }
    }
}
