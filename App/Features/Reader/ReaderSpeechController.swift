@preconcurrency import AVFoundation
@preconcurrency import MediaPlayer
import SwiftUI
import UIKit

@MainActor
final class ReaderSpeechController: NSObject, ObservableObject, AVAudioPlayerDelegate {
    typealias Synthesis = @Sendable (_ text: String, _ voice: ZhLLVoice, _ pacing: SpeechPacing, _ trailing: TimeInterval?) async throws -> Data

    /// Clips prepared in advance. A long sentence takes the device a few
    /// seconds, which a one-word line before it would not cover.
    private static let lookahead = 3

    @Published private(set) var isSpeaking = false
    @Published private(set) var isPaused = false
    @Published private(set) var errorMessage: String?
    @Published private(set) var currentSegmentIndex = 0
    @Published private(set) var castPosition: Int?
    @Published private(set) var speaker: String?
    @Published private(set) var sleepTimerRemainingSeconds = 0
    private var sleepTimerDeadline: Date?
    private var pausedSleepTimerRemaining: TimeInterval?
    nonisolated(unsafe) private var sleepExpiryTimer: DispatchSourceTimer?
    private var sleepTickTask: Task<Void, Never>?
    private let now: () -> Date
    private var castParts: [CastPart] = []
    private var castIndex = 0
    private var castPrefetch: [Int: Task<PreparedVoice, Error>] = [:]
    private var castRequest: Task<Void, Never>?
    private var namesSpeakers = true
    /// Changes each time another voice starts to speak in a cast.
    struct SpeakerCue: Equatable {
        let id: Int
        let text: String
    }
    @Published private(set) var speakerCue: SpeakerCue?
    private var cuedSpeaker: (role: DialogueScript.Role, voice: ZhLLVoice)?
    private var speakerCueCount = 0
    var hasActivePlayback: Bool { isSpeaking || isPaused }
    /// The spoken words in the chapter, without any image between them.
    var spokenRange: NSRange? {
        guard let castPosition, castParts.indices.contains(castIndex) else { return nil }
        return NSRange(location: castPosition, length: castParts[castIndex].line.text.utf16.count)
    }
    var progress: Double { castParts.isEmpty ? 0 : Double(castIndex) / Double(castParts.count) }
    private var audioSessionActive = false
    private let synthesize: Synthesis
    private var audioPlayer: AVAudioPlayer?
    private var synthesisTask: Task<Void, Never>?
    private var synthesisPrefetch: [Int: Task<Data, Error>] = [:]
    private var synthesisSegments: [String] = []
    private var synthesisSegmentIndex = 0
    private var synthesisVoice = ZhLLVoice.narrator
    private var pacing = SpeechPacing.stored()
    private var readByPage = false
    private var continuesAcrossChapters = false
    private(set) var awaitsContinuation = false
    private var pendingContinuation: (() -> Void)?
    private var continuationBackgroundTask = UIBackgroundTaskIdentifier.invalid
    private var notificationTokens: [NSObjectProtocol] = []
    nonisolated(unsafe) private var remoteCommandTargets: [(MPRemoteCommand, Any)] = []
    private var interruptionCoordinator = SpeechInterruptionCoordinator()
    private var resumeTransientInterruptions = true
    private var ignoresAudioFocus = false
    private var pausesForPhoneCalls = false
    private var mediaButtonPerNext = false
    private var bookName = ""
    private var chapterTitle = ""
    private var author = ""
    var onPlaybackUnitFinished: (() -> Void)?
    var onNextChapter: (() -> Void)?
    var onPreviousChapter: (() -> Void)?
    var onRemoteStop: (() -> Void)?
    var onSleepTimerExpired: (() -> Void)?

    private let preview: Bool

    nonisolated static func synthesizeOffline(text: String, voice: ZhLLVoice, pacing: SpeechPacing, trailing: TimeInterval?) async throws -> Data {
        try await OfflineSpeechSynthesizer.shared.audio(text: text, voice: voice, pacing: pacing, trailing: trailing)
    }

    init(
        synthesize: @escaping Synthesis = ReaderSpeechController.synthesizeOffline,
        preview: Bool = false,
        now: @escaping () -> Date = Date.init
    ) {
        self.synthesize = synthesize
        self.preview = preview
        self.now = now
        super.init()
    }

