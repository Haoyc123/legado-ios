import Foundation
#if SWIFT_PACKAGE
import LegadoCore
#endif

/// 一个书源的检测结果。
struct DiscoverCheckResult: Codable, Equatable, Sendable {
    enum Reason: String, Codable, Sendable {
        case noColumns = "没有发现栏目"
        case unreachable = "打不开"
        case emptyColumn = "栏目里没有书"
        case unreadable = "书读不了"
        case timedOut = "超时没查完"
    }
    var columnCount = 0
    var hasCover = false
    var hasIntro = false
    var reason: Reason?
    var checkedAt = Date()
    var passed: Bool { reason == nil }

    var summary: String {
        if let reason { return reason.rawValue }
        let fields = switch (hasCover, hasIntro) {
        case (true, true): "有封面、简介"
        case (true, false): "有封面，没有简介"
        case (false, true): "有简介，没有封面"
        case (false, false): "没有封面、简介"
        }
        return "\(columnCount) 个栏目 · \(fields)"
    }
}

protocol DiscoverChecking: Sendable {
    /// attempt 从 0 开始；重试时换一本书。取消时返回 nil，不算结果。
    func check(_ source: BookSource, attempt: Int, step: @escaping @Sendable () -> Void) async -> DiscoverCheckResult?
}

/// 三步：有没有栏目；打开一个栏目取不取得到书（失败换一个）；抽 1 本打开目录和第一章。
struct DiscoverSourceChecker: DiscoverChecking {
    var explorer = BookExploreService()
    var books = NetworkBookService()
    var requestTimeout: Int64 = 12_000

    func check(_ original: BookSource, attempt: Int, step: @escaping @Sendable () -> Void) async -> DiscoverCheckResult? {
        var source = original
        source.respondTime = requestTimeout
        var result = DiscoverCheckResult()
        guard source.exploreUrl?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false else {
            result.reason = .noColumns
            return result
        }
        let report = await explorer.kinds(for: source)
        guard !Task.isCancelled else { return nil }
        let parsed = DiscoverColumns(kinds: report.kinds), columns = parsed.all
        // 分男女频的只数一边，和首页看到的个数一致。
        result.columnCount = max(parsed.visible(for: .male).count, parsed.visible(for: .female).count)
        guard !columns.isEmpty else { result.reason = .noColumns; return result }
        step()

        var found: [SearchBook] = []
        var failed = false
        for column in columns.prefix(2) {
            let outcome = await explorer.explore(source: source, kind: column.kind, infoMap: report.infoMap)
            guard !Task.isCancelled else { return nil }
            found = outcome.books
            if !found.isEmpty { break }
            failed = failed || outcome.diagnostics.contains { $0.severity == .error }
        }
        guard !found.isEmpty else { result.reason = failed ? .unreachable : .emptyColumn; return result }
        result.hasCover = found.contains { $0.coverURL?.isEmpty == false }
        result.hasIntro = found.contains { DiscoverBookText($0).intro != nil }
        step()

        // 自带榜单本来就没有正文，点书时再去用户的书源里找。
        guard !DiscoverBuiltIn.contains(source.id) else { return result }
        let sample = found[min(attempt, found.count - 1)]
        let detail = await books.loadDetail(searchBook: sample, source: source)
        guard !Task.isCancelled else { return nil }
        let toc = await books.loadChapters(book: detail.book, source: source, maxPages: 1)
        guard !Task.isCancelled else { return nil }
        guard let index = toc.chapters.firstIndex(where: { !$0.isVolume }) else { result.reason = .unreadable; return result }
        let next = toc.chapters.indices.contains(index + 1) ? toc.chapters[index + 1].url : nil
        let content = await books.loadContent(book: detail.book, chapter: toc.chapters[index], source: source,
                                              nextChapterURL: next, maxPages: 1)
        guard !Task.isCancelled else { return nil }
        let text = content.content.trimmingCharacters(in: .whitespacesAndNewlines)
        // 正文太短多半是「请登录」一类提示。听书和漫画的正文是地址，不看长度。
        if text.isEmpty || (source.bookSourceType == 0 && text.count < 50 && !text.contains("<img")) { result.reason = .unreadable }
        return result
    }
}

