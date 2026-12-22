import CryptoKit
import Foundation
#if SWIFT_PACKAGE
import LegadoCore
#endif

protocol DiscoverLoading: Sendable {
    func columns(of source: BookSource) async -> (columns: DiscoverColumns, infoMap: [String: String], error: String?)
    func books(of source: BookSource, column: DiscoverColumn, page: Int, infoMap: [String: String]) async -> (books: [SearchBook], error: String?)
}

struct DiscoverLoader: DiscoverLoading {
    var service = BookExploreService()

    func columns(of source: BookSource) async -> (columns: DiscoverColumns, infoMap: [String: String], error: String?) {
        let report = await service.kinds(for: source)
        var names: [ExploreKind: String] = [:]
        for kind in report.kinds where kind.viewName != nil {
            if Task.isCancelled { break }
            names[kind] = await service.evaluateViewName(for: kind, source: source, infoMap: report.infoMap)
        }
        return (DiscoverColumns(kinds: report.kinds, names: names), report.infoMap,
                report.diagnostics.first { $0.severity == .error }?.message)
    }

    func books(of source: BookSource, column: DiscoverColumn, page: Int, infoMap: [String: String]) async -> (books: [SearchBook], error: String?) {
        let outcome = await service.explore(source: source, kind: column.kind, page: page, infoMap: infoMap)
        let books = outcome.books.map { book in
            var book = book
            book.author = DiscoverBookText.author(book.author)
            return book
        }
        return (books, outcome.diagnostics.first { $0.severity == .error }?.message)
    }
}

/// 发现页显示哪些书源、按什么顺序、男女频，以及每个栏目的第一页。
@MainActor
final class DiscoverModel: ObservableObject {
    struct Page: Codable, Sendable {
        var books: [SearchBook]
        var loadedAt: Date
    }

    struct Shelf: Codable, Sendable {
        var columns: DiscoverColumns
        var infoMap: [String: String]
        var loadedAt: Date
        var pages: [String: Page] = [:]
    }

    /// 打开了开关的书源，顺序就是首页标签的顺序。
    @Published private(set) var shownIDs: [String] { didSet { defaults.set(shownIDs, forKey: "discover.shown") } }
    @Published var gender: DiscoverGender { didSet { defaults.set(gender.rawValue, forKey: "discover.gender") } }
    @Published var selectedID: String? { didSet { defaults.set(selectedID, forKey: "discover.source") } }
    /// 每个书源上次点的栏目名；切换男女频后按同名栏目接着显示。
    @Published var selectedTitles: [String: String] = [:]
    @Published private(set) var shelves: [String: Shelf] = [:]
    /// 键是书源，或「书源 + 栏目」。
    @Published private(set) var errors: [String: String] = [:]

    let loader: any DiscoverLoading
    private let defaults: UserDefaults
    private let directory: URL?
    private let now: () -> Date
    private var tasks: [String: Task<Void, Never>] = [:]
    private let writer = DispatchQueue(label: "Legado.DiscoverCache", qos: .utility)

    init(loader: any DiscoverLoading = DiscoverLoader(), defaults: UserDefaults = .standard, directory: URL?,
         initialShown: [String] = DiscoverModel.defaultShown, now: @escaping () -> Date = Date.init) {
        self.loader = loader
        self.defaults = defaults
        self.directory = directory
        self.now = now
        shownIDs = defaults.stringArray(forKey: "discover.shown") ?? initialShown
        gender = defaults.string(forKey: "discover.gender").flatMap(DiscoverGender.init) ?? .male
        selectedID = defaults.string(forKey: "discover.source")
    }

    // MARK: 显示哪些书源

    /// 第一次打开时显示的：自带三个，加错层小说网、九霄中文网、三九九小说（书源库里有才显示）。
    nonisolated static let defaultShown = DiscoverBuiltIn.sources.map(\.id)
        + ["https://m.cuoceng.org/", "https://jiuxiaozw.com", "http://www.399xs.com/"]

    /// 自带的三个加上已启用的书源。
    static func candidates(_ library: [BookSource]) -> [BookSource] {
        DiscoverBuiltIn.sources + library.filter { $0.enabled && !DiscoverBuiltIn.contains($0.id) }
            .sorted {
                if $0.customOrder != $1.customOrder { return $0.customOrder < $1.customOrder }
                return $0.bookSourceName.localizedStandardCompare($1.bookSourceName) == .orderedAscending
            }
    }

