import Foundation

/// 资源监控的自检：解析逻辑用模拟数据；本机读数只检查是否合理。不连任何服务器。
enum SystemSelfTest {
    static func run(root: URL, check: (Bool, String) -> Void) {
        // 服务器回传数据的解析
        var parser = RemoteStatsParser()
        let first = [
            "cpu  1000 0 500 8000 500 0 0 0 0 0",
            "@tick 0",
            "cpu  1300 0 600 8500 600 0 0 0 0 0",
            "ncpu 144",
            "load 111.23 102.84 114.18 138/31193 1137044",
            "MemTotal:       1584720808 kB",
            "MemAvailable:   845382040 kB",
            "home /home",
            "disk 1000000 900000 100000 /",
            "disk 4000000 3920000 80000 /home",
            "disk 2000 1000 1000 /mnt/my data",
            "gpu 35, 976, 12288",
            "gpu [N/A], 100, 200",
            "@slow",
        ]
        var result: MachineStats?
        for line in first { check(parser.feed(line) == nil, "资源：一轮没收齐之前不出结果（\(line.prefix(12))…）") }
        result = parser.feed("@end")
        check(result != nil, "资源：收到结束标记后给出一份数据")
        if let stats = result {
            // 忙 1000+500 → 1300+600，多了 400；总共 10000 → 11000，多了 1000
            check(abs((stats.cpu ?? -1) - 0.4) < 0.0001, "资源：CPU 占用按两次计数之差算：\(stats.cpu ?? -1)")
            check(stats.cores == 144 && stats.load == 111.23, "资源：核数和负载读对了")
            check(stats.memoryTotal == 1_584_720_808 * 1024 && stats.memoryUsed == (1_584_720_808 - 845_382_040) * 1024,
                  "资源：内存 = 总量 − 可用")
            check(stats.disks.map { $0.mount } == ["/", "/home", "/mnt/my data"] && stats.primaryDisk?.mount == "/home",
                  "资源：磁盘列表读对了，一行里显示主目录所在的盘")
            check(abs((stats.primaryDisk?.fraction ?? 0) - 0.98) < 0.0001, "资源：磁盘占用和 df 的算法一致")
            check(stats.gpus.count == 2 && stats.gpus[0].utilization == 0.35 && stats.gpus[0].memoryTotal == 12288 * 1_048_576
                  && stats.gpus[1].utilization == 0, "资源：显卡占用和显存读对了（读不到占用率时按 0）")
        }
        // 下一轮只有快数据：磁盘、显卡沿用上一次的
        for line in ["@tick 1", "cpu  1300 0 600 9500 600 0 0 0 0 0", "MemTotal: 100 kB", "MemAvailable: 25 kB"] { _ = parser.feed(line) }
        if let stats = parser.feed("@end") {
            check(stats.cpu == 0 && stats.memoryFraction == 0.75 && stats.disks.count == 3 && stats.gpus.count == 2,
                  "资源：没有磁盘数据的那几轮沿用上一次的磁盘和显卡")
        } else {
            check(false, "资源：第二轮也能出结果")
        }
        check(parser.feed("乱七八糟 的 一行") == nil && parser.feed("") == nil, "资源：看不懂的行直接跳过")

        // 各用户的用量：CPU / 内存 10 秒一报，显卡 30 秒一报，合在一起
        check(parser.feed("@end")?.consumers == nil, "资源：还没报过各用户时，详情里显示「正在统计」")
        for line in ["@tick 2", "uu alice 63.50 398458880 12", "uu bob 0.30 1048576 3", "uu root 0.00 20480 210",
                     "uu 坏行 x 1 1", "@users", "gu alice 40960 180 0,1", "gu ? 512 - 2", "gu bob 0 - -", "@slow"] {
            _ = parser.feed(line)
        }
        if let users = parser.feed("@end")?.consumers {
            let alice = users.first { $0.name == "alice" }
            check(users.count == 4 && alice?.cpu == 63.5 && alice?.memory == 398_458_880 * 1024 && alice?.processes == 12
                  && alice?.gpuMemory == 40960 * 1_048_576 && alice?.gpuCards == [0, 1] && alice?.gpu == 1.8,
                  "资源：各用户的 CPU、内存、显卡读对了，按用户合到一起")
            check(users.contains { $0.name == "未知用户" && $0.gpuMemory == 512 * 1_048_576 && $0.gpu == nil && $0.cpu == 0 },
                  "资源：显卡上找不到主人的进程算作「未知用户」，读不到占用率时不瞎写 0%")
            var stats = MachineStats()
            stats.consumers = users
            check(stats.top(.cpu).map(\.name) == ["alice", "bob"], "资源：按 CPU 排，几乎不占的不列")
            check(stats.top(.memory).map(\.name) == ["alice", "bob", "root"] && stats.top(.memory, limit: 1).count == 1,
                  "资源：按内存排，只列前几个")
            check(stats.top(.gpu).map(\.name) == ["alice", "未知用户"], "资源：显卡按显存排")
        } else {
            check(false, "资源：报了各用户之后有数据")
        }
        for line in ["@tick 3", "cpu  1400 0 600 9600 600 0 0 0 0 0"] { _ = parser.feed(line) }
        check(parser.feed("@end")?.consumers?.count == 4, "资源：没报各用户的那几轮沿用上一次的")
        for line in ["@tick 4", "@users"] { _ = parser.feed(line) }
        check(parser.feed("@end")?.consumers?.first { $0.name == "alice" }.map { $0.cpu == 0 && $0.gpuMemory > 0 } == true,
              "资源：新一轮各用户的 CPU 换掉旧的，显卡沿用到下次报")
        check(RemoteLink.script.contains("@users") && RemoteLink.script.contains("pmon") && !RemoteLink.script.contains(" du "),
              "资源：服务器脚本统计各用户，不按人算磁盘")
        let shell = Process()
        shell.executableURL = URL(fileURLWithPath: "/bin/sh")
        shell.arguments = ["-n"]
        let script = Pipe()
        shell.standardInput = script
        shell.standardError = FileHandle.nullDevice
        if (try? shell.run()) != nil {
            try? script.fileHandleForWriting.write(contentsOf: Data(RemoteLink.script.utf8))
            try? script.fileHandleForWriting.close()
            shell.waitUntilExit()
            check(shell.terminationStatus == 0, "资源：服务器脚本语法没问题")
        }

        // 本机读数
        var sampler = LocalSampler()
        let a = sampler.sample()
        var b = a
        // 系统大约每秒更新一次 CPU 计数，最多等 4 秒。
        for _ in 0..<16 where b.cpu == nil {
            usleep(250_000)
            b = sampler.sample()
        }
        check(a.cpu == nil && (b.cpu.map { $0 >= 0 && $0 <= 1 } ?? false), "资源：本机 CPU 第二次采样起有读数，且在 0–100% 之间")
        check((b.memoryFraction.map { $0 > 0.02 && $0 <= 1 } ?? false) && b.memoryTotal == ProcessInfo.processInfo.physicalMemory,
              "资源：本机内存读数合理")
        check((b.primaryDisk.map { $0.total > 1_000_000_000 && $0.fraction > 0 && $0.fraction < 1 } ?? false), "资源：本机磁盘读数合理")
        check((b.cores ?? 0) > 0 && b.load != nil, "资源：本机核数和负载读到了")
        check(b.gpus.allSatisfy { $0.utilization >= 0 && $0.utilization <= 1 && $0.memoryUsed < 1 << 50 },
              "资源：本机 GPU 读数合理（这台有 \(b.gpus.count) 块）")

        // 本机各程序
        check(UsageText.share(0.0004) == "<0.1%" && UsageText.share(0.0834) == "8.3%" && UsageText.share(0.45) == "45%"
              && UsageText.cores(0.05) == "<0.1 核" && UsageText.cores(1.26) == "1.3 核" && UsageText.cores(64.2) == "64 核"
              && UsageText.rate(0) == "0" && UsageText.rate(1_200_000) == "1.2 MB/s" && UsageText.rate(300_000) == "300 KB/s"
              && UsageText.rate(3e9) == "3 GB/s", "资源：详情里的数字写法")
        check(GPURegistry.parseCreator("pid 1714, WindowServer")! == (1714, "WindowServer")
              && GPURegistry.parseCreator("pid 12, a, b")! == (12, "a, b") && GPURegistry.parseCreator("kernel") == nil,
              "资源：认得出 GPU 连接是哪个进程开的")
        check(ProcessSampler.programName("/Applications/某某浏览器.app/Contents/Frameworks/X.framework/Helpers/Helper (Renderer).app/Contents/MacOS/Helper")
              == "某某浏览器" && ProcessSampler.programName("/usr/libexec/abcd") == "abcd" && ProcessSampler.programName("kernel_task") == "kernel_task",
              "资源：应用里的辅助进程算到应用头上，其余用文件名")
        let finder = ProcessSampler.programName("/System/Library/CoreServices/Finder.app/Contents/MacOS/Finder")
        check(!finder.isEmpty && !finder.contains("/") && !finder.hasSuffix(".app"), "资源：应用用访达里显示的名字（\(finder)）")
        let rows = ProcessSampler.parsePS("  1   0.0  1234 /sbin/launchd\n123 12.5 2048 /Applications/A B.app/Contents/MacOS/A B\n坏 行\n")
        check(rows.count == 2 && rows[1].pid == 123 && rows[1].cpu == 12.5 && rows[1].rss == 2048
              && rows[1].path == "/Applications/A B.app/Contents/MacOS/A B", "资源：ps 的输出读对了（路径里可以有空格）")
        var programs = ProcessSampler()
        check(programs.sample() == nil, "资源：各程序第一次只记起点")
        usleep(1_200_000)
        if let list = programs.sample() {
            let total = list.reduce(UInt64(0)) { $0 + $1.memory }
            check(list.count > 5 && total > 100 * 1_048_576 && list.allSatisfy { $0.cpu >= 0 && $0.processes > 0 && $0.diskRead >= 0 },
                  "资源：读到了本机各程序（\(list.count) 个）")
            check(!list.contains { $0.name == "ps" }, "资源：统计时临时开的 ps 不算在里面")
        } else {
            check(false, "资源：第二次统计给出各程序")
        }

        // 主机名检查、报错翻译、数字格式
        check(SystemMonitor.isValidHost("lab-1") && SystemMonitor.isValidHost("me@gpu.example.org")
              && !SystemMonitor.isValidHost("-oProxyCommand=x") && !SystemMonitor.isValidHost("a b")
              && !SystemMonitor.isValidHost("a;rm") && !SystemMonitor.isValidHost(""),
              "资源：主机名里不允许空格、分号，也不能以 - 开头")
        check(RemoteLink.describe("Permission denied (publickey).").contains("免密")
              && RemoteLink.describe("ssh: connect to host x port 22: No route to host").contains("网络不通")
              && RemoteLink.describe("ssh: connect to host x port 22: Operation timed out").contains("超时")
              && RemoteLink.describe("") == "连接断开，稍后重试", "资源：连接失败时给出看得懂的原因")
        check(ByteText.string(12 * 1_073_741_824) == "12 GB" && ByteText.string(1_622_754_107_392) == "1.5 TB"
              && ByteText.string(494_380_000_000, base: 1000) == "494 GB" && ByteText.percent(0.976) == "98%"
              && ByteText.percent(nil) == "—" && ByteText.percent(0.972, roundUp: true) == "98%"
              && ByteText.percent(0.98, roundUp: true) == "98%", "资源：容量和百分比的写法")

        // 服务器列表文件
        let fm = FileManager.default
        let directory = root.appendingPathComponent("servers", isDirectory: true)
        let created = SystemMonitor.loadServers(directory: directory)
        check(created.isEmpty && fm.fileExists(atPath: SystemMonitor.serversFile(in: directory).path),
              "资源：第一次运行时生成一份空的服务器列表（不带任何人的服务器）")
        let guide = (try? String(contentsOf: SystemMonitor.serversGuideFile(in: directory), encoding: .utf8)) ?? ""
        check(guide.contains("servers.json") && guide.contains("\"host\""), "资源：同时放一份怎么填服务器列表的说明")
        if let example = guide.range(of: "["), let end = guide.range(of: "]"),
           let parsed = try? JSONDecoder().decode([SystemMonitor.Server].self, from: Data(guide[example.lowerBound..<end.upperBound].utf8)) {
            check(parsed.count == 2 && parsed.allSatisfy { SystemMonitor.isValidHost($0.host) }, "资源：说明里的例子本身是能用的格式")
        } else {
            check(false, "资源：说明里的例子本身是能用的格式")
        }
        try? #"[{"name":"甲","host":"a.example"},{"name":"坏的","host":"-oX=y"},{"name":"","host":"b"}]"#
            .write(to: SystemMonitor.serversFile(in: directory), atomically: true, encoding: .utf8)
        check(SystemMonitor.loadServers(directory: directory) == [SystemMonitor.Server(name: "甲", host: "a.example")],
              "资源：列表里写得不对的条目会被跳过")
        try? "不是 JSON".write(to: SystemMonitor.serversFile(in: directory), atomically: true, encoding: .utf8)
        check(SystemMonitor.loadServers(directory: directory).isEmpty
              && (try? String(contentsOf: SystemMonitor.serversFile(in: directory), encoding: .utf8)) == "不是 JSON",
              "资源：列表文件写坏了就先不连服务器，也不覆盖你的文件")
    }
}
