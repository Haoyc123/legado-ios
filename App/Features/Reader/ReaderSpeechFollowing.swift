import SwiftUI
import UIKit

/// What reading aloud asks of the visible page. The active text view installs the closures.
@MainActor
final class ReaderSpeechViewport: ObservableObject {
    /// The reader scrolled the paragraph being read off the screen. The page stays there until they return.
    @Published var isAway = false
    /// A paragraph is marked and can be read next.
    @Published fileprivate(set) var offersParagraph = false
    /// Reads on from the marked paragraph.
    fileprivate(set) var playParagraph: (() -> Void)?
    /// Scrolls back to the sentence being read.
    var returnToVoice: (() -> Void)?
    /// The part of a chapter whose lines are completely on screen.
    var visibleText: ((Int) -> NSRange?)?
    /// Keeps the current page, so the next chapter arrives with a page turn.
    var prepareChapterTurn: ((Int) -> Void)?
}

/// The part of the screen in which the highlighted sentence may move before the page scrolls.
struct ReaderFollowZone {
    static let top: CGFloat = 0.28
    static let bottom: CGFloat = 0.70
    /// How long the page stays where the reader scrolled it.
    static let browsingPause: TimeInterval = 3

    /// Distances from the top of the view.
    let lower: CGFloat
    let upper: CGFloat
    let height: CGFloat

    init(lower: CGFloat, upper: CGFloat, height: CGFloat) {
        self.lower = lower
        self.upper = upper
        self.height = height
    }

    @MainActor init(view: UIScrollView) {
        height = view.bounds.height
        // The zone is a share of the screen. A reader in half of a folded window uses its own height.
        if let window = view.window, height >= window.bounds.height * 0.6 {
            let edge = view.convert(view.bounds.origin, to: window).y
            lower = max(window.bounds.height * Self.top - edge, 0)
            upper = min(window.bounds.height * Self.bottom - edge, height)
        } else {
            lower = height * Self.top
            upper = height * Self.bottom
        }
    }

    /// The scroll offset which returns a sentence to the top of the zone, or nil while it can stay.
    func offset(for sentence: CGRect, from current: CGFloat) -> CGFloat? {
        guard sentence.minY < current - 0.5 || sentence.maxY > current + upper + 0.5 else { return nil }
        // A sentence too long for the space below the zone's top starts higher.
        let place = max(min(lower, height - sentence.height), 0)
        let target = max(sentence.minY - place, 0)
        return abs(target - current) > 0.5 ? target : nil
    }
}

/// Moves a scroll view frame by frame. UIKit's own animation would drop the
/// cells which are only visible on the way.
@MainActor
final class ReaderScrollGlide: NSObject {
    static let duration: TimeInterval = 0.3
    private weak var view: UIScrollView?
    private var link: CADisplayLink?
    private var startTime: CFTimeInterval = 0
    private var origin: CGFloat = 0
    private var distance: CGFloat = 0
    private var expected: CGFloat = 0
    var isMoving: Bool { link != nil }

    func move(_ view: UIScrollView, to y: CGFloat) {
        cancel()
        self.view = view
        origin = view.contentOffset.y
        expected = origin
        distance = y - origin
        startTime = CACurrentMediaTime()
        let link = CADisplayLink(target: self, selector: #selector(step(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    func cancel() {
        link?.invalidate()
        link = nil
    }

    @objc private func step(_ link: CADisplayLink) {
        guard let view else { cancel(); return }
        // A chapter inserted above shifts the content under the animation.
        origin += view.contentOffset.y - expected
        let t = min(max((link.targetTimestamp - startTime) / Self.duration, 0), 1)
        view.setContentOffset(CGPoint(x: 0, y: origin + distance * t * t * (3 - 2 * t)), animated: false)
        expected = view.contentOffset.y
        if t >= 1 { cancel() }
    }
}

/// Names the voice above the highlighted sentence, for as long as a cast reads.
@MainActor
final class ReaderSpeakerTag: UIView {
    static let height: CGFloat = 40
    static let gap: CGFloat = 2
    private let label = UILabel()
    private var cue: ReaderSpeechController.SpeakerCue?
    var isShowing: Bool { cue != nil }

    /// The highlight's own color, 15% darker so white text stays readable.
    static let fill: UIColor = {
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0
        UIColor(ReadingTheme.coral).getRed(&red, green: &green, blue: &blue, alpha: nil)
        return UIColor(red: red * 0.85, green: green * 0.85, blue: blue * 0.85, alpha: 1)
    }()