/// 书源查起来占什么资源，用来分道排队。
struct DiscoverCheckLane: Sendable {
    let isScripted: Bool
    let usesWebView: Bool
    /// 同一网站一次只查一个。
    let site: String

    init(_ source: BookSource) {
        let text = (try? JSONEncoder().encode(source)).map { String(decoding: $0, as: UTF8.self).lowercased() } ?? ""
        usesWebView = text.contains("webview") || text.contains("webjs")
        isScripted = usesWebView || source.jsLib?.isEmpty == false || text.contains("@js:") || text.contains("<js>")
            || text.range(of: #"\{\{(?!\s*(page|key)\s*\}\})"#, options: .regularExpression) != nil
        let address = source.bookSourceUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        let host = address.range(of: #"(?<=://)[^/:#?\s]+"#, options: .regularExpression).map { address[$0].lowercased() } ?? address
        let labels = host.split(separator: ".")
        let double: Set<Substring> = ["com", "net", "org", "gov", "edu", "co"]
        let keep = labels.count > 2 && labels.last?.count == 2 && double.contains(labels[labels.count - 2]) ? 3 : 2
        let isAddress = host.range(of: #"^[\d.]+$"#, options: .regularExpression) != nil
        site = isAddress ? host : labels.suffix(keep).joined(separator: ".")
    }
}

/// 一次检测的进度。查完一个存一个，App 被关掉后从 remaining 接着查。
struct DiscoverCheckRun: Codable, Equatable, Sendable {
    var remaining: [String]
    var retrying: [String] = []
    var total: Int
    /// 只有用户点「停止」才为 true；其他中断都会自动续上。
    var stoppedByUser = false
    var completed: Int { max(total - remaining.count - retrying.count, 0) }
}

struct DiscoverCheckState: Codable, Equatable, Sendable {
    var results: [String: DiscoverCheckResult] = [:]
    var run: DiscoverCheckRun?
}

/// 整个 App 共用一个，不挂在页面上，离开页面不会停。
@MainActor
final class DiscoverCheckModel: ObservableObject {
    struct Limits: Sendable {
        /// iPhone 13 Pro Max 实测 246 个书源：12 个（脚本 6 个）45 秒，8 个（脚本 4 个）103 秒，结果逐个相同，内存余 2.7 GB 以上。
        var total = 12
        /// 旧「测试书源」限 1 个是为了省内存（500 多个书源时闪退过），不是脚本不能并行：每个线程有自己的脚本引擎。
        var scripted = 6
        var webView = 2
        var retryTotal = 3
        var secondsPerSource: Double = 45
        var minimumFreeMemory = 250 * 1_024 * 1_024

        /// 启动参数 `-discover.scripted 6`、`-discover.parallel 12` 可临时换并行数，用来在真机上比快慢。
        static func saved(_ defaults: UserDefaults = .standard) -> Limits {
            var limits = Limits()
            let scripted = defaults.integer(forKey: "discover.scripted"), total = defaults.integer(forKey: "discover.parallel")
            if scripted > 0 { limits.scripted = scripted }
            if total > 0 { limits.total = total }
            return limits
        }
    }

    @Published private(set) var state: DiscoverCheckState
    @Published private(set) var activeIDs = Set<String>()
    var isRunning: Bool { worker != nil }
    /// 三步各记一格，供系统后台进度条用；久不动会被系统中止。
    @Published private(set) var stepCount = 0
    var onChange: (() -> Void)?
    /// 切到后台后网页打不开，要用网页的书源先不查，留到回来再查，免得误判。
    var allowsWebView: () -> Bool = { true }

    private let checker: any DiscoverChecking
    private let limits: Limits
    private let fileURL: URL?
    private let freeMemory: @Sendable () -> Int?
    private let writer = DispatchQueue(label: "Legado.DiscoverCheck")
    private var worker: Task<Void, Never>?
    private var generation = 0

    init(fileURL: URL?, checker: any DiscoverChecking = DiscoverSourceChecker(), limits: Limits = .init(),
         freeMemory: @escaping @Sendable () -> Int? = DiscoverCheckModel.availableMemory) {
        self.fileURL = fileURL
        self.checker = checker
        self.limits = limits
        self.freeMemory = freeMemory
        state = fileURL.flatMap { try? Data(contentsOf: $0) }
            .flatMap { try? JSONDecoder().decode(DiscoverCheckState.self, from: $0) } ?? .init()
    }

    nonisolated static func availableMemory() -> Int? {
        #if os(iOS)
        let bytes = os_proc_available_memory()
        return bytes > 0 ? bytes : nil
        #else
        return nil
        #endif
    }

    /// 用户点「一键检测」「重新检测」。
    func start(_ sources: [BookSource]) {
        suspend()
        var seen = Set<String>()
        let ids = sources.map(\.id).filter { seen.insert($0).inserted }
        guard !ids.isEmpty else { return }
        state.run = .init(remaining: ids, total: ids.count)
        save()
        launch(sources)
    }

    /// 用户点「停止」：保留已查结果，之后不自动续。
    func stop() {
        state.run?.stoppedByUser = true
        suspend()
        save()
    }

    /// 用户点「继续检测」。
    func continueStopped(_ sources: [BookSource]) {
        guard state.run != nil else { return }
        state.run?.stoppedByUser = false
        save()
        resumeIfNeeded(sources)
    }

    /// 系统中断：正在查的退回队列，不算失败。
    func suspend() {
        generation &+= 1
        worker?.cancel()
        worker = nil
        activeIDs = []
        onChange?()
    }

    /// 打开 App 或回到前台时调用；用户自己停的不续。
    func resumeIfNeeded(_ sources: [BookSource]) {
        guard worker == nil, let run = state.run, !run.stoppedByUser else { return }
        launch(sources)
    }

    func waitUntilIdle() async { await worker?.value }
    func flush() { writer.sync {} }

    private func launch(_ sources: [BookSource]) {
        guard var run = state.run else { return }
        let table = Dictionary(sources.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        // 中途删掉的书源直接移出。
        let missing = run.remaining.count + run.retrying.count
        run.remaining.removeAll { table[$0] == nil }
        run.retrying.removeAll { table[$0] == nil }
        run.total -= missing - run.remaining.count - run.retrying.count
        state.run = run
        generation &+= 1
        let current = generation
        stepCount = run.completed * 4
        worker = Task { [weak self] in
            await self?.drain(table, retry: false, generation: current)
            await self?.drain(table, retry: true, generation: current)
            guard let self, current == self.generation else { return }
            let left = self.state.run.map { $0.remaining.count + $0.retrying.count } ?? 0
            if left > 0 { self.suspend() } else { self.finish(current) }
        }
        onChange?()
    }

    private func finish(_ current: Int) {
        guard current == generation else { return }
        worker = nil
        activeIDs = []
        state.run = nil
        save()
        onChange?()
    }

    private func drain(_ table: [String: BookSource], retry: Bool, generation current: Int) async {
        guard current == generation, let run = state.run, !retry || run.remaining.isEmpty else { return }
        var pending = retry ? run.retrying : run.remaining
        let lanes = Dictionary(uniqueKeysWithValues: pending.compactMap { id in table[id].map { (id, DiscoverCheckLane($0)) } })
        var running: [String: DiscoverCheckLane] = [:]
        let total = retry ? limits.retryTotal : limits.total
        await withTaskGroup(of: (String, DiscoverCheckResult?).self) { group in
            @MainActor func fill() {
                while running.count < total, !Task.isCancelled {
                    let lowMemory = freeMemory().map { $0 < limits.minimumFreeMemory } ?? false
                    let scripted = running.values.filter(\.isScripted).count
                    let web = running.values.filter(\.usesWebView).count
                    let webViewsAllowed = allowsWebView()
                    let sites = Set(running.values.map(\.site))
                    // 脚本书源排不上时，跳过它先查后面的，不挡路。
                    guard let index = pending.firstIndex(where: { id in
                        guard let lane = lanes[id] else { return true }
                        return !sites.contains(lane.site)
                            && (!lane.isScripted || scripted < (lowMemory ? 1 : limits.scripted))
                            && (!lane.usesWebView || (webViewsAllowed && web < limits.webView))
                    }) else { return }
                    let id = pending.remove(at: index)
                    guard let source = table[id], let lane = lanes[id] else { continue }
                    running[id] = lane
                    activeIDs.insert(id)
                    let checker = checker, seconds = limits.secondsPerSource
                    let step: @Sendable () -> Void = { [weak self] in
                        Task { @MainActor in
                            guard let self, self.generation == current else { return }
                            self.stepCount += 1
                            self.onChange?()
                        }
                    }
                    group.addTask {
                        (id, await Self.check(source, with: checker, attempt: retry ? 1 : 0, seconds: seconds, step: step))
                    }
                }
            }
            fill()
            while let (id, result) = await group.next() {
                guard current == generation, !Task.isCancelled else { group.cancelAll(); return }
                running[id] = nil
                activeIDs.remove(id)
                if let result { record(result, for: id, retry: retry) }
                fill()
            }
        }
    }

    private func record(_ result: DiscoverCheckResult, for id: String, retry: Bool) {
        if retry {
            state.run?.retrying.removeAll { $0 == id }
            state.results[id] = result
        } else {
            state.run?.remaining.removeAll { $0 == id }
            // 并发高时会误判，失败的留到最后低并发再查一次。
            if result.passed || result.reason == .noColumns { state.results[id] = result }
            else { state.run?.retrying.append(id) }
        }
        stepCount = max(stepCount, (state.run?.completed ?? 0) * 4)
        save()
        onChange?()
    }

    /// 超时就放弃等待；卡住的脚本不会拖住队伍。
    private nonisolated static func check(
        _ source: BookSource, with checker: any DiscoverChecking, attempt: Int, seconds: Double,
        step: @escaping @Sendable () -> Void
    ) async -> DiscoverCheckResult? {
        let gate = DiscoverCheckGate()
        let work = Task { gate.finish(await checker.check(source, attempt: attempt, step: step)) }
        let timer = Task {
            guard (try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))) != nil else { return }
            var result = DiscoverCheckResult()
            result.reason = .timedOut
            gate.finish(result)
        }
        defer { work.cancel(); timer.cancel() }
        return await withTaskCancellationHandler { await gate.value() } onCancel: {
            work.cancel()
            gate.finish(nil)
        }
    }

    private func save() {
        guard let fileURL else { return }
        let state = state
        writer.async {
            try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? JSONEncoder().encode(state).write(to: fileURL, options: .atomic)
        }
    }
}

private final class DiscoverCheckGate: @unchecked Sendable {
    private let lock = NSLock()
    private var result: DiscoverCheckResult??
    private var waiter: CheckedContinuation<DiscoverCheckResult?, Never>?

    func finish(_ value: DiscoverCheckResult?) {
        let waiter: CheckedContinuation<DiscoverCheckResult?, Never>? = lock.withLock {
            guard result == nil else { return nil }
            result = .some(value)
            defer { self.waiter = nil }
            return self.waiter
        }
        waiter?.resume(returning: value)
    }

    func value() async -> DiscoverCheckResult? {
        await withCheckedContinuation { continuation in
            let ready: DiscoverCheckResult?? = lock.withLock {
                if result == nil { waiter = continuation }
                return result
            }
            if let ready { continuation.resume(returning: ready) }
        }
    }
}
