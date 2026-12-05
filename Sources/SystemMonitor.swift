import Foundation
import AppKit
import Combine
import IOKit

// MARK: - 数据

struct DiskUsage: Equatable, Identifiable {
    var mount: String
    var used: UInt64        // 字节
    var available: UInt64   // 字节
    var id: String { mount }
    var total: UInt64 { used + available }
    /// 和 df 的「已用%」同一个算法。
    var fraction: Double { total > 0 ? Double(used) / Double(total) : 0 }
}

struct GPUUsage: Equatable {
    var utilization: Double   // 0...1
    var memoryUsed: UInt64    // 字节
    var memoryTotal: UInt64   // 0 = 不知道（Mac 的 GPU 和内存共用）
}

/// 点开一个数看的是哪一样。
enum MonitorResource: String, CaseIterable {
    case cpu, gpu, memory, disk
}

/// 本机上的一个程序，或者服务器上的一个用户，各占了多少。
struct UsageEntry: Equatable, Identifiable {
    var name: String
    /// 用了几个核（1 = 一个核满载）。
    var cpu: Double = 0
    var memory: UInt64 = 0
    /// 本机：GPU 忙于它的时间占比；服务器：它在各张卡上的占用率之和（1 = 一张卡满载）。nil = 读不到。
    var gpu: Double?
    /// 服务器：占的显存。
    var gpuMemory: UInt64 = 0
    /// 服务器：在用哪几张卡。
    var gpuCards: [Int] = []
    /// 本机：每秒读写磁盘多少字节。
    var diskRead: Double = 0
    var diskWrite: Double = 0
    var processes = 0
    var id: String { name }

    /// 按某一样从多到少排时用的数。
    func amount(_ resource: MonitorResource) -> Double {
        switch resource {
        case .cpu: return cpu
        case .memory: return Double(memory)
        case .gpu: return gpuMemory > 0 ? Double(gpuMemory) : (gpu ?? 0)
        case .disk: return diskRead + diskWrite
        }
    }
}

struct MachineStats: Equatable {
    var cpu: Double?            // 0...1
    var memoryUsed: UInt64?
    var memoryTotal: UInt64?
    var disks: [DiskUsage] = []
    /// 你的主目录在哪个盘上（服务器上通常是 /home）。
    var homeMount: String?
    var load: Double?
    var cores: Int?
    var gpus: [GPUUsage] = []
    /// 本机：各程序；服务器：各用户。nil = 还没统计出来（本机只在点开详情时才统计）。
    var consumers: [UsageEntry]?

    var memoryFraction: Double? {
        guard let memoryUsed, let memoryTotal, memoryTotal > 0 else { return nil }
        return Double(memoryUsed) / Double(memoryTotal)
    }

    /// 一行里显示的那块盘：主目录所在的盘，没有就用系统盘。
    var primaryDisk: DiskUsage? {
        disks.first { $0.mount == homeMount } ?? disks.first { $0.mount == "/" } ?? disks.first
    }

    /// 本机 GPU 那一格显示的数：最忙的那块 GPU。
    var gpuFraction: Double? { gpus.map(\.utilization).max() }

    /// 这一样占得最多的几个程序 / 用户（太小的不列）。
    func top(_ resource: MonitorResource, limit: Int = 5) -> [UsageEntry] {
        let floor: Double
        switch resource {
        case .cpu: floor = 0.005                    // 半个百分点的一个核
        case .memory: floor = 1_048_576
        case .gpu: floor = 0.0005
        case .disk: floor = 1
        }
        return (consumers ?? [])
            .filter { $0.amount(resource) >= floor }
            .sorted { a, b in
                let x = a.amount(resource), y = b.amount(resource)
                return x != y ? x > y : a.name < b.name
            }
            .prefix(limit)
            .map { $0 }
    }
}

struct Machine: Identifiable, Equatable {
    enum Link: Equatable {
        case local
        case connecting
        case online
        case offline(String)
    }
    var id: String
    var name: String
    var link: Link
    var stats = MachineStats()
    var updated: Date?
}

// MARK: - 本机

/// 读这台 Mac 自己的 CPU、GPU、内存、磁盘。都是系统公开的计数器，不需要任何权限。
struct LocalSampler {
    private var previous: (busy: UInt32, total: UInt32)?
    private var lastCPU: Double?
    private var disk: DiskUsage?
    private var diskCheckedAt = Date.distantPast