    deinit {
        sleepExpiryTimer?.cancel()
        sleepTickTask?.cancel()
        synthesisTask?.cancel()
        castRequest?.cancel()
        castPrefetch.values.forEach { $0.cancel() }
        synthesisPrefetch.values.forEach { $0.cancel() }
        notificationTokens.forEach(NotificationCenter.default.removeObserver)
        remoteCommandTargets.forEach { command, target in command.removeTarget(target) }
        let task = continuationBackgroundTask
        if task != .invalid { Task { @MainActor in UIApplication.shared.endBackgroundTask(task) } }
    }

    func toggle(text: String, voice: ZhLLVoice) {
        if hasActivePlayback {
            stop()
            return
        }
        speak(text, voice: voice)
    }

    func clearError() {
        errorMessage = nil
    }

    func stop() {
        interruptionCoordinator.didStop()
        clearSleepTimer()
        guard audioSessionActive else { return }
        clearPlayback()
        cuedSpeaker = nil
        speakerCue = nil
        endContinuationBackgroundTask()
        isSpeaking = false
        isPaused = false
        updateNowPlaying()
        remoteCommandTargets.forEach { command, target in command.removeTarget(target) }
        remoteCommandTargets.removeAll()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        audioSessionActive = false
        ReaderAudioFocus.release(self)
    }

    func setSleepTimer(minutes: Int) {
        setSleepTimer(seconds: TimeInterval(max(0, minutes) * 60))
    }

    func setSleepTimer(seconds: TimeInterval) {
        guard seconds.isFinite, seconds > 0 else {
            clearSleepTimer()
            return
        }
        cancelSleepTimerSchedules()
        if isPaused {
            sleepTimerDeadline = nil
            pausedSleepTimerRemaining = seconds
            sleepTimerRemainingSeconds = Int(ceil(seconds))
        } else {
            pausedSleepTimerRemaining = nil
            sleepTimerDeadline = now().addingTimeInterval(seconds)
            sleepTimerRemainingSeconds = Int(ceil(seconds))
            startSleepTimerSchedules(for: seconds)
        }
    }

    func refreshSleepTimer() {
        _ = enforceSleepTimerIfExpired()
    }

