import Foundation

/// 同步的自检：合并规则、位置字符串、加密、配对链接；找得到同步服务的脚本时，再在本机起一个真的服务跑一遍两台设备。
@MainActor
enum SyncSelfTest {
    /// 不联网的一台「设备」：一份清单加一份同步状态，规则和 SyncEngine 一样。
    final class Device {
        let store: TodoStore
        var replica: SyncReplica
        var now: Date

        init(_ dir: URL, device: String, now: Date) {
            self.now = now
            let box = Box(now)
            clockBox = box
            store = TodoStore(directory: dir, clock: { box.value })
            replica = SyncReplica(device: device)
            replica.day = store.day
        }

        private let clockBox: Box
        final class Box { var value: Date; init(_ v: Date) { value = v } }

        func setNow(_ date: Date) {
            now = date
            clockBox.value = date
        }

        var local: SyncLocal { SyncLocal(items: store.items, categories: store.categories) }

        func capture() {
            let stamp: Int64
            if let day = replica.day, day != store.day {
                stamp = Int64(Calendar.current.startOfDay(for: now).timeIntervalSince1970 * 1000)
            } else {
                stamp = replica.nextStamp(now)
            }
            replica.day = store.day
            replica.capture(local, stamp: stamp)
            rebuild()
        }

        func rebuild() {
            let built = replica.build(folded: SyncMap.foldedFlags(store.items), now: now)
            if !SyncMap.same(built, local) { store.replaceAll(built) }
        }

        func receive(_ ops: [SyncOp]) {
            capture()
            replica.apply(ops)
            rebuild()
            capture()
        }

        func take() -> [SyncOp] {
            capture()
            defer { replica.pending = [] }
            return replica.pending
        }

        func titles() -> [String] {
            store.items.map { ($0.done ? "✓" : "") + $0.title + ($0.children.isEmpty ? "" : "(" + subTitles($0.children) + ")") }
        }

        private func subTitles(_ list: [SubItem]) -> String {
            list.map { ($0.done ? "✓" : "") + $0.title + ($0.children.isEmpty ? "" : "(" + subTitles($0.children) + ")") }
                .joined(separator: ",")
        }

        func id(_ title: String) -> UUID { store.items.first { $0.title == title }!.id }
    }

    static func run(root: URL, check: (Bool, String) -> Void) {
        fracIndex(check)
        mapping(root: root, check)
        merging(root: root, check)
        crypto(check)
        links(check)
        endToEnd(root: root, check)
    }

    // MARK: 位置字符串

    static func fracIndex(_ check: (Bool, String) -> Void) {
        check(FracIndex.between(nil, nil) == "i", "位置：空清单里第一条在正中间（i）")
        var keys = [FracIndex.between(nil, nil)]
        var generator = SystemRandomNumberGenerator()
        var ok = true
        for step in 0..<400 {
            let at = step % 3 == 0 ? 0 : (step % 3 == 1 ? keys.count : Int.random(in: 0...keys.count, using: &generator))
            let key = FracIndex.between(at == 0 ? nil : keys[at - 1], at == keys.count ? nil : keys[at])
            if !FracIndex.isValid(key) || (at > 0 && !(keys[at - 1] < key)) || (at < keys.count && !(key < keys[at])) {
                ok = false
            }
            keys.insert(key, at: at)
        }
        check(ok && keys == keys.sorted() && keys.allSatisfy { $0.count < 40 },
              "位置：前、后、中间插 400 次，始终从小到大、不以 0 结尾（最长 \(keys.map(\.count).max() ?? 0) 个字）")
        check(FracIndex.between("1", "2") > "1" && FracIndex.between("1", "2") < "2"
              && FracIndex.between(nil, "1") < "1" && FracIndex.between("z", nil) > "z",
              "位置：相邻的两个之间、最前、最后都插得进去")
        check(!FracIndex.isValid("a0") && !FracIndex.isValid("") && !FracIndex.isValid("A") && FracIndex.isValid("a1"),
              "位置：以 0 结尾、空的、大写的都不算")
        let lis = FracIndex.longestIncreasing([(0, "c"), (1, "a"), (2, "b"), (3, "d"), (4, "b")])
        check(lis == [1, 2, 3], "位置：找最长的一串从小到大（不用动的那些）")
    }

    // MARK: 清单和记录

