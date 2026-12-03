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
    /// 点开看详情的机器。
    @State private var expanded: Set<String> = []

    var body: some View {
        VStack(spacing: 0) {
            FoldHeader(title: headerText, folded: $folded)
            if !folded {
                // 「N 秒前」和掉线变灰每 10 秒核对一次。
                TimelineView(.periodic(from: .now, by: 10)) { context in
                    VStack(spacing: 0) {
                        ForEach(system.machines) { machine in
                            MachineRow(machine: machine, now: context.date,
                                       expanded: expanded.contains(machine.id) || system.debugExpandAll) {
                                if expanded.contains(machine.id) { expanded.remove(machine.id) } else { expanded.insert(machine.id) }
                            }
                        }
                    }
                }
            }
        }
    }

    /// 折叠时把本机的三个数直接写在标题上。
    private var headerText: String {
        guard folded, let local = system.machines.first(where: { $0.link == .local }), local.updated != nil else {
            return "资源监控"
        }
        let stats = local.stats
        return "资源监控 · CPU \(ByteText.percent(stats.cpu)) · 内存 \(ByteText.percent(stats.memoryFraction)) · 磁盘 \(ByteText.percent(stats.primaryDisk?.fraction, roundUp: true))"
    }
}

struct MiniGauge: View {
    let label: String
    let value: Double?
    var roundUp = false

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 3) {
                Text(label).foregroundStyle(.secondary)
                Text(ByteText.percent(value, roundUp: roundUp))
            }
            .font(.system(size: 10, weight: .medium).monospacedDigit())
            .lineLimit(1)
            .fixedSize()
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

struct MachineRow: View {
    let machine: Machine
    let now: Date
    let expanded: Bool
    let toggle: () -> Void
    @State private var hovering = false

    private var stats: MachineStats { machine.stats }
    private var isLocal: Bool { machine.link == .local }
    private var age: TimeInterval { machine.updated.map { now.timeIntervalSince($0) } ?? 0 }
    /// 服务器的数据超过 20 秒没更新：变灰。
    private var isStale: Bool { !isLocal && age > 20 }
    private var base: Double { isLocal ? 1000 : 1024 }

    var body: some View {
        Button(action: toggle) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .center, spacing: 6) {
                    Text(machine.name)
                        .font(.system(size: 12, weight: .medium))
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(width: 54, alignment: .leading)
                    summary
                }
                if machine.updated != nil, !isOffline, !stats.gpus.isEmpty {
                    Text(gpuSummary)
                        .font(.system(size: 10, weight: .medium).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .padding(.leading, 60)
                        .opacity(isStale ? 0.45 : 1)
                }
                if expanded, machine.updated != nil { details }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 4)
            .background(
                RoundedRectangle(cornerRadius: 6)
                    .fill(Color.primary.opacity(hovering ? 0.06 : 0))
                    .padding(.horizontal, 4)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(expanded ? "点一下收起详情" : "点一下看详情")
        .accessibilityLabel("\(machine.name) CPU \(ByteText.percent(stats.cpu)) 内存 \(ByteText.percent(stats.memoryFraction))")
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
            HStack(spacing: 8) {
                MiniGauge(label: "CPU", value: stats.cpu)
                MiniGauge(label: "内存", value: stats.memoryFraction)
                MiniGauge(label: diskLabel, value: stats.primaryDisk?.fraction, roundUp: true)
            }
            .opacity(isStale ? 0.45 : 1)
        }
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

    private var details: some View {
        VStack(alignment: .leading, spacing: 2) {
            if isStale { Text("这是 \(Int(age)) 秒前的数据").foregroundStyle(.orange) }
            Text(overview)
            if let used = stats.memoryUsed, let total = stats.memoryTotal {
                Text("内存 \(ByteText.string(used)) / \(ByteText.string(total))")
            }
            if stats.gpus.count > 1 {
                ForEach(Array(stats.gpus.enumerated()), id: \.offset) { index, gpu in
                    Text("GPU \(index)  \(ByteText.percent(gpu.utilization))  显存 \(ByteText.string(gpu.memoryUsed)) / \(ByteText.string(gpu.memoryTotal))")
                }
            }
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
        .font(.system(size: 10).monospacedDigit())
        .foregroundStyle(.secondary)
        .padding(.leading, 60)
        .padding(.top, 1)
        .padding(.bottom, 2)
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
    static func demoMachines(now: Date) -> [Machine] {
        let gb: UInt64 = 1_073_741_824
        func disk(_ mount: String, _ used: UInt64, _ available: UInt64) -> DiskUsage {
            DiskUsage(mount: mount, used: used * gb, available: available * gb)
        }
        return [
            Machine(id: localID, name: "本机", link: .local,
                    stats: MachineStats(cpu: 0.23, memoryUsed: 11 * gb, memoryTotal: 16 * gb,
                                        disks: [disk("/", 280, 180)], homeMount: "/", load: 2.31, cores: 10),
                    updated: now),
            Machine(id: "a", name: "计算节点", link: .online,
                    stats: MachineStats(cpu: 0.02, memoryUsed: 9 * gb, memoryTotal: 376 * gb,
                                        disks: [disk("/", 296, 560), disk("/scratch_ssd", 2855, 620)], homeMount: "/",
                                        load: 0.19, cores: 80),
                    updated: now),
            Machine(id: "b", name: "lab-0", link: .online,
                    stats: MachineStats(cpu: 0.77, memoryUsed: 705 * gb, memoryTotal: 1511 * gb,
                                        disks: [disk("/", 28358, 6800), disk("/home", 34436, 700), disk("/data", 117363, 5200)],
                                        homeMount: "/home", load: 111.2, cores: 144),
                    updated: now),
            Machine(id: "c", name: "lab-1", link: .online,
                    stats: MachineStats(cpu: 0.0, memoryUsed: 8 * gb, memoryTotal: 376 * gb,
                                        disks: [disk("/", 272, 590), disk("/home", 25705, 620)], homeMount: "/home",
                                        load: 0.03, cores: 96,
                                        gpus: [GPUUsage(utilization: 0.35, memoryUsed: 3 * gb, memoryTotal: 12 * gb)]),
                    updated: now),
            Machine(id: "d", name: "另一台", link: .offline("连接超时")),
        ]
    }
}