    mutating func sample(now: Date = Date()) -> MachineStats {
        var stats = MachineStats()
        if let ticks = Self.cpuTicks() {
            // 系统大约每秒才更新一次这些计数：两次读数之间没变化时，沿用上一次的结果。
            if let previous {
                let total = ticks.total &- previous.total
                let busy = ticks.busy &- previous.busy
                if total > 0 { lastCPU = min(1, Double(busy) / Double(total)) }
            }
            if previous == nil || ticks.total != previous?.total { previous = ticks }
            stats.cpu = lastCPU
        }
        if let memory = Self.memory() {
            stats.memoryUsed = memory.used
            stats.memoryTotal = memory.total
        }
        // 磁盘变化慢，半分钟看一次就够。
        if now.timeIntervalSince(diskCheckedAt) >= 30 || disk == nil {
            diskCheckedAt = now
            disk = Self.disk()
        }
        if let disk {
            stats.disks = [disk]
            stats.homeMount = disk.mount
        }
        var loads = [Double](repeating: 0, count: 3)
        if getloadavg(&loads, 3) > 0 { stats.load = loads[0] }
        stats.cores = ProcessInfo.processInfo.activeProcessorCount
        stats.gpus = Self.gpus()
        return stats
    }

    /// 显卡驱动自己报的「忙碌百分比」和它占用的内存（「活动监视器」的 GPU 历史读的也是这个）。
    /// Apple 芯片的 GPU 和内存共用，没有单独的显存总量。
    static func gpus() -> [GPUUsage] {
        var result: [GPUUsage] = []
        GPURegistry.forEachAccelerator { service in
            guard let stats = GPURegistry.property(service, "PerformanceStatistics") as? [String: Any],
                  let busy = (stats["Device Utilization %"] as? NSNumber)?.doubleValue else { return }
            let used = (stats["In use system memory"] as? NSNumber)?.uint64Value
                ?? (stats["vramUsedBytes"] as? NSNumber)?.uint64Value ?? 0
            let total = (stats["vramTotalBytes"] as? NSNumber)?.uint64Value ?? 0
            result.append(GPUUsage(utilization: min(1, max(0, busy / 100)), memoryUsed: used, memoryTotal: total))
        }
        return result
    }

    /// 开机以来 CPU 忙 / 总共走过的「滴答」数；两次相减就是这段时间的占用率。
    static func cpuTicks() -> (busy: UInt32, total: UInt32)? {
        var info = host_cpu_load_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        let (user, system, idle, nice) = info.cpu_ticks
        let busy = user &+ system &+ nice
        return (busy, busy &+ idle)
    }

    /// 已用内存按「活动监视器」的口径：App 内存 + 联动内存 + 被压缩的内存。
    static func memory() -> (used: UInt64, total: UInt64)? {
        var info = vm_statistics64_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        var pageSize: vm_size_t = 0
        guard host_page_size(mach_host_self(), &pageSize) == KERN_SUCCESS, pageSize > 0 else { return nil }
        let internalPages = UInt64(info.internal_page_count)
        let purgeable = UInt64(info.purgeable_count)
        let app = internalPages > purgeable ? internalPages - purgeable : 0
        let used = (app + UInt64(info.wire_count) + UInt64(info.compressor_page_count)) * UInt64(pageSize)
        let total = ProcessInfo.processInfo.physicalMemory
        return (min(used, total), total)
    }

    /// 主目录所在的盘。可用空间按「访达」的口径（含系统可以自动腾出的空间）。
    static func disk() -> DiskUsage? {
        let home = FileManager.default.homeDirectoryForCurrentUser
        guard let values = try? home.resourceValues(forKeys: [.volumeTotalCapacityKey,
                                                              .volumeAvailableCapacityForImportantUsageKey,
                                                              .volumeAvailableCapacityKey]),
              let total = values.volumeTotalCapacity, total > 0 else { return nil }
        let important = values.volumeAvailableCapacityForImportantUsage ?? 0
        let available = important > 0 ? UInt64(important) : UInt64(max(0, values.volumeAvailableCapacity ?? 0))
        let capacity = UInt64(total)
        return DiskUsage(mount: "/", used: capacity > available ? capacity - available : 0, available: min(available, capacity))
    }
}

/// 在系统的设备目录（IORegistry）里找显卡。只读。
enum GPURegistry {
    static func forEachAccelerator(_ body: (io_registry_entry_t) -> Void) {
        var iterator: io_iterator_t = 0
        // 第一个参数 0 就是默认端口（新旧系统上的常量名不一样）。
        guard IOServiceGetMatchingServices(0, IOServiceMatching("IOAccelerator"), &iterator) == KERN_SUCCESS else { return }
        defer { IOObjectRelease(iterator) }
        while case let service = IOIteratorNext(iterator), service != 0 {
            body(service)
            IOObjectRelease(service)
        }
    }

    static func property(_ entry: io_registry_entry_t, _ key: String) -> Any? {
        IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
    }