    static func mapping(root: URL, _ check: (Bool, String) -> Void) {
        let now = date(6, 9)
        let store = TodoStore(directory: root.appendingPathComponent("sync-map"), clock: { now })
        store.add("订试剂 #实验 !!")
        store.add("写引言 #文章 @周五前")
        let order = store.items[0].id
        store.addSubItem("抗体", under: order)
        let sub = store.addSubItem("引物", under: order)!
        store.addSubItem("F1", under: sub.id)
        store.toggleSub(store.subChildren(of: sub.id)[0].id)
        store.setFolded(order, true)
        store.add("周会")
        store.toggle(store.items.first { $0.title == "周会" }!.id)
        store.addCategory(name: "组会")

        var replica = SyncReplica(device: "a")
        replica.capture(SyncLocal(items: store.items, categories: store.categories), stamp: 5)
        let built = replica.build(folded: SyncMap.foldedFlags(store.items), now: now)
        let original = SyncLocal(items: store.items, categories: store.categories)
        check(SyncMap.same(built, original), "记录：清单拆成记录再拼回来，一模一样")
        check(built.items.first?.folded == true && built.items.first?.children[1].children.first?.done == true,
              "记录：本机的收起状态保留，三级子项也在")
        check(built.items.map(\.title) == original.items.map(\.title) && built.categories.map(\.name) == original.categories.map(\.name),
              "记录：顺序也一样（待办、类型）")
        let again = replica.capture(SyncLocal(items: store.items, categories: store.categories), stamp: 6)
        check(again == 0, "记录：没改动时再比一次，记不出改动")

        let (records, _) = SyncMap.flatten(original)
        check(records.keys.allSatisfy { $0 == $0.lowercased() || $0.hasPrefix("c:") },
              "记录：记录名里的编号一律小写（Windows 版用小写，不会对不上）")
        check(records.values.compactMap { $0["createdAt"]?.text }.allSatisfy { $0.hasSuffix("Z") && $0.count == 20 },
              "记录：日期写成到秒的 UTC 时间")

        // 存盘、读回
        let data = try? JSONEncoder().encode(replica)
        let decoded = data.flatMap { try? JSONDecoder().decode(SyncReplica.self, from: $0) }
        check(decoded?.records == replica.records && decoded?.pending == replica.pending, "记录：同步状态存盘再读回来不变")
        let text = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
        check(text.contains("[\"订试剂\",5,\"a\"]") || text.contains("[\"订试剂\", 5, \"a\"]"), "记录：字段存成 [值, 时间, 设备]")
    }

    // MARK: 两台设备合并

