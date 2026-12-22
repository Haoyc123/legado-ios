import SwiftUI

/// The listening control above the page. It is a round headphone button while
/// nothing plays and unfolds into a capsule once reading aloud starts.
struct ReaderListenCapsule<Timer: View, Speed: View, Voice: View>: View {
    static var buttonSize: CGFloat { 56 }
    private static var coverSize: CGFloat { 42 }

    let isActive: Bool
    let isPlaying: Bool
    let speaker: String?
    let progress: Double
    let isNight: Bool
    let isEInk: Bool
    let side: ReaderListenSide
    @Binding var isFolded: Bool
    let cover: BookCoverArtwork
    let start: () -> Void
    let togglePlayback: () -> Void
    let close: () -> Void
    @ViewBuilder let timer: () -> Timer
    @ViewBuilder let speed: () -> Speed
    @ViewBuilder let voice: () -> Voice

    private var isExpanded: Bool { isActive && !isFolded }

    private enum Item: Hashable { case start, cover, playback, speed, timer, voice, close }

    /// From the screen's edge inwards, so the cover stays in place when the capsule folds.
    private var items: [Item] {
        let items: [Item] = !isActive ? [.start] : isFolded ? [.cover] : [.cover, .playback, .speed, .timer, .voice, .close]
        return side == .left ? items : items.reversed()
    }

    private var outerEdge: CGFloat { isActive ? 7 : 0 }
    private var innerEdge: CGFloat { isExpanded ? 8 : outerEdge }

    var body: some View {
        HStack(spacing: 0) {
            ForEach(items, id: \.self) { item in view(for: item) }
        }
        .buttonStyle(ReaderTactileButtonStyle())
        .padding(.leading, side == .left ? outerEdge : innerEdge)
        .padding(.trailing, side == .left ? innerEdge : outerEdge)
        .frame(height: Self.buttonSize)
        .foregroundStyle(.primary)
        .background {
            ReaderFrostedChromeBackground(isNight: isNight, isEInk: isEInk, cornerRadius: Self.buttonSize / 2)
        }
        .contentShape(Capsule())
        // Without its own element the cover takes the frame of the whole capsule after unfolding.
        .accessibilityElement(children: .contain)
        .dynamicTypeSize(...DynamicTypeSize.large)
        .animation(isEInk ? nil : .easeInOut(duration: 0.3), value: isActive)
        .animation(isEInk ? nil : .easeInOut(duration: 0.3), value: isFolded)
    }

    @ViewBuilder private func view(for item: Item) -> some View {
        switch item {
        case .start: startButton
        case .cover:
            let gap = isExpanded ? ReaderListenSpacing.gap / 2 : 0
            coverButton
                .padding(.trailing, side == .left ? gap : 0)
                .padding(.leading, side == .left ? 0 : gap)
        case .playback: playbackButton.transition(.opacity)
        case .speed: speed().transition(.opacity)
        case .timer: timer().transition(.opacity)
        case .voice: voice().transition(.opacity)
        case .close: closeButton.transition(.opacity)
        }
    }

    private var startButton: some View {
        Button(action: start) {
            Image(systemName: "headphones")
                .font(.system(size: 23, weight: .medium))
                .frame(width: Self.buttonSize, height: Self.buttonSize)
                .contentShape(Circle())
        }
        .buttonStyle(ReaderTactileButtonStyle())
        .transition(.opacity)
        .accessibilityLabel("朗读")
        .accessibilityIdentifier("reader.listen.start")
    }

    private var coverButton: some View {
        Button { isFolded.toggle() } label: {
            ReaderSpinningCover(cover: cover, size: Self.coverSize, isSpinning: isPlaying && !isEInk)
        }
        .buttonStyle(.plain)
        .transition(isEInk ? .identity : .modifier(active: CoverTurn(amount: 0), identity: CoverTurn(amount: 1)))
        .accessibilityLabel(isFolded ? "展开朗读菜单" : "收起朗读菜单")
        .accessibilityIdentifier("reader.listen.cover")
    }