    /// 每个用着 GPU 的连接：哪个进程开的、到现在一共占了 GPU 多少纳秒。
    /// Apple 芯片上才有这个数；读不到就是空的。
    static func clients() -> [(id: UInt64, pid: Int32, name: String, nanoseconds: UInt64)] {
        var result: [(UInt64, Int32, String, UInt64)] = []
        forEachAccelerator { service in
            var children: io_iterator_t = 0
            guard IORegistryEntryGetChildIterator(service, kIOServicePlane, &children) == KERN_SUCCESS else { return }
            defer { IOObjectRelease(children) }
            while case let child = IOIteratorNext(children), child != 0 {
                defer { IOObjectRelease(child) }
                guard IOObjectConformsTo(child, "IOUserClient") != 0,
                      let usage = property(child, "AppUsage") as? [[String: Any]],
                      let creator = property(child, "IOUserClientCreator") as? String,
                      let owner = parseCreator(creator) else { continue }
                var id: UInt64 = 0
                guard IORegistryEntryGetRegistryEntryID(child, &id) == KERN_SUCCESS else { continue }
                let nanoseconds = usage.reduce(UInt64(0)) { $0 &+ (($1["accumulatedGPUTime"] as? NSNumber)?.uint64Value ?? 0) }
                result.append((id, owner.pid, owner.name, nanoseconds))
            }
        }
        return result
    }

    /// 「pid 123, Safari」→ (123, "Safari")
    static func parseCreator(_ text: String) -> (pid: Int32, name: String)? {
        guard text.hasPrefix("pid "), let comma = text.firstIndex(of: ",") else { return nil }
        guard let pid = Int32(text[text.index(text.startIndex, offsetBy: 4)..<comma].trimmingCharacters(in: .whitespaces)) else { return nil }
        return (pid, text[text.index(after: comma)...].trimmingCharacters(in: .whitespaces))
    }
}

/// 本机各程序占了多少 CPU、GPU、内存、磁盘读写。只在点开本机详情时才统计。
/// 程序列表用系统自带的 ps（它能看到所有进程）；内存和磁盘读写对你自己的进程再用系统的计数细算一遍。
/// 同一个应用的多个进程（比如浏览器的各个标签页）算在一起。
struct ProcessSampler {
    private var lastTime: Date?
    private var lastDisk: [Int32: (read: UInt64, written: UInt64)] = [:]
    private var lastGPU: [UInt64: UInt64] = [:]
    private var names: [String: String] = [:]

    /// 第一次调用只记下起点，返回 nil；之后每次给出各程序这段时间的用量。两次间隔太短（不到 1 秒）也返回 nil。
    mutating func sample(now: Date = Date()) -> [UsageEntry]? {
        if let lastTime, now.timeIntervalSince(lastTime) < 1 { return nil }
        guard let listing = Self.runPS() else { return nil }
        let rows = Self.parsePS(listing)
        let clients = GPURegistry.clients()
        let seconds = lastTime.map { now.timeIntervalSince($0) }

        var entries: [String: UsageEntry] = [:]
        var nameOf: [Int32: String] = [:]
        var disk: [Int32: (read: UInt64, written: UInt64)] = [:]
        for row in rows where row.path != "/bin/ps" {   // 统计时临时开的 ps 不算
            let name = displayName(row.path)
            nameOf[row.pid] = name
            var entry = entries[name] ?? UsageEntry(name: name)
            entry.cpu += max(0, row.cpu) / 100
            var memory = row.rss * 1024
            if let usage = Self.usage(row.pid) {
                memory = usage.footprint
                disk[row.pid] = (usage.read, usage.written)
                if let seconds, let old = lastDisk[row.pid], usage.read >= old.read, usage.written >= old.written {
                    entry.diskRead += Double(usage.read - old.read) / seconds
                    entry.diskWrite += Double(usage.written - old.written) / seconds
                }
            }
            entry.memory += memory
            entry.processes += 1
            entries[name] = entry
        }
        var gpu: [UInt64: UInt64] = [:]
        for client in clients {
            gpu[client.id] = client.nanoseconds
            guard let seconds, let old = lastGPU[client.id], client.nanoseconds >= old else { continue }
            let name = nameOf[client.pid] ?? client.name
            entries[name, default: UsageEntry(name: name)].gpu = (entries[name]?.gpu ?? 0) + Double(client.nanoseconds - old) / (seconds * 1e9)
        }
        let ready = lastTime != nil
        lastTime = now
        lastDisk = disk
        lastGPU = gpu
        guard ready else { return nil }
        return entries.values.sorted { $0.name < $1.name }
    }

    private mutating func displayName(_ path: String) -> String {
        if let known = names[path] { return known }
        let name = Self.programName(path)
        if names.count > 4000 { names.removeAll() }
        names[path] = name
        return name
    }

    /// 可执行文件的路径 → 显示的名字：在某个 .app 里面的，算作那个应用（用访达里显示的名字）；其余用文件名。
    static func programName(_ path: String) -> String {
        if let range = path.range(of: ".app/") ?? (path.hasSuffix(".app") ? path.range(of: ".app", options: .backwards) : nil) {
            let bundle = String(path[..<range.lowerBound]) + ".app"
            let fallback = (bundle as NSString).lastPathComponent.replacingOccurrences(of: ".app", with: "")
            guard FileManager.default.fileExists(atPath: bundle) else { return fallback }
            var shown = FileManager.default.displayName(atPath: bundle)
            if shown.hasSuffix(".app") { shown.removeLast(4) }
            return shown.isEmpty ? fallback : shown
        }
        let last = (path as NSString).lastPathComponent
        return last.isEmpty ? path : last
    }

