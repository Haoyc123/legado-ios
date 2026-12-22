import Foundation
import Testing
import LegadoCore
@testable import LegadoAppModels

@MainActor
struct DiscoverTests {
    // MARK: 栏目

    @Test func columnsKeepOriginalNamesAndSkipHeadingsAndAdultOnes() {
        let columns = DiscoverColumns(kinds: [
            .init(title: "【榜单】"), .init(title: "总点击榜", url: "/a"), .init(title: "高辣浓情", url: "/b"),
            .init(title: "总推荐榜", url: "/c"), .init(title: "筛选", type: "button")
        ])
        #expect(columns.all.map(\.title) == ["总点击榜", "总推荐榜"])
        #expect(!columns.hasGenders)
        #expect(DiscoverColumns.companion(of: columns.all[0], in: columns.all)?.title == "总推荐榜")
    }

    @Test func headingsAndTitlesDecideGender() async {
        let report = await BookExploreService().kinds(for: DiscoverBuiltIn.qimao)
        let columns = DiscoverColumns(kinds: report.kinds)
        #expect(columns.hasGenders)
        #expect(columns.visible(for: .male).map(\.title) == ["大热榜", "新书榜", "完结榜", "收藏榜", "更新榜"])
        #expect(columns.visible(for: .female).first?.kind.url?.contains("/girl/hot/") == true)
        #expect(DiscoverColumns.companion(of: columns.all[0], in: columns.visible(for: .male))?.title == "完结榜")
        #expect(!DiscoverColumns(kinds: [.init(title: "男生榜", url: "/a"), .init(title: "玄幻", url: "/b")]).hasGenders)
    }

    @Test func bookTextHidesMissingFields() {
        var book = SearchBook(bookURL: "/1", origin: "o", originName: "o", type: 0, name: "书")
        #expect(DiscoverBookText(book).topic == nil)
        #expect(DiscoverBookText(book).words == nil)
        book.kind = "都市高武,都市,连载中,111.9 万 热度 \u{E64A}"
        book.wordCount = "954.46万字"
        let text = DiscoverBookText(book)
        #expect(text.topic == "都市高武" && text.category == "都市" && text.status == "连载中")
        #expect(text.heat == "111.9万热度")
        #expect(text.words == "954万字")
        #expect(DiscoverBookText.wordCount("155560") == "15万字")
    }

    // MARK: 检测队列

    @Test func resumesAfterSystemInterruptionWithoutRepeatingFinishedSources() async throws {
        let checker = FakeChecker(delay: 0.03)
        let model = DiscoverCheckModel(fileURL: nil, checker: checker, limits: .init(total: 2))
        let sources = (0..<12).map { source("s\($0)") }
        model.start(sources)
        try await wait { model.state.results.count >= 4 }
        model.suspend()
        let kept = Set(model.state.results.keys)
        #expect(!model.isRunning && model.state.run?.stoppedByUser == false)
        try await Task.sleep(nanoseconds: 80_000_000)
        #expect(Set(model.state.results.keys) == kept)
        model.resumeIfNeeded(sources)
        await model.waitUntilIdle()
        #expect(model.state.results.count == 12 && model.state.run == nil)
        #expect(kept.allSatisfy { checker.finished($0) == 1 })
    }

