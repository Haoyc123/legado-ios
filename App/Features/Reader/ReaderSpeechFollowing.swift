import SwiftUI
import UIKit

/// What reading aloud asks of the visible page. The active text view installs the closures.
@MainActor
final class ReaderSpeechViewport {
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

/// Names the voice above the highlighted sentence when somebody else starts to speak.
@MainActor
final class ReaderSpeakerTag: UIView {
    static let height: CGFloat = 20
    static let gap: CGFloat = 2
    private static let visibleTime: TimeInterval = 2
    private let label = UILabel()
    private var cue: ReaderSpeechController.SpeakerCue?
    private var dismissal: Task<Void, Never>?
    private(set) var isShowing = false

    /// The highlight's own color, 15% darker so white text stays readable.
    static let fill: UIColor = {
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0
        UIColor(ReadingTheme.coral).getRed(&red, green: &green, blue: &blue, alpha: nil)
        return UIColor(red: red * 0.85, green: green * 0.85, blue: blue * 0.85, alpha: 1)
    }()

    init() {
        super.init(frame: .zero)
        backgroundColor = Self.fill
        layer.cornerRadius = 4
        layer.cornerCurve = .continuous
        isUserInteractionEnabled = false
        alpha = 0
        label.font = .systemFont(ofSize: 11, weight: .medium)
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

    func update(_ next: ReaderSpeechController.SpeakerCue?, animated: Bool) {
        guard next != cue else { return }
        cue = next
        dismissal?.cancel()
        layer.removeAllAnimations()
        guard let next else {
            isShowing = false
            removeFromSuperview()
            return
        }
        label.text = next.text
        isShowing = true
        alpha = animated ? 0 : 1
        if animated { UIView.animate(withDuration: 0.15) { self.alpha = 1 } }
        dismissal = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: UInt64(Self.visibleTime * 1_000_000_000)) } catch { return }
            guard let self else { return }
            if animated {
                UIView.animate(withDuration: 0.25) { self.alpha = 0 } completion: { finished in
                    if finished { self.hide(next) }
                }
            } else { hide(next) }
        }
    }

    private func hide(_ shown: ReaderSpeechController.SpeakerCue) {
        guard cue == shown else { return }
        isShowing = false
        removeFromSuperview()
    }

    /// Places the tag at the top left of the sentence's first line, in the scroll view's coordinates.
    func place(above line: CGRect?, in view: UIScrollView) {
        // The page mask of the text view would cut a tag above the first line.
        guard isShowing, let line, let host = view.superview else { removeFromSuperview(); return }
        if superview !== host { host.addSubview(self) }
        let rect = view.convert(line, to: host), edges = view.convert(view.bounds, to: host)
        let width = min(ceil(label.intrinsicContentSize.width) + 14, edges.width - 16)
        var y = rect.minY - Self.gap - Self.height
        if let window = view.window { y = max(y, host.convert(CGPoint(x: 0, y: window.safeAreaInsets.top), from: window).y) }
        let x = min(rect.minX, edges.maxX - 8 - width)
        // Set the geometry without the fade's animation.
        UIView.performWithoutAnimation {
            bounds.size = CGSize(width: width, height: Self.height)
            center = CGPoint(x: x + width / 2, y: y + Self.height / 2)
            layoutIfNeeded()
        }
    }
}