    /// ps 的输出：「进程号 CPU% 常驻内存KB 可执行文件路径」，路径里可能有空格。
    static func parsePS(_ text: String) -> [(pid: Int32, cpu: Double, rss: UInt64, path: String)] {
        var rows: [(Int32, Double, UInt64, String)] = []
        for line in text.split(separator: "\n") {
            var fields: [Substring] = []
            var rest = line[...]
            for _ in 0..<3 {
                rest = rest.drop { $0 == " " }
                guard let space = rest.firstIndex(of: " ") else { break }
                fields.append(rest[..<space])
                rest = rest[space...]
            }
            let path = rest.drop { $0 == " " }
            guard fields.count == 3, let pid = Int32(fields[0]), let cpu = Double(fields[1]), let rss = UInt64(fields[2]),
                  !path.isEmpty else { continue }
            rows.append((pid, cpu, rss, String(path)))
        }
        return rows
    }

    static func runPS() -> String? {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/ps")
        task.arguments = ["-axo", "pid=,pcpu=,rss=,comm="]
        task.environment = ["LC_ALL": "C"]   // 小数点固定是「.」
        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = FileHandle.nullDevice
        do { try task.run() } catch { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        guard task.terminationStatus == 0 else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    /// 你自己的进程才读得到：实际占用的内存（和「活动监视器」的「内存」一列同一个数）、累计读写了多少字节。
    static func usage(_ pid: Int32) -> (footprint: UInt64, read: UInt64, written: UInt64)? {
        var info = rusage_info_v4()
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
        }
        guard result == 0 else { return nil }
        return (info.ri_phys_footprint, info.ri_diskio_bytesread, info.ri_diskio_byteswritten)
    }
}

// MARK: - 服务器

/// 把服务器那头回传的文字一行行喂进来，收齐一轮就给出一份数据。
struct RemoteStatsParser {
    private var previous: (busy: UInt64, total: UInt64)?
    private var stats = MachineStats()
    private var disks: [DiskUsage] = []
    private var gpus: [GPUUsage] = []
    private var users: [UsageEntry] = []
    private var gpuUsers: [UsageEntry] = []
    private var lastUsers: [UsageEntry]?
    private var lastGPUUsers: [UsageEntry]?

    mutating func feed(_ rawLine: String) -> MachineStats? {
        let line = rawLine.trimmingCharacters(in: .whitespaces)
        let parts = line.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        guard let key = parts.first else { return nil }
        switch key {
        case "@tick":
            disks = []
            gpus = []
            users = []
            gpuUsers = []
        case "cpu":
            // /proc/stat 第一行：user nice system idle iowait irq softirq steal …
            let values = parts.dropFirst().compactMap { UInt64($0) }
            guard values.count >= 4 else { break }
            func at(_ index: Int) -> UInt64 { index < values.count ? values[index] : 0 }
            let busy = at(0) + at(1) + at(2) + at(5) + at(6) + at(7)
            let total = busy + at(3) + at(4)
            if let previous, total > previous.total, busy >= previous.busy {
                stats.cpu = min(1, Double(busy - previous.busy) / Double(total - previous.total))
            }
            previous = (busy, total)
        case "ncpu":
            if parts.count > 1 { stats.cores = Int(parts[1]) }
        case "load":
            if parts.count > 1 { stats.load = Double(parts[1]) }
        case "MemTotal:":
            if parts.count > 1, let kb = UInt64(parts[1]) { stats.memoryTotal = kb * 1024 }
        case "MemAvailable:":
            if parts.count > 1, let kb = UInt64(parts[1]), let total = stats.memoryTotal {
                stats.memoryUsed = total > kb * 1024 ? total - kb * 1024 : 0
            }
        case "home":
            if parts.count > 1 { stats.homeMount = parts.dropFirst().joined(separator: " ") }
        case "disk":
            // disk <总 KB> <已用 KB> <可用 KB> <挂载点>
            guard parts.count >= 5, let used = UInt64(parts[2]), let available = UInt64(parts[3]) else { break }
            let mount = parts.dropFirst(4).joined(separator: " ")
            if !disks.contains(where: { $0.mount == mount }) {
                disks.append(DiskUsage(mount: mount, used: used * 1024, available: available * 1024))
            }
        case "gpu":
            // gpu <占用%>, <已用显存 MiB>, <总显存 MiB>
            let numbers = line.dropFirst(3).split(separator: ",").map { Double($0.trimmingCharacters(in: .whitespaces)) }
            guard numbers.count >= 3, let used = numbers[1], let total = numbers[2] else { break }
            gpus.append(GPUUsage(utilization: min(1, max(0, (numbers[0] ?? 0) / 100)),
                                 memoryUsed: UInt64(max(0, used) * 1_048_576), memoryTotal: UInt64(max(0, total) * 1_048_576)))
        case "uu":
            // uu <用户> <用了几个核> <常驻内存 KB> <进程数>
            guard parts.count >= 5, let cores = Double(parts[2]), let kb = UInt64(parts[3]) else { break }
            users.append(UsageEntry(name: Self.userName(parts[1]), cpu: max(0, cores), memory: kb * 1024, processes: Int(parts[4]) ?? 0))
        case "@users":
            lastUsers = users
            users = []
        case "gu":
            // gu <用户> <显存 MiB> <各卡占用%之和，读不到是 -> <卡号,卡号，没有是 ->
            guard parts.count >= 5, let mib = Double(parts[2]) else { break }
            let cards = parts[4] == "-" ? [] : parts[4].split(separator: ",").compactMap { Int($0) }
            gpuUsers.append(UsageEntry(name: Self.userName(parts[1]), gpu: Double(parts[3]).map { max(0, $0) / 100 },
                                       gpuMemory: UInt64(max(0, mib) * 1_048_576), gpuCards: cards))
        case "@slow":
            stats.disks = disks
            stats.gpus = gpus
            lastGPUUsers = gpuUsers
            gpuUsers = []
        case "@end":
            stats.consumers = mergedUsers()
            return stats
        default:
            break
        }
        return nil
    }