    init() {
        super.init(frame: .zero)
        backgroundColor = Self.fill
        layer.cornerRadius = 8
        layer.cornerCurve = .continuous
        isUserInteractionEnabled = false
        label.font = .systemFont(ofSize: 18, weight: .medium)
        label.textColor = .white
        label.textAlignment = .center
        // The playback button names the speaker for VoiceOver, for as long as the voice reads.
        label.isAccessibilityElement = false
        addSubview(label)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        label.frame = bounds
    }

    func update(_ next: ReaderSpeechController.SpeakerCue?) {
        guard next != cue else { return }
        cue = next
        label.text = next?.text
        if next == nil { removeFromSuperview() }
    }

    /// Places the tag at the top left of a sentence, or below its last line where the screen has no room above.
    /// The lines are the visible ones, in the scroll view's coordinates. The tag never covers any of them.
    func place(at lines: [CGRect], in view: UIScrollView) {
        // The page mask of the text view would cut a tag above the first line.
        guard isShowing, let host = view.superview else { removeFromSuperview(); return }
        let edges = view.convert(view.bounds, to: host)
        let top = view.window.map { host.convert(CGPoint(x: 0, y: $0.safeAreaInsets.top), from: $0).y } ?? edges.minY
        guard let spot = Self.spot(for: lines.map { view.convert($0, to: host) }, top: top, bottom: edges.maxY) else {
            removeFromSuperview()
            return
        }
        if superview !== host { host.addSubview(self) }
        let width = min(ceil(label.intrinsicContentSize.width) + 24, edges.width - 16)
        let x = min(spot.x, edges.maxX - 8 - width)
        // The tag moves with the sentence and never slides to it.
        UIView.performWithoutAnimation {
            bounds.size = CGSize(width: width, height: Self.height)
            center = CGPoint(x: x + width / 2, y: spot.y + Self.height / 2)
            layoutIfNeeded()
        }
    }

    /// The top left corner of the tag, or nil while the sentence leaves no room for it.
    static func spot(for lines: [CGRect], top: CGFloat, bottom: CGFloat) -> CGPoint? {
        guard let first = lines.min(by: { $0.minY < $1.minY }), let last = lines.max(by: { $0.maxY < $1.maxY }) else { return nil }
        let above = first.minY - gap - height, below = last.maxY + gap
        if above >= top { return CGPoint(x: first.minX, y: above) }
        return below + height <= bottom ? CGPoint(x: last.minX, y: below) : nil
    }
}

/// While the reader scrolls and the paragraph being read is off the screen: marks the paragraph at the
/// middle of the screen and offers to continue from there. Both fade three seconds after the page stops.
@MainActor
final class ReaderParagraphPlayer: NSObject {
    struct Target: Equatable {
        let chapter: Int
        /// The source offset of the paragraph's first word.
        let position: Int
        /// In the scroll view's content coordinates.
        let frame: CGRect
    }

    private let mark = CAShapeLayer()
    private var target: Target?
    private var dismissal: Task<Void, Never>?
    var play: ((Target) -> Void)?
    /// Shows the button, which SwiftUI draws so that VoiceOver finds it.
    weak var viewport: ReaderSpeechViewport? {
        didSet {
            guard viewport !== oldValue else { return }
            viewport?.playParagraph = { [weak self] in self?.playTarget() }
        }
    }
    private(set) var isShowing = false {
        didSet {
            guard isShowing != oldValue else { return }
            // Scrolling can be reported while SwiftUI updates the view.
            DispatchQueue.main.async { [weak self] in
                guard let self, self.viewport?.offersParagraph != self.isShowing else { return }
                self.viewport?.offersParagraph = self.isShowing
            }
        }
    }

    /// The line of the screen, in the scroll view's content coordinates, at which the button points.
    static func pointer(in view: UIScrollView) -> CGFloat { view.bounds.midY }

    func show(_ next: Target?, in view: UIScrollView, isDark: Bool) {
        guard let next else { hide(animated: false); return }
        dismissal?.cancel()
        target = next
        mark.removeAllAnimations()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        mark.frame = CGRect(x: 12, y: next.frame.minY - 4, width: max(view.bounds.width - 24, 0), height: next.frame.height + 8)
        mark.path = UIBezierPath(roundedRect: mark.bounds, cornerRadius: 8).cgPath
        mark.fillColor = (isDark ? UIColor.white : .black).withAlphaComponent(isDark ? 0.12 : 0.08).cgColor
        mark.opacity = 1
        if mark.superlayer !== view.layer { view.layer.addSublayer(mark) }
        CATransaction.commit()
        isShowing = true
    }

