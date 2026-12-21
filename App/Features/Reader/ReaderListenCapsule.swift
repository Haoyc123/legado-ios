import SwiftUI

/// The listening control above the page. It is a round headphone button while
/// nothing plays and unfolds into a capsule once reading aloud starts.
struct ReaderListenCapsule<Timer: View, Speed: View, Voice: View>: View {
    static var buttonSize: CGFloat { 56 }
    private static var coverSize: CGFloat { 42 }

    let isActive: Bool
    let isPlaying: Bool
    let progress: Double
    let isNight: Bool
    let isEInk: Bool
    @Binding var isFolded: Bool
    let cover: BookCoverArtwork
    let start: () -> Void
    let togglePlayback: () -> Void
    let close: () -> Void
    @ViewBuilder let timer: () -> Timer
    @ViewBuilder let speed: () -> Speed
    @ViewBuilder let voice: () -> Voice

    private var isExpanded: Bool { isActive && !isFolded }

    var body: some View {
        HStack(spacing: 0) {
            if isActive { coverButton } else { startButton }
            if isExpanded {
                controls.padding(.leading, ReaderListenSpacing.gap / 2).transition(.opacity)
            }
        }
        .padding(.leading, isActive ? 7 : 0)
        .padding(.trailing, isExpanded ? 8 : (isActive ? 7 : 0))
        .frame(height: Self.buttonSize)
        .foregroundStyle(.primary)
        .background {
            ReaderFrostedChromeBackground(isNight: isNight, isEInk: isEInk, cornerRadius: Self.buttonSize / 2)
        }
        .contentShape(Capsule())
        .simultaneousGesture(DragGesture(minimumDistance: 24).onEnded { drag in
            if isExpanded, drag.translation.width > 40 { isFolded = true }
        })
        // Without its own element the cover takes the frame of the whole capsule after unfolding.
        .accessibilityElement(children: .contain)
        .dynamicTypeSize(...DynamicTypeSize.large)
        .animation(isEInk ? nil : .easeInOut(duration: 0.3), value: isActive)
        .animation(isEInk ? nil : .easeInOut(duration: 0.3), value: isFolded)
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

    private var controls: some View {
        HStack(spacing: 0) {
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
            timer()
            speed()
            voice()
            Button(action: close) {
                Image(systemName: "xmark")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .readerListenItem(drawnWidth: 11.5)
            }
            .accessibilityLabel("停止")
            .accessibilityIdentifier("reader.listen.close")
        }
        .buttonStyle(ReaderTactileButtonStyle())
    }

    private struct CoverTurn: ViewModifier {
        let amount: Double

        func body(content: Content) -> some View {
            content.rotationEffect(.degrees(-180 * (1 - amount))).scaleEffect(max(amount, 0.01)).opacity(amount)
        }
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