    func shown(in candidates: [BookSource]) -> [BookSource] {
        let table = Dictionary(candidates.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return shownIDs.compactMap { table[$0] }.filter(\.enabledExplore)
    }

    /// 打开的排到「已显示」最后。
    func setShown(_ shown: Bool, id: String) {
        shownIDs.removeAll { $0 == id }
        if shown { shownIDs.append(id) }
    }

    /// 只重排看得见的几个；暂时停用的书源留在原来的位置。
    func reorder(_ ids: [String]) {
        let moving = Set(ids)
        var next = ids.makeIterator()
        shownIDs = shownIDs.map { moving.contains($0) ? next.next() ?? $0 : $0 }
    }

    // MARK: 栏目和书

    func columns(of source: BookSource) -> [DiscoverColumn]? { shelves[source.id]?.columns.visible(for: gender) }
    func hasGenders(_ source: BookSource) -> Bool { shelves[source.id]?.columns.hasGenders == true }

    func selectedColumn(of source: BookSource) -> DiscoverColumn? {
        guard let columns = columns(of: source) else { return nil }
        return columns.first { $0.title == selectedTitles[source.id] } ?? columns.first
    }

    func page(_ column: DiscoverColumn, of source: BookSource) -> Page? { shelves[source.id]?.pages[column.id] }
    func error(_ column: DiscoverColumn, of source: BookSource) -> String? { errors[key(column, source)] }

    private func key(_ column: DiscoverColumn, _ source: BookSource) -> String { source.id + "\n" + column.id }

    func loadColumns(of source: BookSource, force: Bool = false) async {
        await once(source.id) { [self] in
            let cached: Shelf?
            if let shelf = shelves[source.id] { cached = shelf } else { cached = await readCache(source) }
            if shelves[source.id] == nil, let cached { shelves[source.id] = cached }
            if let cached, !force, isFresh(cached.loadedAt) { return }
            let result = await loader.columns(of: source)
            guard !result.columns.all.isEmpty else {
                // 取不到就继续用上次的。
                errors[source.id] = cached == nil ? (result.error ?? "这个书源没有可显示的栏目") : nil
                return
            }
            errors[source.id] = nil
            let ids = Set(result.columns.all.map(\.id))
            let pages = (shelves[source.id]?.pages ?? [:]).filter { ids.contains($0.key) }
            shelves[source.id] = .init(columns: result.columns, infoMap: result.infoMap, loadedAt: now(), pages: pages)
            writeCache(source)
        }
    }

    func loadPage(_ column: DiscoverColumn, of source: BookSource, force: Bool = false) async {
        if let page = page(column, of: source), !force, isFresh(page.loadedAt) { return }
        let key = key(column, source)
        await once(key) { [self] in
            errors[key] = nil
            let result = await loader.books(of: source, column: column, page: 1, infoMap: shelves[source.id]?.infoMap ?? [:])
            guard !result.books.isEmpty else {
                if page(column, of: source) == nil { errors[key] = result.error == nil ? "这个栏目里没有书" : "没取到内容，请稍后再试" }
                return
            }
            var seen = Set<String>()
            shelves[source.id]?.pages[column.id] = .init(books: result.books.filter { seen.insert($0.bookURL).inserted }, loadedAt: now())
            writeCache(source)
        }
    }

    /// 同一份内容同时只取一次；页面关掉也让它取完，下次直接用。
    private func once(_ key: String, _ work: @escaping @MainActor () async -> Void) async {
        if let task = tasks[key] { return await task.value }
        let task = Task { await work() }
        tasks[key] = task
        await task.value
        tasks[key] = nil
    }

    private func isFresh(_ date: Date) -> Bool { Calendar.current.isDate(date, inSameDayAs: now()) }

    // MARK: 缓存

    private func cacheURL(_ source: BookSource) -> URL? {
        guard let directory else { return nil }
        // 规则改了就换一份缓存。
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let rule = (try? encoder.encode(source.ruleExplore)).map { String(decoding: $0, as: UTF8.self) } ?? ""
        let digest = SHA256.hash(data: Data([source.id, source.exploreUrl ?? "", rule].joined(separator: "\n").utf8))
        return directory.appendingPathComponent(digest.prefix(16).map { String(format: "%02x", $0) }.joined() + ".json")
    }

    private func readCache(_ source: BookSource) async -> Shelf? {
        guard let url = cacheURL(source) else { return nil }
        return await Task.detached(priority: .userInitiated) {
            (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(Shelf.self, from: $0) }
        }.value
    }

    private func writeCache(_ source: BookSource) {
        guard let url = cacheURL(source), let shelf = shelves[source.id] else { return }
        writer.async {
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? JSONEncoder().encode(shelf).write(to: url, options: .atomic)
        }
    }

    func flush() { writer.sync {} }
}

/// 七猫公开书页上的评分和在读人数。榜单页没有，要逐本取，最多同时 2 本。
@MainActor
final class DiscoverRatings: ObservableObject {
    struct Rating: Codable, Equatable, Sendable {
        var score: String?
        var readers: String?
        var loadedAt = Date()
    }

