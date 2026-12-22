import SwiftUI

/// 完整榜单：上面切栏目和题材，下面整榜往下翻。
struct DiscoverListView: View {
    @EnvironmentObject private var model: DiscoverModel
    let source: BookSource
    @State private var title: String?
    @State private var topic: String?
    @State private var finishedOnly = false
    @State private var more: [SearchBook] = []
    @State private var nextPage = 2
    @State private var reachedEnd = false
    @State private var isLoadingMore = false
    @State private var failedMore = false
    @State private var selection: DiscoverSelection?

    init(source: BookSource, title: String? = nil) {
        self.source = source
        _title = State(initialValue: title)
    }

    private struct Entry: Identifiable {
        let rank: Int
        let book: SearchBook
        let text: DiscoverBookText
        var id: String { book.id }
    }

    var body: some View {
        let columns = model.columns(of: source) ?? []
        let column = columns.first { $0.title == title } ?? columns.first
        let page = column.flatMap { model.page($0, of: source) }
        let entries = ((page?.books ?? []) + more).enumerated().map {
            Entry(rank: $0.offset + 1, book: $0.element, text: DiscoverBookText($0.element))
        }
        let topics = Self.topics(entries.compactMap(\.text.category))
        let mixesFinished = entries.contains { $0.text.isFinished } && entries.contains { !$0.text.isFinished }
        let shown = entries.filter { (topic == nil || $0.text.category == topic) && (!finishedOnly || $0.text.isFinished) }
        let covers = entries.contains { $0.book.coverURL?.isEmpty == false }

        ScrollView {
            LazyVStack(alignment: .leading, spacing: 20) {
                if let column, page != nil {
                    ForEach(shown) { entry in
                        Button { selection = .init(book: entry.book, source: source) } label: {
                            row(entry, ranked: column.isRanking, covers: covers)
                        }
                        .buttonStyle(.plain)
                    }
                    if shown.isEmpty {
                        Text("没有符合的书").font(.footnote).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity).padding(.top, 60)
                    }
                    footer(column)
                } else if let error = column.flatMap({ model.error($0, of: source) }) ?? model.errors[source.id] {
                    DiscoverFailure(title: nil, message: error) {
                        Task {
                            await model.loadColumns(of: source, force: columns.isEmpty)
                            if let column { await model.loadPage(column, of: source, force: true) }
                        }
                    }
                    .padding(.top, 100)
                } else {
                    ProgressView().frame(maxWidth: .infinity).padding(.top, 120)
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 12)
            .padding(.bottom, 30)
            .frame(maxWidth: 620)
            .frame(maxWidth: .infinity)
        }
        .id(column?.id)
        .refreshable { if let column { await reload(column) } }
        .background(ReadingTheme.canvas.ignoresSafeArea())
        .safeAreaInset(edge: .top, spacing: 0) {
            VStack(spacing: 10) {
                if columns.count > 1 { columnBar(columns, selected: column) }
                if topics.count > 1 || mixesFinished { filterBar(topics, showsFinished: mixesFinished) }
            }
            .padding(.vertical, 6)
            .frame(maxWidth: 620)
            .frame(maxWidth: .infinity)
            .background(ReadingTheme.canvas.ignoresSafeArea())
        }
        .navigationTitle(source.bookSourceName)
        .navigationBarTitleDisplayMode(.inline)
        .readingNavigationBarBackground()
        .readingTabBarHidden()
        .toolbar {
            ToolbarItem(placement: .principal) {
                if model.hasGenders(source) {
                    Picker("男频女频", selection: $model.gender) {
                        Text("男频").tag(DiscoverGender.male)
                        Text("女频").tag(DiscoverGender.female)
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 144)
                } else {
                    Text(source.bookSourceName).font(.headline)
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                NavigationLink { SearchView() } label: { Image(systemName: "magnifyingglass") }
                    .accessibilityLabel("搜索")
            }
        }
        .task(id: column?.id) {
            resetPaging()
            topic = nil
            finishedOnly = false
            guard let column else { return await model.loadColumns(of: source) }
            await model.loadPage(column, of: source)
        }
        .discoverSelection($selection)
    }

    /// 按出现次数排，太零碎的不列。
    private static func topics(_ all: [String]) -> [String] {
        var counts: [String: Int] = [:], order: [String] = []
        for topic in all {
            if counts[topic] == nil { order.append(topic) }
            counts[topic, default: 0] += 1
        }
        return Array(order.enumerated().sorted {
            let lhs = counts[$0.element] ?? 0, rhs = counts[$1.element] ?? 0
            return lhs == rhs ? $0.offset < $1.offset : lhs > rhs
        }.map(\.element).prefix(12))
    }

    private func row(_ entry: Entry, ranked: Bool, covers: Bool) -> some View {
        HStack(alignment: .top, spacing: 0) {
            if ranked {
                Text("\(entry.rank)")
                    .font(.system(size: 17, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .minimumScaleFactor(0.7)
                    .lineLimit(1)
                    .foregroundStyle(entry.rank < 4 ? ReadingTheme.coral : .secondary)
                    .frame(width: 30, alignment: .leading)
            }
            DiscoverBookRow(book: entry.book, source: source, covers: covers)
        }
        .contentShape(Rectangle())
    }

    private func columnBar(_ columns: [DiscoverColumn], selected: DiscoverColumn?) -> some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(columns) { column in
                        let isSelected = column.id == selected?.id
                        Button {
                            title = column.title
                            model.selectedTitles[source.id] = column.title
                            withAnimation { proxy.scrollTo(column.id, anchor: .center) }
                        } label: {
                            Text(column.title)
                                .font(.system(size: 14, weight: isSelected ? .semibold : .regular))
                                .lineLimit(1)
                                .foregroundStyle(isSelected ? ReadingTheme.onAccent : .primary)
                                .padding(.horizontal, 16)
                                .frame(height: 34)
                                .background(isSelected ? ReadingTheme.accentFill : ReadingTheme.groupedCanvas, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                        .id(column.id)
                    }
                }
                .padding(.horizontal, 20)
            }
            .onAppear { if let selected { proxy.scrollTo(selected.id, anchor: .center) } }
        }
    }

    private func filterBar(_ topics: [String], showsFinished: Bool) -> some View {
        HStack(spacing: 14) {
            if topics.count > 1 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 18) {
                        filter("全部", isOn: topic == nil) { topic = nil }
                        ForEach(topics, id: \.self) { name in
                            filter(name, isOn: topic == name) { topic = topic == name ? nil : name }
                        }
                    }
                    .padding(.leading, 20)
                    .padding(.trailing, 20)
                }
                .mask(DiscoverFade(width: 20))
            } else {
                Spacer()
            }
            if showsFinished {
                filter("完结", isOn: finishedOnly) { finishedOnly.toggle() }
                    .fixedSize()
                    .padding(.trailing, 20)
            }
        }
        .frame(height: 30)
    }

    private func filter(_ name: String, isOn: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(name)
                .font(.system(size: 14, weight: isOn ? .semibold : .regular))
                .foregroundStyle(isOn ? .primary : .secondary)
                .lineLimit(1)
                .frame(height: 30)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    // MARK: 翻页

    /// 规则里没有页码的榜单就是一整页。
    private func canPage(_ column: DiscoverColumn) -> Bool {
        let url = column.kind.navigableURL?.lowercased() ?? ""
        return url.contains("page") || url.contains("<") || url.contains("@js:")
    }

    @ViewBuilder
    private func footer(_ column: DiscoverColumn) -> some View {
        if canPage(column), !reachedEnd {
            if failedMore {
                DiscoverFailure(title: nil, message: "下一页没取到") {
                    failedMore = false
                    Task { await loadMore(column) }
                }
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .onAppear { Task { await loadMore(column) } }
                    // 筛选后剩得少时，加载完这一页转圈还在屏幕里，要接着取。
                    .id(nextPage)
            }
        }
    }

    private func loadMore(_ column: DiscoverColumn) async {
        guard !isLoadingMore, !reachedEnd, let page = model.page(column, of: source) else { return }
        isLoadingMore = true
        defer { isLoadingMore = false }
        let wanted = nextPage
        let result = await model.loader.books(of: source, column: column, page: wanted, infoMap: model.shelves[source.id]?.infoMap ?? [:])
        guard wanted == nextPage, title == nil || title == column.title else { return }
        if result.books.isEmpty, result.error != nil { failedMore = true; return }
        var seen = Set((page.books + more).map(\.bookURL))
        let fresh = result.books.filter { seen.insert($0.bookURL).inserted }
        // 翻页不管用的网站每页都一样，没有新书就算到底。
        if fresh.isEmpty { reachedEnd = true; return }
        more += fresh
        nextPage = wanted + 1
    }

    private func resetPaging() {
        more = []
        nextPage = 2
        reachedEnd = false
        failedMore = false
    }

    private func reload(_ column: DiscoverColumn) async {
        await model.loadPage(column, of: source, force: true)
        resetPaging()
    }
}

