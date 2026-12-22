import SwiftUI
import UIKit

/// What reading aloud asks of the visible page. The active text view installs the closures.
@MainActor
final class ReaderSpeechViewport: ObservableObject {
    /// The reader scrolled the sentence being read off the screen. The page stays there until they return.
    @Published var isAway = false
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

    /// Places the tag at the top left of the sentence's first line, in the scroll view's coordinates.
    func place(above line: CGRect?, in view: UIScrollView) {
        // The page mask of the text view would cut a tag above the first line.
        guard isShowing, let line, let host = view.superview else { removeFromSuperview(); return }
        if superview !== host { host.addSubview(self) }
        let rect = view.convert(line, to: host), edges = view.convert(view.bounds, to: host)
        let width = min(ceil(label.intrinsicContentSize.width) + 24, edges.width - 16)
        var y = rect.minY - Self.gap - Self.height
        if let window = view.window { y = max(y, host.convert(CGPoint(x: 0, y: window.safeAreaInsets.top), from: window).y) }
        let x = min(rect.minX, edges.maxX - 8 - width)
        // The tag moves with the sentence and never slides to it.
        UIView.performWithoutAnimation {
            bounds.size = CGSize(width: width, height: Self.height)
            center = CGPoint(x: x + width / 2, y: y + Self.height / 2)
            layoutIfNeeded()
        }
    }
}

/// While the reader scrolls and a voice reads: marks the paragraph at the middle of the screen
/// and offers to continue from there. Both fade three seconds after the page stops.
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
    private let button = ReaderParagraphPlayButton()
    private var target: Target?
    private var dismissal: Task<Void, Never>?
    var play: ((Target) -> Void)?
    private(set) var isShowing = false

    override init() {
        super.init()
        button.addTarget(self, action: #selector(tapped), for: .touchUpInside)
    }

    /// The line of the screen, in the scroll view's content coordinates, at which the button points.
    static func pointer(in view: UIScrollView) -> CGFloat { view.bounds.midY }

    func show(_ next: Target?, in view: UIScrollView, isDark: Bool, isEInk: Bool) {
        guard let next, let host = view.superview else { hide(animated: false); return }
        dismissal?.cancel()
        target = next
        mark.removeAllAnimations()
        button.layer.removeAllAnimations()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        mark.frame = CGRect(x: 12, y: next.frame.minY - 4, width: max(view.bounds.width - 24, 0), height: next.frame.height + 8)
        mark.path = UIBezierPath(roundedRect: mark.bounds, cornerRadius: 8).cgPath
        mark.fillColor = (isDark ? UIColor.white : .black).withAlphaComponent(isDark ? 0.12 : 0.08).cgColor
        mark.opacity = 1
        if mark.superlayer !== view.layer { view.layer.addSublayer(mark) }
        CATransaction.commit()
        button.apply(isDark: isDark, isEInk: isEInk)
        if button.superview !== host { host.addSubview(button) }
        let edges = view.convert(view.bounds, to: host)
        let size = ReaderParagraphPlayButton.size
        button.frame = CGRect(x: edges.maxX - size.width, y: edges.midY - size.height / 2, width: size.width, height: size.height)
        if !isShowing, !isEInk {
            button.alpha = 0
            UIView.animate(withDuration: 0.2, delay: 0, options: .allowUserInteraction) { self.button.alpha = 1 }
        } else { button.alpha = 1 }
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
            button.removeFromSuperview()
            return
        }
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.3)
        mark.opacity = 0
        CATransaction.commit()
        UIView.animate(withDuration: 0.3) { self.button.alpha = 0 } completion: { _ in
            guard !self.isShowing else { return }
            self.mark.removeFromSuperlayer()
            self.button.removeFromSuperview()
        }
    }

    @objc private func tapped() {
        guard let target else { return }
        hide(animated: false)
        play?(target)
    }
}

/// A label at the right edge which points at the paragraph.
private final class ReaderParagraphPlayButton: UIControl {
    /// The touch area. The drawn label is smaller.
    static let size = CGSize(width: 86, height: 56)
    private static let drawn = CGRect(x: 10, y: 9, width: 76, height: 38)
    private let shape = CAShapeLayer()
    private let icon = UIImageView(image: UIImage(systemName: "play.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .bold)))
    private let title = UILabel()

    init() {
        super.init(frame: CGRect(origin: .zero, size: Self.size))
        let area = Self.drawn, tip: CGFloat = 13
        let path = CGMutablePath()
        path.move(to: CGPoint(x: area.maxX, y: area.minY))
        path.addArc(tangent1End: CGPoint(x: area.minX + tip, y: area.minY), tangent2End: CGPoint(x: area.minX, y: area.midY), radius: 6)
        path.addArc(tangent1End: CGPoint(x: area.minX, y: area.midY), tangent2End: CGPoint(x: area.minX + tip, y: area.maxY), radius: 4)
        path.addArc(tangent1End: CGPoint(x: area.minX + tip, y: area.maxY), tangent2End: CGPoint(x: area.maxX, y: area.maxY), radius: 6)
        path.addLine(to: CGPoint(x: area.maxX, y: area.maxY))
        path.closeSubpath()
        shape.path = path
        shape.shadowColor = UIColor.black.cgColor
        shape.shadowRadius = 6
        shape.shadowOffset = CGSize(width: 0, height: 1)
        layer.addSublayer(shape)
        title.text = "播放"
        title.font = .systemFont(ofSize: 14, weight: .semibold)
        title.sizeToFit()
        icon.sizeToFit()
        icon.center = CGPoint(x: area.minX + 23, y: area.midY)
        title.center = CGPoint(x: area.minX + 50, y: area.midY)
        addSubview(icon)
        addSubview(title)
        isAccessibilityElement = true
        accessibilityTraits = .button
        accessibilityLabel = "从本段播放"
        accessibilityIdentifier = "reader.listen.paragraph"
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isHighlighted: Bool {
        didSet { icon.alpha = isHighlighted ? 0.4 : 1; title.alpha = icon.alpha }
    }

    func apply(isDark: Bool, isEInk: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        shape.fillColor = (isDark ? UIColor(white: 0.23, alpha: 1) : .white).cgColor
        shape.shadowOpacity = isEInk ? 0 : 0.18
        shape.strokeColor = isEInk ? UIColor.black.cgColor : nil
        CATransaction.commit()
        let ink: UIColor = isDark ? .white : .black
        icon.tintColor = ink
        title.textColor = ink
    }
}

/// Appears at the bottom of the page while the sentence being read is off the screen.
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
