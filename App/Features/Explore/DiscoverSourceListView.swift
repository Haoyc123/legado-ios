import SwiftUI

/// 「书源」：哪些显示在发现页、什么顺序，以及一键检测。
struct DiscoverSourceListView: View {
    @EnvironmentObject private var library: SourceLibraryModel
    @EnvironmentObject private var discover: DiscoverModel
    @EnvironmentObject private var check: DiscoverCheckModel
    @EnvironmentObject private var runner: DiscoverCheckRunner
    @State private var showsUnfit = false
    /// 拖动时先在这里排，松手再保存。
    @State private var dragging: (id: String, order: [BookSource], offset: CGFloat)?
    private let rowGap: CGFloat = 8
    private let rowHeight: CGFloat = 61

    var body: some View {
        let candidates = DiscoverModel.candidates(library.sources)
        let results = check.state.results
        let shown = discover.shown(in: candidates)
        let shownIDs = Set(shown.map(\.id))
        let rest = candidates.filter { !shownIDs.contains($0.id) }
        let fit = rest.filter { results[$0.id]?.passed == true }
        let unfit = rest.filter { results[$0.id]?.passed == false }
        let unchecked = rest.filter { results[$0.id] == nil }
        let waiting = Set((check.state.run?.remaining ?? []) + (check.state.run?.retrying ?? []))

        ScrollView {
            LazyVStack(alignment: .leading, spacing: rowGap) {
                checkCard(candidates: shown + rest, fit: fit.count, unfit: unfit.count)
                if !shown.isEmpty {
                    heading("已显示", hint: "拖动调整顺序")
                    shownRows(dragging?.order ?? shown)
                }
                if !fit.isEmpty {
                    heading("可显示", hint: "打开开关就会显示")
                    ForEach(fit) { row($0, isShown: false, waiting: waiting) }
                }
                if !unchecked.isEmpty {
                    heading("未检测", hint: "")
                    ForEach(unchecked) { row($0, isShown: false, waiting: waiting) }
                }
                if !unfit.isEmpty {
                    heading("不适合", hint: "")
                    unfitToggle(unfit.count)
                    if showsUnfit { ForEach(unfit) { row($0, isShown: false, waiting: waiting) } }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 10)
            .padding(.bottom, 20)
            .frame(maxWidth: 620)
            .frame(maxWidth: .infinity)
        }
        .accessibilityIdentifier("discover.sources")
        .background(ReadingTheme.canvas.ignoresSafeArea())
        .navigationTitle("书源")
        .navigationBarTitleDisplayMode(.inline)
        .readingTabBarHidden()
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                NavigationLink("管理") { SourceManagementView() }.accessibilityIdentifier("discover.manage")
            }
        }
    }

    // MARK: 检测卡片

    private func checkCard(candidates: [BookSource], fit: Int, unfit: Int) -> some View {
        let run = check.state.run
        let results = check.state.results
        let unchecked = candidates.filter { results[$0.id] == nil }
        let hasResults = unchecked.count < candidates.count
        let title: String, detail: String
        if let run {
            let count = "\(run.completed) / \(run.total)"
            if check.isRunning {
                title = "正在检测 \(count)"
                detail = "离开这一页也会继续"
            } else if run.stoppedByUser {
                title = "已停止 \(count)"
                detail = "查过的结果都留着"
            } else {
                title = "已查 \(count)"
                detail = runner.isOffline ? "没有网络，联网后自动继续" : "马上自动继续"
            }
        } else if hasResults {
            title = "可显示 \(fit) 个 · 不适合 \(unfit) 个"
            detail = unchecked.isEmpty ? Self.finished(candidates.compactMap { results[$0.id]?.checkedAt }.max()) : "还有 \(unchecked.count) 个没查过"
        } else {
            title = "检测哪些书源适合发现页"
            detail = "查栏目格式，再看书能不能读"
        }
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: run == nil ? 4 : 8) {
                Text(title).font(.system(size: 15, weight: .semibold)).monospacedDigit()
                if let run { ProgressView(value: Double(run.completed), total: Double(max(run.total, 1))).tint(.primary) }
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            if let run {
                if run.stoppedByUser { cardButton("继续检测", filled: true) { runner.continueStopped() } }
                else { cardButton("停止", filled: false) { runner.stop() } }
            } else if unchecked.isEmpty {
                cardButton("重新检测", filled: false) { runner.start(candidates) }
            } else {
                cardButton("一键检测", filled: true) { runner.start(unchecked) }
            }
        }
        .padding(.leading, 18)
        .padding(.trailing, 14)
        .padding(.vertical, 14)
        .background(ReadingTheme.groupedCanvas, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .accessibilityIdentifier("discover.checkCard")
    }

    private static func finished(_ date: Date?) -> String {
        guard let date else { return "结果会保存" }
        if Date().timeIntervalSince(date) < 600 { return "刚刚检测完，结果会保存" }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = Calendar.current.isDateInToday(date) ? "今天 HH:mm" : "M月d日 HH:mm"
        return "\(formatter.string(from: date)) 检测完，结果会保存"
    }

    private func cardButton(_ title: String, filled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(filled ? ReadingTheme.onAccent : .primary)
                .fixedSize()
                .padding(.horizontal, 14)
                .frame(height: 34)
                .background(filled ? ReadingTheme.accentFill : ReadingTheme.surface, in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("discover.check")
    }

    // MARK: 书源

    private func heading(_ title: String, hint: String) -> some View {
        HStack {
            Text(title).font(.footnote.weight(.medium)).accessibilityAddTraits(.isHeader)
            Spacer()
            Text(hint).font(.caption)
        }
        .foregroundStyle(.secondary)
        .padding(.horizontal, 14)
        .padding(.top, 14)
    }

    private func shownRows(_ sources: [BookSource]) -> some View {
        VStack(spacing: rowGap) {
            ForEach(sources) { source in
                let isLifted = dragging?.id == source.id
                row(source, isShown: true, isLifted: isLifted)
                    .scaleEffect(isLifted ? 1.03 : 1)
                    .offset(y: isLifted ? dragging?.offset ?? 0 : 0)
                    .zIndex(isLifted ? 1 : 0)
            }
        }
        .coordinateSpace(name: "discover.shown")
    }

    private func row(_ source: BookSource, isShown: Bool, waiting: Set<String> = [], isLifted: Bool = false) -> some View {
        let result = check.state.results[source.id]
        let isChecking = check.activeIDs.contains(source.id)
        let failed = result?.passed == false
        let subtitle = isChecking ? "正在检测…"
            : result?.summary ?? (check.isRunning && waiting.contains(source.id) ? "等待检测" : Self.address(source))
        return HStack(spacing: 14) {
            NavigationLink { destination(source) } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(source.bookSourceName).font(.system(size: 16, weight: .semibold)).lineLimit(1)
                    Text(subtitle).font(.caption).lineLimit(1)
                        .foregroundStyle(isShown && failed && !isChecking ? ReadingTheme.coral : .secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if isChecking { ProgressView().controlSize(.small) }
            Toggle(source.bookSourceName, isOn: Binding(get: { isShown }, set: { setShown($0, source) }))
                .labelsHidden()
                .disabled(result?.reason == .noColumns && !isShown)
                .accessibilityIdentifier("discover.toggle.\(source.bookSourceName)")
            if isShown {
                Image(systemName: "line.3.horizontal")
                    .font(.system(size: 17))
                    .foregroundStyle(isLifted ? .primary : .secondary)
                    .frame(width: 22, height: 40)
                    .contentShape(Rectangle().inset(by: -8))
                    .highPriorityGesture(drag(source))
                    .accessibilityLabel("调整\(source.bookSourceName)的顺序")
                    .accessibilityIdentifier("discover.handle.\(source.bookSourceName)")
                    .accessibilityAdjustableAction { direction in move(source, by: direction == .increment ? -1 : 1) }
            } else {
                NavigationLink { destination(source) } label: {
                    Image(systemName: "chevron.right").font(.system(size: 13)).foregroundStyle(.secondary)
                        .frame(width: 22, height: 40)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHidden(true)
            }
        }
        .padding(.leading, 18)
        .padding(.trailing, 14)
        .frame(height: rowHeight)
        .background {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(ReadingTheme.surface)
                .shadow(color: .black.opacity(isLifted ? 0.2 : 0.035), radius: isLifted ? 16 : 12, y: isLifted ? 8 : 6)
        }
    }

    private func unfitToggle(_ count: Int) -> some View {
        Button { withAnimation { showsUnfit.toggle() } } label: {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("\(count) 个书源").font(.system(size: 16, weight: .semibold))
                    Text("没有栏目、栏目里没有书，或读不了").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "chevron.down").font(.system(size: 13)).foregroundStyle(.secondary)
                    .rotationEffect(.degrees(showsUnfit ? 180 : 0)).frame(width: 22)
            }
            .padding(.leading, 18)
            .padding(.trailing, 14)
            .frame(height: rowHeight)
            .background {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(ReadingTheme.surface)
                    .shadow(color: .black.opacity(0.035), radius: 12, y: 6)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("discover.unfit")
    }

    @ViewBuilder
    private func destination(_ source: BookSource) -> some View {
        if DiscoverBuiltIn.contains(source.id) { DiscoverListView(source: source) }
        else { ExploreSourceView(source: source) }
    }

    /// 有网址写网址，没有就写分组。
    private static func address(_ source: BookSource) -> String {
        // 有的书源在网址后面直接接中文备注，只取域名部分。
        source.bookSourceUrl.range(of: #"(?<=://)[A-Za-z0-9.-]+\.[A-Za-z0-9]+"#, options: .regularExpression).map { String(source.bookSourceUrl[$0]) }
            ?? (source.groups.isEmpty ? source.bookSourceUrl : source.groups.joined(separator: " · "))
    }

    private func setShown(_ shown: Bool, _ source: BookSource) {
        withAnimation { discover.setShown(shown, id: source.id) }
        // 「书源管理」里停用过发现的，打开开关时一起恢复。
        if shown, !source.enabledExplore, !DiscoverBuiltIn.contains(source.id) {
            Task { await library.setExploreEnabled(true, for: source.id) }
        }
    }

    // MARK: 拖动排序

    private func move(_ source: BookSource, by step: Int) {
        var order = discover.shown(in: DiscoverModel.candidates(library.sources)).map(\.id)
        guard let index = order.firstIndex(of: source.id), order.indices.contains(index + step) else { return }
        order.swapAt(index, index + step)
        withAnimation { discover.reorder(order) }
    }

    private func drag(_ source: BookSource) -> some Gesture {
        DragGesture(minimumDistance: 2, coordinateSpace: .named("discover.shown"))
            .onChanged { value in
                var state = dragging ?? (source.id, discover.shown(in: DiscoverModel.candidates(library.sources)), 0)
                guard state.id == source.id, let index = state.order.firstIndex(where: { $0.id == source.id }) else { return }
                // 手指落在第几格就排到第几格；偏移按当前格子重算，让这一行一直跟着手指。
                let step = rowHeight + rowGap
                let target = min(max(Int(value.location.y / step), 0), state.order.count - 1)
                if target != index {
                    state.order.remove(at: index)
                    state.order.insert(source, at: target)
                    UISelectionFeedbackGenerator().selectionChanged()
                }
                state.offset = value.location.y - (CGFloat(target) * step + rowHeight / 2)
                if target != index { withAnimation(.easeOut(duration: 0.18)) { dragging = state } } else { dragging = state }
            }
            .onEnded { _ in
                guard let state = dragging else { return }
                withAnimation(.easeOut(duration: 0.2)) {
                    discover.reorder(state.order.map(\.id))
                    dragging = nil
                }
            }
    }
}
