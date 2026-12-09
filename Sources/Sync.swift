import Foundation
import CryptoKit

// 同步：每台设备都存一份完整的清单，改动以「字段」为单位记下来，加密后经服务器转给别的设备。
//
// 合并规则（每台设备算出来的结果都一样，不管改动以什么顺序、重复几次到达）：
// - 每条待办、子项、类型是一条「记录」，记录由几个字段组成（标题、做完没有、时间……）。
// - 每个字段记着最后是谁、在什么时候改的；两边都改了同一个字段，以后改的为准。
//   手机上改标题、电脑上打勾，两个改动都保留。
// - 删除也是一个字段（deleted）：删掉就是删掉，别的设备同时改了别的字段也不会让它复活。
// - 顺序用「位置字符串」表示（pos），插到两条中间时取两者之间的一个字符串，不用改别的记录。
//
// 这个文件只用 Foundation 和 CryptoKit，Mac 和 iPhone 共用。

// MARK: - 值、时间戳、改动

/// 字段的值：只有三种（空、真假、文字），日期和时间都写成文字。
enum SyncValue: Codable, Equatable, Hashable {
    case null
    case bool(Bool)
    case text(String)

    init(_ text: String?) { self = text.map { .text($0) } ?? .null }

    var text: String? { if case .text(let s) = self { return s } else { return nil } }
    var bool: Bool? { if case .bool(let b) = self { return b } else { return nil } }

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null; return }
        if let b = try? c.decode(Bool.self) { self = .bool(b); return }
        self = .text(try c.decode(String.self))
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let b): try c.encode(b)
        case .text(let s): try c.encode(s)
        }
    }
}

/// 一个字段现在的值，和最后一次是谁（d）、什么时候（t，毫秒）改的。存盘时写成 [值, t, d]。
struct SyncField: Codable, Equatable {
    var v: SyncValue
    var t: Int64
    var d: String

    init(v: SyncValue, t: Int64, d: String) {
        self.v = v
        self.t = t
        self.d = d
    }

    init(from decoder: Decoder) throws {
        var c = try decoder.unkeyedContainer()
        v = try c.decode(SyncValue.self)
        t = try c.decode(Int64.self)
        d = try c.decode(String.self)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.unkeyedContainer()
        try c.encode(v)
        try c.encode(t)
        try c.encode(d)
    }

    /// 先比时间，一样时比设备编号，保证每台设备挑出来的「赢家」都一样。
    func isNewer(than other: SyncField) -> Bool { t != other.t ? t > other.t : d > other.d }
}

/// 一个改动：把哪条记录（k）的哪个字段（f）改成什么（v）。传输时写成 [k, f, v, t, d]。
struct SyncOp: Codable, Equatable {
    var k: String
    var f: String
    var v: SyncValue
    var t: Int64
    var d: String

    init(k: String, f: String, v: SyncValue, t: Int64, d: String) {
        self.k = k
        self.f = f
        self.v = v
        self.t = t
        self.d = d
    }

    init(from decoder: Decoder) throws {
        var c = try decoder.unkeyedContainer()
        k = try c.decode(String.self)
        f = try c.decode(String.self)
        v = try c.decode(SyncValue.self)
        t = try c.decode(Int64.self)
        d = try c.decode(String.self)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.unkeyedContainer()
        try c.encode(k)
        try c.encode(f)
        try c.encode(v)
        try c.encode(t)
        try c.encode(d)
    }

    var field: SyncField { SyncField(v: v, t: t, d: d) }
}

/// 一个改动包（加密前的样子）。
struct SyncPayload: Codable {
    var v = 1
    var ops: [SyncOp]
}

// MARK: - 位置字符串