    static func formattedSleepTimerClock(seconds: Int) -> String {
        let clamped = max(0, seconds)
        let hours = clamped / 3600
        let minutes = (clamped % 3600) / 60
        let secs = clamped % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, secs)
        }
        return String(format: "%02d:%02d", minutes, secs)
    }

    static func formattedSleepTimerCaption(seconds: Int) -> String {
        let clamped = max(0, seconds)
        let hours = clamped / 3600
        let minutes = (clamped % 3600) / 60
        let secs = clamped % 60
        if hours > 0 {
            return "\(hours) 小时 \(minutes) 分 \(String(format: "%02d", secs)) 秒"
        }
        if minutes > 0 {
            return "\(minutes) 分 \(String(format: "%02d", secs)) 秒"
        }
        return "\(secs) 秒"
    }

    private func clearSleepTimer() {
        cancelSleepTimerSchedules()
        sleepTimerDeadline = nil
        pausedSleepTimerRemaining = nil
        if sleepTimerRemainingSeconds != 0 {
            sleepTimerRemainingSeconds = 0
        }
    }

    private func cancelSleepTimerSchedules() {
        sleepExpiryTimer?.cancel()
        sleepExpiryTimer = nil
        sleepTickTask?.cancel()
        sleepTickTask = nil
    }

    private func startSleepTimerSchedules(for remaining: TimeInterval) {
        cancelSleepTimerSchedules()
        let clamped = min(max(0.01, remaining), 24 * 60 * 60)
        // Use a strict wall-clock timer so background / lock-screen playback
        // expires on time instead of drifting with throttled Task.sleep loops.
        let expiry = DispatchSource.makeTimerSource(flags: .strict, queue: .main)
        expiry.schedule(wallDeadline: .now() + clamped, leeway: .milliseconds(250))
        expiry.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                self?.refreshSleepTimer()
            }
        }
        expiry.resume()
        sleepExpiryTimer = expiry

        sleepTickTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self, let deadline = self.sleepTimerDeadline else { return }
                let left = deadline.timeIntervalSince(self.now())
                if left <= 0 {
                    self.handleSleepTimerExpiration()
                    return
                }
                let rounded = Int(ceil(left))
                if self.sleepTimerRemainingSeconds != rounded {
                    self.sleepTimerRemainingSeconds = rounded
                }
                let nextSecond = left - floor(max(0, left - 0.001))
                let delay = min(left, max(0.05, min(nextSecond, 1.0)))
                let nanoseconds = UInt64(max(delay, 0.02) * 1_000_000_000)
                do {
                    try await Task.sleep(nanoseconds: nanoseconds)
                } catch {
                    return
                }
            }
        }
    }

    @discardableResult
    private func pauseSleepTimerAndCheckExpired() -> Bool {
        guard let deadline = sleepTimerDeadline else { return false }
        let remaining = deadline.timeIntervalSince(now())
        cancelSleepTimerSchedules()
        sleepTimerDeadline = nil
        if remaining <= 0 {
            pausedSleepTimerRemaining = nil
            sleepTimerRemainingSeconds = 0
            handleSleepTimerExpiration()
            return true
        }
        pausedSleepTimerRemaining = remaining
        sleepTimerRemainingSeconds = Int(ceil(remaining))
        return false
    }

    private func resumeSleepTimer() {
        guard let remaining = pausedSleepTimerRemaining else { return }
        pausedSleepTimerRemaining = nil
        guard remaining > 0 else {
            handleSleepTimerExpiration()
            return
        }
        sleepTimerDeadline = now().addingTimeInterval(remaining)
        sleepTimerRemainingSeconds = Int(ceil(remaining))
        startSleepTimerSchedules(for: remaining)
    }

    @discardableResult
    private func enforceSleepTimerIfExpired() -> Bool {
        if let deadline = sleepTimerDeadline {
            let remaining = deadline.timeIntervalSince(now())
            if remaining <= 0 {
                handleSleepTimerExpiration()
                return true
            }
            let rounded = Int(ceil(remaining))
            if sleepTimerRemainingSeconds != rounded {
                sleepTimerRemainingSeconds = rounded
            }
            return false
        }
        if let remaining = pausedSleepTimerRemaining, remaining <= 0 {
            handleSleepTimerExpiration()
            return true
        }
        return false
    }

    private func handleSleepTimerExpiration() {
        let expired = onSleepTimerExpired
        stop()
        expired?()
    }

    func beginContinuation() {
        clearPlayback()
        // An empty trailing page can advance before the first utterance starts.
        if !audioSessionActive {
            activateAudioSession()
            interruptionCoordinator.didStartPlaying()
            isSpeaking = true
        }
        awaitsContinuation = true
        if !isPaused { beginContinuationBackgroundTask() }
    }

    func continueWhenReady(_ start: @escaping () -> Void) {
        guard awaitsContinuation else { return }
        guard !enforceSleepTimerIfExpired() else { return }
        if isPaused { pendingContinuation = start }
        else { start() }
    }

    func restartWhenReady(_ start: @escaping () -> Void) {
        beginContinuation()
        continueWhenReady(start)
    }

    private func beginContinuationBackgroundTask() {
        guard continuationBackgroundTask == .invalid else { return }
        continuationBackgroundTask = UIApplication.shared.beginBackgroundTask(withName: "Continue reading aloud") { [weak self] in
            self?.endContinuationBackgroundTask()
        }
    }

    private func endContinuationBackgroundTask() {
        guard continuationBackgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(continuationBackgroundTask)
        continuationBackgroundTask = .invalid
    }

    private func clearPlayback() {
        awaitsContinuation = false
        pendingContinuation = nil
        castRequest?.cancel()
        castRequest = nil
        castPrefetch.values.forEach { $0.cancel() }
        castPrefetch = [:]
        castPosition = nil
        speaker = nil
        castParts = []
        castIndex = 0
        audioPlayer?.stop()
        audioPlayer = nil
        synthesisTask?.cancel()
        synthesisTask = nil
        synthesisPrefetch.values.forEach { $0.cancel() }
        synthesisPrefetch = [:]
        synthesisSegments = []
        synthesisSegmentIndex = 0
        continuesAcrossChapters = false
    }

    func configure(
        readByPage: Bool,
        ignoresAudioFocus: Bool = false,
        pausesForPhoneCalls: Bool = false,
        resumeTransientInterruptions: Bool = true,
        mediaButtonPerNext: Bool = false,
        bookName: String = "",
        chapterTitle: String = "",
        author: String = ""
    ) {
        pacing = .stored()
        self.readByPage = readByPage
        self.ignoresAudioFocus = ignoresAudioFocus
        self.pausesForPhoneCalls = pausesForPhoneCalls
        self.resumeTransientInterruptions = resumeTransientInterruptions
        self.mediaButtonPerNext = mediaButtonPerNext
        self.bookName = bookName
        self.chapterTitle = chapterTitle
        self.author = author
    }

    /// Applies changed settings from the next clip on, without a restart.
    func reloadPacing() {
        let stored = SpeechPacing.stored()
        guard stored != pacing else { return }
        pacing = stored
        synthesisPrefetch.values.forEach { $0.cancel() }
        synthesisPrefetch = [:]
        castPrefetch.values.forEach { $0.cancel() }
        castPrefetch = [:]
        if !castParts.isEmpty, isSpeaking, audioPlayer != nil { prepareFollowingPart() }
    }

    func speak(_ text: String, voice: ZhLLVoice, continuesAcrossChapters: Bool = false, startSegment: Int = 0) {
        errorMessage = nil
        let values = segments(for: text)
        guard !values.isEmpty else { stop(); return }
        clearPlayback()
        if !audioSessionActive { activateAudioSession() }
        self.continuesAcrossChapters = continuesAcrossChapters
        synthesisSegments = values
        synthesisVoice = voice
        synthesisSegmentIndex = min(max(startSegment, 0), values.count - 1)
        playCurrentSynthesisSegment()
    }

    func togglePlaybackPause() {
        if isPaused {
            interruptionCoordinator.didResumeByUser()
            resumePlayback()
        } else if isSpeaking {
            interruptionCoordinator.didPauseByUser()
            pausePlayback()
        }
    }

    private func segments(for text: String) -> [String] {
        let values = readByPage ? [text] : text.components(separatedBy: .newlines)
        return values.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    private func activateAudioSession() {
        ReaderAudioFocus.claim(self)
        if notificationTokens.isEmpty {
            observeAudioSession()
        }
        if !preview && remoteCommandTargets.isEmpty { installRemoteCommands() }
        audioSessionActive = true
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .spokenAudio, options: ignoresAudioFocus ? [.mixWithOthers] : [])
        try? session.setActive(true)
    }

    private func pausePlayback() {
        if let audioPlayer {
            audioPlayer.pause()
        } else if castRequest != nil {
            castRequest?.cancel()
            castRequest = nil
        } else if synthesisTask != nil {
            synthesisTask?.cancel()
            synthesisTask = nil
        } else if !awaitsContinuation {
            return
        }
        if pauseSleepTimerAndCheckExpired() { return }
        endContinuationBackgroundTask()
        isPaused = true
        isSpeaking = false
        updateNowPlaying()
    }

    private func resumePlayback() {
        if enforceSleepTimerIfExpired() { return }
        activateAudioSession()
        if awaitsContinuation {
            beginContinuationBackgroundTask()
            isPaused = false
            isSpeaking = true
            resumeSleepTimer()
            updateNowPlaying()
            let start = pendingContinuation
            pendingContinuation = nil
            start?()
            return
        } else if let audioPlayer {
            guard audioPlayer.play() else {
                errorMessage = "无法恢复朗读播放"
                stop()
                return
            }
            isSpeaking = true
        } else if !castParts.isEmpty {
            beginContinuationBackgroundTask()
            playCastPart()
        } else if synthesisSegments.indices.contains(synthesisSegmentIndex) {
            beginContinuationBackgroundTask()
            isSpeaking = true
            playCurrentSynthesisSegment()
        } else {
            return
        }
        isPaused = false
        resumeSleepTimer()
        updateNowPlaying()
    }

    private func observeAudioSession() {
        let center = NotificationCenter.default
        notificationTokens.append(center.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] note in
            let type = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            let options = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            Task { @MainActor in self?.handleAudioInterruption(type: type, options: options) }
        })
        notificationTokens.append(center.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] note in
            let reason = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            Task { @MainActor in self?.handleRouteChange(reason: reason) }
        })
    }

    private func handleAudioInterruption(type raw: UInt?, options rawOptions: UInt) {
        guard let raw,
              let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
        switch type {
        case .began:
            let action = interruptionCoordinator.handleInterruptionBegan(
                ignoresAudioFocus: ignoresAudioFocus,
                pausesForPhoneCalls: pausesForPhoneCalls
            )
            if action == .pause { pausePlayback() }
        case .ended:
            let options = AVAudioSession.InterruptionOptions(rawValue: rawOptions)
            let action = interruptionCoordinator.handleInterruptionEnded(
                shouldResume: options.contains(.shouldResume),
                ignoresAudioFocus: ignoresAudioFocus,
                pausesForPhoneCalls: pausesForPhoneCalls,
                resumeTransientWithoutHint: resumeTransientInterruptions
            )
            if action == .resume { resumePlayback() }
        @unknown default:
            break
        }
    }

    private func handleRouteChange(reason raw: UInt?) {
        guard let raw,
              AVAudioSession.RouteChangeReason(rawValue: raw) == .oldDeviceUnavailable else { return }
        if interruptionCoordinator.handleRouteDisconnected() == .pause {
            pausePlayback()
        }
    }

    private func installRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.isEnabled = true
        center.pauseCommand.isEnabled = true
        center.togglePlayPauseCommand.isEnabled = true
        center.stopCommand.isEnabled = true
        center.nextTrackCommand.isEnabled = true
        center.previousTrackCommand.isEnabled = true
        addRemoteTarget(center.playCommand) { controller in
            guard controller.isPaused else { return }
            controller.interruptionCoordinator.didResumeByUser()
            controller.resumePlayback()
        }
        addRemoteTarget(center.pauseCommand) { controller in
            controller.interruptionCoordinator.didPauseByUser()
            controller.pausePlayback()
        }
        addRemoteTarget(center.togglePlayPauseCommand) { controller in
            controller.togglePlaybackPause()
        }
        addRemoteTarget(center.stopCommand) { controller in
            controller.stop()
            controller.onRemoteStop?()
        }
        addRemoteTarget(center.nextTrackCommand) { $0.skipForward(usesChapterPreference: true) }
        addRemoteTarget(center.previousTrackCommand) { $0.skipBackward(usesChapterPreference: true) }
    }

    private func addRemoteTarget(_ command: MPRemoteCommand, action: @escaping @MainActor (ReaderSpeechController) -> Void) {
        let target = command.addTarget { [weak self] _ in
            guard self != nil else { return .noSuchContent }
            Task { @MainActor [weak self] in
                guard let self, self.audioSessionActive else { return }
                action(self)
            }
            return .success
        }
        remoteCommandTargets.append((command, target))
    }

    func nextSegment() {
        guard isSpeaking || isPaused else { return }
        skipForward(usesChapterPreference: false)
    }

    func previousSegment() {
        guard isSpeaking || isPaused else { return }
        skipBackward(usesChapterPreference: false)
    }

    private func skipForward(usesChapterPreference: Bool) {
        if usesChapterPreference && mediaButtonPerNext {
            onNextChapter?()
        } else if !castParts.isEmpty && castParts.indices.contains(castIndex + 1) {
            moveCast(to: castIndex + 1)
        } else if synthesisSegmentIndex + 1 < synthesisSegments.count {
            stopCurrentSynthesisPlayback()
            synthesisSegmentIndex += 1
            playCurrentSynthesisSegment()
        } else {
            onNextChapter?()
        }
    }

    private func skipBackward(usesChapterPreference: Bool) {
        if usesChapterPreference && mediaButtonPerNext {
            onPreviousChapter?()
        } else if !castParts.isEmpty && castIndex > 0 {
            moveCast(to: castIndex - 1)
        } else if synthesisSegmentIndex > 0 {
            stopCurrentSynthesisPlayback()
            synthesisSegmentIndex -= 1
            playCurrentSynthesisSegment()
        } else {
            onPreviousChapter?()
        }
    }

    private func stopCurrentSynthesisPlayback() {
        audioPlayer?.stop()
        audioPlayer = nil
        synthesisTask?.cancel()
        synthesisTask = nil
    }

    private func updateNowPlaying() {
        guard audioSessionActive, !preview else { return }
        guard isSpeaking || isPaused else {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            return
        }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: chapterTitle,
            MPMediaItemPropertyAlbumTitle: bookName,
            MPMediaItemPropertyArtist: author,
            MPNowPlayingInfoPropertyPlaybackRate: isSpeaking ? 1 : 0
        ]
        if let player = audioPlayer, player.duration > 0 {
            info[MPMediaItemPropertyPlaybackDuration] = player.duration
            info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = player.currentTime
        } else {
            let total = max(castParts.count, synthesisSegments.count)
            let current = currentSegmentIndex
            if total > 0 {
                info[MPMediaItemPropertyPlaybackDuration] = Double(total)
                info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = Double(min(current, total))
            }
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    private func synthesis(of index: Int) -> Task<Data, Error> {
        let text = synthesisSegments[index], voice = synthesisVoice, pacing = pacing
        // A page can end in the middle of a paragraph.
        let trailing = readByPage ? nil : pacing.pause(after: text, before: nil, startsParagraph: true)
        return Task { [synthesize] in try await synthesize(text, voice, pacing, trailing) }
    }

    private func playCurrentSynthesisSegment() {
        guard synthesisSegments.indices.contains(synthesisSegmentIndex) else {
            finishNaturally()
            return
        }
        let index = synthesisSegmentIndex
        interruptionCoordinator.didStartPlaying()
        isSpeaking = true
        isPaused = false
        currentSegmentIndex = index

        let audio = synthesisPrefetch.removeValue(forKey: index) ?? synthesis(of: index)
        let upcoming = index + 1..<index + 1 + Self.lookahead
        for stale in synthesisPrefetch.keys.filter({ !upcoming.contains($0) }) {
            synthesisPrefetch.removeValue(forKey: stale)?.cancel()
        }

        synthesisTask?.cancel()
        synthesisTask = Task { [weak self] in
            do {
                let data = try await withTaskCancellationHandler {
                    try await audio.value
                } onCancel: { audio.cancel() }
                try Task.checkCancellation()
                guard let self, !self.enforceSleepTimerIfExpired() else { return }
                try self.playBufferedAudio(data)
                self.isPaused = false
                self.updateNowPlaying()
                if !self.isSpeaking { throw CocoaError(.fileReadCorruptFile) }
                for next in upcoming where self.synthesisSegments.indices.contains(next) && self.synthesisPrefetch[next] == nil {
                    self.synthesisPrefetch[next] = self.synthesis(of: next)
                }
            } catch {
                guard !Task.isCancelled, let self else { return }
                self.fail(error.localizedDescription)
            }
        }
    }

    private func fail(_ message: String) {
        errorMessage = message
        stop()
    }

    private func playBufferedAudio(_ data: Data) throws {
        let player = try AVAudioPlayer(data: data)
        player.muteInSimulator()
        player.delegate = self
        player.prepareToPlay()
        audioPlayer = player
        isSpeaking = player.play()
        if isSpeaking { endContinuationBackgroundTask() }
    }

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        guard audioPlayer === player else { return }
        audioPlayer = nil
        guard !enforceSleepTimerIfExpired() else { return }
        guard flag else { fail("朗读音频播放失败"); return }
        if !castParts.isEmpty { finishCastPart(); return }
        synthesisSegmentIndex += 1
        playCurrentSynthesisSegment()
    }

    private func finishNaturally() {
        guard !enforceSleepTimerIfExpired() else { return }
        guard continuesAcrossChapters, let onPlaybackUnitFinished else { stop(); return }
        restartWhenReady(onPlaybackUnitFinished)
    }
}

