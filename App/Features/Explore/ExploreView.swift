import SwiftUI

/// 单个书源的全部栏目和书，从「书源」列表的箭头进来。
struct ExploreSourceView: View {
    @StateObject private var model: ExploreSourceViewModel
    @ScaledMetric(relativeTo: .subheadline) private var controlWidth: CGFloat = 132
    @State private var showsSourceLogin = false
    @State private var websitePage: WebsitePage?
    @State private var lastPixivPage: URL?

    init(source: BookSource) {
        _model = StateObject(wrappedValue: ExploreSourceViewModel(
            source: source,
            demoBooks: ProcessInfo.processInfo.arguments.contains("-uiDemo") ? DemoContent.exploreBooks : nil
        ))
    }

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                if model.hasKindMenu {
                    if let selected = model.selectedKind {
                        Button { model.showKindMenu() } label: {
                            Label(model.displayName(for: selected), systemImage: "square.grid.2x2")
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        }
                        .accessibilityHint("选择其他发现分类")
                    }
                } else if model.kinds.count > 1 { kindPicker }
                content
                if model.isLoadingMore { ProgressView("继续加载…").padding(.vertical, 12) }
                if let error = model.paginationError {
                    VStack(spacing: 8) {
                        Text(error).font(.caption).foregroundStyle(.secondary)
                        Button("重试加载下一页") { model.retryNextPage() }
                    }
                    .padding(.vertical, 12)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .background(ReadingTheme.canvas)
        .overlay(alignment: .bottom) {
            if let message = model.toastMessage {
                Text(message)
                    .font(.subheadline.weight(.medium))
                    .multilineTextAlignment(.center)
                    .lineLimit(4)
                    .foregroundStyle(ReadingTheme.onAccent)
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .background(ReadingTheme.emphasisSurface, in: RoundedRectangle(cornerRadius: 18))
                    .padding(20)
                    .allowsHitTesting(false)
                    .task(id: message) {
                        UIAccessibility.post(notification: .announcement, argument: message)
                        do { try await Task.sleep(nanoseconds: 2_500_000_000) } catch { return }
                        model.toastMessage = nil
                    }
            }
        }
        .navigationTitle(model.source.bookSourceName)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if model.isPerformingAction {
                    ProgressView().accessibilityLabel("正在执行发现操作")
                } else {
                    Button { Task { await model.reload() } } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .accessibilityLabel("刷新")
                    .disabled(model.state == .loading)
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                if let pixiv = model.pixivWebsite {
                    Menu {
                        Button("常规排行榜") { openWebsite(pixiv.publicRanking) }
                        Button("登录 Pixiv") { websitePage = WebsitePage(url: pixiv.login(returningTo: lastPixivPage)) }
                    } label: {
                        Label("Pixiv 账户与榜单", systemImage: "ellipsis.circle")
                    }
                    .accessibilityLabel("Pixiv 账户与榜单")
                } else if model.source.offersLogin {
                    Button { showsSourceLogin = true } label: {
                        Label("书源登录", systemImage: "person.crop.circle")
                    }
                }
            }
        }
        .readingNavigationDestination(isPresented: $showsSourceLogin) {
            SourceLoginView(source: model.source)
        }
        .sheet(item: $websitePage) { page in
            ReadingWebBrowser(url: page.url, close: { websitePage = nil }).ignoresSafeArea()
        }
        .onReceive(NotificationCenter.default.publisher(for: .sourceLoginUpdated)) { event in
            if event.object as? String == model.source.id { Task { await model.reload() } }
        }
        .task { await model.load() }
        .refreshable { await model.reload() }
    }

    private var kindPicker: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(indexed(model.kinds), id: \.id) { _, kind in
                    Button(model.displayName(for: kind)) { Task { await model.select(kind: kind) } }
                        .font(.subheadline.weight(.medium))
                        .padding(.horizontal, 12)
                        .frame(minHeight: 44)
                        .foregroundStyle(model.selectedKind?.id == kind.id ? Color.primary : .secondary)
                        .overlay(alignment: .bottom) {
                            if model.selectedKind?.id == kind.id {
                                Rectangle().fill(Color.primary).frame(height: 2)
                            }
                        }
                        .accessibilityAddTraits(model.selectedKind?.id == kind.id ? .isSelected : [])
                }
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        switch model.state {
        case .choosingKind:
            ForEach(Array(model.sections.enumerated()), id: \.offset) { _, section in
                menuSection(section)
            }
        case .idle, .loading:
            ProgressView("正在加载小说…")
                .frame(maxWidth: .infinity)
                .padding(.vertical, 80)
        case .empty:
            ReadingUnavailableView(
                "暂无小说",
                systemImage: "books.vertical",
                description: Text("当前书源或分类暂时没有内容，可以点按刷新按钮重试。")
            )
            .padding(.vertical, 40)
        case .failed where model.books.isEmpty:
            ReadingUnavailableView(
                "加载失败",
                systemImage: "exclamationmark.triangle",
                description: Text(model.diagnostics.first?.message ?? "书源发现规则解析失败。")
            )
            .padding(.vertical, 40)
        default:
            ForEach(model.books) { book in
                NavigationLink {
                    BookDetailView(searchBook: book, source: model.source)
                } label: {
                    ExploreBookRow(book: book, source: model.source)
                }
                .buttonStyle(.plain)
                .onAppear { model.loadNextPageIfNeeded(current: book) }
            }
        }
    }

    private func indexed(_ kinds: [ExploreKind]) -> [(id: String, kind: ExploreKind)] {
        kinds.enumerated().map { ("\($0.offset):\($0.element.id)", $0.element) }
    }

    private func menuSection(_ section: ExploreSourceViewModel.KindSection) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if let heading = section.heading {
                Text(model.displayName(for: heading)).font(.headline).accessibilityAddTraits(.isHeader)
            }
            ForEach(Array(section.rows.enumerated()), id: \.offset) { index, row in
                switch row {
                case .input(let kind):
                    ExploreTextInput(model: model, kind: kind).id("\(index):\(kind.id)")
                case .grid(let kinds):
                    let width = kinds.allSatisfy { $0.controlKind == .url } ? 104 : controlWidth
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: width), alignment: .leading)], alignment: .leading) {
                        ForEach(indexed(kinds), id: \.id) { _, kind in
                            menuControl(for: kind)
                        }
                    }
                }
            }
        }
        .padding(.bottom, 12)
        .disabled(model.isPerformingAction)
    }

    @ViewBuilder
    private func menuControl(for kind: ExploreKind) -> some View {
        let name = model.displayName(for: kind)
        let value = model.infoMap[kind.title] ?? ""
        switch kind.controlKind {
        case .url:
            Button(name) {
                if let url = model.pixivWebsite?.destination(for: kind) {
                    openWebsite(url)
                } else {
                    Task { await model.select(kind: kind) }
                }
            }
            .frame(minHeight: 44)
        case .button:
            Button { Task { await model.triggerButton(kind) } } label: {
                Text(name)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(ReadingTheme.onAccent)
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .background(ReadingTheme.accentFill, in: Capsule())
            }
            .buttonStyle(.plain)
        case .toggle:
            Button { Task { await model.cycleToggle(kind) } } label: {
                HStack(spacing: 6) {
                    Text(value).fontWeight(.semibold)
                    Text(name)
                }
                .font(.subheadline)
                .foregroundStyle(ReadingTheme.ink)
                .padding(.horizontal, 14).padding(.vertical, 8)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(ReadingTheme.accentSoft, in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(kind.options.isEmpty)
            .accessibilityLabel(name)
            .accessibilityValue(value)
            .accessibilityHint("切换到下一项")
        case .select:
            Menu {
                ForEach(Array(kind.options.enumerated()), id: \.offset) { _, option in
                    Button { Task { await model.selectOption(for: kind, value: option) } } label: {
                        if option == value { Label(option, systemImage: "checkmark") }
                        else { Text(option) }
                    }
                }
            } label: {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(name).font(.caption).foregroundStyle(.secondary)
                        Text(value).font(.subheadline.weight(.medium))
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.up.chevron.down").font(.caption.weight(.medium))
                }
                .foregroundStyle(ReadingTheme.ink)
                .padding(.horizontal, 12).padding(.vertical, 6)
                .frame(minHeight: 44)
                .background(ReadingTheme.groupedCanvas, in: RoundedRectangle(cornerRadius: 12))
            }
            .disabled(kind.options.isEmpty)
        case .groupHeader, .text:
            EmptyView()
        }
    }

    private struct WebsitePage: Identifiable {
        let url: URL
        var id: URL { url }
    }

    private func openWebsite(_ url: URL) {
        lastPixivPage = url
        websitePage = WebsitePage(url: url)
    }
}