/// 顺序用字符串表示：0-9a-z 按字典序比大小。between(a, b) 取 a、b 之间的一个，不用动别的。
/// 字符串不会以 "0" 结尾，所以任何一个前面都还插得进去。（和 rocicorp/fractional-indexing 的做法一样。）
enum FracIndex {
    static let digits = Array("0123456789abcdefghijklmnopqrstuvwxyz")
    private static let lookup: [Character: Int] = Dictionary(uniqueKeysWithValues: digits.enumerated().map { ($1, $0) })

    /// 能不能当位置用：非空、只有 0-9a-z、不以 0 结尾。
    static func isValid(_ key: String) -> Bool {
        guard let last = key.last, last != "0" else { return false }
        return key.allSatisfy { lookup[$0] != nil }
    }

    /// a < b（nil 表示最前 / 最后）。
    static func between(_ a: String?, _ b: String?) -> String {
        let left = (a.flatMap { isValid($0) ? $0 : nil } ?? "").map { lookup[$0]! }
        let right = b.flatMap { isValid($0) ? $0 : nil }.map { $0.map { lookup[$0]! } }
        if let right, !(left.lexicographicallyPrecedes(right)) {
            // 给的两个不是从小到大：放到 a 后面（调用方保证不会发生，这里只是不出错）
            return String(midpoint(left, nil).map { digits[$0] })
        }
        return String(midpoint(left, right).map { digits[$0] })
    }

    private static func midpoint(_ a: [Int], _ b: [Int]?) -> [Int] {
        if let b {
            var n = 0
            while n < b.count && (n < a.count ? a[n] : 0) == b[n] { n += 1 }
            if n > 0 {
                return Array(b[0..<n]) + midpoint(Array(a.dropFirst(n)), Array(b.dropFirst(n)))
            }
        }
        let da = a.first ?? 0
        let db = b?.first ?? digits.count
        if db - da > 1 { return [(da + db + 1) / 2] }
        if let b, b.count > 1 { return [b[0]] }
        return [da] + midpoint(Array(a.dropFirst()), nil)
    }

    /// 一串位置里最长的、严格从小到大的那些（下标）。这些不用动，其余的重新取位置。
    static func longestIncreasing(_ values: [(index: Int, key: String)]) -> Set<Int> {
        var tails: [Int] = []          // tails[k]：长度 k+1 的递增子序列里，结尾最小的那个（在 values 里的下标）
        var previous = [Int](repeating: -1, count: values.count)
        for (i, value) in values.enumerated() {
            var lo = 0, hi = tails.count
            while lo < hi {
                let mid = (lo + hi) / 2
                if values[tails[mid]].key < value.key { lo = mid + 1 } else { hi = mid }
            }
            if lo > 0 { previous[i] = tails[lo - 1] }
            if lo == tails.count { tails.append(i) } else { tails[lo] = i }
        }
        var result = Set<Int>()
        var i = tails.last ?? -1
        while i >= 0 {
            result.insert(values[i].index)
            i = previous[i]
        }
        return result
    }
}

// MARK: - 清单和记录互相转换

/// 一台设备上的清单（同步只管待办、子项和类型）。
struct SyncLocal: Equatable {
    var items: [TodoItem]
    var categories: [TodoCategory]
}

/// 清单拆成记录：
///   待办 "i:<uuid>"：title done daily category urgent due dueKind createdAt doneAt
///   子项 "s:<uuid>"：title done parent（上一级的记录名） item（所属待办的记录名）
///   类型 "c:<id>"：name color
/// 每条记录还有 pos（在同一级里的位置）和 deleted。收起/展开只在本机，不同步。
enum SyncMap {
    static let rootContainer = "root"
    static let categoryContainer = "cats"
    static let syncedFields: [Character: [String]] = [
        "i": ["title", "done", "daily", "category", "urgent", "due", "dueKind", "createdAt", "doneAt"],
        "s": ["title", "done", "parent", "item"],
        "c": ["name", "color"],
    ]