    static func merging(root: URL, _ check: (Bool, String) -> Void) {
        let a = Device(root.appendingPathComponent("sync-a"), device: "a", now: date(6, 9))
        let b = Device(root.appendingPathComponent("sync-b"), device: "b", now: date(6, 9))
        a.store.add("X")
        a.store.add("Y #实验")
        a.store.deleteCategory("paper")
        a.replica.importLocal(a.local, defaultCategoryIDs: [])
        let created = a.take()
        // b 是新装的：有默认的两个类型，还有一条自己的待办，以及一个和 a 不同编号的同名类型
        b.store.add("B 自己的")
        let group = b.store.addCategory(name: "实验2")!
        b.store.renameCategory(group.id, to: "组会")
        a.store.addCategory(name: "组会")
        let aGroup = a.take()
        b.store.setCategory(b.id("B 自己的"), group.id)
        b.replica.apply(created + aGroup)
        b.replica.importLocal(b.local, defaultCategoryIDs: Set(TodoStore.defaultCategories.map(\.id)))
        b.rebuild()
        let joined = b.take()
        a.receive(joined)
        check(a.titles() == ["X", "Y", "B 自己的"] && b.titles() == a.titles(), "加入：服务器上的在前，新设备自己的接在后面")
        check(b.store.categories.map(\.name) == ["实验", "组会"] && a.store.categories.map(\.name) == ["实验", "组会"],
              "加入：a 删掉的默认类型「文章」没有因为新设备又冒出来；同名的类型并成一个")
        check(b.store.items.last?.category == a.store.categories.first { $0.name == "组会" }?.id,
              "加入：新设备的待办改用并过去的那个类型")

        // 各改各的字段
        a.setNow(date(6, 10))
        b.setNow(date(6, 10))
        a.store.rename(a.id("X"), to: "X1")
        b.store.toggle(b.id("X"))
        let fromA = a.take()
        let fromB = b.take()
        a.receive(fromB)
        b.receive(fromA)
        check(a.titles() == b.titles() && a.titles().contains("✓X1"), "同时改：一边改标题、一边打勾，两个都保留")

        // 同一个字段：后改的为准
        a.setNow(date(6, 11))
        a.store.rename(a.id("Y"), to: "Y-a")
        b.setNow(date(6, 11).addingTimeInterval(30))
        b.store.rename(b.id("Y"), to: "Y-b")
        let ya = a.take()
        let yb = b.take()
        b.receive(ya)
        a.receive(yb)
        check(a.titles() == b.titles() && a.titles().contains("Y-b"), "同时改同一个地方：以后改的为准")

        // 一边删、一边改
        a.store.add("Z")
        b.receive(a.take())
        a.setNow(date(6, 12))
        b.setNow(date(6, 12))
        a.store.delete(a.id("Z"))
        b.store.rename(b.id("Z"), to: "Z 改过")
        let za = a.take()
        let zb = b.take()
        a.receive(zb)
        b.receive(za)
        check(!a.titles().contains { $0.hasPrefix("Z") } && a.titles() == b.titles(), "一边删、一边改：删掉的不会复活")

        // 一边挪位置、一边新加
        a.store.moveToTop(a.id("B 自己的"))
        b.store.add("W")
        let ma = a.take()
        let mb = b.take()
        a.receive(mb)
        b.receive(ma)
        check(a.titles() == b.titles() && a.titles().first == "B 自己的" && a.titles().contains("W"),
              "一边挪位置、一边新加：两边排出来一样（\(a.titles().joined(separator: " ")))")

        // 子项：各勾一个，上一级自动勾上
        a.store.add("订试剂")
        let parent = a.id("订试剂")
        let s1 = a.store.addSubItem("抗体", under: parent)!
        let s2 = a.store.addSubItem("引物", under: parent)!
        b.receive(a.take())
        a.store.toggleSub(s1.id)
        b.store.toggleSub(s2.id)
        let sa = a.take()
        let sb = b.take()
        a.receive(sb)
        b.receive(sa)
        check(a.titles().contains("✓订试剂(✓抗体,✓引物)") && b.titles() == a.titles(),
              "子项：两边各勾一个，合起来都勾完了，这一条自动勾上")
        // 子项降一级
        a.store.addSubItem("F1", under: parent)
        b.receive(a.take())
        let f1 = a.store.subChildren(of: parent).first { $0.title == "F1" }!.id
        a.store.indentSub(f1)
        b.receive(a.take())
        check(b.store.subChildren(of: s2.id).map(\.title) == ["F1"], "子项：降一级（挪到别的子项下面）也同步过去")

        // 乱序、重复收到
        let c = Device(root.appendingPathComponent("sync-c"), device: "c", now: date(6, 12))
        let everything = a.replica.snapshotOps()
        c.replica.apply(everything.reversed())
        c.replica.apply(everything)
        c.rebuild()
        check(c.titles() == a.titles(), "整份状态倒着、重复合并一遍，结果还是一样（快照可以这样用）")

        // 过零点：a 一直没开，9 点才整理；b 7 点已经把每天的待办勾上了
        a.store.add("打卡")
        a.store.setDaily(a.id("打卡"), true)
        a.store.toggle(a.id("打卡"))
        a.store.add("报销")
        a.store.toggle(a.id("报销"))
        b.receive(a.take())
        b.setNow(date(7, 7))
        b.store.rolloverIfNeeded()
        b.capture()  // 和 SyncEngine 一样：整理完马上记一次（算零点的），之后的改动另算
        b.store.toggle(b.id("打卡"))
        let morning = b.take()
        a.setNow(date(7, 9))
        a.receive(morning)
        a.store.rolloverIfNeeded()
        b.receive(a.take())
        a.receive(b.take())
        check(a.titles().contains("✓打卡") && b.titles().contains("✓打卡"),
              "过零点：别的设备今天早上勾的「每天」待办，不会被晚整理的设备改回没做")
        check(!a.titles().contains("✓报销") && a.titles() == b.titles(), "过零点：昨天做完的一次性待办两边都清掉了")
        let history = (try? String(contentsOf: a.store.historyURL, encoding: .utf8)) ?? ""
        check(history.contains("- [x] 报销"), "过零点：别的设备先清掉的，本机的 history.md 里也记上了")
    }

