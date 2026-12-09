import SwiftUI
import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins

// 「同步」窗口：连上自己的服务器、添加设备（二维码 / 配对链接）、看设备列表、断开。

struct SyncSettingsView: View {
    @ObservedObject var sync: SyncEngine
    @State private var address = ""
    @State private var linkText = ""
    @State private var busy = false
    @State private var message: String?
    @State private var confirmDisconnect = false
    @State private var confirmRemove: SyncAPI.Device?
    @State private var copied = false

    /// 这台设备在同步里叫什么（比如「张三的 MacBook Pro」）。
    static var deviceName: String {
        let name = Host.current().localizedName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return name.isEmpty ? "Mac" : String(name.prefix(40))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if sync.config != nil {
                connected
            } else {
                setup
            }
            if let message {
                Text(message)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
        }
        .padding(18)
        .frame(width: 440)
        .confirmationDialog("断开同步？", isPresented: $confirmDisconnect) {
            Button("断开", role: .destructive) { run { await sync.disconnect() } }
        } message: {
            Text("这台电脑上的待办都还在，只是不再和别的设备同步。以后可以用配对链接重新加入。")
        }
        .confirmationDialog("把「\(confirmRemove?.name ?? "")」移出同步？", isPresented: Binding(
            get: { confirmRemove != nil }, set: { if !$0 { confirmRemove = nil } })) {
            Button("移出", role: .destructive) {
                if let device = confirmRemove { run { try await sync.remove(device: device.id) } }
            }
        } message: {
            Text("那台设备马上就不能再同步了（它上面的待办还在）。手机丢了也可以这样把它踢出去。")
        }
    }

    // MARK: 还没连上

    private var setup: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("在自己的服务器上同步 Mac、iPhone 和 Windows 上的待办。")
                    .font(.system(size: 13, weight: .medium))
                Text("待办在设备上加密以后才上传，服务器上只有一串看不懂的密文；密钥只在你自己的设备之间传。")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            section("已经在别的设备上连好了") {
                Text("在那台设备的「同步」里点「添加设备」，把配对链接粘贴到这里（iPhone 直接扫二维码）。")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    TextField("floattodo://pair?…", text: $linkText)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12, design: .monospaced))
                        .onSubmit(join)
                    Button("加入", action: join)
                        .disabled(busy || linkText.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }

            section("这是第一台设备") {
                Text("填同步服务的地址，新建一份同步，这台电脑上的待办会原样传上去。")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    TextField("https://todo.example.com", text: $address)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit(create)
                    Button("新建同步", action: create)
                        .disabled(busy || address.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }

            if busy {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("正在连接…").font(.system(size: 11.5)).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func create() {
        let server = address
        run { try await sync.create(server: server, deviceName: Self.deviceName) }
    }

    private func join() {
        guard let link = SyncLink(linkText) else {
            message = SyncError.badLink.errorDescription
            return
        }
        run {
            try await sync.join(link, deviceName: Self.deviceName)
            linkText = ""
        }
    }

    // MARK: 已经连上

    private var connected: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Circle().fill(status.color).frame(width: 8, height: 8)
                VStack(alignment: .leading, spacing: 2) {
                    Text(status.text).font(.system(size: 13, weight: .medium))
                    Text(serverText)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
                Spacer()
                Button("立即同步") { sync.syncNow() }
                    .controlSize(.small)
                    .disabled(sync.phase == .revoked)
            }

            if let offer = sync.pairing {
                PairingCard(offer: offer, copied: $copied) { sync.closePairing() }
            }

            section("设备") {
                if sync.devices.isEmpty {
                    Text(sync.phase == .ok ? "正在读设备列表…" : "连上以后显示")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
                ForEach(sync.devices) { device in
                    HStack(spacing: 8) {
                        Image(systemName: Self.icon(device.name))
                            .frame(width: 16)
                            .foregroundStyle(.secondary)
                        Text(device.name).font(.system(size: 12.5))
                        if device.current == true {
                            Text("本机")
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 5).padding(.vertical, 1)
                                .background(Capsule().fill(Color.primary.opacity(0.07)))
                        }
                        Spacer()
                        if device.current != true {
                            Text(Self.ago(Date(timeIntervalSince1970: device.last_seen)))
                                .font(.system(size: 11))
                                .foregroundStyle(.tertiary)
                            Button("移出") { confirmRemove = device }
                                .controlSize(.small)
                                .buttonStyle(.borderless)
                        }
                    }
                }
                if sync.pairing == nil {
                    Button("添加设备…") {
                        copied = false
                        run { try await sync.offerPairing() }
                    }
                    .disabled(busy || sync.phase == .revoked)
                    .padding(.top, 2)
                }
            }

            HStack {
                Text("密钥存在这台电脑的钥匙串里。")
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
                Spacer()
                Button("断开同步…") { confirmDisconnect = true }
                    .controlSize(.small)
            }
        }
        .task(id: sync.config?.device) { await sync.refreshDevices() }
    }

    private var serverText: String {
        guard let config = sync.config else { return "" }
        let host = URL(string: config.server)?.host ?? config.server
        let pending = sync.pendingCount > 0 ? " · \(sync.pendingCount) 处改动待上传" : ""
        return "\(host) · 本机叫「\(config.deviceName)」" + pending
    }

    private var status: (text: String, color: Color) {
        switch sync.phase {
        case .off: return ("没有连上", .secondary)
        case .connecting: return ("正在连接…", .orange)
        case .ok:
            return ("已同步" + (sync.lastSync.map { "（\(Self.ago($0))）" } ?? ""), .green)
        case .offline(let text): return ("暂时连不上，会自动重试：\(text)", .orange)
        case .failed(let text): return (text, .red)
        case .revoked: return ("这台电脑已经被移出同步。断开以后可以重新配对。", .red)
        }
    }

    // MARK: 小工具

    private func section<Content: View>(_ title: String, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
            content()
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.04)))
    }

    private func run(_ body: @escaping @MainActor () async throws -> Void) {
        busy = true
        message = nil
        Task { @MainActor in
            do {
                try await body()
            } catch is CancellationError {
            } catch {
                message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
            busy = false
        }
    }

    static func icon(_ name: String) -> String {
        let lower = name.lowercased()
        if lower.contains("iphone") { return "iphone" }
        if lower.contains("ipad") { return "ipad" }
        if lower.contains("windows") || lower.contains("pc") { return "pc" }
        return "laptopcomputer"
    }

    static func ago(_ date: Date, now: Date = Date()) -> String {
        let seconds = now.timeIntervalSince(date)
        if seconds < 60 { return "刚刚" }
        if seconds < 3600 { return "\(Int(seconds / 60)) 分钟前" }
        if seconds < 86400 { return "\(Int(seconds / 3600)) 小时前" }
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "M月d日"
        return f.string(from: date)
    }
}