    static func key(item id: UUID) -> String { "i:" + id.uuidString.lowercased() }
    static func key(sub id: UUID) -> String { "s:" + id.uuidString.lowercased() }
    static func key(category id: String) -> String { "c:" + id }

    static func uuid(_ key: String) -> UUID? { UUID(uuidString: String(key.dropFirst(2))) }

    /// 日期统一写成到秒的 UTC 时间（2026-12-06T08:30:00Z），每台设备写出来一字不差。
    static func dateText(_ date: Date) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        f.timeZone = TimeZone(identifier: "UTC")
        return f.string(from: date)
    }

    static func date(_ text: String?) -> Date? {
        guard let text else { return nil }
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        if let d = f.date(from: text) { return d }
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.date(from: text)
    }

    /// 记录的字段（不含 pos、deleted），和每一级里的先后顺序（容器名 → 记录名）。
    static func flatten(_ local: SyncLocal) -> (records: [String: [String: SyncValue]], order: [String: [String]]) {
        var records: [String: [String: SyncValue]] = [:]
        var order: [String: [String]] = [:]
        var seen = Set<String>()

        for category in local.categories {
            let k = key(category: category.id)
            guard seen.insert(k).inserted else { continue }
            records[k] = ["name": .text(category.name), "color": .text(category.color)]
            order[categoryContainer, default: []].append(k)
        }

        func addSubs(_ list: [SubItem], parent: String, item: String) {
            for node in list {
                let k = key(sub: node.id)
                guard seen.insert(k).inserted else { continue }
                records[k] = ["title": .text(node.title), "done": .bool(node.done),
                              "parent": .text(parent), "item": .text(item)]
                order[parent, default: []].append(k)
                addSubs(node.children, parent: k, item: item)
            }
        }

        for item in local.items {
            let k = key(item: item.id)
            guard seen.insert(k).inserted else { continue }
            records[k] = [
                "title": .text(item.title),
                "done": .bool(item.done),
                "daily": .bool(item.daily),
                "category": SyncValue(item.category),
                "urgent": .bool(item.urgent),
                "due": SyncValue(item.due?.string),
                "dueKind": .text(item.dueKind.rawValue),
                "createdAt": .text(dateText(item.createdAt)),
                "doneAt": SyncValue(item.doneAt.map(dateText)),
            ]
            order[rootContainer, default: []].append(k)
            addSubs(item.children, parent: k, item: k)
        }
        return (records, order)
    }

    /// 记录拼回清单。folded 给的是本机现在每一条收没收起。
    /// 拼的时候顺手整理：有子项的那一级「做完没有」跟着子项走；未完成的排在已完成前面。
    static func build(_ records: [String: [String: SyncField]], folded: [UUID: Bool] = [:], now: Date = Date()) -> SyncLocal {
        func alive(_ fields: [String: SyncField]) -> Bool { fields["deleted"]?.v.bool != true }
        func sortKey(_ k: String) -> (String, String) { (records[k]?["pos"]?.v.text ?? "", k) }
        func sorted(_ keys: [String]) -> [String] { keys.sorted { sortKey($0) < sortKey($1) } }
        func text(_ fields: [String: SyncField], _ name: String) -> String? { fields[name]?.v.text }
        func flag(_ fields: [String: SyncField], _ name: String) -> Bool { fields[name]?.v.bool ?? false }

        var categories: [TodoCategory] = []
        var itemKeys: [String] = []
        var children: [String: [String]] = [:]
        var subsOfItem: [String: [String]] = [:]
        for (k, fields) in records where alive(fields) {
            if k.hasPrefix("i:") {
                guard uuid(k) != nil, text(fields, "title") != nil else { continue }
                itemKeys.append(k)
            } else if k.hasPrefix("s:") {
                guard uuid(k) != nil, text(fields, "title") != nil else { continue }
                if let parent = text(fields, "parent") { children[parent, default: []].append(k) }
                if let item = text(fields, "item") { subsOfItem[item, default: []].append(k) }
            }
        }
        for k in sorted(records.keys.filter { $0.hasPrefix("c:") && alive(records[$0]!) }) {
            let fields = records[k]!
            guard let name = text(fields, "name"), !name.isEmpty else { continue }
            categories.append(TodoCategory(id: String(k.dropFirst(2)), name: name, color: text(fields, "color") ?? "gray"))
        }

        var items: [TodoItem] = []
        for k in sorted(itemKeys) {
            let fields = records[k]!
            var used = Set<String>()
            func subtree(_ parent: String, depth: Int) -> [SubItem] {
                guard depth < 8 else { return [] }
                return sorted(children[parent] ?? []).compactMap { sk -> SubItem? in
                    guard text(records[sk]!, "item") == k, used.insert(sk).inserted, let id = uuid(sk) else { return nil }
                    let f = records[sk]!
                    return SubItem(id: id, title: text(f, "title") ?? "", done: flag(f, "done"),
                                   children: subtree(sk, depth: depth + 1), folded: folded[id] ?? false)
                }
            }
            var list = subtree(k, depth: 0)
            // 上一级被删掉、或者两边同时挪动绕成了圈的子项：挂回这条待办的最外面，不丢。
            for sk in sorted(subsOfItem[k] ?? []) where !used.contains(sk) {
                guard let id = uuid(sk) else { continue }
                used.insert(sk)
                let f = records[sk]!
                list.append(SubItem(id: id, title: text(f, "title") ?? "", done: flag(f, "done"),
                                    children: subtree(sk, depth: 1), folded: folded[id] ?? false))
            }
            SubTree.settle(&list)
            let kind = text(fields, "dueKind").flatMap(DueKind.init(rawValue:)) ?? .plan
            var done = flag(fields, "done")
            var doneAt = date(text(fields, "doneAt"))
            if !list.isEmpty {
                let all = list.allSatisfy { $0.done }
                if all != done {
                    done = all
                    doneAt = all ? (doneAt ?? now) : nil
                }
            }
            guard let id = uuid(k) else { continue }
            items.append(TodoItem(id: id, title: text(fields, "title") ?? "", done: done, daily: flag(fields, "daily"),
                                  category: text(fields, "category"), urgent: flag(fields, "urgent"),
                                  due: text(fields, "due").flatMap(DueDate.init(string:)), dueKind: kind,
                                  createdAt: date(text(fields, "createdAt")) ?? now, doneAt: done ? doneAt : nil,
                                  children: list, folded: folded[id] ?? false))
        }
        return SyncLocal(items: items.filter { !$0.done } + items.filter { $0.done }, categories: categories)
    }

    /// 本机每一条（待办和子项）收没收起。
    static func foldedFlags(_ items: [TodoItem]) -> [UUID: Bool] {
        var result: [UUID: Bool] = [:]
        func walk(_ list: [SubItem]) {
            for node in list {
                if node.folded { result[node.id] = true }
                walk(node.children)
            }
        }
        for item in items {
            if item.folded { result[item.id] = true }
            walk(item.children)
        }
        return result
    }

    /// 两份清单在同步看来是不是一样（不管收起展开、不管秒以下的时间）。
    static func same(_ a: SyncLocal, _ b: SyncLocal) -> Bool {
        let x = flatten(a)
        let y = flatten(b)
        return x.records == y.records && x.order == y.order
    }
}