private extension ExploreSourceViewModel.KindSection {
    enum Row {
        case input(ExploreKind)
        case grid([ExploreKind])
    }

    // Text inputs need the full row on iOS 15, where grid cells cannot span columns.
    var rows: [Row] {
        var rows: [Row] = []
        var grid: [ExploreKind] = []
        for kind in kinds {
            if kind.controlKind == .text {
                if !grid.isEmpty { rows.append(.grid(grid)); grid = [] }
                rows.append(.input(kind))
            } else {
                grid.append(kind)
            }
        }
        if !grid.isEmpty { rows.append(.grid(grid)) }
        return rows
    }
}

private struct ExploreTextInput: View {
    @ObservedObject var model: ExploreSourceViewModel
    let kind: ExploreKind
    @State private var draft: String?
    @FocusState private var editing: Bool

    var body: some View {
        HStack(spacing: 10) {
            TextField(model.displayName(for: kind), text: Binding(
                get: { draft ?? model.infoMap[kind.title] ?? "" },
                set: { draft = $0 }
            ))
            .focused($editing)
            .textInputAutocapitalization(.never)
            .disableAutocorrection(true)
            .submitLabel(.done)
            .onSubmit(confirm)
            .padding(.horizontal, 12).padding(.vertical, 8)
            .frame(minHeight: 44)
            .background(ReadingTheme.groupedCanvas, in: RoundedRectangle(cornerRadius: 12))
            Button("确认", action: confirm)
                .readingProminentButtonStyle()
                .buttonBorderShape(.capsule)
                .fixedSize()
                .frame(minHeight: 44)
        }
        .padding(.vertical, 4)
    }

    private func confirm() {
        editing = false
        let value = draft ?? model.infoMap[kind.title] ?? ""
        Task {
            await model.submitText(for: kind, value: value)
            draft = nil
        }
    }
}

private struct ExploreBookRow: View {
    let book: SearchBook
    let source: BookSource

    var body: some View {
        HStack(alignment: .top, spacing: 13) {
            BookCoverArtwork(title: book.name, author: book.author, remoteURL: book.coverURL, source: source, bookURL: book.bookURL, width: 52, height: 74)
            VStack(alignment: .leading, spacing: 6) {
                Text(book.name)
                    .font(.body.weight(.medium))
                    .foregroundStyle(ReadingTheme.ink)
                    .lineLimit(2)
                Text(book.author.isEmpty ? "未知作者" : book.author)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                if let kind = book.kind, !kind.isEmpty {
                    Text(kind)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                if let intro = BookIntroContent.summary(book.intro) {
                    Text(intro)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.tertiary)
                .padding(.top, 4)
        }
        .padding(.vertical, 12)
        .overlay(alignment: .bottom) {
            Rectangle().fill(ReadingTheme.separator).frame(height: 0.5)
                .padding(.leading, 65)
        }
    }
}