/// 添加设备：二维码 + 配对链接。
struct PairingCard: View {
    let offer: SyncEngine.PairingOffer
    @Binding var copied: Bool
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 14) {
                if let image = QRCode.image(offer.link.url, size: 156) {
                    Image(nsImage: image)
                        .interpolation(.none)
                        .resizable()
                        .frame(width: 156, height: 156)
                        .padding(6)
                        .background(RoundedRectangle(cornerRadius: 6).fill(Color.white))
                        .accessibilityLabel("配对二维码")
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text("添加设备").font(.system(size: 13, weight: .semibold))
                    Text("iPhone：打开浮窗待办，在「同步」里扫这个二维码（用系统相机扫也行）。")
                    Text("Windows：点「复制配对链接」，粘贴到那边「同步」的「加入」里。")
                    Text(expiryText)
                        .foregroundStyle(.secondary)
                }
                .font(.system(size: 11.5))
                .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button(copied ? "已复制" : "复制配对链接") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(offer.link.url, forType: .string)
                    copied = true
                }
                Spacer()
                Button("完成", action: close)
            }
            .controlSize(.small)
            Text("链接里带着密钥：只发给自己的设备，别发到群里。")
                .font(.system(size: 11))
                .foregroundStyle(.orange)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.accentColor.opacity(0.5)))
    }

    private var expiryText: String {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return "只能用一次，\(f.string(from: offer.expires)) 前有效。"
    }
}

enum QRCode {
    /// 黑白二维码（不模糊：放大时用最近邻）。
    static func image(_ text: String, size: CGFloat) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage, output.extent.width > 0 else { return nil }
        let scale = max(1, (size * 2 / output.extent.width).rounded(.down))
        let scaled = output.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        guard let cg = CIContext(options: [.useSoftwareRenderer: true]).createCGImage(scaled, from: scaled.extent) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: size, height: size))
    }
}