// MARK: - 一台设备上的同步状态

/// 合并好的所有记录，加上还没传上去的改动、读到服务器的第几号。存在数据文件夹的 sync-state.json 里。
struct SyncReplica: Codable {
    /// 本机在服务器上的设备编号（写进每个改动里）。
    var device: String
    /// 发过、见过的最大时间戳（毫秒）：本机新的改动总比这个大。
    var clock: Int64 = 0
    /// 读到服务器的第几号改动包。
    var cursor: Int = 0
    var records: [String: [String: SyncField]] = [:]
    /// 本机的改动，还没确认传上去。
    var pending: [SyncOp] = []
    /// 上次记改动时清单是哪一天：日期变了说明中间有过「每日整理」。
    var day: String?

    init(device: String) { self.device = device }

    func isAlive(_ k: String) -> Bool {
        guard let fields = records[k] else { return false }
        return fields["deleted"]?.v.bool != true
    }

    /// 合并一个改动：比现有的新才算数。返回有没有改变。
    @discardableResult
    mutating func apply(_ op: SyncOp) -> Bool {
        clock = max(clock, op.t)
        if let current = records[op.k]?[op.f], !op.field.isNewer(than: current) { return false }
        records[op.k, default: [:]][op.f] = op.field
        return true
    }

    @discardableResult
    mutating func apply(_ ops: [SyncOp]) -> Bool {
        var changed = false
        for op in ops where apply(op) { changed = true }
        return changed
    }

