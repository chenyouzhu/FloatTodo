import Foundation
import Combine
import Security

// 同步的联网部分：连服务器、上传下载改动包、配对新设备。Mac 和 iPhone 共用（只用 Foundation）。

/// 同步的设置（不含密钥），存在数据文件夹的 sync.json。
struct SyncConfig: Codable, Equatable {
    var server: String
    var space: String
    var device: String
    var deviceName: String
}

// MARK: - 密钥放哪里

/// 设备凭证（token）和加密密钥（key）。
protocol SyncSecretStore {
    func read(_ name: String) -> Data?
    @discardableResult func write(_ name: String, _ data: Data?) -> Bool
}

/// 正式使用：放在系统钥匙串里（「钥匙串访问」里名字是 service）。
struct KeychainSecretStore: SyncSecretStore {
    var service: String

    private func query(_ name: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: name]
    }

    func read(_ name: String) -> Data? {
        var q = query(name)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &result) == errSecSuccess, let data = result as? Data,
              !data.isEmpty else { return nil }
        return data
    }

    @discardableResult
    func write(_ name: String, _ data: Data?) -> Bool {
        let q = query(name)
        guard let data, !data.isEmpty else {
            let status = SecItemDelete(q as CFDictionary)
            return status == errSecSuccess || status == errSecItemNotFound
        }
        if SecItemUpdate(q as CFDictionary, [kSecValueData as String: data] as CFDictionary) == errSecSuccess { return true }
        var add = q
        add[kSecValueData as String] = data
        add[kSecAttrLabel as String] = "浮窗待办 · 同步（\(name)）"
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }
}

/// 测试、调试（--data-dir）时用：放在那个数据文件夹里的一个只有自己能读的文件，不碰钥匙串。
struct FileSecretStore: SyncSecretStore {
    var url: URL

    private func load() -> [String: String] {
        guard let data = try? Data(contentsOf: url),
              let dict = try? JSONDecoder().decode([String: String].self, from: data) else { return [:] }
        return dict
    }

    func read(_ name: String) -> Data? { load()[name].flatMap { Data(base64Encoded: $0) } }

    @discardableResult
    func write(_ name: String, _ data: Data?) -> Bool {
        var dict = load()
        dict[name] = data?.base64EncodedString()
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            if dict.isEmpty {
                try? FileManager.default.removeItem(at: url)
                return true
            }
            try JSONEncoder().encode(dict).write(to: url, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            return true
        } catch {
            return false
        }
    }
}

// MARK: - 服务器接口

enum SyncError: LocalizedError, Equatable {
    case badServer
    case badLink
    case network(String)
    case server(Int, String, String)
    case closed
    case unauthorized
    case wrongKey
    case notConnected

    var errorDescription: String? {
        switch self {
        case .badServer: return "服务器地址不对：要以 https:// 开头（本机测试可以用 http://127.0.0.1）"
        case .badLink: return "配对链接不对：要以 floattodo://pair 开头，整串复制过来"
        case .network(let text): return "连不上服务器：\(text)"
        case .server(let status, _, let message): return "服务器出错（\(status)）：\(message)"
        case .closed: return "这台服务器不能再新建同步：请在已经连上的设备上点「添加设备」，用配对链接加入"
        case .unauthorized: return "这台设备已经被移出同步（或者凭证不对），需要重新配对"
        case .wrongKey: return "服务器上的内容解不开：配对链接里的密钥和别的设备的不一样"
        case .notConnected: return "还没有连上同步"
        }
    }
}

struct SyncAPI {
    struct Health: Decodable { var ok: Bool; var `protocol`: Int; var open: Bool }
    struct Joined: Decodable { var space: String; var device: String; var token: String }
    struct Batch: Decodable { var seq: Int; var device: String; var blob: String }
    struct Batches: Decodable {
        var reset: Bool
        var snapshot_upto: Int
        var latest: Int
        var more: Bool
        var compact: Bool?
        var batches: [Batch]
    }
    struct Snapshot: Decodable { var upto: Int; var blob: String? }
    struct Pairing: Decodable { var code: String; var expires: Double }
    struct Device: Decodable, Identifiable, Equatable {
        var id: String
        var name: String
        var created: Double
        var last_seen: Double
        var current: Bool?
    }
    struct Devices: Decodable { var devices: [Device] }
    struct Pushed: Decodable { var seq: Int }
    struct Saved: Decodable { var ok: Bool; var upto: Int }
    struct Done: Decodable { var ok: Bool }
    private struct Failure: Decodable { var error: String; var message: String? }