    /// 进程的主人在系统里找不到（比如容器里跑的程序）时，服务器那头写的是「?」。
    static func userName(_ raw: String) -> String { raw == "?" ? "未知用户" : raw }

    /// 各用户的 CPU / 内存（10 秒一报）和显卡（30 秒一报）合到一起。
    private func mergedUsers() -> [UsageEntry]? {
        // 各用户的 CPU / 内存报过一次才算统计出来了（第一轮就会报）。
        guard lastUsers != nil else { return nil }
        var merged: [String: UsageEntry] = [:]
        for user in lastUsers ?? [] { merged[user.name] = user }
        for user in lastGPUUsers ?? [] {
            var entry = merged[user.name] ?? UsageEntry(name: user.name)
            entry.gpu = user.gpu
            entry.gpuMemory = user.gpuMemory
            entry.gpuCards = user.gpuCards
            merged[user.name] = entry
        }
        return merged.values.sorted { $0.name < $1.name }
    }
}

/// 和一台服务器之间的一条 SSH 连接。用的是系统自带的 ssh 和你 ~/.ssh/config 里已有的配置，
/// 只跑一段只读的小脚本（读 /proc、df、nvidia-smi），不在服务器上写任何东西。
final class RemoteLink {
    /// 在服务器上循环执行：每 5 秒报一次 CPU / 内存，每 10 秒报一次各用户占的 CPU / 内存
    /// （读 /proc 里每个进程的计数，隔 1 秒读两次相减），每 30 秒报一次磁盘、显卡和各用户占的显卡。
    /// 最多跑一小时就自己退出（浮窗会自动重连），这样即使连接异常断开也不会留下常驻进程。
    static let script = """
    export LC_ALL=C
    n=$(nproc 2>/dev/null || grep -c '^processor' /proc/cpuinfo)
    hz=$(getconf CLK_TCK 2>/dev/null || echo 100)
    pg=$(getconf PAGESIZE 2>/dev/null || echo 4096)
    owners() { ps -eo pid=,user:32= 2>/dev/null | sed 's/^/u /'; }
    users() {
      {
        owners
        echo "t $(cut -d ' ' -f 1 /proc/uptime)"
        cat /proc/[0-9]*/stat 2>/dev/null | sed 's/^/a /'
        sleep 1
        echo "t $(cut -d ' ' -f 1 /proc/uptime)"
        cat /proc/[0-9]*/stat 2>/dev/null | sed 's/^/b /'
      } | awk -v hz="$hz" -v pg="$pg" '
        $1 == "u" { owner[$2] = $3; next }
        $1 == "t" { if (t0 == "") t0 = $2; else t1 = $2; next }
        {
          pid = $2; s = $0; sub(/^.*\\) /, "", s); split(s, f, " ")
          t = f[12] + f[13]
          if ($1 == "a") { first[pid] = t; next }
          if (!(pid in owner)) next
          u = owner[pid]
          if ((pid in first) && t > first[pid]) ticks[u] += t - first[pid]
          rss[u] += f[22] * pg
          procs[u]++
        }
        END {
          w = t1 - t0
          if (w <= 0) w = 1
          for (u in procs) printf "uu %s %.2f %.0f %d\\n", u, ticks[u] / hz / w, rss[u] / 1024, procs[u]
        }'
      echo "@users"
    }
    gpuusers() {
      {
        owners
        nvidia-smi --query-gpu=index,uuid --format=csv,noheader 2>/dev/null | sed 's/^/i /'
        nvidia-smi --query-compute-apps=gpu_uuid,pid,used_memory --format=csv,noheader,nounits 2>/dev/null | sed 's/^/c /'
        nvidia-smi pmon -c 1 -s u 2>/dev/null | sed 's/^/p /'
      } | awk '
        function who(pid) { return (pid in owner) ? owner[pid] : "?" }
        function addcard(u, c) { if (c == "" || ((u, c) in on)) return; on[u, c] = 1; cards[u] = (cards[u] == "") ? c : cards[u] "," c }
        { gsub(/,/, " ") }
        $1 == "u" { owner[$2] = $3; next }
        $1 == "i" { card[$3] = $2; next }
        $1 == "c" && $3 ~ /^[0-9]+$/ { u = who($3); mem[u] += ($4 ~ /^[0-9]+$/) ? $4 : 0; addcard(u, card[$2]); next }
        $1 == "p" && $2 ~ /^[0-9]+$/ && $3 ~ /^[0-9]+$/ { u = who($3); mem[u] += 0; addcard(u, $2); if ($5 ~ /^[0-9]+$/) { sm[u] += $5; busy[u] = 1 } }
        END { for (u in mem) printf "gu %s %d %s %s\\n", u, mem[u], (u in busy) ? sm[u] : "-", (cards[u] == "") ? "-" : cards[u] }'
    }
    head -n 1 /proc/stat
    sleep 1
    i=0
    while [ $i -lt 720 ]; do
      echo "@tick $i"
      head -n 1 /proc/stat
      echo "ncpu $n"
      echo "load $(cat /proc/loadavg)"
      grep -E '^(MemTotal|MemAvailable):' /proc/meminfo
      pause=5
      if [ $((i % 2)) -eq 0 ]; then
        users
        pause=4
      fi
      if [ $((i % 6)) -eq 0 ]; then
        echo "home $(df -kP "$HOME" 2>/dev/null | awk 'NR==2 {print $6}')"
        df -kP -x tmpfs -x devtmpfs -x squashfs -x overlay -x efivarfs 2>/dev/null | awk 'NR>1 && $2 > 0 {print "disk", $2, $3, $4, $6}'
        if command -v nvidia-smi >/dev/null 2>&1; then
          nvidia-smi --query-gpu=utilization.gpu,memory.used,memory.total --format=csv,noheader,nounits 2>/dev/null | sed 's/^/gpu /'
          gpuusers
        fi
        echo "@slow"
      fi
      echo "@end"
      i=$((i+1))
      sleep $pause
    done

    """