    /// The page stopped. The paragraph can still be played for a moment.
    func settle(isEInk: Bool) {
        guard isShowing else { return }
        dismissal?.cancel()
        dismissal = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: UInt64(ReaderFollowZone.browsingPause * 1_000_000_000)) } catch { return }
            self?.hide(animated: !isEInk)
        }
    }

    func hide(animated: Bool) {
        dismissal?.cancel()
        dismissal = nil
        guard isShowing else { return }
        isShowing = false
        target = nil
        guard animated else {
            mark.removeFromSuperlayer()
            return
        }
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.3)
        CATransaction.setCompletionBlock { [weak self] in
            guard let self, !self.isShowing else { return }
            self.mark.removeFromSuperlayer()
        }
        mark.opacity = 0
        CATransaction.commit()
    }

    private func playTarget() {
        guard let target else { return }
        hide(animated: false)
        play?(target)
    }
}

/// A label at the middle of the page's right edge which points at the marked paragraph.
struct ReaderParagraphPlayButton: View {
    @ObservedObject var viewport: ReaderSpeechViewport
    let isEnabled: Bool
    let isNight: Bool
    let isEInk: Bool

    private var isShowing: Bool { viewport.offersParagraph && isEnabled }

    var body: some View {
        ZStack {
            if isShowing {
                Button { viewport.playParagraph?() } label: {
                    HStack(spacing: 7) {
                        Image(systemName: "play.fill").font(.system(size: 12, weight: .bold))
                        Text("播放").font(.system(size: 14, weight: .semibold))
                    }
                    .foregroundStyle(isNight ? Color.white : .black)
                    .padding(.leading, 7)
                    .frame(width: 76, height: 38)
                    .background {
                        PointedLabel().fill(isNight ? Color(white: 0.32) : .white)
                            .shadow(color: .black.opacity(isEInk ? 0 : 0.18), radius: 6, y: 1)
                        if isEInk { PointedLabel().stroke(Color.black, lineWidth: 1) }
                    }
                    // The touch area is larger than the drawn label.
                    .padding(.leading, 10)
                    .padding(.vertical, 9)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("从本段播放")
                .accessibilityIdentifier("reader.listen.paragraph")
                .transition(.opacity)
            }
        }
        .animation(isEInk ? nil : .easeInOut(duration: isShowing ? 0.2 : 0.3), value: isShowing)
    }

    private struct PointedLabel: Shape {
        func path(in area: CGRect) -> Path {
            let tip: CGFloat = 13
            var path = Path()
            path.move(to: CGPoint(x: area.maxX, y: area.minY))
            path.addArc(tangent1End: CGPoint(x: area.minX + tip, y: area.minY), tangent2End: CGPoint(x: area.minX, y: area.midY), radius: 6)
            path.addArc(tangent1End: CGPoint(x: area.minX, y: area.midY), tangent2End: CGPoint(x: area.minX + tip, y: area.maxY), radius: 4)
            path.addArc(tangent1End: CGPoint(x: area.minX + tip, y: area.maxY), tangent2End: CGPoint(x: area.maxX, y: area.maxY), radius: 6)
            path.addLine(to: CGPoint(x: area.maxX, y: area.maxY))
            path.closeSubpath()
            return path
        }
    }
}

/// Appears at the bottom of the page while the paragraph being read is off the screen.
struct ReaderReturnToVoiceButton: View {
    @ObservedObject var viewport: ReaderSpeechViewport
    let isEnabled: Bool
    let isNight: Bool
    let isEInk: Bool

    var body: some View {
        ZStack {
            if viewport.isAway, isEnabled {
                Button { viewport.returnToVoice?() } label: {
                    Label("返回原进度", systemImage: "arrow.uturn.backward")
                        .font(.system(size: 15, weight: .semibold))
                        .padding(.horizontal, 18)
                        .frame(height: 44)
                        .background { ReaderFrostedChromeBackground(isNight: isNight, isEInk: isEInk, cornerRadius: 22) }
                        .contentShape(Capsule())
                }
                .buttonStyle(ReaderTactileButtonStyle())
                .foregroundStyle(.primary)
                .dynamicTypeSize(...DynamicTypeSize.large)
                .accessibilityIdentifier("reader.listen.return")
                .transition(.opacity)
            }
        }
        .animation(isEInk ? nil : .easeInOut(duration: 0.2), value: viewport.isAway && isEnabled)
    }
}