    // MARK: 加密、链接

    static func crypto(_ check: (Bool, String) -> Void) {
        let key = SyncCrypto.newKey()
        let ops = (0..<300).map { SyncOp(k: "i:\($0)", f: "title", v: .text("第 \($0) 条待办"), t: Int64($0), d: "a") }
        let sealed = try? SyncCrypto.sealOps(ops, key: key, space: "s1")
        let opened = sealed.flatMap { try? SyncCrypto.openOps($0, key: key, space: "s1") }
        check(opened == ops, "加密：封起来再打开，内容不变")
        let plain = (try? JSONEncoder().encode(SyncPayload(ops: ops)))?.count ?? 0
        check((sealed?.count ?? .max) < plain / 2, "加密：先压缩（\(plain) 字节 → \(sealed?.count ?? 0) 个字符）")
        check(sealed.map { !$0.contains("待办") && (Data(base64Encoded: $0).map { String(decoding: $0, as: UTF8.self).contains("title") } == false) } == true,
              "加密：密文里看不到任何内容")
        check(sealed.flatMap { try? SyncCrypto.openOps($0, key: SyncCrypto.newKey(), space: "s1") } == nil, "加密：换一把钥匙打不开")
        check(sealed.flatMap { try? SyncCrypto.openOps($0, key: key, space: "s2") } == nil, "加密：换一个同步空间打不开")
        if var bytes = sealed.flatMap({ Data(base64Encoded: $0) }) {
            bytes[20] ^= 1
            check((try? SyncCrypto.openOps(bytes.base64EncodedString(), key: key, space: "s1")) == nil, "加密：改了一个字节就打不开")
        }
        let twice = try? SyncCrypto.sealOps(ops, key: key, space: "s1")
        check(twice != sealed, "加密：同样的内容每次密文都不一样")
    }

    static func links(_ check: (Bool, String) -> Void) {
        let key = SyncCrypto.newKey()
        let link = SyncLink(server: "https://todo.example.com", space: "abc123", code: "K7Q2M9XR4T", key: key)
        check(SyncLink(link.url) == link && link.url.hasPrefix("floattodo://pair?"), "配对链接：写出来再读回来一样")
        check(SyncLink("  " + link.url + "\n") == link, "配对链接：前后多了空格、换行也认")
        check(SyncLink("https://x.com") == nil && SyncLink("floattodo://pair?u=https://a.com&s=x&c=y&k=short") == nil,
              "配对链接：不是配对链接、密钥长度不对的不认")
        check(SyncServerAddress.normalize("todo.example.com/") == "https://todo.example.com"
              && SyncServerAddress.normalize("http://todo.example.com") == nil
              && SyncServerAddress.normalize("http://127.0.0.1:8790") == "http://127.0.0.1:8790"
              && SyncServerAddress.normalize("https://") == nil,
              "服务器地址：自动补 https://；外面的地址必须 https，本机测试可以 http")
    }

    // MARK: 真的服务器