// A cast shares the session, interruption handling and chapter callbacks with
// single-voice playback. The queue index is never a paragraph index.
extension ReaderSpeechController {
    func speakCast(_ parts: [CastPart], from offset: Int, continues: Bool = true, namesSpeakers: Bool = true) {
        guard !parts.isEmpty else { stop(); return }
        clearPlayback()
        errorMessage = nil
        if !audioSessionActive { activateAudioSession() }
        continuesAcrossChapters = continues
        self.namesSpeakers = namesSpeakers
        castParts = parts
        castIndex = parts.lastIndex { $0.line.offset <= offset } ?? 0
        let line = parts[castIndex].line
        if offset >= line.offset + line.text.utf16.count && parts.indices.contains(castIndex + 1) {
            castIndex += 1
        }
        playCastPart()
    }

    private func announceSpeaker(of part: CastPart) {
        guard namesSpeakers else {
            cuedSpeaker = nil
            speakerCue = nil
            return
        }
        guard cuedSpeaker?.role != part.line.role || cuedSpeaker?.voice != part.voice else { return }
        cuedSpeaker = (part.line.role, part.voice)
        speakerCueCount += 1
        let name = part.line.role == .dialogue ? "对白" : part.line.role.label
        speakerCue = SpeakerCue(id: speakerCueCount, text: "\(part.voice.name)(\(name))")
    }