    mutating func nextStamp(_ now: Date) -> Int64 {
        clock = max(clock + 1, Int64((now.timeIntervalSince1970 * 1000).rounded()))
        return clock
    }

    /// 合并好的样子拼回清单。
    func build(folded: [UUID: Bool] = [:], now: Date = Date()) -> SyncLocal {
        SyncMap.build(records, folded: folded, now: now)
    }

    /// 比较本机清单和合并好的样子，把不一样的地方记成本机的改动（时间戳都是 stamp）。
    /// 返回记下了几个改动（输给更新的改动的不算）。
    @discardableResult
    mutating func capture(_ local: SyncLocal, stamp: Int64) -> Int {
        let (current, order) = SyncMap.flatten(local)
        var ops: [SyncOp] = []
        func set(_ k: String, _ f: String, _ v: SyncValue) { ops.append(SyncOp(k: k, f: f, v: v, t: stamp, d: device)) }

        for (k, fields) in current {
            let existing = records[k]
            if existing != nil && !isAlive(k) { set(k, "deleted", .bool(false)) }
            for (f, v) in fields where existing?[f]?.v != v { set(k, f, v) }
        }
        for k in records.keys where current[k] == nil && isAlive(k) {
            set(k, "deleted", .bool(true))
        }
        ops += positionOps(order, stamp: stamp)

        var kept: [SyncOp] = []
        for op in ops where apply(op) { kept.append(op) }
        pending += kept
        return kept.count
    }

    /// 每一级里谁挪了位置：最长的一串从小到大排着的不动，其余的取新位置。
    private func positionOps(_ order: [String: [String]], stamp: Int64) -> [SyncOp] {
        var ops: [SyncOp] = []
        for (container, keys) in order {
            var candidates: [(index: Int, key: String)] = []
            for (i, k) in keys.enumerated() {
                guard isAlive(k), let pos = records[k]?["pos"]?.v.text, FracIndex.isValid(pos) else { continue }
                // 换了上一级的子项，原来的位置没有意义
                if k.hasPrefix("s:"), records[k]?["parent"]?.v.text != container { continue }
                candidates.append((i, pos))
            }
            let kept = FracIndex.longestIncreasing(candidates)
            var positions = [String?](repeating: nil, count: keys.count)
            for (i, k) in keys.enumerated() where kept.contains(i) { positions[i] = records[k]?["pos"]?.v.text }
            var previous: String?
            for (i, k) in keys.enumerated() {
                if let pos = positions[i] {
                    previous = pos
                    continue
                }
                let next = positions[(i + 1)...].lazy.compactMap { $0 }.first
                let pos = FracIndex.between(previous, next)
                positions[i] = pos
                previous = pos
                if records[k]?["pos"]?.v.text != pos {
                    ops.append(SyncOp(k: k, f: "pos", v: .text(pos), t: stamp, d: device))
                }
            }
        }
        return ops
    }