    /// 当前文件夹里有 server/floattodo_sync.py（在代码目录里跑自检时）就起一个本机服务，两台设备真的同步一遍。
    static func endToEnd(root: URL, _ check: (Bool, String) -> Void) {
        let script = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("server/floattodo_sync.py")
        guard FileManager.default.fileExists(atPath: script.path),
              FileManager.default.isExecutableFile(atPath: "/usr/bin/python3") else {
            print("  skip  同步服务：没找到 server/floattodo_sync.py，跳过和真服务器的测试")
            return
        }
        let data = root.appendingPathComponent("sync-server")
        let port = 18000 + Int.random(in: 0..<2000)
        func python(_ args: [String]) -> Process {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
            p.arguments = ["-I", script.path] + args
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            return p
        }
        let allow = python(["allow-spaces", "--data", data.path, "1"])
        try? allow.run()
        allow.waitUntilExit()
        let server = python(["serve", "--data", data.path, "--port", "\(port)"])
        guard (try? server.run()) != nil else {
            check(false, "同步服务：起不来")
            return
        }
        defer { server.terminate(); server.waitUntilExit() }
        let base = "http://127.0.0.1:\(port)"
        let oldWait = SyncEngine.pollWait
        SyncEngine.pollWait = 3
        defer { SyncEngine.pollWait = oldWait }

        let storeA = TodoStore(directory: root.appendingPathComponent("e2e-a"))
        let storeB = TodoStore(directory: root.appendingPathComponent("e2e-b"))
        storeA.add("Mac 上的待办 #实验")
        storeB.add("手机上的待办")
        let a = SyncEngine(store: storeA)
        let b = SyncEngine(store: storeB)
        defer { a.stop(); b.stop() }

        var up = false
        for _ in 0..<50 where !up {
            up = ask(seconds: 0.1) { (try? await a.checkServer(base))?.ok == true }
        }
        check(up, "同步服务：本机起来了")
        guard up else { return }
        check(wait(seconds: 10) { try await a.create(server: base, deviceName: "Mac") } && a.isConnected,
              "同步服务：Mac 新建同步")
        check(!wait(seconds: 5) { try await b.create(server: base, deviceName: "第二台") }, "同步服务：第二台不能再新建，只能配对")
        _ = wait(seconds: 5) { try await a.offerPairing() }
        guard let link = a.pairing?.link else {
            check(false, "同步服务：拿到配对链接")
            return
        }
        check(wait(seconds: 10) { try await b.join(link, deviceName: "iPhone") } && b.isConnected, "同步服务：手机用配对链接加入")
        check(until(10) { storeB.items.map(\.title) == ["Mac 上的待办", "手机上的待办"] },
              "同步服务：手机收到 Mac 的待办，自己的也留着（\(storeB.items.map(\.title))）")
        check(until(10) { storeA.items.map(\.title) == ["Mac 上的待办", "手机上的待办"] }, "同步服务：Mac 也收到了手机的待办")
        storeB.toggle(storeB.items[0].id)
        check(until(10) { storeA.items.last?.done == true && storeA.items.last?.title == "Mac 上的待办" },
              "同步服务：手机上打勾，Mac 几秒内就看到")
        let sealedOnDisk = ["sync.db", "sync.db-wal"].compactMap { try? Data(contentsOf: data.appendingPathComponent($0)) }
            .map { String(decoding: $0, as: UTF8.self) }.joined()
        check(sealedOnDisk.contains("iPhone") && !sealedOnDisk.contains("手机上的待办") && !sealedOnDisk.contains("Mac 上的待办"),
              "同步服务：服务器的数据库里只有设备名，找不到待办的文字")
        let secrets = (try? String(contentsOf: storeA.directory.appendingPathComponent("sync-secrets.json"), encoding: .utf8)) ?? ""
        check(!secrets.isEmpty, "同步服务：测试时密钥放在数据文件夹里（不动钥匙串）")

        // 像退出再打开应用一样：换一个新的 SyncEngine，从文件里读回设置和同步状态
        a.stop()
        storeB.add("重开以后手机加的")
        let reopened = SyncEngine(store: storeA)
        defer { reopened.stop() }
        reopened.start()
        check(reopened.isConnected && reopened.replicaForTest?.records.isEmpty == false, "重新打开：读回上次的设置和同步状态")
        check(until(10) { storeA.items.contains { $0.title == "重开以后手机加的" } }, "重新打开：关着时手机加的也收到了")
        storeA.add("重开以后 Mac 加的")
        check(until(10) { storeB.items.contains { $0.title == "重开以后 Mac 加的" } }, "重新打开：Mac 的改动照样传过去")

        _ = wait(seconds: 5) { await reopened.refreshDevices() }
        check(reopened.devices.map(\.name) == ["Mac", "iPhone"], "同步服务：设备列表")
        let phone = reopened.devices.first { $0.name == "iPhone" }?.id ?? ""
        _ = wait(seconds: 5) { try await reopened.remove(device: phone) }
        storeB.add("被移除以后加的")
        check(until(10) { b.phase == .revoked }, "同步服务：被移除的设备马上知道")
        check(!storeA.items.contains { $0.title == "被移除以后加的" }, "同步服务：被移除的设备传不上来")

        windows(root: root, mac: reopened, store: storeA, check)
    }

    // MARK: Mac 和 Windows

    /// 测试用的「Windows 设备」（windows/test/sync-peer.js，用 Windows 版的同步代码）：一行一个 JSON 命令。
    final class Peer {
        private let process = Process()
        private let input = Pipe()
        private let output = Pipe()
        private let queue = DispatchQueue(label: "sync-peer")
        private var buffer = Data()
        private var replies: [Int: [String: Any]] = [:]
        private var lastID = 0