    /// Seconds until the voice reaches this share of the current sentence, or nil before its sound is ready.
    func timeUntilSpoken(_ share: Double) -> TimeInterval? {
        guard castParts.indices.contains(castIndex), let audioPlayer else { return nil }
        let speech = max(audioPlayer.duration - pause(afterPart: castIndex), 0)
        return speech * share - audioPlayer.currentTime
    }

    private func moveCast(to index: Int) {
        audioPlayer?.stop()
        audioPlayer = nil
        castRequest?.cancel()
        castRequest = nil
        castIndex = index
        playCastPart()
    }

    private func finishCastPart() {
        guard castParts.indices.contains(castIndex + 1) else { finishNaturally(); return }
        if isPaused {
            castIndex += 1
        } else { moveCast(to: castIndex + 1) }
    }

    private func pause(afterPart index: Int) -> TimeInterval {
        let line = castParts[index].line
        guard castParts.indices.contains(index + 1) else { return pacing.pause(after: line.text, before: nil) }
        let next = castParts[index + 1].line
        return pacing.pause(after: line.text, before: next.text, changesSpeaker: next.role != line.role,
                            startsParagraph: next.startsParagraph)
    }

    /// Reusing the prepared player avoids reopening a decoder at each change of
    /// speaker.
    @MainActor private final class PreparedVoice {
        let player: AVAudioPlayer

