import SwiftUI

/// 点榜单里的一本书弹出的卡片：榜单给的信息，加上在用户书源里找到的、能读的那个来源。
struct DiscoverBookSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var library: BookLibraryModel
    @EnvironmentObject private var sourceLibrary: SourceLibraryModel
    @EnvironmentObject private var ratings: DiscoverRatings
    let book: SearchBook
    let source: BookSource
    let read: (ReaderViewModel) -> Void
    @StateObject private var finder = DiscoverBookFinder()

    var body: some View {
        let text = DiscoverBookText(book)
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    header(text)
                    stats(text)
                    if let intro = BookIntroContent.summary(book.intro)?.trimmingCharacters(in: .whitespacesAndNewlines), !intro.isEmpty {
                        Text(intro).font(.system(size: 15)).lineSpacing(5).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 28)
                .padding(.bottom, 16)
            }
            VStack(spacing: 16) {
                if let match = finder.match {
                    DiscoverMatchPanel(finder: finder, model: match, item: book) { reader in
                        read(reader)
                        dismiss()
                    }
                } else {
                    searching
                    DiscoverSheetButtons(isReady: false, shelfTitle: "加入书架", readTitle: "开始阅读", addToShelf: {}, read: {})
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 8)
            .padding(.bottom, 16)
        }
        .background(ReadingTheme.canvas.ignoresSafeArea())
        .discoverSheetDetents()
        .readingPresentationDragIndicator()
        .onAppear { ratings.load(book, first: true) }
        .task { await find() }
        .onDisappear { finder.stop() }
    }

    private func find() async {
        let sources = sourceLibrary.sources
        var shelved: BookDetailViewModel?
        if let stored = library.books.first(where: { DiscoverBookFinder.isSameBook(book, name: $0.name, author: $0.author) }),
           let origin = sources.first(where: { $0.id == stored.origin }) {
            let model = BookDetailViewModel(book: stored, source: origin)
            await model.load(in: library, sources: [])
            guard !Task.isCancelled else { return }
            if !model.chapters.isEmpty { shelved = model }
        }
        finder.start(book, sources: sources, shelved: shelved) { [library] book, source in
            await DiscoverBookFinder.openReadable(book, source, library: library)
        }
    }

    private func header(_ text: DiscoverBookText) -> some View {
        HStack(alignment: .top, spacing: 14) {
            BookCoverArtwork(title: book.name, author: book.author, remoteURL: book.coverURL, source: source,
                             bookURL: book.bookURL, width: 100, height: 133, flat: true)
            VStack(alignment: .leading, spacing: 8) {
                Text(book.name).font(.title3.bold()).lineLimit(3).fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                if !book.author.isEmpty { Text(book.author).font(.subheadline).foregroundStyle(.secondary).lineLimit(1) }
                Spacer(minLength: 0)
                HStack(spacing: 6) {
                    ForEach(tags(text), id: \.self) { tag in
                        Text(tag).font(.caption).lineLimit(1).padding(.horizontal, 9).frame(height: 24)
                            .background(ReadingTheme.groupedCanvas, in: Capsule())
                    }
                }
            }
            .frame(minHeight: 133, alignment: .topLeading)
            Spacer(minLength: 0)
        }
    }

    private func tags(_ text: DiscoverBookText) -> [String] {
        var seen = Set<String>()
        return [text.category, text.topic, text.status].compactMap { $0 }.filter { seen.insert($0).inserted }
    }

    @ViewBuilder
    private func stats(_ text: DiscoverBookText) -> some View {
        let rating = ratings.rating(book)
        let items = [("评分", rating?.score), ("在读", rating?.readers), ("热度", rating == nil ? text.heat.map(Self.number) : nil), ("字数", text.words)]
            .compactMap { name, value in value.map { (name, $0) } }
        if !items.isEmpty {
            HStack(spacing: 0) {
                ForEach(Array(items.enumerated()), id: \.element.0) { index, item in
                    if index > 0 { Rectangle().fill(Color.primary.opacity(0.1)).frame(width: 0.5, height: 28) }
                    VStack(spacing: 4) {
                        Text(item.1).font(.system(size: 16, weight: .semibold)).monospacedDigit().lineLimit(1)
                        Text(item.0).font(.caption).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .accessibilityElement(children: .combine)
                }
            }
            .padding(.vertical, 14)
            .background(ReadingTheme.groupedCanvas, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
    }

    private static func number(_ heat: String) -> String {
        heat.replacingOccurrences(of: #"[^0-9.万亿]"#, with: "", options: .regularExpression)
    }

    private var searching: some View {
        HStack(spacing: 10) {
            if finder.state == .notFound {
                Text(finder.total == 0 ? "还没有能搜索的书源" : "你的书源里没找到能读的")
                    .font(.system(size: 15)).foregroundStyle(.secondary)
                Spacer(minLength: 0)
                if finder.total > 0 {
                    Button("再找一次") { Task { await find() } }.font(.system(size: 14, weight: .medium)).buttonStyle(.plain)
                }
            } else {
                ProgressView().controlSize(.small)
                Text("正在找能读的书源").font(.system(size: 15)).foregroundStyle(.secondary)
                Spacer(minLength: 0)
                if finder.total > 0 {
                    Text("\(finder.completed) / \(finder.total)").font(.footnote).monospacedDigit().foregroundStyle(.secondary)
                }
            }
        }
        .padding(.horizontal, 16)
        .frame(height: 50)
        .background(ReadingTheme.groupedCanvas, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

private struct DiscoverMatchPanel: View {
    @EnvironmentObject private var library: BookLibraryModel
    @EnvironmentObject private var sourceLibrary: SourceLibraryModel
    @EnvironmentObject private var replaceRules: ReplaceRuleLibraryModel
    @ObservedObject var finder: DiscoverBookFinder
    @ObservedObject var model: BookDetailViewModel
    let item: SearchBook
    let read: (ReaderViewModel) -> Void
    @State private var showsSources = false
    @State private var isOpening = false

    /// 书源没给封面、简介时，用榜单上的。
    private var book: Book {
        var book = model.book
        if book.coverUrl?.isEmpty != false { book.coverUrl = item.coverURL }
        if book.intro?.isEmpty != false { book.intro = item.intro }
        return book
    }

    var body: some View {
        let onShelf = library.contains(model.book)
        Button { showsSources = true } label: {
            HStack(spacing: 8) {
                Image(systemName: "checkmark.circle.fill").font(.system(size: 16)).foregroundStyle(.green)
                Text(model.source.bookSourceName).font(.system(size: 15, weight: .medium)).lineLimit(1)
                Text(verbatim: "\(model.chapters.filter { !$0.isVolume }.count)章").font(.system(size: 15)).foregroundStyle(.secondary).fixedSize()
                Spacer(minLength: 4)
                HStack(spacing: 4) {
                    Text(finder.otherCount > 0 ? "另有\(finder.otherCount)个来源" : "换来源")
                    Image(systemName: "chevron.right").font(.system(size: 11, weight: .medium))
                }
                .font(.footnote).foregroundStyle(.secondary).fixedSize()
            }
            .padding(.horizontal, 16)
            .frame(height: 50)
            .background(ReadingTheme.groupedCanvas, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("discover.match")
        .sheet(isPresented: $showsSources) {
            ReadingNavigationStack {
                SourceSwitchView(book: model.book, sources: sourceLibrary.sources) { report, source in
                    if library.contains(model.book) {
                        guard await library.commitSourceSwitch(oldBookURL: model.book.bookUrl, report: report) else { return false }
                    }
                    model.applySourceSwitch(report, source: source)
                    return true
                }
            }
        }
        DiscoverSheetButtons(
            isReady: !isOpening,
            shelfTitle: onShelf ? "已在书架" : "加入书架",
            readTitle: model.book.hasStartedReading ? "继续阅读" : "开始阅读",
            addToShelf: { if !onShelf { Task { await library.addOrUpdate(book, chapters: model.chapters) } } },
            read: {
                isOpening = true
                Task {
                    defer { isOpening = false }
                    read(await ReaderViewModel.cachedOpening(book: book, chapters: model.chapters, source: model.source, rules: replaceRules.rules))
                }
            }
        )
    }
}

private struct DiscoverSheetButtons: View {
    let isReady: Bool
    let shelfTitle: String
    let readTitle: String
    let addToShelf: () -> Void
    let read: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Button(action: addToShelf) {
                Text(shelfTitle).foregroundStyle(.primary).frame(maxWidth: .infinity).frame(height: 48)
                    .background(ReadingTheme.groupedCanvas, in: Capsule())
            }
            .accessibilityIdentifier("discover.addToShelf")
            Button(action: read) {
                Text(readTitle).foregroundStyle(ReadingTheme.onAccent).frame(maxWidth: .infinity).frame(height: 48)
                    .background(ReadingTheme.accentFill, in: Capsule())
            }
            .accessibilityIdentifier("discover.read")
        }
        .font(.system(size: 16, weight: .semibold))
        .buttonStyle(.plain)
        .disabled(!isReady)
        .opacity(isReady ? 1 : 0.4)
    }
}

private extension View {
    @ViewBuilder
    func discoverSheetDetents() -> some View {
        if #available(iOS 16.0, *), !ReadingCompatibility.usesLegacyUI {
            presentationDetents([.fraction(0.64), .large])
        } else {
            self
        }
    }
}
