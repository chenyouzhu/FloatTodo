import SwiftUI

enum ByteText {
    /// 「739 GB」「1.5 TB」。服务器和内存按 1024 进位，本机磁盘按 1000（和访达一致）。
    static func string(_ bytes: UInt64, base: Double = 1024) -> String {
        let units = ["B", "KB", "MB", "GB", "TB", "PB"]
        var value = Double(bytes)
        var index = 0
        while value >= base, index < units.count - 1 {
            value /= base
            index += 1
        }
        var number = value >= 100 || index < 3 ? String(format: "%.0f", value) : String(format: "%.1f", value)
        if number.hasSuffix(".0") { number.removeLast(2) }
        return number + " " + units[index]
    }

    /// roundUp：磁盘占用和 df 一样向上取整（97.2% 写成 98%）。
    static func percent(_ fraction: Double?, roundUp: Bool = false) -> String {
        guard let fraction else { return "—" }
        let value = min(1, max(0, fraction)) * 100
        return "\(Int(roundUp ? (value - 0.0001).rounded(.up) : value.rounded()))%"
    }
}

enum UsageLevel {
    /// 占用越高颜色越警示。
    static func color(_ fraction: Double?) -> Color {
        guard let fraction else { return .secondary }
        if fraction >= 0.9 { return .red }
        if fraction >= 0.75 { return .orange }
        return .green
    }
}

// MARK: - 可以折叠的栏目标题

struct FoldHeader<Trailing: View>: View {
    let title: String
    @Binding var folded: Bool
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack(spacing: 4) {
            Button { folded.toggle() } label: {
                HStack(spacing: 3) {
                    Image(systemName: folded ? "chevron.right" : "chevron.down")
                        .font(.system(size: 7, weight: .bold))
                        .frame(width: 8)
                    Text(title)
                        .font(.system(size: 10, weight: .medium))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .foregroundStyle(.tertiary)
                .frame(height: 14)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(folded ? "展开这一栏" : "折叠这一栏")
            Spacer(minLength: 4)
            trailing()
        }
        .padding(.leading, 12)
        .padding(.trailing, 12)
        .padding(.top, 6)
        .padding(.bottom, 2)
    }
}

extension FoldHeader where Trailing == EmptyView {
    init(title: String, folded: Binding<Bool>) {
        self.init(title: title, folded: folded) { EmptyView() }
    }
}

// MARK: - 「资源监控」一栏

struct SystemSection: View {
    @ObservedObject var system: SystemMonitor
    @AppStorage("fold.system") private var folded = false
    /// 每台机器点开看的是哪一样（没有 = 收着）。
    @State private var selected: [String: MonitorResource] = [:]
    @State private var appeared = false

    var body: some View {
        VStack(spacing: 0) {
            FoldHeader(title: headerText, folded: $folded)
            if !folded {
                // 「N 秒前」和掉线变灰每 10 秒核对一次。
                TimelineView(.periodic(from: .now, by: 10)) { context in
                    VStack(spacing: 0) {
                        ForEach(system.machines) { machine in
                            MachineRow(machine: machine, now: context.date, selected: selected[machine.id]) { resource in
                                selected[machine.id] = resource
                            }
                        }
                    }
                }
            }
        }
        .onAppear {
            if !appeared, selected.isEmpty { selected = system.debugExpanded }
            appeared = true
        }
        // 本机的详情开着时才统计各程序。
        .onChange(of: showsPrograms, initial: true) { _, on in system.setShowsPrograms(on) }
        .onDisappear { system.setShowsPrograms(false) }
    }

    private var showsPrograms: Bool {
        !folded && system.isVisible && selected[SystemMonitor.localID] != nil
    }

