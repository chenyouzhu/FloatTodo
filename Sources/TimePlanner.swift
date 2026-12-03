import Foundation
import AppKit
import Combine

/// TimePlanner（指尖时光）里今天的一条日程。只读。
struct PlannerItem: Identifiable, Equatable {
    let id: String
    let title: String
    /// 「16:00」「全天」「至 16:30」
    let timeLabel: String
    let completed: Bool
    /// TimePlanner 里这条日程的颜色，"#AARRGGBB"。
    let colorHex: String?
    /// TimePlanner 自己的列表排序依据。
    let sortKey: [Double]
}

/// 连接 TimePlanner：读取它为桌面小组件导出的数据文件，文件一变就自动刷新。
/// 只读，不往 TimePlanner 的任何文件里写东西。
final class TimePlannerSource: ObservableObject {
    enum Status: Equatable {
        case notFound            // 没装 TimePlanner，或它还没导出过数据
        case loading
        case waiting             // 读取被系统的权限询问卡住了，等用户点「允许」
        case ok
        case unreadable(String)  // 文件在，但读不了（多半是系统权限）
    }

    static let bundleID = "list.calendar"

    static var defaultFileURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Group Containers/group.list.calendar/fingertip-widgets-v1.json")
    }

    static var isInstalled: Bool {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) != nil
            || FileManager.default.fileExists(atPath: defaultFileURL.deletingLastPathComponent().path)
    }

    @Published private(set) var items: [PlannerItem] = []
    @Published private(set) var status: Status = .loading
    /// 数据文件是 TimePlanner 什么时候生成的。
    @Published private(set) var generatedAt: Date?
    @Published var enabled: Bool {
        didSet {
            guard enabled != oldValue else { return }
            onEnabledChange?(enabled)
            if enabled { start() } else { stop() }
        }
    }
    var onEnabledChange: ((Bool) -> Void)?

    let fileURL: URL
    private let clock: () -> Date
    private let queue = DispatchQueue(label: "local.floattodo.timeplanner", qos: .utility)
    private var watcher: DispatchSourceFileSystemObject?
    private var watcherPending = false
    private var timer: Timer?
    private var pendingReload: DispatchWorkItem?
    /// 系统拒绝过一次就不再自动重试，免得反复弹出系统询问。重新勾选这一栏或重启应用会再试。
    private var accessDenied = false
    private var loading = false

    init(fileURL: URL = TimePlannerSource.defaultFileURL, enabled: Bool = true, clock: @escaping () -> Date = { Date() }) {
        self.fileURL = fileURL
        self.enabled = enabled
        self.clock = clock
        if enabled { start() }
    }

    deinit {
        watcher?.cancel()
        timer?.invalidate()
    }

    var doneCount: Int { items.lazy.filter { $0.completed }.count }
    /// 要不要在界面上占位置。
    var isVisible: Bool { enabled && status != .notFound && status != .loading }
    /// 数据超过 3 小时没更新（TimePlanner 没开着），提示一下。
    var isStale: Bool {
        guard let generatedAt else { return false }
        return clock().timeIntervalSince(generatedAt) > 3 * 3600
    }

    /// 把 TimePlanner 叫到前台。
    func openApp() {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: Self.bundleID) else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
    }

    // MARK: 刷新

    func start() {
        accessDenied = false
        if case .unreadable = status { status = .loading }
        reload()
        startWatching()
        if timer == nil {
            // 兜底：每分钟看一次（也顺带处理跨天）。
            let t = Timer(timeInterval: 60, repeats: true) { [weak self] _ in self?.reload() }
            t.tolerance = 10
            RunLoop.main.add(t, forMode: .common)
            timer = t
        }
    }

    func stop() {
        watcher?.cancel()
        watcher = nil
        timer?.invalidate()
        timer = nil
        pendingReload?.cancel()
    }

    // 注意：读 TimePlanner 的文件夹时，macOS 可能弹出「想访问其他 App 的数据」的询问，
    // 并且在用户回答之前一直卡住这次读取。所以碰这个文件夹的操作全部放在后台线程，不能卡界面。
    func reload() {
        guard enabled, !accessDenied, !loading else { return }
        loading = true
        if status == .loading {
            // 两秒还没读出来，多半是系统正在询问权限：先在界面上说明一下。
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                guard let self, self.loading, self.status == .loading else { return }
                self.status = .waiting
            }
        }
        let url = fileURL
        let now = clock()
        queue.async { [weak self] in
            let result = Self.read(url: url, now: now)
            DispatchQueue.main.async {
                guard let self else { return }
                self.loading = false
                guard self.enabled else { return }
                if self.status != result.status {
                    self.status = result.status
                    NSLog("FloatTodo: TimePlanner 状态 %@，今天 %ld 条", String(describing: result.status), result.items.count)
                }
                if self.items != result.items { self.items = result.items }
                if self.generatedAt != result.generatedAt { self.generatedAt = result.generatedAt }
                if result.denied {
                    self.accessDenied = true
                    self.stop()
                } else if self.watcher == nil, result.status == .ok {
                    // 之前没能盯住文件夹（比如刚拿到权限），现在补上。
                    self.startWatching()
                }
            }
        }
    }

    /// 盯住数据文件所在的文件夹：TimePlanner 一改写文件就刷新。
    private func startWatching() {
        guard watcher == nil, !watcherPending else { return }
        watcherPending = true
        let directory = fileURL.deletingLastPathComponent().path
        queue.async { [weak self] in
            let fd = open(directory, O_EVTONLY)
            DispatchQueue.main.async {
                guard let self else {
                    if fd >= 0 { close(fd) }
                    return
                }
                self.watcherPending = false
                guard fd >= 0, self.enabled, self.watcher == nil else {
                    if fd >= 0 { close(fd) }
                    return
                }
                let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd,
                                                                       eventMask: [.write, .rename, .delete],
                                                                       queue: .main)
                source.setEventHandler { [weak self] in self?.scheduleReload() }
                source.setCancelHandler { close(fd) }
                source.resume()
                self.watcher = source
            }
        }
    }

    private func scheduleReload() {
        pendingReload?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.reload() }
        pendingReload = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
    }

    // MARK: 读文件

    struct ReadResult {
        var status: Status
        var items: [PlannerItem] = []
        var generatedAt: Date?
        /// 系统明确拒绝了访问。
        var denied = false
    }

    static func read(url: URL, now: Date) -> ReadResult {
        // TimePlanner 写文件写到一半时主文件可能读不出来，这时用它自己留的备份。
        let candidates = [url, url.appendingPathExtension("last-good")]
        var lastError = "没有找到数据文件"
        var sawFile = false
        var denied = false
        for candidate in candidates {
            do {
                let data = try Data(contentsOf: candidate)
                sawFile = true
                let parsed = try parse(data, now: now)
                return ReadResult(status: .ok, items: parsed.items, generatedAt: parsed.generatedAt)
            } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
                continue
            } catch {
                sawFile = true
                lastError = describe(error)
                if let cocoa = error as? CocoaError, cocoa.code == .fileReadNoPermission { denied = true }
            }
        }
        return ReadResult(status: sawFile ? .unreadable(lastError) : .notFound, denied: denied)
    }

    private static func describe(_ error: Error) -> String {
        if let cocoa = error as? CocoaError, cocoa.code == .fileReadNoPermission {
            return "系统没有允许「浮窗待办」读取 TimePlanner 的数据。退出后重新打开浮窗待办，在系统询问时点「允许」"
        }
        if error is DecodingError { return "TimePlanner 的数据格式变了，读不懂" }
        return error.localizedDescription
    }

    // MARK: 解析

    private struct Export: Decodable {
        let generatedAt: String?
        let events: [Lossy<Event>]
    }

    /// 某一条格式不对就跳过它，不影响其他条目。
    private struct Lossy<T: Decodable>: Decodable {
        let value: T?
        init(from decoder: Decoder) throws {
            value = try? T(from: decoder)
        }
    }

    private struct Event: Decodable {
        struct Span: Decodable {
            let begin: String
            let end: String
        }
        struct SortKeys: Decodable {
            struct Key: Decodable { let values: [Double]? }
            let list: Key?
        }
        let id: String
        let title: String
        let date: String
        let allDay: Bool?
        let completed: Bool?
        let fullTime: Span?
        let sortKeys: SortKeys?
        let displayBackgroundColor: String?
    }

    /// 从导出文件里挑出「今天」的日程（包括跨到今天的多日日程），按 TimePlanner 的顺序排好。
    static func parse(_ data: Data, now: Date, calendar: Calendar = .current) throws -> (items: [PlannerItem], generatedAt: Date?) {
        let export = try JSONDecoder().decode(Export.self, from: data)
        let today = calendar.startOfDay(for: now)
        var items: [PlannerItem] = []

        for event in export.events.compactMap({ $0.value }) {
            guard let begin = wallClock(event.fullTime?.begin ?? event.date, calendar)
                    ?? wallClock(event.date, calendar) else { continue }
            let end = event.fullTime.flatMap { wallClock($0.end, calendar) } ?? begin
            let allDay = event.allDay ?? false
            let firstDay = calendar.startOfDay(for: begin)
            let lastDay: Date
            if allDay {
                // 全天日程按「占几天」算，避免时区换算出来的 10:00~次日 09:59 被算成两天。
                let days = max(1, Int((end.timeIntervalSince(begin) / 86400).rounded()))
                lastDay = calendar.date(byAdding: .day, value: days - 1, to: firstDay) ?? firstDay
            } else {
                lastDay = calendar.startOfDay(for: max(begin, end.addingTimeInterval(-1)))
            }
            guard firstDay <= today, today <= lastDay else { continue }

            let label: String
            if allDay {
                label = "全天"
            } else if firstDay == today {
                label = clockText(begin, calendar)
            } else if lastDay == today {
                label = "至 " + clockText(end, calendar)
            } else {
                label = "全天"
            }
            items.append(PlannerItem(id: event.id, title: event.title, timeLabel: label,
                                     completed: event.completed ?? false,
                                     colorHex: event.displayBackgroundColor,
                                     sortKey: event.sortKeys?.list?.values ?? []))
        }

        items.sort { a, b in
            if a.completed != b.completed { return !a.completed }
            if a.sortKey != b.sortKey { return a.sortKey.lexicographicallyPrecedes(b.sortKey) }
            return a.title < b.title
        }
        return (items, export.generatedAt.flatMap { wallClock($0, calendar) })
    }

    /// TimePlanner 里的时间都是「墙上时钟」（有的带 Z、有的不带，但都不是真正的 UTC），按本地时间理解。
    static func wallClock(_ text: String, _ calendar: Calendar) -> Date? {
        let parts = text.prefix(19).split(whereSeparator: { "-T:".contains($0) }).compactMap { Int($0) }
        guard parts.count >= 3 else { return nil }
        var components = DateComponents()
        components.year = parts[0]
        components.month = parts[1]
        components.day = parts[2]
        components.hour = parts.count > 3 ? parts[3] : 0
        components.minute = parts.count > 4 ? parts[4] : 0
        components.second = parts.count > 5 ? parts[5] : 0
        return calendar.date(from: components)
    }

    private static func clockText(_ date: Date, _ calendar: Calendar) -> String {
        let c = calendar.dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", c.hour ?? 0, c.minute ?? 0)
    }
}