extension View {
    func discoverSelection(_ selection: Binding<DiscoverSelection?>) -> some View {
        modifier(DiscoverSelectionModifier(selection: selection))
    }
}

/// 自带榜单的书弹单本卡片，在用户的书源里找能读的；其他书源直接进书籍详情。
private struct DiscoverSelectionModifier: ViewModifier {
    @Binding var selection: DiscoverSelection?
    @State private var pendingReader: ReaderViewModel?
    @State private var reader: ReaderViewModel?

    func body(content: Content) -> some View {
        content
            .sheet(item: Binding(
                get: { selection.flatMap { DiscoverBuiltIn.contains($0.source.id) ? $0 : nil } },
                set: { if $0 == nil, selection.map({ DiscoverBuiltIn.contains($0.source.id) }) == true { selection = nil } }
            ), onDismiss: {
                reader = pendingReader
                pendingReader = nil
            }) { item in
                DiscoverBookSheet(book: item.book, source: item.source) { pendingReader = $0 }
            }
            .readingNavigationDestination(isPresented: Binding(
                get: { selection.map { !DiscoverBuiltIn.contains($0.source.id) } ?? false },
                set: { if !$0 { selection = nil } }
            )) {
                if let selection { BookDetailView(searchBook: selection.book, source: selection.source) }
            }
            .background {
                Color.clear.readingNavigationDestination(isPresented: Binding(
                    get: { reader != nil }, set: { if !$0 { reader = nil } }
                )) {
                    if let reader { ReaderView(prepared: reader) }
                }
            }
    }
}