    let server: SystemMonitor.Server
    /// 在后台队列上调用。
    var onChange: ((Machine.Link, MachineStats?, Date?) -> Void)?

    private let queue: DispatchQueue
    private var process: Process?
    private var parser = RemoteStatsParser()
    private var buffer = Data()
    private var errorText = ""
    private var retryDelay: TimeInterval = 15
    private var startedAt = Date.distantPast
    private var lastTick: Date?
    private var everOnline = false
    private var stopped = true

    init(server: SystemMonitor.Server, queue: DispatchQueue) {
        self.server = server
        self.queue = queue
    }

    func start() {
        queue.async {
            guard self.stopped else { return }
            self.stopped = false
            self.connect()
        }
    }

    func stop() {
        queue.async {
            self.stopped = true
            self.tearDown()
        }
    }

    /// 电脑睡醒、换了网络之后：旧连接多半已经死了，直接重连。
    func reconnect() {
        queue.async {
            guard !self.stopped else { return }
            self.tearDown()
            self.retryDelay = 15
            self.connect()
        }
    }

    /// 定期调用：连接看着还在、却很久没数据了，就断开重连。
    func checkHealth(now: Date) {
        queue.async {
            guard !self.stopped, let process = self.process else { return }
            let reference = self.lastTick ?? self.startedAt
            if now.timeIntervalSince(reference) > 40 {
                self.errorText = "timed out"
                process.terminate()
            }
        }
    }

    private func tearDown() {
        guard let process else { return }
        self.process = nil
        (process.standardOutput as? Pipe)?.fileHandleForReading.readabilityHandler = nil
        (process.standardError as? Pipe)?.fileHandleForReading.readabilityHandler = nil
        process.terminationHandler = nil
        if process.isRunning { process.terminate() }
    }