        init(data: Data) throws {
            player = try AVAudioPlayer(data: data)
            player.muteInSimulator()
            guard player.prepareToPlay() else { throw CocoaError(.fileReadCorruptFile) }
        }
    }

    private func prepareVoice(at index: Int) -> Task<PreparedVoice, Error> {
        let part = castParts[index], pacing = pacing, trailing = pause(afterPart: index)
        return Task { [synthesize] in
            let bytes = try await synthesize(part.line.text, part.voice, pacing, trailing)
            try Task.checkCancellation()
            return try PreparedVoice(data: bytes)
        }
    }

    private func prepareFollowingPart() {
        for next in castIndex + 1...castIndex + Self.lookahead {
            guard castParts.indices.contains(next) else { return }
            if castPrefetch[next] == nil { castPrefetch[next] = prepareVoice(at: next) }
        }
    }

    private func playCastPart() {
        guard castParts.indices.contains(castIndex) else { stop(); return }
        let part = castParts[castIndex]
        let prepared = castPrefetch.removeValue(forKey: castIndex)
        for stale in castPrefetch.keys where stale < castIndex || stale > castIndex + Self.lookahead {
            castPrefetch[stale]?.cancel()
            castPrefetch[stale] = nil
        }
        interruptionCoordinator.didStartPlaying()
        isSpeaking = true
        isPaused = false
        speaker = namesSpeakers ? part.line.role.label : nil
        castPosition = part.line.offset
        currentSegmentIndex = castIndex
        beginContinuationBackgroundTask()
        let audio = prepared ?? prepareVoice(at: castIndex)
        castRequest = Task { [weak self] in
            do {
                let prepared = try await withTaskCancellationHandler {
                    try await audio.value
                } onCancel: { audio.cancel() }
                try Task.checkCancellation()
                guard let self, !self.enforceSleepTimerIfExpired() else { return }
                let player = prepared.player
                player.delegate = self
                audioPlayer = player
                guard player.play() else { throw CocoaError(.fileReadCorruptFile) }
                announceSpeaker(of: part)
                endContinuationBackgroundTask()
                updateNowPlaying()
                prepareFollowingPart()
            } catch {
                guard !Task.isCancelled, let self else { return }
                fail(error.localizedDescription)
            }
        }
    }
}

private extension AVAudioPlayer {
    /// The simulator plays through the Mac's speakers, so tests there stay silent.
    func muteInSimulator() {
        #if targetEnvironment(simulator)
        volume = 0
        #endif
    }
}
