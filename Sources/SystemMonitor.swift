import Foundation
import AppKit
import Combine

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
    var memoryTotal: UInt64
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

    var memoryFraction: Double? {
        guard let memoryUsed, let memoryTotal, memoryTotal > 0 else { return nil }
        return Double(memoryUsed) / Double(memoryTotal)
    }

    /// 一行里显示的那块盘：主目录所在的盘，没有就用系统盘。
    var primaryDisk: DiskUsage? {
        disks.first { $0.mount == homeMount } ?? disks.first { $0.mount == "/" } ?? disks.first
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

/// 读这台 Mac 自己的 CPU、内存、磁盘。都是系统公开的计数器，不需要任何权限。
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
        return stats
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

// MARK: - 服务器

/// 把服务器那头回传的文字一行行喂进来，收齐一轮就给出一份数据。
struct RemoteStatsParser {
    private var previous: (busy: UInt64, total: UInt64)?
    private var stats = MachineStats()
    private var disks: [DiskUsage] = []
    private var gpus: [GPUUsage] = []

    mutating func feed(_ rawLine: String) -> MachineStats? {
        let line = rawLine.trimmingCharacters(in: .whitespaces)
        let parts = line.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        guard let key = parts.first else { return nil }
        switch key {
        case "@tick":
            disks = []
            gpus = []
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
        case "@slow":
            stats.disks = disks
            stats.gpus = gpus
        case "@end":
            return stats
        default:
            break
        }
        return nil
    }
}

/// 和一台服务器之间的一条 SSH 连接。用的是系统自带的 ssh 和你 ~/.ssh/config 里已有的配置，
/// 只跑一段只读的小脚本（读 /proc、df、nvidia-smi），不在服务器上写任何东西。
final class RemoteLink {
    /// 在服务器上循环执行：每 5 秒报一次 CPU / 内存，每 30 秒报一次磁盘和显卡。
    /// 最多跑一小时就自己退出（浮窗会自动重连），这样即使连接异常断开也不会留下常驻进程。
    static let script = """
    export LC_ALL=C
    n=$(nproc 2>/dev/null || grep -c '^processor' /proc/cpuinfo)
    head -n 1 /proc/stat
    sleep 1
    i=0
    while [ $i -lt 720 ]; do
      echo "@tick $i"
      head -n 1 /proc/stat
      echo "ncpu $n"
      echo "load $(cat /proc/loadavg)"
      grep -E '^(MemTotal|MemAvailable):' /proc/meminfo
      if [ $((i % 6)) -eq 0 ]; then
        echo "home $(df -kP "$HOME" 2>/dev/null | awk 'NR==2 {print $6}')"
        df -kP -x tmpfs -x devtmpfs -x squashfs -x overlay -x efivarfs 2>/dev/null | awk 'NR>1 && $2 > 0 {print "disk", $2, $3, $4, $6}'
        if command -v nvidia-smi >/dev/null 2>&1; then
          nvidia-smi --query-gpu=utilization.gpu,memory.used,memory.total --format=csv,noheader,nounits 2>/dev/null | sed 's/^/gpu /'
        fi
        echo "@slow"
      fi
      echo "@end"
      i=$((i+1))
      sleep 5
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
    /// 调试截图用：所有机器都展开详情。
    var debugExpandAll = false

    private let servers: [Server]
    private let queue = DispatchQueue(label: "local.floattodo.system", qos: .utility)
    private var timer: DispatchSourceTimer?
    private var links: [RemoteLink] = []
    private let isDemo: Bool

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
            let stats = sampler.sample(now: now)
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