    @Test func resumesFromDiskAfterTheAppIsKilled() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString)/discover.json")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let sources = (0..<10).map { source("s\($0)") }
        let first = FakeChecker(delay: 0.03)
        let killed = DiscoverCheckModel(fileURL: file, checker: first, limits: .init(total: 2))
        killed.start(sources)
        try await wait { killed.state.results.count >= 3 }
        killed.flush()
        // 不走任何收尾，直接用磁盘上的状态重开。
        let second = FakeChecker(delay: 0)
        let reopened = DiscoverCheckModel(fileURL: file, checker: second)
        let kept = Set(reopened.state.results.keys)
        killed.suspend()
        #expect(kept.count >= 3)
        reopened.resumeIfNeeded(Array(sources.dropLast()))
        await reopened.waitUntilIdle()
        #expect(reopened.state.run == nil)
        #expect(kept.allSatisfy { second.finished($0) == 0 })
        #expect(reopened.state.results.count == 9)
    }

    @Test func stoppingByHandDoesNotResumeByItself() async throws {
        let checker = FakeChecker(delay: 0.03)
        let model = DiscoverCheckModel(fileURL: nil, checker: checker, limits: .init(total: 1))
        let sources = (0..<6).map { source("s\($0)") }
        model.start(sources)
        try await wait { model.state.results.count >= 2 }
        model.stop()
        let count = model.state.results.count
        model.resumeIfNeeded(sources)
        #expect(!model.isRunning && model.state.results.count == count)
        model.continueStopped(sources)
        await model.waitUntilIdle()
        #expect(model.state.results.count == 6)
    }

    @Test func limitsParallelWorkPerSiteAndLetsPlainSourcesPassScriptedOnes() async {
        let checker = FakeChecker(delay: 0.03)
        let model = DiscoverCheckModel(fileURL: nil, checker: checker, limits: .init(total: 6, scripted: 2))
        let scripted = (0..<8).map { index -> BookSource in
            var value = source("js\(index)")
            value.jsLib = "function f(){}"
            return value
        }
        let same = (0..<4).map { BookSource(bookSourceUrl: "https://m\($0).same.com#\($0)", bookSourceName: "同站") }
        model.start(scripted + same + (0..<8).map { source("p\($0)") })
        await model.waitUntilIdle()
        #expect(model.state.results.count == 20)
        #expect(checker.peak { $0.hasPrefix("https://js") } == 2)
        #expect(checker.peak { $0.contains("same.com") } == 1)
        #expect(checker.peak { _ in true } == 6)
        #expect(checker.order.prefix(6).contains { $0.hasPrefix("https://p") })
    }

    @Test func stuckSourcesTimeOutAndFailuresAreRetriedOnce() async {
        let checker = FakeChecker(delay: 0, stuck: ["https://stuck.example"], failOnce: ["https://flaky.example"])
        let model = DiscoverCheckModel(fileURL: nil, checker: checker, limits: .init(secondsPerSource: 0.1))
        model.start([source("stuck"), source("flaky"), source("good")])
        await model.waitUntilIdle()
        #expect(model.state.results["https://stuck.example"]?.reason == .timedOut)
        #expect(model.state.results["https://flaky.example"]?.passed == true)
        #expect(model.state.results["https://good.example"]?.passed == true)
    }

    @Test func checkerReadsColumnBookDirectoryAndFirstChapter() async {
        var value = source("full")
        value.exploreUrl = "空榜::/empty\n月榜::/list"
        value.ruleExplore = .init(bookList: "$.books", name: "$.name", intro: "$.intro", bookUrl: "$.url")
        value.ruleBookInfo = .init()
        var toc = TocRule()
        toc.chapterList = "$.toc"
        toc.chapterName = "$.name"
        toc.chapterUrl = "$.url"
        value.ruleToc = toc
        value.ruleContent = ContentRule()
        value.ruleContent?.content = "$.text"
        let transport = PageTransport()
        let checker = DiscoverSourceChecker(explorer: .init(transport: transport), books: .init(transport: transport))
        let passed = await checker.check(value, attempt: 0) {}
        #expect(passed?.summary == "2 个栏目 · 有简介，没有封面")
        value.ruleContent?.content = "$.missing"
        #expect(await checker.check(value, attempt: 0) {}?.reason == .unreadable)
        value.exploreUrl = "空榜::/empty"
        #expect(await checker.check(value, attempt: 0) {}?.reason == .emptyColumn)
        value.exploreUrl = "坏榜::/broken"
        #expect(await checker.check(value, attempt: 0) {}?.reason == .unreachable)
        value.exploreUrl = "【分组】"
        #expect(await checker.check(value, attempt: 0) {}?.reason == .noColumns)
    }

    /// 真实网站，设 LEGADO_LIVE_DISCOVER=1 才跑。
    @Test(.enabled(if: ProcessInfo.processInfo.environment["LEGADO_LIVE_DISCOVER"] == "1"))
    func builtInBoardsReturnBooks() async {
        for source in DiscoverBuiltIn.sources {
            let columns = DiscoverColumns(kinds: await BookExploreService().kinds(for: source).kinds)
            let outcome = await BookExploreService().explore(source: source, kind: columns.all[0].kind)
            print("LIVE", source.bookSourceName, columns.all.count, outcome.books.count, outcome.books.first?.kind ?? "-",
                  outcome.books.first.map { "\($0.name)|\($0.author)|\(DiscoverBookText($0))" }?.prefix(420) ?? "-")
            #expect(outcome.books.count >= 10)
        }
    }

    private func source(_ name: String) -> BookSource { .init(bookSourceUrl: "https://\(name).example", bookSourceName: name) }

    private func wait(_ condition: () -> Bool) async throws {
        for _ in 0..<300 {
            if condition() { return }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        Issue.record("等待超时")
    }
}

private final class FakeChecker: DiscoverChecking, @unchecked Sendable {
    private let lock = NSLock()
    private let delay: Double, stuck: Set<String>, failOnce: Set<String>
    private var active: [String] = [], samples: [[String]] = [], done: [String: Int] = [:]
    private(set) var order: [String] = []

    init(delay: Double, stuck: Set<String> = [], failOnce: Set<String> = []) {
        self.delay = delay; self.stuck = stuck; self.failOnce = failOnce
    }

    func finished(_ id: String) -> Int { lock.withLock { done[id] ?? 0 } }
    func peak(_ match: (String) -> Bool) -> Int { lock.withLock { samples.map { $0.filter(match).count }.max() ?? 0 } }

    func check(_ source: BookSource, attempt: Int, step: @escaping @Sendable () -> Void) async -> DiscoverCheckResult? {
        lock.withLock { active.append(source.id); order.append(source.id); samples.append(active) }
        defer { lock.withLock { active.removeAll { $0 == source.id } } }
        if stuck.contains(source.id) { await withCheckedContinuation { waiter in DispatchQueue.global().asyncAfter(deadline: .now() + 1) { waiter.resume() } } }
        if delay > 0 { guard (try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))) != nil else { return nil } }
        lock.withLock { done[source.id, default: 0] += 1 }
        var result = DiscoverCheckResult()
        if failOnce.contains(source.id), attempt == 0 { result.reason = .unreachable }
        return result
    }
}

private struct PageTransport: HTTPTransport {
    func data(for request: URLRequest) async throws -> HTTPResponse {
        let url = request.url!
        let body = switch url.path {
        case "/list": #"{"books":[{"name":"书","intro":"简介","url":"/book"}]}"#
        case "/book": #"{"toc":[{"name":"第一章","url":"/one"}]}"#
        case "/one": #"{"text":"\#(String(repeating: "正文", count: 40))"}"#
        case "/broken": "error"
        default: #"{"books":[]}"#
        }
        return .init(data: Data(body.utf8), statusCode: url.path == "/broken" ? 500 : 200, headers: [:], finalURL: url)
    }
}