    /// 折叠时把本机的几个数直接写在标题上。
    private var headerText: String {
        guard folded, let local = system.machines.first(where: { $0.link == .local }), local.updated != nil else {
            return "资源监控"
        }
        let stats = local.stats
        var parts = ["资源监控", "CPU \(ByteText.percent(stats.cpu))"]
        if let gpu = stats.gpuFraction { parts.append("GPU \(ByteText.percent(gpu))") }
        parts.append("内存 \(ByteText.percent(stats.memoryFraction))")
        parts.append("磁盘 \(ByteText.percent(stats.primaryDisk?.fraction, roundUp: true))")
        return parts.joined(separator: " · ")
    }
}

struct MiniGauge: View {
    let label: String
    let value: Double?
    var roundUp = false
    var selected = false

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            // 一行放四个数时窄一点：字可以稍微缩小，但不撑破浮窗。
            (Text(label).foregroundColor(selected ? Color.accentColor : .secondary)
             + Text(" " + ByteText.percent(value, roundUp: roundUp)))
                .font(.system(size: 10, weight: .medium).monospacedDigit())
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.10))
                    Capsule().fill(UsageLevel.color(value))
                        .frame(width: value == nil ? 0 : max(3, geo.size.width * CGFloat(min(1, max(0, value ?? 0)))))
                }
            }
            .frame(height: 3)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// 详情里的数字写法。
enum UsageText {
    /// 占整台机器的百分之几：小的带一位小数。
    static func share(_ fraction: Double) -> String {
        let value = max(0, fraction) * 100
        if value < 0.1 { return "<0.1%" }
        return value < 10 ? String(format: "%.1f%%", value) : String(format: "%.0f%%", min(value, 999))
    }

    static func cores(_ count: Double) -> String {
        if count < 0.1 { return "<0.1 核" }
        return count < 10 ? String(format: "%.1f 核", count) : String(format: "%.0f 核", count)
    }

    /// 每秒读写多少（和「活动监视器」一样按 1000 进位，MB 以上带一位小数）。
    static func rate(_ bytesPerSecond: Double) -> String {
        var value = max(0, bytesPerSecond)
        if value < 0.5 { return "0" }
        let units = ["B", "KB", "MB", "GB", "TB"]
        var index = 0
        while value >= 1000, index < units.count - 1 {
            value /= 1000
            index += 1
        }
        var number = index >= 2 && value < 100 ? String(format: "%.1f", value) : String(format: "%.0f", value)
        if number.hasSuffix(".0") { number.removeLast(2) }
        return "\(number) \(units[index])/s"
    }
}

struct MachineRow: View {
    let machine: Machine
    let now: Date
    let selected: MonitorResource?
    let select: (MonitorResource?) -> Void
    @State private var hovering = false