    @Published private(set) var ratings: [String: Rating] = [:]
    private var queue: [String] = []
    private var running = Set<String>()
    private let fileURL: URL?
    private let fetch: @Sendable (URL) async -> String?

    init(fileURL: URL?, fetch: @escaping @Sendable (URL) async -> String? = DiscoverRatings.download) {
        self.fileURL = fileURL
        self.fetch = fetch
        if let fileURL, let data = try? Data(contentsOf: fileURL),
           let saved = try? JSONDecoder().decode([String: Rating].self, from: data) {
            ratings = saved.filter { $0.value.loadedAt > Date(timeIntervalSinceNow: -7 * 86_400) }
        }
    }

    nonisolated static func bookID(_ book: SearchBook) -> String? {
        guard book.origin == DiscoverBuiltIn.qimao.id else { return nil }
        return book.bookURL.range(of: #"(?<=/shuku/)[0-9]+"#, options: .regularExpression).map { String(book.bookURL[$0]) }
    }

    func rating(_ book: SearchBook) -> Rating? { Self.bookID(book).flatMap { ratings[$0] } }

    func load(_ book: SearchBook, first: Bool = false) {
        guard let id = Self.bookID(book), ratings[id] == nil, !running.contains(id) else { return }
        if first { queue.removeAll { $0 == id } }
        guard !queue.contains(id) else { return }
        first ? queue.insert(id, at: 0) : queue.append(id)
        pump()
    }

    private func pump() {
        while running.count < 2, !queue.isEmpty {
            let id = queue.removeFirst()
            guard let url = URL(string: "https://m.qimao.com/shuku/\(id)/") else { continue }
            running.insert(id)
            Task {
                let html = await fetch(url)
                running.remove(id)
                // 没取到的不记，下次显示时再取。
                if let html, let rating = Self.parse(html) {
                    ratings[id] = rating
                    save()
                }
                pump()
            }
        }
    }

    private func save() {
        guard let fileURL, let data = try? JSONEncoder().encode(ratings) else { return }
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: fileURL, options: .atomic)
    }

