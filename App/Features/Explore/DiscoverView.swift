import SwiftUI

/// 点开一本书：自带榜单弹出单本卡片，其他书源进书籍详情。
struct DiscoverSelection: Identifiable {
    let book: SearchBook
    let source: BookSource
    var id: String { source.id + "\n" + book.id }
}

/// 发现首页：第一行书源标签，第二行搜索和男女频，下面是当前书源的栏目。
struct DiscoverView: View {
    @EnvironmentObject private var library: SourceLibraryModel
    @EnvironmentObject private var model: DiscoverModel
    @State private var selection: DiscoverSelection?

    private var tabs: [BookSource] { model.shown(in: DiscoverModel.candidates(library.sources)) }

    var body: some View {
        let tabs = tabs
        let source = tabs.first { $0.id == model.selectedID } ?? tabs.first
        ScrollView {
            Group {
                if let source {
                    DiscoverSourcePage(source: source) { selection = .init(book: $0, source: source) }
                        .id(source.id)
                } else {
                    ReadingUnavailableView("还没有显示的书源", systemImage: "books.vertical",
                                           description: Text("点左上角「书源」，打开想看的书源。"))
                        .padding(.top, 80)
                }
            }
            .frame(maxWidth: 620)
            .frame(maxWidth: .infinity)
            .padding(.bottom, 30)
        }
        .accessibilityIdentifier("explore.scroll")
        .refreshable {
            guard let source else { return }
            await model.loadColumns(of: source, force: true)
            guard let column = model.selectedColumn(of: source) else { return }
            await model.loadPage(column, of: source, force: true)
            if let companion = DiscoverColumns.companion(of: column, in: model.columns(of: source) ?? []) {
                await model.loadPage(companion, of: source, force: true)
            }
        }
        .background(ReadingTheme.canvas.ignoresSafeArea())
        .safeAreaInset(edge: .top, spacing: 0) {
            VStack(spacing: 12) {
                sourceBar(tabs, selected: source)
                searchBar(source)
            }
            .padding(.vertical, 8)
            .frame(maxWidth: 620)
            .frame(maxWidth: .infinity)
            .background(ReadingTheme.canvas.ignoresSafeArea())
        }
        .navigationBarHidden(true)
        .discoverSelection($selection)
    }