    private var stats: MachineStats { machine.stats }
    private var isLocal: Bool { machine.link == .local }
    private var age: TimeInterval { machine.updated.map { now.timeIntervalSince($0) } ?? 0 }
    /// 服务器的数据超过 20 秒没更新：变灰。
    private var isStale: Bool { !isLocal && age > 20 }
    private var base: Double { isLocal ? 1000 : 1024 }
    private var hasData: Bool { machine.updated != nil && !isOffline }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .center, spacing: 6) {
                Button { toggle(.cpu) } label: {
                    Text(machine.name)
                        .font(.system(size: 12, weight: .medium))
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(width: 54, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!hasData)
                .help(selected == nil ? "点一下看详情" : "点一下收起详情")
                summary
            }
            // 服务器的显卡单独一行，点它看各用户占的显卡。
            if hasData, !isLocal, !stats.gpus.isEmpty {
                Button { toggle(.gpu) } label: {
                    Text(gpuSummary)
                        .font(.system(size: 10, weight: .medium).monospacedDigit())
                        .foregroundStyle(selected == .gpu ? Color.accentColor : .secondary)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.leading, 60)
                .opacity(isStale ? 0.45 : 1)
                .help(selected == .gpu ? "点一下收起" : "点一下看谁在用显卡")
            }
            if let selected, machine.updated != nil { details(selected) }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 4)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(Color.primary.opacity(hovering ? 0.06 : 0))
                .padding(.horizontal, 4)
        )
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(machine.name) CPU \(ByteText.percent(stats.cpu)) 内存 \(ByteText.percent(stats.memoryFraction))")
    }

    private func toggle(_ resource: MonitorResource) {
        // 点名字：开着就收起；点某个数：换成看那一样，再点一下收起。
        if selected == resource || (resource == .cpu && selected != nil) { select(nil) } else { select(resource) }
    }

    private var isOffline: Bool {
        if case .offline = machine.link { return true }
        return false
    }

    @ViewBuilder
    private var summary: some View {
        if case .offline(let reason) = machine.link {
            note("连不上：" + reason)
        } else if machine.updated == nil {
            note(isLocal ? "读取中…" : "连接中…")
        } else {
            HStack(spacing: isLocal && stats.gpuFraction != nil ? 6 : 8) {
                gauge(.cpu, "CPU", stats.cpu)
                if isLocal, let gpu = stats.gpuFraction { gauge(.gpu, "GPU", gpu) }
                gauge(.memory, "内存", stats.memoryFraction)
                gauge(.disk, diskLabel, stats.primaryDisk?.fraction, roundUp: true)
            }
            .opacity(isStale ? 0.45 : 1)
        }
    }

    private func gauge(_ resource: MonitorResource, _ label: String, _ value: Double?, roundUp: Bool = false) -> some View {
        Button { select(selected == resource ? nil : resource) } label: {
            MiniGauge(label: label, value: value, roundUp: roundUp, selected: selected == resource)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(selected == resource ? "点一下收起" : (isLocal ? "点一下看哪些程序在用" : (resource == .disk ? "点一下看各个盘" : "点一下看哪些用户在用")))
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 10))
            .foregroundStyle(.secondary)
            .lineLimit(2)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// 服务器上显示的是主目录所在的盘（比如 /home），名字短就直接写出来。
    private var diskLabel: String {
        guard !isLocal, let mount = stats.primaryDisk?.mount, mount != "/", mount.count <= 6 else { return "磁盘" }
        return mount
    }

    private var gpuSummary: String {
        let gpus = stats.gpus
        let used = gpus.reduce(UInt64(0)) { $0 + $1.memoryUsed }
        let total = gpus.reduce(UInt64(0)) { $0 + $1.memoryTotal }
        let average = gpus.reduce(0.0) { $0 + $1.utilization } / Double(max(1, gpus.count))
        let head = gpus.count == 1 ? "GPU" : "GPU ×\(gpus.count) 平均"
        return "\(head) \(ByteText.percent(average)) · 显存 \(ByteText.string(used)) / \(ByteText.string(total))"
    }

    // MARK: 详情

    private func details(_ resource: MonitorResource) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            if isStale { Text("这是 \(Int(age)) 秒前的数据").foregroundStyle(.orange) }
            switch resource {
            case .cpu:
                if !overview.isEmpty { Text(overview) }
            case .memory:
                if let used = stats.memoryUsed, let total = stats.memoryTotal {
                    Text("内存 \(ByteText.string(used)) / \(ByteText.string(total))")
                }
            case .gpu:
                gpuLines
            case .disk:
                diskLines
            }
            consumers(resource)
        }
        .font(.system(size: 10).monospacedDigit())
        .foregroundStyle(.secondary)
        .padding(.leading, 60)
        .padding(.top, 1)
        .padding(.bottom, 2)
    }

    @ViewBuilder
    private var gpuLines: some View {
        if isLocal {
            ForEach(Array(stats.gpus.enumerated()), id: \.offset) { index, gpu in
                let head = stats.gpus.count > 1 ? "GPU \(index)" : "GPU"
                if gpu.memoryTotal > 0 {
                    Text("\(head) \(ByteText.percent(gpu.utilization)) · 显存 \(ByteText.string(gpu.memoryUsed)) / \(ByteText.string(gpu.memoryTotal))")
                } else {
                    Text("\(head) \(ByteText.percent(gpu.utilization)) · 占用内存 \(ByteText.string(gpu.memoryUsed))")
                }
            }
        } else if stats.gpus.count > 1 {
            ForEach(Array(stats.gpus.enumerated()), id: \.offset) { index, gpu in
                Text("GPU \(index)  \(ByteText.percent(gpu.utilization))  显存 \(ByteText.string(gpu.memoryUsed)) / \(ByteText.string(gpu.memoryTotal))")
            }
        }
    }

    private var diskLines: some View {
        ForEach(sortedDisks.prefix(12)) { disk in
            HStack(spacing: 6) {
                Text(isLocal ? "磁盘" : disk.mount)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text("\(ByteText.string(disk.used, base: base)) / \(ByteText.string(disk.total, base: base))")
                    .fixedSize()
                Text(ByteText.percent(disk.fraction, roundUp: true))
                    .foregroundStyle(disk.fraction >= 0.9 ? Color.red : (disk.fraction >= 0.75 ? Color.orange : Color.secondary))
                    .frame(width: 30, alignment: .trailing)
            }
        }
    }

    /// 占得最多的几个程序（本机）或用户（服务器）。服务器的磁盘只看容量，不按人算。
    @ViewBuilder
    private func consumers(_ resource: MonitorResource) -> some View {
        if isLocal || resource != .disk {
            let who = isLocal ? "程序" : "用户"
            if stats.consumers == nil {
                Text(isLocal ? "正在统计各程序…" : "正在统计各用户…").foregroundStyle(.tertiary)
            } else {
                let top = stats.top(resource)
                Text(caption(resource, who: who))
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(.tertiary)
                    .padding(.top, 2)
                if top.isEmpty {
                    Text(emptyText(resource, who: who)).foregroundStyle(.tertiary)
                } else {
                    ForEach(top) { entry in
                        let values = columns(entry, resource)
                        HStack(spacing: 6) {
                            Text(entry.name)
                                .foregroundStyle(.primary.opacity(0.8))
                                .lineLimit(1)
                                .truncationMode(.tail)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            if !values.secondary.isEmpty {
                                Text(values.secondary).lineLimit(1).fixedSize()
                            }
                            Text(values.primary)
                                .foregroundStyle(.primary.opacity(0.8))
                                .lineLimit(1)
                                .fixedSize()
                                .frame(minWidth: 34, alignment: .trailing)
                        }
                        .help(entry.processes > 1 ? "\(entry.name)：\(entry.processes) 个进程" : entry.name)
                    }
                }
            }
        }
    }

    private func caption(_ resource: MonitorResource, who: String) -> String {
        switch resource {
        case .cpu, .memory: return "占得最多的\(who)"
        case .gpu: return isLocal ? "在用 GPU 的程序" : "在用显卡的用户"
        case .disk: return "正在读写磁盘的程序（只算你自己的）"
        }
    }

    private func emptyText(_ resource: MonitorResource, who: String) -> String {
        switch resource {
        case .cpu: return "没有\(who)明显占用 CPU"
        case .memory: return "没有读到各\(who)的内存"
        case .gpu: return isLocal ? "现在没有程序在用 GPU" : "现在没有人在用显卡"
        case .disk: return "现在没有程序在读写磁盘"
        }
    }

    /// 一行右边的两个数：次要的（灰）和主要的。
    private func columns(_ entry: UsageEntry, _ resource: MonitorResource) -> (secondary: String, primary: String) {
        switch resource {
        case .cpu:
            let cores = Double(max(1, stats.cores ?? 1))
            return (UsageText.cores(entry.cpu), UsageText.share(entry.cpu / cores))
        case .memory:
            let share = stats.memoryTotal.map { $0 > 0 ? UsageText.share(Double(entry.memory) / Double($0)) : "" } ?? ""
            return (share, ByteText.string(entry.memory))
        case .gpu:
            if isLocal { return ("", UsageText.share(min(1, entry.gpu ?? 0))) }
            var parts: [String] = []
            if let gpu = entry.gpu {
                parts.append(ByteText.percent(gpu / Double(max(1, entry.gpuCards.count))))
            }
            if !entry.gpuCards.isEmpty { parts.append("卡 " + entry.gpuCards.map(String.init).joined(separator: ",")) }
            return (parts.joined(separator: " · "), entry.gpuMemory > 0 ? ByteText.string(entry.gpuMemory) : "—")
        case .disk:
            return ("读 " + UsageText.rate(entry.diskRead), "写 " + UsageText.rate(entry.diskWrite))
        }
    }

    private var overview: String {
        var parts: [String] = []
        if let cores = stats.cores { parts.append("\(cores) 核") }
        if let load = stats.load { parts.append("负载 " + String(format: load >= 100 ? "%.0f" : "%.2f", load)) }
        return parts.joined(separator: " · ")
    }

    /// 主目录所在的盘排第一，其余按占用从高到低；太小的分区（不到 20 GB）不列。
    private var sortedDisks: [DiskUsage] {
        let home = stats.primaryDisk?.mount
        return stats.disks
            .filter { $0.mount == home || $0.mount == "/" || $0.total >= 20 * 1_073_741_824 }
            .sorted { a, b in
                if (a.mount == home) != (b.mount == home) { return a.mount == home }
                if a.fraction != b.fraction { return a.fraction > b.fraction }
                return a.mount < b.mount
            }
    }
}