    private var playbackButton: some View {
        Button(action: togglePlayback) {
            Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                .font(.system(size: 14, weight: .bold))
                .frame(width: 32, height: 32)
                .background {
                    Circle().stroke(Color.primary.opacity(0.14), lineWidth: 2.5)
                    Circle().trim(from: 0, to: min(max(progress, 0), 1))
                        .stroke(Color.primary, style: .init(lineWidth: 2.5, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                }
                .padding(1.25)
                .readerListenItem()
        }
        .accessibilityLabel(isPlaying ? "暂停朗读" : "继续朗读")
        .accessibilityValue(speaker ?? "")
    }

    private var closeButton: some View {
        Button(action: close) {
            Image(systemName: "xmark")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.secondary)
                .readerListenItem(drawnWidth: 11.5)
        }
        .accessibilityLabel("停止")
        .accessibilityIdentifier("reader.listen.close")
    }

    private struct CoverTurn: ViewModifier {
        let amount: Double

        func body(content: Content) -> some View {
            content.rotationEffect(.degrees(-180 * (1 - amount))).scaleEffect(max(amount, 0.01)).opacity(amount)
        }
    }
}

enum ReaderListenSide: String { case left, right }

/// Lets the listening control be dragged. It stays at the height where it is
/// released and moves to the nearer side of the screen.
struct ReaderListenDock<Content: View>: View {
    /// Distances from the edges of the page. The menus raise `top` and `bottom` for as long as they are open.
    let leading: CGFloat
    let trailing: CGFloat
    let top: CGFloat
    let bottom: CGFloat
    let isEInk: Bool
    @ViewBuilder let content: (ReaderListenSide) -> Content
    @AppStorage("readerListenSide") private var side = ReaderListenSide.right
    @AppStorage("readerListenBottom") private var height = 34.0
    @State private var size = CGSize.zero
    @GestureState(resetTransaction: Transaction(animation: Self.settling)) private var drag = CGSize.zero

    private static var settling: Animation { .spring(response: 0.34, dampingFraction: 0.84) }

    var body: some View {
        GeometryReader { page in
            let rest = min(max(CGFloat(height), bottom), max(page.size.height - top - size.height, bottom))
            content(side)
                .background {
                    GeometryReader { capsule in
                        Color.clear.onAppear { size = capsule.size }.onChange(of: capsule.size) { size = $0 }
                    }
                }
                .offset(moved(drag, rest: rest, in: page.size))
                // Buttons under the finger must not fire when a drag ends.
                .highPriorityGesture(
                    DragGesture(minimumDistance: 8, coordinateSpace: .global)
                        .updating($drag) { value, state, _ in state = value.translation }
                        .onEnded { value in
                            let offset = moved(value.translation, rest: rest, in: page.size)
                            let center = (side == .left ? leading + size.width / 2 : page.size.width - trailing - size.width / 2) + offset.width
                            withAnimation(isEInk ? nil : Self.settling) {
                                side = center < (leading + page.size.width - trailing) / 2 ? .left : .right
                                height = Double(rest - offset.height)
                            }
                        }
                )
                .padding(.leading, leading)
                .padding(.trailing, trailing)
                .padding(.bottom, rest)
                .frame(width: page.size.width, height: page.size.height, alignment: side == .left ? .bottomLeading : .bottomTrailing)
        }
    }

    /// Keeps the control on the page while it follows the finger.
    private func moved(_ drag: CGSize, rest: CGFloat, in page: CGSize) -> CGSize {
        let room = max(page.width - leading - trailing - size.width, 0)
        let x = side == .left ? min(max(drag.width, 0), room) : max(min(drag.width, 0), -room)
        let y = min(max(drag.height, -(max(page.height - top - size.height, bottom) - rest)), rest - bottom)
        return CGSize(width: x, height: y)
    }
}

private enum ReaderListenSpacing {
    /// The space between the visible edges of two neighbours.
    static let gap: CGFloat = 20
}

extension View {
    /// The label of a control in the capsule. Half of the gap belongs to each side, so the targets touch and the gaps are equal.
    /// A symbol passes the width it draws, because its image has empty edges.
    func readerListenItem(drawnWidth: CGFloat? = nil) -> some View {
        fixedSize().frame(width: drawnWidth).padding(.horizontal, ReaderListenSpacing.gap / 2).frame(height: 48).contentShape(Rectangle())
    }
}

/// One turn every ten seconds. The angle is kept when playback pauses.
private struct ReaderSpinningCover: View {
    let cover: BookCoverArtwork
    let size: CGFloat
    let isSpinning: Bool
    @Environment(\.accessibilityReduceMotion) private var reducesMotion
    @State private var settled = 0.0
    @State private var startedAt: Date?

    private var spins: Bool { isSpinning && !reducesMotion }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: !spins)) { context in
            cover
                .frame(width: size, height: size)
                .clipShape(Circle())
                .overlay { Circle().strokeBorder(Color.black.opacity(0.1), lineWidth: 0.5) }
                .rotationEffect(.degrees(angle(at: context.date)))
        }
        .onAppear { if spins { startedAt = Date() } }
        .onChange(of: spins) { spins in
            let now = Date()
            settled = angle(at: now)
            startedAt = spins ? now : nil
        }
    }

    private func angle(at date: Date) -> Double {
        guard let startedAt else { return settled }
        return (settled + max(date.timeIntervalSince(startedAt), 0) * 36).truncatingRemainder(dividingBy: 360)
    }
}