    /// 「书源」固定在左侧并盖在标签上面，标签从它下面滑过。
    private func sourceBar(_ tabs: [BookSource], selected: BookSource?) -> some View {
        ZStack(alignment: .leading) {
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(tabs) { source in
                            let isSelected = source.id == selected?.id
                            Button { model.selectedID = source.id } label: {
                                Text(source.bookSourceName)
                                    .font(.system(size: 14, weight: isSelected ? .semibold : .regular))
                                    .lineLimit(1)
                                    .foregroundStyle(isSelected ? ReadingTheme.onAccent : .primary)
                                    .padding(.horizontal, 14)
                                    .frame(height: 36)
                                    .background(isSelected ? ReadingTheme.accentFill : ReadingTheme.groupedCanvas, in: Capsule())
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(isSelected ? .isSelected : [])
                            .accessibilityIdentifier("discover.source.\(source.bookSourceName)")
                            .id(source.id)
                        }
                    }
                    .padding(.leading, 108)
                    .padding(.trailing, 16)
                }
                .onChange(of: selected?.id) { id in
                    if let id { withAnimation { proxy.scrollTo(id, anchor: .center) } }
                }
            }
            HStack(spacing: 0) {
                NavigationLink { DiscoverSourceListView() } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "list.bullet").font(.system(size: 12, weight: .semibold))
                        Text("书源").font(.system(size: 14, weight: .medium))
                    }
                    .padding(.horizontal, 13)
                    .frame(height: 36)
                    .background(ReadingTheme.surface, in: Capsule())
                    .overlay(Capsule().stroke(Color.primary.opacity(0.1), lineWidth: 0.5))
                    .shadow(color: .black.opacity(0.1), radius: 5, y: 2)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("explore.manageSources")
                .padding(.leading, 16)
                .padding(.trailing, 6)
                .frame(height: 52)
                .background(ReadingTheme.canvas)
                LinearGradient(colors: [ReadingTheme.canvas, ReadingTheme.canvas.opacity(0)], startPoint: .leading, endPoint: .trailing)
                    .frame(width: 10, height: 52)
                    .allowsHitTesting(false)
            }
        }
        .frame(height: 36)
    }

    private func searchBar(_ source: BookSource?) -> some View {
        HStack(spacing: 8) {
            NavigationLink { SearchView() } label: {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").font(.system(size: 16, weight: .medium))
                    Text("搜书名或作者").font(.subheadline)
                    Spacer(minLength: 0)
                }
                .foregroundStyle(.secondary)
                .padding(.horizontal, 14)
                .frame(height: 44)
                .background(ReadingTheme.groupedCanvas, in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("搜索书名或作者")
            .accessibilityIdentifier("explore.search")
            if let source, model.hasGenders(source) {
                Button { model.gender = model.gender.other } label: {
                    HStack(spacing: 5) {
                        Text(model.gender.title).font(.subheadline.weight(.medium))
                        Image(systemName: "arrow.left.arrow.right").font(.system(size: 11, weight: .semibold))
                    }
                    .padding(.horizontal, 14)
                    .frame(height: 44)
                    .background(ReadingTheme.groupedCanvas, in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(model.gender.title)
                .accessibilityHint("切换到\(model.gender.other.title)")
                .accessibilityIdentifier("discover.gender")
            }
        }
        .padding(.horizontal, 16)
    }
}

private struct DiscoverSourcePage: View {
    @EnvironmentObject private var model: DiscoverModel
    let source: BookSource
    let open: (SearchBook) -> Void

    var body: some View {
        Group {
            if let columns = model.columns(of: source), let selected = model.selectedColumn(of: source) {
                VStack(alignment: .leading, spacing: 0) {
                    card(columns, selected)
                    if let companion = DiscoverColumns.companion(of: selected, in: columns) {
                        companionSection(companion)
                    }
                }
            } else if let error = model.errors[source.id] {
                DiscoverFailure(title: "没取到栏目", message: error) { Task { await model.loadColumns(of: source, force: true) } }
                    .padding(.top, 60)
            } else {
                ProgressView().frame(maxWidth: .infinity).padding(.top, 120)
            }
        }
        .task { await model.loadColumns(of: source) }
    }

    private func card(_ columns: [DiscoverColumn], _ selected: DiscoverColumn) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                ScrollViewReader { proxy in
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(alignment: .firstTextBaseline, spacing: 18) {
                            ForEach(columns) { column in
                                let isSelected = column.id == selected.id
                                Button {
                                    model.selectedTitles[source.id] = column.title
                                    withAnimation { proxy.scrollTo(column.id, anchor: .center) }
                                } label: {
                                    Text(column.title)
                                        .font(.system(size: isSelected ? 18 : 15, weight: isSelected ? .bold : .regular))
                                        .foregroundStyle(isSelected ? .primary : .secondary)
                                        .lineLimit(1)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityAddTraits(isSelected ? .isSelected : [])
                                .id(column.id)
                            }
                        }
                        .padding(.leading, 16)
                        .padding(.trailing, 20)
                    }
                    .mask(DiscoverFade(width: 28))
                    .onAppear { proxy.scrollTo(selected.id, anchor: .center) }
                }
                NavigationLink { DiscoverListView(source: source, title: selected.title) } label: {
                    HStack(spacing: 3) {
                        Text(selected.isRanking ? "完整榜单" : "全部")
                        Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold))
                    }
                    .font(.system(size: 14))
                    .fixedSize()
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("discover.fullList")
                .padding(.trailing, 14)
            }
            DiscoverColumnContent(source: source, column: selected, placeholderHeight: 322) { page in
                grid(page.books, ranked: selected.isRanking)
            }
            .id(selected.id)
        }
        .padding(.vertical, 18)
        .background(ReadingTheme.surface)
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .background {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(ReadingTheme.surface)
                .shadow(color: .black.opacity(0.05), radius: 12, y: 6)
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
    }

    private func grid(_ all: [SearchBook], ranked: Bool) -> some View {
        let covers = all.contains { $0.coverURL?.isEmpty == false }
        let books = Array(all.prefix(20)), rows = covers ? 4 : 5
        return ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(alignment: .top, spacing: 16) {
                ForEach(Array(stride(from: 0, to: books.count, by: rows)), id: \.self) { start in
                    VStack(alignment: .leading, spacing: covers ? 18 : 16) {
                        ForEach(start..<min(start + rows, books.count), id: \.self) { index in
                            Button { open(books[index]) } label: {
                                DiscoverCardRow(book: books[index], source: source, rank: ranked ? index + 1 : nil, covers: covers)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .frame(width: covers ? 214 : 268)
                }
            }
            .padding(.horizontal, 16)
        }
        .mask(DiscoverFade(width: 24))
    }

    private func companionSection(_ column: DiscoverColumn) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            NavigationLink { DiscoverListView(source: source, title: column.title) } label: {
                HStack {
                    Text(column.title).font(.title3.bold()).accessibilityAddTraits(.isHeader)
                    Spacer()
                    HStack(spacing: 3) {
                        Text("全部")
                        Image(systemName: "chevron.right").font(.system(size: 11, weight: .medium))
                    }
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            DiscoverColumnContent(source: source, column: column, placeholderHeight: 200) { page in
                let books = Array(page.books.prefix(10))
                let covers = books.contains { $0.coverURL?.isEmpty == false }
                LazyVStack(alignment: .leading, spacing: 18) {
                    ForEach(books) { book in
                        Button { open(book) } label: {
                            DiscoverBookRow(book: book, source: source, covers: covers).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .id(column.id)
        }
        .padding(.horizontal, 20)
        .padding(.top, 28)
    }
}

/// 一个栏目的第一页：有上次的先显示，没有就等取到。
private struct DiscoverColumnContent<Content: View>: View {
    @EnvironmentObject private var model: DiscoverModel
    let source: BookSource
    let column: DiscoverColumn
    let placeholderHeight: CGFloat
    @ViewBuilder let content: (DiscoverModel.Page) -> Content

    var body: some View {
        Group {
            if let page = model.page(column, of: source) {
                content(page)
            } else if let error = model.error(column, of: source) {
                DiscoverFailure(title: nil, message: error) { Task { await model.loadPage(column, of: source, force: true) } }
                    .frame(minHeight: placeholderHeight)
            } else {
                ProgressView().frame(maxWidth: .infinity, minHeight: placeholderHeight)
            }
        }
        .task { await model.loadPage(column, of: source) }
    }
}

struct DiscoverFailure: View {
    let title: String?
    let message: String
    let retry: () -> Void

    var body: some View {
        VStack(spacing: 10) {
            if let title { Text(title).font(.headline) }
            Text(message).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center).lineLimit(4)
            Button("重试", action: retry)
                .font(.system(size: 14, weight: .medium))
                .padding(.horizontal, 16)
                .frame(height: 34)
                .background(ReadingTheme.groupedCanvas, in: Capsule())
                .buttonStyle(.plain)
        }
        .padding(.horizontal, 24)
        .frame(maxWidth: .infinity)
    }
}

/// 右边缘渐隐，提示还能往左滑。
struct DiscoverFade: View {
    let width: CGFloat
    var body: some View {
        HStack(spacing: 0) {
            Color.black
            LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing).frame(width: width)
        }
    }
}

/// 卡片里的一行。没有封面时每列多放一本、写作者。
private struct DiscoverCardRow: View {
    let book: SearchBook
    let source: BookSource
    let rank: Int?
    let covers: Bool

    var body: some View {
        let text = DiscoverBookText(book)
        HStack(alignment: covers ? .top : .firstTextBaseline, spacing: 0) {
            if covers {
                BookCoverArtwork(title: book.name, author: book.author, remoteURL: book.coverURL, source: source,
                                 bookURL: book.bookURL, width: 50, height: 67, flat: true)
            }
            if let rank {
                Text("\(rank)")
                    .font(.system(size: 16, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(rank < 4 ? ReadingTheme.coral : .primary)
                    .frame(width: 30, alignment: covers ? .center : .leading)
            } else if covers {
                Color.clear.frame(width: 12, height: 1)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(book.name)
                    .font(.system(size: 15, weight: .medium))
                    .lineLimit(covers ? 2 : 1)
                    .lineSpacing(1)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                detail(text).font(.system(size: 12)).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .frame(height: covers ? 67 : nil, alignment: .top)
        .accessibilityElement(children: .combine)
    }

    private func detail(_ text: DiscoverBookText) -> Text {
        let rest: [String] = if covers, text.topic != nil {
            [text.heat ?? text.status ?? text.words].compactMap { $0 }
        } else {
            [book.author, text.status ?? ""].filter { !$0.isEmpty }
        }
        let tail = Text(rest.joined(separator: " · ")).foregroundColor(.secondary)
        guard let topic = text.topic else { return tail }
        return Text(topic).foregroundColor(ReadingTheme.coral)
            + Text(rest.isEmpty ? "" : " · ").foregroundColor(.secondary) + tail
    }
}

/// 首页下半部分和完整榜单共用的一行。
struct DiscoverBookRow: View {
    let book: SearchBook
    let source: BookSource
    let covers: Bool

    var body: some View {
        let text = DiscoverBookText(book)
        if covers {
            HStack(alignment: .top, spacing: 12) {
                BookCoverArtwork(title: book.name, author: book.author, remoteURL: book.coverURL, source: source,
                                 bookURL: book.bookURL, width: 72, height: 96, flat: true)
                VStack(alignment: .leading, spacing: 5) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(book.name).font(.body.weight(.medium)).lineLimit(1)
                        Spacer(minLength: 6)
                        DiscoverScore(book: book)
                    }
                    if let intro = text.intro {
                        Text(intro).font(.footnote).foregroundStyle(.secondary).lineLimit(2).lineSpacing(2)
                            .multilineTextAlignment(.leading)
                    } else if !book.author.isEmpty {
                        Text(book.author).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    Text([text.topic, text.status, text.words].compactMap { $0 }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                .frame(height: 96)
            }
            .accessibilityElement(children: .combine)
        } else {
            VStack(alignment: .leading, spacing: 5) {
                Text(book.name).font(.body.weight(.medium)).lineLimit(1)
                if let latest = text.latest {
                    Text("最新 " + latest).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                } else if let intro = text.intro {
                    Text(intro).font(.footnote).foregroundStyle(.secondary).lineLimit(2).lineSpacing(2)
                        .multilineTextAlignment(.leading)
                }
                Text([book.author, text.topic ?? "", text.status ?? "", text.words ?? ""].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                Rectangle().fill(Color.primary.opacity(0.08)).frame(height: 0.5).padding(.top, 9)
            }
            .padding(.bottom, -4)
            .accessibilityElement(children: .combine)
        }
    }
}

private struct DiscoverScore: View {
    @EnvironmentObject private var ratings: DiscoverRatings
    let book: SearchBook

    var body: some View {
        Group {
            if let score = ratings.rating(book)?.score {
                (Text(score).font(.subheadline.weight(.semibold)).monospacedDigit() + Text(" 分").font(.caption2))
                    .foregroundStyle(ReadingTheme.coral)
                    .fixedSize()
            } else {
                Color.clear.frame(width: 1, height: 1)
            }
        }
        .onAppear { ratings.load(book) }
    }
}