    /// 刚连上同步时，把本机原有的清单并进来（先已经读完了服务器上的）：
    /// 服务器上已经有的记录以服务器为准；本机独有的待办加在后面。
    /// 本机的类型和服务器上的同名，就并到服务器那个；没人用的默认类型不带过去（免得别的设备删掉的又冒出来）。
    /// 这些改动的时间戳是 1（比任何真正的改动都旧）。返回并进来几条。
    @discardableResult
    mutating func importLocal(_ local: SyncLocal, defaultCategoryIDs: Set<String>) -> Int {
        var remap: [String: String] = [:]
        var categories: [TodoCategory] = []
        let used = Set(local.items.compactMap { $0.category })
        for category in local.categories {
            let k = SyncMap.key(category: category.id)
            if records[k] != nil { continue }
            if let same = records.first(where: { $0.key.hasPrefix("c:") && isAlive($0.key)
                && $0.value["name"]?.v.text?.lowercased() == category.name.lowercased() }) {
                remap[category.id] = String(same.key.dropFirst(2))
                continue
            }
            if defaultCategoryIDs.contains(category.id) && !used.contains(category.id) { continue }
            categories.append(category)
        }
        var items: [TodoItem] = []
        for var item in local.items where records[SyncMap.key(item: item.id)] == nil {
            if let c = item.category, let target = remap[c] { item.category = target }
            items.append(item)
        }
        let (fresh, order) = SyncMap.flatten(SyncLocal(items: items, categories: categories))
        var ops: [SyncOp] = []
        for (k, fields) in fresh where records[k] == nil {
            for (f, v) in fields { ops.append(SyncOp(k: k, f: f, v: v, t: 1, d: device)) }
        }
        // 位置：接在每一级已有的最后面，保持本机原来的先后。
        for (container, keys) in order {
            var last = records.filter { entry in
                guard isAlive(entry.key) else { return false }
                switch container {
                case SyncMap.rootContainer: return entry.key.hasPrefix("i:")
                case SyncMap.categoryContainer: return entry.key.hasPrefix("c:")
                default: return entry.key.hasPrefix("s:") && entry.value["parent"]?.v.text == container
                }
            }.compactMap { $0.value["pos"]?.v.text }.filter(FracIndex.isValid).max()
            for k in keys where records[k] == nil {
                let pos = FracIndex.between(last, nil)
                ops.append(SyncOp(k: k, f: "pos", v: .text(pos), t: 1, d: device))
                last = pos
            }
        }
        for op in ops where apply(op) { pending.append(op) }
        return fresh.keys.filter { $0.hasPrefix("i:") }.count
    }

    /// 整份状态写成改动（上传快照用）。
    func snapshotOps() -> [SyncOp] {
        records.sorted { $0.key < $1.key }.flatMap { k, fields in
            fields.sorted { $0.key < $1.key }.map { f, field in SyncOp(k: k, f: f, v: field.v, t: field.t, d: field.d) }
        }
    }
}

// MARK: - 加密

enum SyncCryptoError: LocalizedError {
    case badData
    case badKey

    var errorDescription: String? {
        switch self {
        case .badData: return "改动包解不开（数据坏了，或者密钥不对）"
        case .badKey: return "密钥格式不对"
        }
    }
}