    nonisolated static func parse(_ html: String) -> Rating? {
        let text = html
            .replacingOccurrences(of: #"(?s)<script.*?</script>|<style.*?</style>"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"<[^>]+>"#, with: "|", options: .regularExpression)
            .replacingOccurrences(of: #"[\s|]*\|[\s|]*"#, with: "|", options: .regularExpression)
        func match(_ pattern: String) -> String? {
            text.range(of: pattern, options: .regularExpression).map { text[$0].replacingOccurrences(of: "|", with: "") }
        }
        let rating = Rating(score: match(#"[0-9.]+(?=\|分\|作品评分)"#), readers: match(#"[0-9.]+\|[万亿]?人(?=\|正在阅读)"#))
        return rating.score == nil && rating.readers == nil ? nil : rating
    }

    nonisolated static let download: @Sendable (URL) async -> String? = { url in
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1",
                         forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return String(decoding: data, as: UTF8.self)
    }
}

/// 榜单上的书没有正文：到用户自己的书源里找书名、作者都对得上，目录和第一章也打得开的那个。
@MainActor
final class DiscoverBookFinder: ObservableObject {
    enum State: Equatable { case searching, found, notFound }

    @Published private(set) var state = State.searching
    @Published private(set) var match: BookDetailViewModel?
    @Published private(set) var completed = 0
    @Published private(set) var total = 0
    @Published private(set) var isOnShelf = false
    /// 书名和作者都对得上的书源。
    @Published private(set) var origins = Set<String>()
    var otherCount: Int { origins.subtracting([match?.source.id ?? ""]).count }

    typealias Search = @MainActor (String, [BookSource]) -> AsyncStream<SourceSearchOutcome>
    typealias Open = @MainActor (SearchBook, BookSource) async -> BookDetailViewModel?
    private let search: Search
    private var open: Open = { _, _ in nil }
    private let secondsPerCandidate: Double
    private var pending: [(SearchBook, BookSource)] = []
    private var authorless: [(SearchBook, BookSource)] = []
    private var running: [UUID: Task<Void, Never>] = [:]
    private var stream: Task<Void, Never>?
    private var searchEnded = false

    init(secondsPerCandidate: Double = 20, search: @escaping Search = DiscoverBookFinder.searchSources) {
        self.secondsPerCandidate = secondsPerCandidate
        self.search = search
    }

    static func searchSources(_ name: String, _ sources: [BookSource]) -> AsyncStream<SourceSearchOutcome> {
        let service = BookSearchService()
        return AsyncStream { continuation in
            let task = Task {
                for await outcome in service.searchOutcomes(keyword: name, sources: sources, recordHistory: false) {
                    continuation.yield(outcome)
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// 目录有章节、第一章正文打得开，才算能读。
    static func openReadable(_ book: SearchBook, _ source: BookSource, library: BookLibraryModel) async -> BookDetailViewModel? {
        let model = BookDetailViewModel(searchBook: book, source: source)
        await model.load(in: library, sources: [])
        guard !Task.isCancelled, model.state == .ready,
              let index = model.chapters.firstIndex(where: { !$0.isVolume }) else { return nil }
        let next = model.chapters.indices.contains(index + 1) ? model.chapters[index + 1].url : nil
        let content = await NetworkBookService().loadContent(book: model.book, chapter: model.chapters[index], source: source,
                                                             nextChapterURL: next, maxPages: 1)
        return content.content.trimmingCharacters(in: .whitespacesAndNewlines).count >= 100 ? model : nil
    }

    /// 去掉书名后面的括号备注，如「（番外完结）」。
    static func plainName(_ name: String) -> String {
        let plain = name.replacingOccurrences(of: #"[（(【\[〔［][^）)】\]〕］]*[）)】\]〕］]"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return plain.isEmpty ? name : plain
    }

    static func identity(_ value: String) -> String {
        String(value.unicodeScalars.filter {
            !CharacterSet.whitespacesAndNewlines.contains($0) && !CharacterSet.punctuationCharacters.contains($0)
                && !CharacterSet.symbols.contains($0)
        }).lowercased()
    }

    static func authorIdentity(_ value: String) -> String {
        identity(value).replacingOccurrences(of: #"^(作者|著者)|(著|撰)$"#, with: "", options: .regularExpression)
    }

    /// 书架上已有同一本时传 shelved，直接接着读，只再数一数其他来源。
    func start(_ item: SearchBook, sources: [BookSource], shelved: BookDetailViewModel? = nil, open: @escaping Open) {
        stop()
        self.open = open
        state = .searching
        match = nil
        isOnShelf = false
        completed = 0
        origins = []
        pending = []
        authorless = []
        searchEnded = false
        let name = Self.plainName(item.name)
        let wantedName = Self.identity(name), wantedAuthor = Self.authorIdentity(item.author)
        let usable = sources.filter { $0.enabled && $0.bookSourceType == 0 && $0.searchUrl?.isEmpty == false }
        let table = Dictionary(usable.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        total = table.count
        if let shelved {
            match = shelved
            isOnShelf = true
            state = .found
        }
        stream = Task { [weak self, search] in
            for await outcome in search(name, usable) {
                guard let self, !Task.isCancelled else { return }
                completed += 1
                for book in outcome.books where Self.identity(Self.plainName(book.name)) == wantedName {
                    guard let source = table[book.origin] else { continue }
                    let author = Self.authorIdentity(book.author)
                    if author == wantedAuthor || wantedAuthor.isEmpty {
                        if origins.insert(source.id).inserted { pending.append((book, source)) }
                    } else if author.isEmpty {
                        authorless.append((book, source))
                    }
                }
                pump()
            }
            guard let self, !Task.isCancelled else { return }
            searchEnded = true
            pump()
        }
    }

    static func isSameBook(_ item: SearchBook, name: String, author: String) -> Bool {
        identity(plainName(item.name)) == identity(plainName(name)) && authorIdentity(item.author) == authorIdentity(author)
    }

    func stop() {
        stream?.cancel()
        stream = nil
        running.values.forEach { $0.cancel() }
        running = [:]
    }

    private func pump() {
        guard match == nil else { return }
        // 没有作者信息的可能是同名书，最后才试。
        if searchEnded, pending.isEmpty, running.isEmpty, !authorless.isEmpty {
            pending = authorless
            authorless = []
        }
        while running.count < 3, !pending.isEmpty {
            let (book, source) = pending.removeFirst()
            let id = UUID()
            running[id] = Task { [weak self, open] in
                let model = await open(book, source)
                guard let self, !Task.isCancelled else { return }
                running[id] = nil
                if let model, match == nil {
                    match = model
                    origins.insert(source.id)
                    state = .found
                    running.values.forEach { $0.cancel() }
                    running = [:]
                }
                pump()
            }
            // 卡住的不占位置。
            Task { [weak self, secondsPerCandidate] in
                try? await Task.sleep(nanoseconds: UInt64(secondsPerCandidate * 1_000_000_000))
                guard let self, let task = running.removeValue(forKey: id) else { return }
                task.cancel()
                pump()
            }
        }
        if searchEnded, running.isEmpty, pending.isEmpty { state = .notFound }
    }
}