    private func connect() {
        guard !stopped, process == nil else { return }
        guard SystemMonitor.isValidHost(server.host) else {
            onChange?(.offline("主机名写得不对"), nil, nil)
            return
        }
        if !everOnline { onChange?(.connecting, nil, nil) }
        parser = RemoteStatsParser()
        buffer = Data()
        errorText = ""
        startedAt = Date()
        lastTick = nil

        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        // BatchMode：绝不弹密码询问，登不上就直接报失败。ControlPath=none：不碰你已有的共享连接。
        task.arguments = ["-T", "-o", "BatchMode=yes", "-o", "ConnectTimeout=10",
                          "-o", "ServerAliveInterval=10", "-o", "ServerAliveCountMax=2",
                          "-o", "ControlMaster=no", "-o", "ControlPath=none", "-o", "LogLevel=ERROR",
                          "--", server.host, "/bin/sh"]
        let input = Pipe(), output = Pipe(), errors = Pipe()
        task.standardInput = input
        task.standardOutput = output
        task.standardError = errors
        output.fileHandleForReading.readabilityHandler = { [weak self, weak task] handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil }
            guard let self, let task else { return }
            self.queue.async { self.consume(data, from: task) }
        }
        errors.fileHandleForReading.readabilityHandler = { [weak self, weak task] handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil }
            guard let self, let task else { return }
            self.queue.async {
                guard task === self.process, self.errorText.count < 4000 else { return }
                self.errorText += String(decoding: data, as: UTF8.self)
            }
        }
        task.terminationHandler = { [weak self] finished in
            self?.queue.async { self?.ended(finished) }
        }
        do {
            try task.run()
        } catch {
            onChange?(.offline("这台电脑上找不到 ssh"), nil, nil)
            return
        }
        process = task
        // 脚本从标准输入送过去（服务器上的登录 shell 不管是 bash、zsh 还是别的都一样）。
        let writer = input.fileHandleForWriting
        try? writer.write(contentsOf: Data(Self.script.utf8))
        try? writer.close()
    }

    private func consume(_ data: Data, from task: Process) {
        guard task === process, !data.isEmpty else { return }
        buffer.append(data)
        if buffer.count > 1_000_000 { buffer.removeAll() }
        while let newline = buffer.firstIndex(of: 0x0A) {
            let line = String(decoding: buffer[buffer.startIndex..<newline], as: UTF8.self)
            buffer.removeSubrange(buffer.startIndex...newline)
            if let stats = parser.feed(line) {
                let now = Date()
                lastTick = now
                everOnline = true
                retryDelay = 15
                onChange?(.online, stats, now)
            }
        }
    }

    private func ended(_ task: Process) {
        guard task === process else { return }
        process = nil
        (task.standardOutput as? Pipe)?.fileHandleForReading.readabilityHandler = nil
        (task.standardError as? Pipe)?.fileHandleForReading.readabilityHandler = nil
        guard !stopped else { return }
        // 脚本跑满一小时正常退出：马上接着连，不算掉线。
        let finishedNormally = task.terminationStatus == 0 && lastTick.map { Date().timeIntervalSince($0) < 20 } == true
        let delay: TimeInterval
        if finishedNormally {
            delay = 1
        } else {
            onChange?(.offline(Self.describe(errorText)), nil, nil)
            delay = retryDelay
            retryDelay = min(retryDelay * 2, 120)
        }
        queue.asyncAfter(deadline: .now() + delay) { [weak self] in self?.connect() }
    }

    /// 把 ssh 的报错换成一句人话。
    static func describe(_ errorText: String) -> String {
        let text = errorText.lowercased()
        if text.contains("permission denied") { return "登录被拒绝（需要能免密码登录）" }
        if text.contains("host key verification failed") { return "不认识这台主机，先在终端里 ssh 连一次" }
        if text.contains("could not resolve") { return "找不到这台主机" }
        if text.contains("no route to host") { return "网络不通（或系统没允许访问本地网络）" }
        if text.contains("connection refused") { return "连接被拒绝" }
        if text.contains("timed out") || text.contains("timeout") { return "连接超时" }
        return "连接断开，稍后重试"
    }
}

// MARK: - 给界面用的监控器

/// 本机的 CPU / 内存 / 磁盘，加上服务器列表里每台机器的使用情况。
final class SystemMonitor: ObservableObject {
    struct Server: Codable, Equatable {
        var name: String
        /// ssh 时用的名字：~/.ssh/config 里的 Host，或者 用户名@地址。
        var host: String
    }

    /// 默认不连任何服务器：每个人在自己的 servers.json 里填。
    static let defaultServers: [Server] = []
    /// 和 servers.json 放在一起的填写说明。
    static let serversGuideName = "服务器列表说明.txt"
    static let serversGuide = """
    在 servers.json 里列出想在浮窗里监控的服务器。每台写一个名字，加一个 ssh 主机名
    （就是你平时在终端里输入「ssh 主机名」能直接登录、不用输密码的那个）。例如：

    [
      {"name": "实验室服务器", "host": "lab-server"},
      {"name": "云主机", "host": "me@203.0.113.10"}
    ]

    一台都不需要的话保持 [] 就行。改完后退出并重新打开浮窗待办生效。
    浮窗只会在服务器上运行只读的查看命令（CPU、内存、磁盘、显卡占用），不会改动任何东西。
    """
    static let localID = "local"

    @Published private(set) var machines: [Machine] = []
    @Published var enabled: Bool {
        didSet {
            guard enabled != oldValue else { return }
            onEnabledChange?(enabled)
            if enabled { start() } else { stop() }
        }
    }
    var onEnabledChange: ((Bool) -> Void)?
    /// 调试截图用：一打开就展开的详情（机器 → 看哪一样）。
    var debugExpanded: [String: MonitorResource] = [:]

    private let servers: [Server]
    private let queue = DispatchQueue(label: "local.floattodo.system", qos: .utility)
    private var timer: DispatchSourceTimer?
    private var links: [RemoteLink] = []
    private let isDemo: Bool
    // 下面三个只在 queue 上读写。
    private var wantsPrograms = false
    private var programs = ProcessSampler()
    private var lastPrograms: [UsageEntry]?