/// AES-GCM（256 位）。密文 = base64(12 字节随机数 + 密文 + 16 字节校验)。
/// 加密前：1 个字节的格式（0 原文，1 压缩过的）+ 内容。附加数据绑定同步空间，换一个空间解不开。
enum SyncCrypto {
    static func newKey() -> Data { SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) } }

    static func aad(_ space: String) -> Data { Data(("floattodo-sync-v1:" + space).utf8) }

    static func seal(_ plain: Data, key: Data, space: String) throws -> String {
        guard key.count == 32 else { throw SyncCryptoError.badKey }
        var body = Data([1])
        body.append((try (plain as NSData).compressed(using: .zlib)) as Data)
        let box = try AES.GCM.seal(body, using: SymmetricKey(data: key), authenticating: aad(space))
        guard let combined = box.combined else { throw SyncCryptoError.badData }
        return combined.base64EncodedString()
    }

    static func open(_ text: String, key: Data, space: String) throws -> Data {
        guard key.count == 32 else { throw SyncCryptoError.badKey }
        guard let data = Data(base64Encoded: text), data.count > 28 else { throw SyncCryptoError.badData }
        let body: Data
        do {
            body = try AES.GCM.open(try AES.GCM.SealedBox(combined: data), using: SymmetricKey(data: key),
                                    authenticating: aad(space))
        } catch {
            throw SyncCryptoError.badData
        }
        guard let format = body.first else { throw SyncCryptoError.badData }
        let rest = Data(body.dropFirst())
        switch format {
        case 0: return rest
        case 1:
            guard let plain = try? (rest as NSData).decompressed(using: .zlib) else { throw SyncCryptoError.badData }
            return plain as Data
        default: throw SyncCryptoError.badData
        }
    }

    static func sealOps(_ ops: [SyncOp], key: Data, space: String) throws -> String {
        try seal(try JSONEncoder().encode(SyncPayload(ops: ops)), key: key, space: space)
    }

    static func openOps(_ text: String, key: Data, space: String) throws -> [SyncOp] {
        let data = try open(text, key: key, space: space)
        guard let payload = try? JSONDecoder().decode(SyncPayload.self, from: data) else { throw SyncCryptoError.badData }
        return payload.ops
    }
}

// MARK: - 配对链接

/// 配对链接：floattodo://pair?u=服务器&s=空间&c=配对码&k=密钥。
/// 新设备扫二维码（或者粘贴这串文字）就能加入：配对码一次有效、10 分钟过期，密钥只在设备之间传。
struct SyncLink: Equatable {
    var server: String
    var space: String
    var code: String
    var key: Data

    var url: String {
        var c = URLComponents()
        c.scheme = "floattodo"
        c.host = "pair"
        c.queryItems = [URLQueryItem(name: "u", value: server), URLQueryItem(name: "s", value: space),
                        URLQueryItem(name: "c", value: code), URLQueryItem(name: "k", value: SyncLink.base64url(key))]
        return c.string ?? ""
    }

    init(server: String, space: String, code: String, key: Data) {
        self.server = server
        self.space = space
        self.code = code
        self.key = key
    }

    init?(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let c = URLComponents(string: trimmed), c.scheme == "floattodo", c.host == "pair" else { return nil }
        func value(_ name: String) -> String? { c.queryItems?.first { $0.name == name }?.value }
        guard let server = value("u").flatMap(SyncServerAddress.normalize), let space = value("s"), !space.isEmpty,
              let code = value("c"), !code.isEmpty, let key = value("k").flatMap(SyncLink.data(base64url:)),
              key.count == 32 else { return nil }
        self.init(server: server, space: space, code: code, key: key)
    }

    static func base64url(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    static func data(base64url text: String) -> Data? {
        var s = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while s.count % 4 != 0 { s += "=" }
        return Data(base64Encoded: s)
    }
}

enum SyncServerAddress {
    /// 服务器地址：要 https（本机测试的 http://127.0.0.1、localhost 除外），去掉结尾的斜杠。
    static func normalize(_ raw: String) -> String? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.contains("://") { text = "https://" + text }
        while text.hasSuffix("/") { text.removeLast() }
        guard let url = URL(string: text), let scheme = url.scheme?.lowercased(), let host = url.host?.lowercased(),
              !host.isEmpty, url.query == nil, url.fragment == nil else { return nil }
        let local = host == "127.0.0.1" || host == "localhost" || host == "::1"
        guard scheme == "https" || (scheme == "http" && local) else { return nil }
        return text
    }
}