        init?(electron: URL, script: URL, directory: URL) {
            process.executableURL = electron
            process.arguments = [script.path, directory.path]
            var environment = ProcessInfo.processInfo.environment
            environment["ELECTRON_RUN_AS_NODE"] = "1"
            process.environment = environment
            process.standardInput = input
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice
            let queue = self.queue
            output.fileHandleForReading.readabilityHandler = { [weak self] handle in
                let data = handle.availableData
                queue.sync { self?.received(data) }
            }
            do { try process.run() } catch { return nil }
        }

        private func received(_ data: Data) {
            buffer.append(data)
            while let newline = buffer.firstIndex(of: 0x0A) {
                let line = Data(buffer[buffer.startIndex..<newline])
                buffer.removeSubrange(buffer.startIndex...newline)
                if let object = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any], let id = object["id"] as? Int {
                    replies[id] = object
                }
            }
        }

        /// 发一个命令，等回答（一边等一边让主线程转着，Mac 这边的同步照常进行）。
        @MainActor
        func send(_ command: [String: Any], timeout: TimeInterval = 15) -> [String: Any]? {
            lastID += 1
            let id = lastID
            var object = command
            object["id"] = id
            guard let data = try? JSONSerialization.data(withJSONObject: object) else { return nil }
            input.fileHandleForWriting.write(data + Data([0x0A]))
            var reply: [String: Any]?
            _ = SyncSelfTest.until(timeout) {
                reply = queue.sync { replies.removeValue(forKey: id) }
                return reply != nil
            }
            return reply
        }