    init(servers: [Server], enabled: Bool) {
        self.servers = servers
        self.enabled = enabled
        self.isDemo = false
        if enabled { start() }
    }

    /// 调试截图用。
    init(demo machines: [Machine]) {
        self.servers = []
        self.enabled = true
        self.isDemo = true
        self.machines = machines
    }

    deinit {
        timer?.cancel()
        links.forEach { $0.stop() }
    }

    var isVisible: Bool { enabled }

    func start() {
        guard timer == nil, !isDemo else { return }
        machines = [Machine(id: Self.localID, name: "本机", link: .local)]
            + servers.map { Machine(id: $0.host, name: $0.name, link: .connecting) }

        var sampler = LocalSampler()
        var ticks = 0
        let source = DispatchSource.makeTimerSource(queue: queue)
        source.schedule(deadline: .now(), repeating: .seconds(3), leeway: .milliseconds(500))
        source.setEventHandler { [weak self] in
            let now = Date()
            var stats = sampler.sample(now: now)
            if let self, self.wantsPrograms {
                if let fresh = self.programs.sample(now: now) { self.lastPrograms = fresh }
                stats.consumers = self.lastPrograms
            }
            ticks += 1
            if ticks % 4 == 0 { self?.links.forEach { $0.checkHealth(now: now) } }
            DispatchQueue.main.async { self?.update(Self.localID, link: .local, stats: stats, at: now) }
        }
        source.resume()
        timer = source

        links = servers.map { server in
            let link = RemoteLink(server: server, queue: queue)
            link.onChange = { [weak self] state, stats, date in
                DispatchQueue.main.async { self?.update(server.host, link: state, stats: stats, at: date) }
            }
            link.start()
            return link
        }
    }

    func stop() {
        timer?.cancel()
        timer = nil
        links.forEach { $0.stop() }
        links = []
        if !isDemo { machines = [] }
    }

    /// 本机的详情点开时才统计各程序（要跑一下 ps），收起就停。
    func setShowsPrograms(_ on: Bool) {
        guard !isDemo else { return }
        queue.async {
            guard self.wantsPrograms != on else { return }
            self.wantsPrograms = on
            self.programs = ProcessSampler()
            self.lastPrograms = nil
            // 先记下起点，下一次（3 秒内）就有数了。
            if on { _ = self.programs.sample() }
        }
    }

    /// 调试截图用：把每台机器都展开成 resource 那一样（示例数据用预先挑好的几样）。
    func debugExpand(_ resource: MonitorResource?) {
        if isDemo, resource == nil {
            debugExpanded = Self.demoExpanded
        } else {
            debugExpanded = Dictionary(uniqueKeysWithValues: machines.map { ($0.id, resource ?? .cpu) })
        }
    }

    /// 电脑睡醒后调用。
    func reconnect() {
        links.forEach { $0.reconnect() }
    }

    private func update(_ id: String, link: Machine.Link, stats: MachineStats?, at date: Date?) {
        guard enabled, timer != nil, let index = machines.firstIndex(where: { $0.id == id }) else { return }
        var machine = machines[index]
        machine.link = link
        if let stats {
            machine.stats = stats
            machine.updated = date
        }
        if machine != machines[index] { machines[index] = machine }
    }

    // MARK: 服务器列表

    /// 主机名只允许字母、数字和 . _ - @ :，而且不能以 - 开头（避免被 ssh 当成选项）。
    static func isValidHost(_ host: String) -> Bool {
        guard !host.isEmpty, host.count <= 255, !host.hasPrefix("-") else { return false }
        return host.unicodeScalars.allSatisfy { scalar in
            scalar.isASCII && (CharacterSet.alphanumerics.contains(scalar) || "._-@:".unicodeScalars.contains(scalar))
        }
    }

    static func serversFile(in directory: URL) -> URL {
        directory.appendingPathComponent("servers.json")
    }

    /// 读服务器列表；文件不存在就写入默认的三台。文件写坏了就先不连任何服务器（不覆盖你的文件）。
    static func serversGuideFile(in directory: URL) -> URL {
        directory.appendingPathComponent(serversGuideName)
    }

    /// 把填写说明放到数据文件夹里（已经有就不动）。
    static func writeServersGuide(directory: URL) {
        let url = serversGuideFile(in: directory)
        guard !FileManager.default.fileExists(atPath: url.path) else { return }
        try? serversGuide.write(to: url, atomically: true, encoding: .utf8)
    }

    static func loadServers(directory: URL) -> [Server] {
        let url = serversFile(in: directory)
        if let data = try? Data(contentsOf: url) {
            guard let servers = try? JSONDecoder().decode([Server].self, from: data) else {
                NSLog("FloatTodo: servers.json 读不懂，暂时不连服务器")
                return []
            }
            return servers.filter { isValidHost($0.host) && !$0.name.isEmpty }
        }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
        if let data = try? encoder.encode(defaultServers) { try? data.write(to: url, options: .atomic) }
        writeServersGuide(directory: directory)
        return defaultServers
    }
}