    var base: String
    var token: String?
    var session: URLSession

    static func makeSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 60
        config.timeoutIntervalForResource = 120
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.httpCookieStorage = nil
        config.waitsForConnectivity = false
        return URLSession(configuration: config)
    }

    func call<T: Decodable>(_ method: String, _ path: String, query: [String: String] = [:],
                            body: [String: Any]? = nil, timeout: TimeInterval = 20) async throws -> T {
        guard var components = URLComponents(string: base + path) else { throw SyncError.badServer }
        if !query.isEmpty { components.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) } }
        guard let url = components.url else { throw SyncError.badServer }
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let token { request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
        if let body {
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        } else if method != "GET" {
            request.httpBody = Data("{}".utf8)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch {
            throw SyncError.network(error.localizedDescription)
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if (200..<300).contains(status), let value = try? JSONDecoder().decode(T.self, from: data) { return value }
        let failure = try? JSONDecoder().decode(Failure.self, from: data)
        if status == 401 { throw SyncError.unauthorized }
        if status == 403, failure?.error == "closed" { throw SyncError.closed }
        if (200..<300).contains(status) || failure == nil {
            // 不是这个服务的回答（比如中间的代理挡住了、或者地址不对）
            throw SyncError.server(status, "unexpected", status == 0 ? "没有回应" : "回答看不懂，这个地址可能不是同步服务")
        }
        throw SyncError.server(status, failure!.error, failure!.message ?? failure!.error)
    }
}

// MARK: - 同步

/// 一台设备上的同步：盯着本机清单的改动，加密上传；一直等着服务器上的新改动，合并进本机清单。
@MainActor
final class SyncEngine: ObservableObject {
    enum Phase: Equatable {
        case off
        case connecting
        case ok
        case offline(String)
        case failed(String)
        case revoked
    }

    /// 添加设备时显示的配对链接（二维码里也是它）。
    struct PairingOffer: Equatable {
        var link: SyncLink
        var expires: Date
    }

    @Published private(set) var config: SyncConfig?
    @Published private(set) var phase: Phase = .off
    @Published private(set) var lastSync: Date?
    @Published private(set) var devices: [SyncAPI.Device] = []
    @Published private(set) var pairing: PairingOffer?
    @Published private(set) var pendingCount = 0

    let store: TodoStore
    private let secrets: SyncSecretStore
    private let session: URLSession
    private let now: () -> Date
    private var replica: SyncReplica?
    private var key: Data?
    private var token: String?
    private var watch: AnyCancellable?
    private var pollTask: Task<Void, Never>?
    private var pushTask: Task<Void, Never>?
    private var setupTask: Task<Void, Never>?
    private var pushAgain = false
    private var saveWork: DispatchWorkItem?
    private var retryDelay: Double = 2
    private var lastCompact: Date?
    /// 调试截图用：不联网，只显示一份示例状态。
    private(set) var isDemo = false

    var configURL: URL { store.directory.appendingPathComponent("sync.json") }
    var stateURL: URL { store.directory.appendingPathComponent("sync-state.json") }
    var isConnected: Bool { config != nil }

    /// 一次最多传多少个改动（防止一个包太大）。
    static let opsPerBatch = 4000
    /// 长轮询一次等多久（秒）。
    static var pollWait = 25

    init(store: TodoStore, secrets: SyncSecretStore? = nil, session: URLSession = SyncAPI.makeSession(),
         now: @escaping () -> Date = { Date() }) {
        self.store = store
        self.secrets = secrets ?? SyncEngine.secrets(for: store.directory)
        self.session = session
        self.now = now
    }

    /// 正在用的那份数据放钥匙串；调试、测试用的数据文件夹放在文件夹里，不动钥匙串。
    nonisolated static func secrets(for directory: URL) -> SyncSecretStore {
        if directory.standardizedFileURL.path == TodoStore.defaultDirectory.standardizedFileURL.path {
            return KeychainSecretStore(service: "local.floattodo.sync")
        }
        return FileSecretStore(url: directory.appendingPathComponent("sync-secrets.json"))
    }

    // MARK: 启动和停止

    /// 读上次的设置；连着同步的话开始工作。
    func start() {
        guard !isDemo, config == nil else { return }
        guard let data = try? Data(contentsOf: configURL),
              let saved = try? JSONDecoder().decode(SyncConfig.self, from: data),
              let token = secrets.read("token").flatMap({ String(data: $0, encoding: .utf8) }),
              let key = secrets.read("key"), key.count == 32 else { return }
        config = saved
        self.token = token
        self.key = key
        if let data = try? Data(contentsOf: stateURL), let state = try? JSONDecoder().decode(SyncReplica.self, from: data),
           state.device == saved.device {
            replica = state
            pendingCount = state.pending.count
            begin()
        } else {
            setUp(joining: true)
        }
    }

    /// 退出前：把还没记下的改动记下来、存盘。
    func stop() {
        if replica != nil { captureLocal() }
        pollTask?.cancel()
        pushTask?.cancel()
        setupTask?.cancel()
        watch = nil
        saveNow()
    }

    private func begin() {
        phase = .connecting
        watch = store.$items.combineLatest(store.$categories)
            .dropFirst()
            .debounce(for: .milliseconds(500), scheduler: RunLoop.main)
            .sink { [weak self] _ in self?.localChanged() }
        captureLocal()
        startPolling()
        requestPush()
    }

    // MARK: 连接

    func checkServer(_ address: String) async throws -> SyncAPI.Health {
        guard let server = SyncServerAddress.normalize(address) else { throw SyncError.badServer }
        return try await SyncAPI(base: server, token: nil, session: session).call("GET", "/v1/health")
    }

    /// 在这台设备上新建同步（服务器上的第一台设备）。本机的清单原样传上去。
    func create(server address: String, deviceName: String) async throws {
        guard let server = SyncServerAddress.normalize(address) else { throw SyncError.badServer }
        let api = SyncAPI(base: server, token: nil, session: session)
        let joined: SyncAPI.Joined = try await api.call("POST", "/v1/spaces",
                                                        body: ["name": "浮窗待办", "device_name": deviceName])
        let key = SyncCrypto.newKey()
        try await connect(SyncConfig(server: server, space: joined.space, device: joined.device, deviceName: deviceName),
                          token: joined.token, key: key, joining: false)
    }

    /// 用配对链接加入：先读服务器上已有的，再把本机独有的并进去。
    func join(_ link: SyncLink, deviceName: String) async throws {
        let api = SyncAPI(base: link.server, token: nil, session: session)
        let joined: SyncAPI.Joined = try await api.call("POST", "/v1/pairings/claim",
                                                        body: ["code": link.code, "device_name": deviceName])
        guard joined.space == link.space else { throw SyncError.badLink }
        try await connect(SyncConfig(server: link.server, space: joined.space, device: joined.device, deviceName: deviceName),
                          token: joined.token, key: link.key, joining: true)
    }

    private func connect(_ config: SyncConfig, token: String, key: Data, joining: Bool) async throws {
        secrets.write("token", Data(token.utf8))
        secrets.write("key", key)
        self.config = config
        self.token = token
        self.key = key
        replica = nil
        try? FileManager.default.removeItem(at: stateURL)
        saveConfig()
        phase = .connecting
        do {
            try await initialSync(joining: joining)
        } catch SyncError.wrongKey {
            await disconnect()
            throw SyncError.wrongKey
        } catch is CancellationError {
            return
        } catch {
            // 服务器那边已经认了这台设备，只是第一次合并没做完：在后台接着试。
            report(error)
            setUp(joining: joining)
        }
    }

    /// 连上了但还没做过第一次合并（比如上次做到一半断网了）：稍后再试。
    private func setUp(joining: Bool) {
        setupTask?.cancel()
        setupTask = Task { [weak self] in
            while let self, !Task.isCancelled, self.replica == nil, self.config != nil {
                do {
                    try await self.initialSync(joining: joining)
                    return
                } catch is CancellationError {
                    return
                } catch {
                    self.report(error)
                    if case .unauthorized? = error as? SyncError { return }
                    if case .wrongKey? = error as? SyncError { return }
                    try? await Task.sleep(nanoseconds: UInt64(self.retryDelay * 1_000_000_000))
                    self.retryDelay = min(self.retryDelay * 2, 60)
                }
            }
        }
    }

    private func initialSync(joining: Bool) async throws {
        guard let config, let key, let token else { throw SyncError.notConnected }
        let api = SyncAPI(base: config.server, token: token, session: session)
        var fresh = SyncReplica(device: config.device)
        fresh.day = store.day
        var after = 0
        while true {
            let reply: SyncAPI.Batches = try await api.call("GET", "/v1/batches", query: ["after": "\(after)"])
            if reply.reset {
                let snap: SyncAPI.Snapshot = try await api.call("GET", "/v1/snapshot")
                if let blob = snap.blob {
                    guard let ops = try? SyncCrypto.openOps(blob, key: key, space: config.space) else { throw SyncError.wrongKey }
                    fresh.apply(ops)
                }
                after = snap.upto
                continue
            }
            for batch in reply.batches {
                guard let ops = try? SyncCrypto.openOps(batch.blob, key: key, space: config.space) else { throw SyncError.wrongKey }
                fresh.apply(ops)
            }
            after = reply.batches.last?.seq ?? after
            if !reply.more { break }
        }
        guard self.config == config else { throw CancellationError() }
        fresh.cursor = after
        let defaults = joining ? Set(TodoStore.defaultCategories.map { $0.id }) : []
        fresh.importLocal(SyncLocal(items: store.items, categories: store.categories), defaultCategoryIDs: defaults)
        replica = fresh
        rebuildStore()
        saveNow()
        retryDelay = 2
        begin()
    }

    /// 断开同步：本机清单留着，服务器上把这台设备移掉（连不上就算了）。
    func disconnect() async {
        if let config, let token {
            let api = SyncAPI(base: config.server, token: token, session: session)
            let _: SyncAPI.Done? = try? await api.call("DELETE", "/v1/devices/\(config.device)", timeout: 8)
        }
        forget()
    }

    private func forget() {
        pollTask?.cancel()
        pushTask?.cancel()
        setupTask?.cancel()
        pollTask = nil
        pushTask = nil
        setupTask = nil
        watch = nil
        saveWork?.cancel()
        secrets.write("token", nil)
        secrets.write("key", nil)
        try? FileManager.default.removeItem(at: configURL)
        try? FileManager.default.removeItem(at: stateURL)
        config = nil
        token = nil
        key = nil
        replica = nil
        devices = []
        pairing = nil
        pendingCount = 0
        lastSync = nil
        phase = .off
    }

    // MARK: 设备

    func offerPairing() async throws {
        guard let config, let key, let token else { throw SyncError.notConnected }
        let api = SyncAPI(base: config.server, token: token, session: session)
        let reply: SyncAPI.Pairing = try await api.call("POST", "/v1/pairings")
        pairing = PairingOffer(link: SyncLink(server: config.server, space: config.space, code: reply.code, key: key),
                               expires: Date(timeIntervalSince1970: reply.expires))
    }

    func closePairing() { pairing = nil }

    func refreshDevices() async {
        guard let config, let token, !isDemo else { return }
        let api = SyncAPI(base: config.server, token: token, session: session)
        do {
            let reply: SyncAPI.Devices = try await api.call("GET", "/v1/devices")
            devices = reply.devices
        } catch {
            report(error)
        }
    }

    func remove(device id: String) async throws {
        guard let config, let token else { throw SyncError.notConnected }
        let api = SyncAPI(base: config.server, token: token, session: session)
        let _: SyncAPI.Done = try await api.call("DELETE", "/v1/devices/\(id)")
        await refreshDevices()
    }

    // MARK: 平时的同步

    /// 马上同步一次（比如从睡眠醒来、点了「立即同步」）。
    func syncNow() {
        guard replica != nil else { return }
        captureLocal()
        requestPush()
        retryDelay = 2
        if pollTask == nil || pollTask?.isCancelled == true { startPolling() } else { restartPolling() }
    }

    private func localChanged() {
        guard replica != nil else { return }
        captureLocal()
        requestPush()
    }

    /// 本机清单和合并好的样子比一比，不一样的记成改动。
    /// 刚过零点整理过（日期变了），这次记下的改动算作零点那一刻的：比别的设备今天的改动旧。
    private func captureLocal() {
        guard var replica else { return }
        let local = SyncLocal(items: store.items, categories: store.categories)
        let stamp: Int64
        if let day = replica.day, day != store.day, let start = Self.startOfDay(store.day) {
            stamp = max(Int64(start.timeIntervalSince1970 * 1000), 2)
        } else {
            stamp = replica.nextStamp(now())
        }
        replica.day = store.day
        let count = replica.capture(local, stamp: stamp)
        self.replica = replica
        pendingCount = replica.pending.count
        if count > 0 { scheduleSave() }
        // 有的改动输给了别的设备更新的改动：清单要按合并好的样子改回来。
        rebuildStore()
    }

    private static func startOfDay(_ day: String) -> Date? {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        f.dateFormat = "yyyy-MM-dd"
        return f.date(from: day)
    }

    private func rebuildStore() {
        guard let replica else { return }
        let current = SyncLocal(items: store.items, categories: store.categories)
        let built = replica.build(folded: SyncMap.foldedFlags(store.items), now: now())
        if !SyncMap.same(built, current) { store.replaceAll(built) }
    }

    /// 收到别的设备的改动：先记下本机的改动，再合并，再拼回清单。
    private func ingest(_ ops: [SyncOp], cursor: Int?) {
        guard replica != nil else { return }
        captureLocal()
        guard var merged = replica else { return }
        merged.apply(ops)
        if let cursor { merged.cursor = max(merged.cursor, cursor) }
        replica = merged
        rebuildStore()
        // 拼回去的时候整理过（比如子项都勾完了，上一级自动勾上），这些也要传出去
        captureLocal()
        scheduleSave()
        if !(replica?.pending.isEmpty ?? true) { requestPush() }
    }

    private func requestPush() {
        guard replica != nil, !(replica?.pending.isEmpty ?? true) else { return }
        if pushTask != nil {
            pushAgain = true
            return
        }
        pushTask = Task { [weak self] in
            await self?.pushLoop()
        }
    }

    private func pushLoop() async {
        repeat {
            pushAgain = false
            do {
                try await pushPending()
                if case .offline = phase { phase = .ok }
            } catch is CancellationError {
                break
            } catch {
                report(error)
                if case .unauthorized? = error as? SyncError { break }
                try? await Task.sleep(nanoseconds: UInt64(retryDelay * 1_000_000_000))
                retryDelay = min(retryDelay * 2, 60)
                pushAgain = !(replica?.pending.isEmpty ?? true) && config != nil && !Task.isCancelled
            }
        } while pushAgain
        pushTask = nil
    }

    private func pushPending() async throws {
        while let replica, !replica.pending.isEmpty, let config, let key, let token {
            let ops = Array(replica.pending.prefix(Self.opsPerBatch))
            let blob = try SyncCrypto.sealOps(ops, key: key, space: config.space)
            let api = SyncAPI(base: config.server, token: token, session: session)
            let _: SyncAPI.Pushed = try await api.call("POST", "/v1/batches", body: ["blob": blob])
            guard self.config == config, var current = self.replica else { return }
            current.pending.removeFirst(min(ops.count, current.pending.count))
            self.replica = current
            pendingCount = current.pending.count
            lastSync = now()
            scheduleSave()
        }
    }

    private func startPolling() {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, self.replica != nil else { return }
                let ok = await self.pollOnce()
                if !ok && !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: UInt64(self.retryDelay * 1_000_000_000))
                    self.retryDelay = min(self.retryDelay * 2, 60)
                }
            }
        }
    }

    /// 正在等的那一次不等了，马上重新问一次。
    private func restartPolling() { startPolling() }

    private func pollOnce() async -> Bool {
        do {
            try await pull(wait: phase == .ok ? Self.pollWait : 0)
            phase = .ok
            lastSync = now()
            retryDelay = 2
            return true
        } catch is CancellationError {
            return true
        } catch {
            report(error)
            return false
        }
    }

    private func pull(wait: Int) async throws {
        guard let config, let key, let token, let replica else { throw SyncError.notConnected }
        let api = SyncAPI(base: config.server, token: token, session: session)
        var after = replica.cursor
        var waiting = wait
        while true {
            let reply: SyncAPI.Batches = try await api.call("GET", "/v1/batches",
                                                            query: ["after": "\(after)", "wait": "\(waiting)"],
                                                            timeout: TimeInterval(waiting + 20))
            guard self.config == config else { throw CancellationError() }
            if reply.reset {
                let snap: SyncAPI.Snapshot = try await api.call("GET", "/v1/snapshot")
                var ops: [SyncOp] = []
                if let blob = snap.blob {
                    guard let opened = try? SyncCrypto.openOps(blob, key: key, space: config.space) else { throw SyncError.wrongKey }
                    ops = opened
                }
                ingest(ops, cursor: snap.upto)
                after = snap.upto
                waiting = 0
                continue
            }
            let others = reply.batches.filter { $0.device != config.device }
            var ops: [SyncOp] = []
            var failed = 0
            for batch in others {
                if let opened = try? SyncCrypto.openOps(batch.blob, key: key, space: config.space) { ops += opened } else { failed += 1 }
            }
            if failed > 0 && failed == others.count { throw SyncError.wrongKey }
            if let last = reply.batches.last?.seq {
                ingest(ops, cursor: last)
                after = last
            }
            if reply.more {
                waiting = 0
                continue
            }
            if reply.compact == true, (self.replica?.cursor ?? 0) >= reply.latest,
               lastCompact.map({ now().timeIntervalSince($0) > 3600 }) ?? true {
                lastCompact = now()
                try? await uploadSnapshot(api)
            }
            return
        }
    }

    /// 服务器上攒的改动包太多了：传一份整理好的全量（加密的），服务器就可以把旧的删掉。
    private func uploadSnapshot(_ api: SyncAPI) async throws {
        guard let config, let key, let replica, replica.pending.isEmpty else { return }
        let blob = try SyncCrypto.sealOps(replica.snapshotOps(), key: key, space: config.space)
        let _: SyncAPI.Saved = try await api.call("PUT", "/v1/snapshot", body: ["upto": replica.cursor, "blob": blob], timeout: 60)
    }

    private func report(_ error: Error) {
        guard config != nil else { return }
        switch error as? SyncError {
        case .unauthorized?:
            phase = .revoked
            pollTask?.cancel()
        case .wrongKey?:
            phase = .failed(SyncError.wrongKey.errorDescription ?? "")
        case .network(let text)?:
            phase = .offline(text)
        case let other?:
            phase = .offline(other.errorDescription ?? "")
        case nil:
            phase = .offline(error.localizedDescription)
        }
    }

    // MARK: 存盘

    private func saveConfig() {
        guard let config, let data = try? JSONEncoder().encode(config) else { return }
        try? FileManager.default.createDirectory(at: store.directory, withIntermediateDirectories: true)
        try? data.write(to: configURL, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: configURL.path)
    }

    private func scheduleSave() {
        guard saveWork == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.saveNow() }
        }
        saveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: work)
    }

    private func saveNow() {
        saveWork?.cancel()
        saveWork = nil
        guard let replica, config != nil, !isDemo, let data = try? JSONEncoder().encode(replica) else { return }
        try? data.write(to: stateURL, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: stateURL.path)
    }

    // MARK: 调试

    /// 截图用的示例：连着一台服务器、两台设备，正在添加第三台。
    func loadDemo(pairing showPairing: Bool) {
        isDemo = true
        config = SyncConfig(server: "https://todo.example.com", space: "demo", device: "mac1", deviceName: "我的 MacBook")
        phase = .ok
        lastSync = now().addingTimeInterval(-12)
        let t = now().timeIntervalSince1970
        devices = [SyncAPI.Device(id: "mac1", name: "我的 MacBook", created: t - 86400 * 9, last_seen: t, current: true),
                   SyncAPI.Device(id: "phone1", name: "iPhone", created: t - 86400 * 2, last_seen: t - 300, current: false)]
        if showPairing {
            pairing = PairingOffer(link: SyncLink(server: "https://todo.example.com", space: "demo", code: "K7Q2M9XR4T",
                                                  key: Data(repeating: 7, count: 32)),
                                   expires: now().addingTimeInterval(540))
        }
    }

    /// 菜单上的一两个字。
    static func shortLabel(_ phase: Phase) -> String {
        switch phase {
        case .off: return ""
        case .connecting: return "连接中"
        case .ok: return "已连上"
        case .offline: return "暂时连不上"
        case .failed, .revoked: return "需要处理"
        }
    }

    /// 测试用：现在合并好的样子。
    var replicaForTest: SyncReplica? { replica }
}