        func close() {
            output.fileHandleForReading.readabilityHandler = nil
            try? input.fileHandleForWriting.close()
            if process.isRunning { process.terminate() }
            process.waitUntilExit()
        }
    }

    struct PeerFlat: Decodable {
        var records: [String: [String: SyncValue]]
        var order: [String: [String]]
    }

    static func titles(_ store: TodoStore) -> [String] {
        func subs(_ list: [SubItem]) -> String {
            list.map { ($0.done ? "✓" : "") + $0.title + ($0.children.isEmpty ? "" : "(" + subs($0.children) + ")") }.joined(separator: ",")
        }
        return store.items.map { ($0.done ? "✓" : "") + $0.title + ($0.children.isEmpty ? "" : "(" + subs($0.children) + ")") }
    }

    /// Mac 的 SyncEngine 和 Windows 版的同步代码，经同一个服务器互相同步：两边的待办、记录（编号、日期、位置）一字不差。
    static func windows(root: URL, mac: SyncEngine, store: TodoStore, _ check: (Bool, String) -> Void) {
        let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        let electron = cwd.appendingPathComponent("windows/.cache/electron-mac/Electron.app/Contents/MacOS/Electron")
        let script = cwd.appendingPathComponent("windows/test/sync-peer.js")
        guard FileManager.default.isExecutableFile(atPath: electron.path), FileManager.default.fileExists(atPath: script.path) else {
            print("  skip  Mac ↔ Windows：没找到测试用的 Electron（windows/.cache），跳过")
            return
        }
        // Mac 这边先放各种样子的：截止日期、安排的时段、紧急、每天、三级子项、收起的
        store.add("交初稿 #文章 @周五前")
        store.add("组会 @明天 14:00-15:00")
        store.add("跑 Western #实验 !!")
        store.add("整理实验记录")
        if let daily = store.items.first(where: { $0.title == "整理实验记录" }) { store.setDaily(daily.id, true) }
        if let western = store.items.first(where: { $0.title == "跑 Western" }) {
            store.addSubItem("配胶", under: western.id)
            if let load = store.addSubItem("上样", under: western.id) {
                store.addSubItem("样品 1–6", under: load.id)
                store.addSubItem("Marker", under: load.id)
            }
            store.setFolded(western.id, true)
        }
        _ = wait(seconds: 5) { try await mac.offerPairing() }
        guard let link = mac.pairing?.link.url else {
            check(false, "Mac ↔ Windows：拿到配对链接")
            return
        }
        let directory = root.appendingPathComponent("e2e-windows")
        guard let peer = Peer(electron: electron, script: script, directory: directory) else {
            check(false, "Mac ↔ Windows：Windows 版的测试设备起不来")
            return
        }
        defer {
            _ = peer.send(["cmd": "stop"], timeout: 3)
            peer.close()
        }
        func state() -> (titles: [String], flat: PeerFlat?)? {
            guard let reply = peer.send(["cmd": "state"]), let titles = reply["titles"] as? [String] else { return nil }
            let flat = (reply["flat"]).flatMap { try? JSONSerialization.data(withJSONObject: $0) }.flatMap { try? JSONDecoder().decode(PeerFlat.self, from: $0) }
            return (titles, flat)
        }
        func same() -> Bool {
            guard let s = state(), let flat = s.flat else { return false }
            let (records, order) = SyncMap.flatten(SyncLocal(items: store.items, categories: store.categories))
            return s.titles == titles(store) && flat.records == records && flat.order == order
        }
        func ok(_ command: [String: Any]) -> Bool { (peer.send(command)?["ok"] as? Bool) == true }

        let joined = peer.send(["cmd": "join", "link": link], timeout: 20)
        check((joined?["ok"] as? Bool) == true, "Mac ↔ Windows：Windows 版用 Mac 给的配对链接加入（\(joined?["error"] as? String ?? "")）")
        check(until(15) { same() }, "Mac ↔ Windows：Windows 收到 Mac 的全部待办，两边拆出来的记录一字不差（编号、日期、到期时间、位置）")

        let edits = ok(["cmd": "toggleSub", "item": "跑 Western", "title": "配胶"])
            && ok(["cmd": "rename", "title": "组会", "to": "组会（改到三点）"])
            && ok(["cmd": "add", "title": "Windows 上加的 #实验"])
            && ok(["cmd": "addSub", "item": "交初稿", "title": "引言"])
            && ok(["cmd": "toggle", "title": "交初稿"])
        check(edits, "Mac ↔ Windows：在 Windows 上改了几处")
        check(until(15) {
            let western = store.items.first { $0.title == "跑 Western" }
            let draft = store.items.first { $0.title == "交初稿" }
            return western?.children.first?.done == true && store.items.contains { $0.title == "组会（改到三点）" }
                && store.items.contains { $0.title == "Windows 上加的" && $0.category == "experiment" }
                && draft?.done == true && draft?.children.first?.done == true
        }, "Mac ↔ Windows：Mac 几秒内收到 Windows 的改动（勾子项、改标题、新加、加子项、打勾）")

        if let added = store.items.first(where: { $0.title == "Windows 上加的" }), let group = store.addCategory(name: "组会") {
            store.setCategory(added.id, group.id)
            store.toggle(added.id)
        }
        if let item = store.items.first(where: { $0.title == "整理实验记录" }) { store.delete(item.id) }
        if let western = store.items.first(where: { $0.title == "跑 Western" }),
           let marker = store.subChildren(of: western.id).last.flatMap({ store.subChildren(of: $0.id).last }) {
            store.toggleSub(marker.id)
        }
        check(until(15) {
            guard let s = state() else { return false }
            return s.titles.contains("✓Windows 上加的") && !s.titles.contains { $0.hasPrefix("整理实验记录") }
                && s.titles.contains { $0.contains("✓Marker") }
        }, "Mac ↔ Windows：Windows 几秒内收到 Mac 的改动（新类型、打勾、删除、勾第三级子项）")
        check(until(15) { same() }, "Mac ↔ Windows：最后两边一模一样")
        let phase = peer.send(["cmd": "state"])?["phase"] as? String
        check(phase == "ok", "Mac ↔ Windows：Windows 那边显示已同步（\(phase ?? "")）")
    }

    // MARK: 小工具

    static func date(_ day: Int, _ hour: Int) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        return calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour))!
    }

    /// 在主线程上等一个异步操作做完（一边等一边让主线程处理别的事）。做完且没出错返回 true。
    @discardableResult
    static func wait(seconds: TimeInterval, _ body: @escaping @MainActor () async throws -> Void) -> Bool {
        var result: Bool?
        let task = Task { @MainActor in
            do {
                try await body()
                result = true
            } catch {
                result = false
            }
        }
        let deadline = Date().addingTimeInterval(seconds)
        while result == nil && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
        if result == nil { task.cancel() }
        return result ?? false
    }

    static func ask(seconds: TimeInterval, _ body: @escaping @MainActor () async -> Bool) -> Bool {
        var ok = false
        _ = wait(seconds: seconds) { () async throws -> Void in ok = await body() }
        return ok
    }

    /// 等到条件成立（最多 seconds 秒）。
    static func until(_ seconds: TimeInterval, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if condition() { return true }
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        return condition()
    }
}