// MARK: - 调试截图用的示例

extension SystemMonitor {
    /// 示例截图里各台展开哪一样。
    static let demoExpanded: [String: MonitorResource] = [localID: .gpu, "b": .cpu, "c": .gpu]

    static func demoMachines(now: Date) -> [Machine] {
        let gb: UInt64 = 1_073_741_824
        let mb: UInt64 = 1_048_576
        func disk(_ mount: String, _ used: UInt64, _ available: UInt64) -> DiskUsage {
            DiskUsage(mount: mount, used: used * gb, available: available * gb)
        }
        func program(_ name: String, cpu: Double, memory: UInt64, gpu: Double, read: Double = 0, write: Double = 0) -> UsageEntry {
            UsageEntry(name: name, cpu: cpu, memory: memory * mb, gpu: gpu, diskRead: read, diskWrite: write, processes: 1)
        }
        func user(_ name: String, cpu: Double, memory: UInt64, gpu: Double? = nil, gpuMemory: UInt64 = 0, cards: [Int] = []) -> UsageEntry {
            UsageEntry(name: name, cpu: cpu, memory: memory * gb, gpu: gpu, gpuMemory: gpuMemory * gb, gpuCards: cards, processes: 3)
        }
        return [
            Machine(id: localID, name: "本机", link: .local,
                    stats: MachineStats(cpu: 0.23, memoryUsed: 11 * gb, memoryTotal: 16 * gb,
                                        disks: [disk("/", 280, 180)], homeMount: "/", load: 2.31, cores: 10,
                                        gpus: [GPUUsage(utilization: 0.31, memoryUsed: 2 * gb + 400 * mb, memoryTotal: 0)],
                                        consumers: [
                                            program("浏览器", cpu: 0.92, memory: 3100, gpu: 0.12, read: 1_200_000, write: 300_000),
                                            program("WindowServer", cpu: 0.41, memory: 820, gpu: 0.14),
                                            program("照片", cpu: 0.18, memory: 640, gpu: 0.04, read: 8_400_000),
                                            program("浮窗待办", cpu: 0.02, memory: 90, gpu: 0.003),
                                            program("音乐", cpu: 0.05, memory: 310, gpu: 0),
                                        ]),
                    updated: now),
            Machine(id: "a", name: "计算节点", link: .online,
                    stats: MachineStats(cpu: 0.02, memoryUsed: 9 * gb, memoryTotal: 376 * gb,
                                        disks: [disk("/", 296, 560), disk("/scratch_ssd", 2855, 620)], homeMount: "/",
                                        load: 0.19, cores: 80),
                    updated: now),
            Machine(id: "b", name: "lab-0", link: .online,
                    stats: MachineStats(cpu: 0.77, memoryUsed: 705 * gb, memoryTotal: 1511 * gb,
                                        disks: [disk("/", 28358, 6800), disk("/home", 34436, 700), disk("/data", 117363, 5200)],
                                        homeMount: "/home", load: 111.2, cores: 144,
                                        consumers: [
                                            user("alice", cpu: 64.2, memory: 380),
                                            user("bob", cpu: 31.5, memory: 210),
                                            user("carol", cpu: 12.0, memory: 72),
                                            user("root", cpu: 0.6, memory: 18),
                                        ]),
                    updated: now),
            Machine(id: "c", name: "lab-1", link: .online,
                    stats: MachineStats(cpu: 0.0, memoryUsed: 8 * gb, memoryTotal: 376 * gb,
                                        disks: [disk("/", 272, 590), disk("/home", 25705, 620)], homeMount: "/home",
                                        load: 0.03, cores: 96,
                                        gpus: [GPUUsage(utilization: 0.35, memoryUsed: 3 * gb, memoryTotal: 12 * gb)],
                                        consumers: [
                                            user("dave", cpu: 1.0, memory: 6, gpu: 0.35, gpuMemory: 3, cards: [0]),
                                            user("root", cpu: 0.1, memory: 2),
                                        ]),
                    updated: now),
            Machine(id: "d", name: "另一台", link: .offline("连接超时")),
        ]
    }
}
