import Combine
import CryptoKit
import XCTest
@testable import Legado

@MainActor
final class ReaderSpeechControllerTests: XCTestCase {
    func testCastPersistsPerBookAndPinsCorrectionsToExactChapterContent() async throws {
        let suite = "cast-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let book = Book(bookUrl: "https://book.test/1", name: "山河", origin: "https://book.test")
        let chapter = "山谷里下起了雨。\n“别走。”"
        let cast = ReaderCast(defaults: defaults)
        cast.open(book)
        cast.setEnabled(true)
        cast.add("林秋", aliases: ["阿秋"])
        cast.assign(.suyingxue, to: .named("林秋"))
        await cast.prepare(content: chapter, chapter: "1")
        let cue = try XCTUnwrap(cast.script?.cues.last)
        cast.correct(.named("林秋"), for: cue)
        let restored = ReaderCast(defaults: defaults)
        restored.open(book)
        XCTAssertEqual(restored.profile, cast.profile)
        XCTAssertNotEqual(restored.profile.voice(for: .narration), restored.profile.voice(for: .dialogue))
        await restored.prepare(content: chapter, chapter: "1")
        let parts = restored.parts(range: nil)
        XCTAssertEqual(parts.last?.line.role, .named("林秋"))
        XCTAssertEqual(parts.last?.voice, .suyingxue)
        XCTAssertEqual(restored.profile.aliases["阿秋"], "林秋")
        await restored.prepare(content: chapter, chapter: "2")
        XCTAssertTrue(restored.overrides.isEmpty)
        await restored.prepare(content: chapter + "。", chapter: "1")
        XCTAssertTrue(restored.overrides.isEmpty)
        restored.open(Book(bookUrl: "https://book.test/2", name: "山河", origin: "https://book.test"))
        XCTAssertTrue(restored.profile.enabled, "A new book starts with a cast")
        XCTAssertNil(restored.script)
        XCTAssertTrue(restored.profile.manual.isEmpty)
    }

    func testCastUsesSpeakerHintsForNewCharactersWithoutRecastingOnLaterChapters() {
        var profile = ReaderCastProfile()
        profile.allocate(names: ["林安", "周晨"], hints: ["林安": "他", "周晨": "她"])
        XCTAssertFalse(profile.voice(for: .named("林安")).isFemale)
        XCTAssertTrue(profile.voice(for: .named("周晨")).isFemale)
        let before = profile.automatic
        profile.allocate(names: ["林安", "周晨"], hints: ["林安": "她", "周晨": "他"])
        XCTAssertEqual(profile.automatic, before)
    }

    func testFirstHintReplacesAGuessedVoiceButNotOneTheReaderPicked() {
        var profile = ReaderCastProfile()
        profile.allocate(names: ["林晚", "顾沉"])
        profile.manual[.named("顾沉")] = CastVoice(.suyingxue)
        let hint = profile.voice(for: .named("林晚")).isFemale ? "他" : "她"
        profile.allocate(names: [], hints: ["林晚": hint, "顾沉": "他"])
        XCTAssertEqual(profile.voice(for: .named("林晚")).isFemale, hint == "她")
        XCTAssertEqual(profile.voice(for: .named("顾沉")), .suyingxue)
    }

    func testSpeakerTagNeverCoversTheSentence() throws {
        let height = ReaderSpeakerTag.height
        func lines(_ y: CGFloat, count: Int = 2) -> [CGRect] {
            (0..<count).map { CGRect(x: $0 == 0 ? 200 : 20, y: y + CGFloat($0) * 36, width: 150, height: 28) }
        }
        let above = try XCTUnwrap(ReaderSpeakerTag.spot(for: lines(300), top: 60, bottom: 800))
        XCTAssertEqual(above.x, 200)
        XCTAssertLessThan(above.y + height, 300)
        for y in stride(from: CGFloat(60), through: 101, by: 1) {
            let below = try XCTUnwrap(ReaderSpeakerTag.spot(for: lines(y), top: 60, bottom: 800))
            XCTAssertEqual(below.x, 20)
            XCTAssertGreaterThan(below.y, y + 36 + 28)
        }
        XCTAssertNil(ReaderSpeakerTag.spot(for: lines(60, count: 20), top: 60, bottom: 800))
        XCTAssertNil(ReaderSpeakerTag.spot(for: [], top: 60, bottom: 800))
    }

    func testCastKeepsNarratorOutOfDialogueAndHonorsManualChoice() async throws {
        let suite = "zhll-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let book = Book(bookUrl: "https://book.test/zhll", name: "渡口", origin: "https://book.test")
        let text = "雨停了。天亮了。\n林公子笑道：“走吧。别回头！”\n苏姑娘说道：“我不走。”\n“谁？”"
        let cast = ReaderCast(defaults: defaults)
        cast.open(book)
        cast.setEnabled(true)
        await cast.prepare(content: text, chapter: "1")
        XCTAssertEqual(cast.profile.voice(for: .narration), .narrator)
        let parts = cast.parts(range: nil)
        XCTAssertEqual(parts.map(\.line.text), ["雨停了。", "天亮了。", "林公子笑道：", "“走吧。", "别回头！”", "苏姑娘说道：", "“我不走。”", "“谁？”"])
        for part in parts { XCTAssertEqual(part.voice == .narrator, part.line.role == .narration) }
        XCTAssertFalse(cast.profile.voice(for: .named("林公子")).isFemale)
        XCTAssertTrue(cast.profile.voice(for: .named("苏姑娘")).isFemale)

        cast.assign(.gunian, to: .narration)
        let restored = ReaderCast(defaults: defaults)
        restored.open(book)
        XCTAssertEqual(restored.profile, cast.profile)
        XCTAssertEqual(restored.profile.voice(for: .narration), .gunian)
        cast.assign(nil, to: .narration)
        XCTAssertNil(cast.profile.choice(for: .narration))
    }

    func testNarrationReadsEachSentenceWithItsSourceOffset() {
        let text = "雨停了。天亮了。\n林公子笑道：“走吧。别回头！”"
        let parts = ReaderCast.narration(of: text, voice: .gunian, range: nil)
        XCTAssertEqual(parts.map(\.line.text).joined(), text.replacingOccurrences(of: "\n", with: ""))
        XCTAssertGreaterThan(parts.count, 3)
        for part in parts {
            XCTAssertEqual(part.voice, .gunian)
            XCTAssertEqual(part.line.role, .narration)
            let range = NSRange(location: part.line.offset, length: part.line.text.utf16.count)
            XCTAssertEqual((text as NSString).substring(with: range), part.line.text)
        }
        // Reading from the middle of a sentence keeps the sentences before it and skips only its start.
        let later = ReaderCast.narration(of: text, voice: .gunian, range: nil, startAt: 5)
        XCTAssertEqual(later.first?.line.text, "雨停了。")
        XCTAssertTrue(later.contains { $0.line.offset == 5 && $0.line.text == "亮了。" })
    }

    func testSpeedsHaveOneDecimal() throws {
        let suite = "speed-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        for (stored, speed) in [(0.85, 0.8), (1.15, 1.2), (1.3, 1.3), (0.6, 0.6)] {
            defaults.set(stored, forKey: SpeechPacing.Field.speed.rawValue)
            XCTAssertEqual(SpeechPacing.stored(in: defaults).speed, speed)
        }
    }

    func testCastSavedWithRemovedEnginesKeepsItsCharactersAndGetsOfflineVoices() throws {
        let suite = "removed-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let book = Book(bookUrl: "https://book.test/old", name: "渡口", origin: "https://book.test")
        var saved = ReaderCastProfile()
        saved.enabled = true
        saved.offlineVoices = nil
        saved.characters = ["林秋", "叶青", "周晨"]
        saved.manual = [.narration: .system("com.apple.voice", 88), .named("叶青"): .zhLL(2)]
        saved.automatic = [.dialogue: .edge("zh-CN-XiaoxiaoNeural"), .named("林秋"): .http(17, "Lin"), .named("周晨"): .offline]
        saved.corrections = ["chapter": [3: .named("林秋")]]
        // The key an earlier version wrote for this book.
        defaults.set(try JSONEncoder().encode(saved), forKey: "reader.voiceCast.v1." + DialogueScript.digest(book.bookUrl))
        let cast = ReaderCast(defaults: defaults)
        cast.open(book)
        XCTAssertTrue(cast.profile.enabled)
        XCTAssertEqual(cast.profile.characters, saved.characters)
        XCTAssertEqual(cast.profile.corrections, saved.corrections)
        XCTAssertNil(cast.profile.choice(for: .narration))
        XCTAssertEqual(cast.profile.voice(for: .narration), .narrator)
        XCTAssertEqual(cast.profile.voice(for: .named("叶青")), .fushiyu)
        for role in cast.roles.dropFirst() {
            XCTAssertNotNil(cast.profile.choice(for: role) ?? cast.profile.automatic[role]?.voice)
            XCTAssertNotEqual(cast.profile.voice(for: role), .narrator)
        }
        XCTAssertEqual(cast.profile.manual[.narration], .system("com.apple.voice", 88))
    }

    func testCastProfileFromEarlierVersionStillLoads() throws {
        let old = #"{"enabled":true,"onlineVoices":true,"manual":[],"automatic":[],"characters":["林秋"],"aliases":{},"corrections":{},"editedChapters":[]}"#
        let profile = try JSONDecoder().decode(ReaderCastProfile.self, from: Data(old.utf8))
        XCTAssertEqual(profile.characters, ["林秋"])
    }

    func testOfflineTextKeepsPausesForMarksTheModelsIgnore() {
        XCTAssertEqual(OfflineSpeechSynthesizer.pronounceable("他说：“好；行、走吧。”").text, "他说，好，行，走吧。")
        XCTAssertEqual(OfflineSpeechSynthesizer.pronounceable("——是你！").text, "是你！")
        XCTAssertEqual(OfflineSpeechSynthesizer.pronounceable("现在是10：30。").text, "现在是10:30。")
        XCTAssertEqual(OfflineSpeechSynthesizer.pronounceable("“是。”").speech, "是")
    }

    /// Set TEST_RUNNER_LEGADO_ZHLL_MODEL to a directory holding the model files.
    /// TEST_RUNNER_LEGADO_ZHLL_OUTPUT additionally saves the reading as a WAV file.
    func testZhLLReadsACastWithPausesBetweenClauses() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let path = environment["LEGADO_ZHLL_MODEL"] else {
            throw XCTSkip("Set TEST_RUNNER_LEGADO_ZHLL_MODEL to run")
        }
        let synthesizer = OfflineSpeechSynthesizer(directory: URL(fileURLWithPath: path))
        let suite = "zhll-audio-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let text = try environment["LEGADO_ZHLL_TEXT"].map { try String(contentsOfFile: $0, encoding: .utf8) }
            ?? "雨停了。\n林公子笑道：“走吧。别回头！”\n苏姑娘说道：“我不走。”"
        let cast = ReaderCast(defaults: defaults)
        cast.open(Book(bookUrl: "https://book.test/audio", name: "渡口", origin: "https://book.test"))
        cast.setEnabled(true)
        await cast.prepare(content: text, chapter: "1")
        var pcm = Data()
        let pacing = SpeechPacing()
        let parts = cast.parts(range: nil)
        for (index, part) in parts.enumerated() {
            let started = Date()
            let next = parts.indices.contains(index + 1) ? parts[index + 1].line : nil
            let pause = pacing.pause(after: part.line.text, before: next?.text, changesSpeaker: next.map { $0.role != part.line.role } ?? false,
                                     startsParagraph: next?.startsParagraph ?? false)
            let clip = try await synthesizer.audio(text: part.line.text, voice: part.voice, pacing: pacing, trailing: pause)
            let samples = clip.dropFirst(44)
            let seconds = Double(samples.count) / 32_000
            print("ZHLL \(part.line.role.label) \(part.voice) \(part.line.text) audio=\(seconds) pause=\(pause) synth=\(Date().timeIntervalSince(started))")
            XCTAssertGreaterThan(seconds, pause + 0.1)
            XCTAssertTrue(samples.suffix(Int(pause * 32_000)).allSatisfy { $0 == 0 })
            pcm.append(samples)
        }
        if let output = environment["LEGADO_ZHLL_OUTPUT"] { try pcm.write(to: URL(fileURLWithPath: output)) }
        // Words the model cannot pronounce are skipped instead of ending the reading.
        for (text, trailing) in [("Hello", 0.4), ("——", 0.4), ("OK。", 0)] {
            let clip = try await synthesizer.audio(text: text, voice: .bazong, pacing: pacing, trailing: trailing).dropFirst(44)
            XCTAssertEqual(Double(clip.count) / 32_000, max(trailing, 0.05), accuracy: 0.001)
            XCTAssertTrue(clip.allSatisfy { $0 == 0 })
        }
    }

    func testCastVoiceReuseAndCorrectionLimit() {
        var profile = ReaderCastProfile()
        profile.allocate(names: ["小林"])
        let old = profile.automatic
        XCTAssertEqual(Set(old.values).count, 3)
        profile.allocate(names: ["小田", "小林", "小张"])
        for (role, voice) in old { XCTAssertEqual(profile.voice(for: role), voice.voice) }
        for index in 0...100 { profile.correct(.dialogue, at: 42, chapter: "\(index)") }
        XCTAssertNil(profile.corrections["0"])
        XCTAssertEqual(profile.corrections.count, 100)
        profile.correct(nil, at: 42, chapter: "50")
        XCTAssertEqual(profile.editedChapters.count, 99)
    }

    func testPhrasesTakenForCharactersAreForgottenUnlessTheReaderUsedThem() {
        var profile = ReaderCastProfile()
        profile.allocate(names: ["林晚", "心中暗", "话没", "心中默念"], hints: ["心中暗": "他"])
        profile.manual[.named("心中默念")] = CastVoice(.gunian)
        profile.forgetPhrases()
        XCTAssertEqual(profile.characters, ["林晚", "心中默念"])
        XCTAssertNil(profile.automatic[.named("心中暗")])
        XCTAssertNil(profile.voiceHints?["心中暗"])
    }

    func testPlaybackOpensWithTheFirstSentenceThatBeginsOnScreen() {
        let parts = ReaderCast.narration(of: "雨停了。天亮了。\n　　林安走了。", voice: .gunian, range: nil)
        XCTAssertEqual(ReaderCast.firstSentence(of: parts, startingIn: NSRange(location: 0, length: 9)), 0)
        XCTAssertEqual(ReaderCast.firstSentence(of: parts, startingIn: NSRange(location: 2, length: 7)), 4)
        XCTAssertEqual(ReaderCast.firstSentence(of: parts, startingIn: NSRange(location: 5, length: 12)), 11)
        XCTAssertNil(ReaderCast.firstSentence(of: parts, startingIn: NSRange(location: 1, length: 2)))
    }

    func testSpeakerIsAnnouncedOnlyWhenItChanges() async throws {
        let log = SynthesisLog()
        let controller = ReaderSpeechController(synthesize: { try await log.clip($0, $1, $3) })
        defer { controller.stop() }
        let completed = expectation(description: "Finished")
        controller.onPlaybackUnitFinished = { completed.fulfill() }
        var cues: [String] = []
        let observation = controller.$speakerCue.compactMap { $0?.text }.sink { cues.append($0) }
        defer { observation.cancel() }
        let roles: [(DialogueScript.Role, ZhLLVoice)] = [
            (.narration, .bazong), (.narration, .bazong), (.named("顾沉"), .gunian), (.dialogue, .fushiyu), (.narration, .bazong)
        ]
        controller.speakCast(roles.enumerated().map { index, item in
            CastPart(line: .init(text: "第\(index)句。", role: item.0, offset: index * 5), voice: item.1)
        }, from: 0)
        await fulfillment(of: [completed], timeout: 10)
        XCTAssertEqual(cues, ["沉稳霸总(旁白)", "低沉大叔(顾沉)", "成熟姐姐(对白)", "沉稳霸总(旁白)"])
        controller.stop()
        XCTAssertNil(controller.speakerCue)
    }

    func testCastPlaysEachVoiceWithItsPauseAndContinuesOnce() async throws {
        let log = SynthesisLog()
        let controller = ReaderSpeechController(synthesize: { try await log.clip($0, $1, $3) })
        defer { controller.stop() }
        let completed = expectation(description: "Only finish after the last role")
        controller.onPlaybackUnitFinished = { completed.fulfill() }
        var speakers: [String] = []
        let observation = controller.$speaker.compactMap { $0 }.sink { speakers.append($0) }
        defer { observation.cancel() }
        let parts = [("甲", ZhLLVoice.bazong), ("乙", .fushiyu), ("甲", .bazong)].enumerated().map { index, item in
            CastPart(line: .init(text: "第\(index)句。", role: .named(item.0), offset: index * 5, startsParagraph: index == 2), voice: item.1)
        }
        controller.speakCast(parts, from: 0)
        await fulfillment(of: [completed], timeout: 10)
        XCTAssertEqual(speakers, ["甲", "乙", "甲"])
        let requests = await log.requests
        XCTAssertEqual(Set(requests.map(\.text)).count, 3)
        XCTAssertEqual(requests.count, 3)
        XCTAssertEqual(requests.first { $0.text == "第1句。" }?.voice, .fushiyu)
        let pacing = SpeechPacing.stored()
        XCTAssertEqual(requests.first { $0.text == "第0句。" }?.trailing, pacing.sentence)
        XCTAssertEqual(requests.first { $0.text == "第1句。" }?.trailing, max(pacing.paragraph, pacing.sentence))
        XCTAssertTrue(controller.awaitsContinuation)
        XCTAssertNil(controller.errorMessage)
    }

    func testCastStartsInTheMiddleOfSpeechAndTransfersVoicesButNotCorrections() async throws {
        let suite = "read-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = Book(bookUrl: "https://source.test/1", name: "山河", origin: "first")
        let second = Book(bookUrl: "https://second.test/1", name: "山河", origin: "second")
        let cast = ReaderCast(defaults: defaults)
        cast.open(first)
        cast.setEnabled(true)
        cast.assign(.gunian, to: .named("叶青"))
        let text = "风停了。\n叶青笑道：“我们一起去看日出吧。”"
        await cast.prepare(content: text, chapter: "1")
        let position = (text as NSString).range(of: "去看").location
        let parts = cast.parts(range: nil, startAt: position)
        XCTAssertEqual(parts.last?.line.offset, position)
        XCTAssertEqual(parts.last?.line.role, .named("叶青"))
        XCTAssertTrue(parts.last?.line.text.hasPrefix("去看") == true)
        let last = try XCTUnwrap(cast.script?.cues.last)
        cast.correct(.dialogue, for: last)
        ReaderCast.transfer(from: first.bookUrl, to: second.bookUrl, defaults: defaults)
        cast.open(second)
        XCTAssertTrue(cast.profile.enabled)
        XCTAssertTrue(cast.profile.corrections.isEmpty)
        XCTAssertEqual(cast.profile.voice(for: .named("叶青")), .gunian)
        cast.setEnabled(false)
        ReaderCast.transfer(from: first.bookUrl, to: second.bookUrl, defaults: defaults)
        cast.open(first)
        cast.open(second)
        XCTAssertFalse(cast.profile.enabled)
    }


    func testCastNavigationTracksTextOffsetsInsteadOfParagraphNumbers() {
        let controller = ReaderSpeechController(synthesize: hangingSynthesis)
        defer { controller.stop() }
        let parts = [0, 13, 45].map { position in
            CastPart(line: .init(text: "下午好", role: .named("角色\(position)"), offset: position),
                     voice: .bazong)
        }
        controller.speakCast(parts, from: 14)
        XCTAssertEqual(controller.speaker, "角色13")
        controller.previousSegment()
        XCTAssertEqual(controller.castPosition, 0)
        controller.nextSegment()
        controller.nextSegment()
        XCTAssertEqual(controller.castPosition, 45)
        controller.togglePlaybackPause()
        XCTAssertTrue(controller.isPaused)
        controller.togglePlaybackPause()
        XCTAssertEqual(controller.speaker, "角色45")
        controller.stop()
        XCTAssertNil(controller.castPosition)
        XCTAssertNil(controller.speaker)
    }


    func testFailedSynthesisStopsAndReportsDismissibleError() async {
        let controller = ReaderSpeechController(synthesize: { _, _, _, _ in throw OfflineSpeechSynthesizer.Failure.needsDownload })
        defer { controller.stop() }
        let failed = expectation(description: "Synthesis failed")
        let observation = controller.$errorMessage.compactMap { $0 }.sink { _ in failed.fulfill() }
        defer { observation.cancel() }

        controller.speak("朗读", voice: .bazong)
        XCTAssertTrue(controller.isSpeaking)
        await fulfillment(of: [failed], timeout: 10)

        XCTAssertFalse(controller.isSpeaking)
        XCTAssertFalse(controller.isPaused)
        XCTAssertNotNil(controller.errorMessage)
        controller.clearError()
        XCTAssertNil(controller.errorMessage)
    }

    func testStartingInMiddleOfChapterCanSkipBackToEarlierParagraphs() {
        let controller = ReaderSpeechController(synthesize: hangingSynthesis)
        defer { controller.stop() }
        var chapterChanges = 0
        controller.onPreviousChapter = { chapterChanges += 1 }
        controller.speak("第一段\n\n第二段\n第三段", voice: .bazong, startSegment: 2)
        XCTAssertEqual(controller.currentSegmentIndex, 2)
        controller.previousSegment()
        XCTAssertEqual(controller.currentSegmentIndex, 1)
        controller.previousSegment()
        XCTAssertEqual(controller.currentSegmentIndex, 0)
        XCTAssertEqual(chapterChanges, 0)
        controller.previousSegment()
        XCTAssertEqual(chapterChanges, 1)
    }

    func testChangingReadingModeWhilePausedWaitsForResumeAndHonorsStop() {
        let controller = ReaderSpeechController(synthesize: hangingSynthesis)
        defer { controller.stop() }
        controller.speak("朗读", voice: .bazong)
        controller.togglePlaybackPause()
        var restarts = 0
        controller.restartWhenReady {
            restarts += 1
            controller.speak("按页朗读", voice: .bazong)
        }
        XCTAssertTrue(controller.isPaused)
        XCTAssertEqual(restarts, 0)
        controller.togglePlaybackPause()
        XCTAssertTrue(controller.isSpeaking)
        XCTAssertEqual(restarts, 1)

        controller.togglePlaybackPause()
        controller.restartWhenReady { restarts += 1 }
        controller.stop()
        controller.togglePlaybackPause()
        XCTAssertFalse(controller.hasActivePlayback)
        XCTAssertEqual(restarts, 1)
    }

    func testPausedPreviewRemainsActiveUntilToggledOff() {
        let controller = ReaderSpeechController(synthesize: hangingSynthesis)
        defer { controller.stop() }
        controller.toggle(text: "朗读", voice: .bazong)
        controller.togglePlaybackPause()
        XCTAssertFalse(controller.isSpeaking)
        XCTAssertTrue(controller.isPaused)
        XCTAssertTrue(controller.hasActivePlayback)

        controller.toggle(text: "朗读", voice: .bazong)
        XCTAssertFalse(controller.hasActivePlayback)
    }

    func testSleepTimerCanBeSetDuringActiveSpeechPausesCleanlyAndStopsAtWallClockDeadline() {
        var now = Date(timeIntervalSince1970: 1_700_000_000)
        let controller = ReaderSpeechController(
            synthesize: hangingSynthesis,
            now: { now }
        )
        defer { controller.stop() }
        var expiredCount = 0
        controller.onSleepTimerExpired = { expiredCount += 1 }

        controller.speak("第一段\n第二段", voice: .bazong)
        XCTAssertTrue(controller.isSpeaking)
        XCTAssertEqual(controller.sleepTimerRemainingSeconds, 0)

        // Issue #49: setting a 20-minute sleep timer while speech is already active must arm immediately.
        controller.setSleepTimer(minutes: 20)
        XCTAssertEqual(controller.sleepTimerRemainingSeconds, 1200)

        now.addTimeInterval(600)
        controller.refreshSleepTimer()
        XCTAssertEqual(controller.sleepTimerRemainingSeconds, 600)
        XCTAssertTrue(controller.isSpeaking)
        XCTAssertEqual(expiredCount, 0)

        // Pausing freezes the countdown regardless of wall-clock time passed while paused.
        controller.togglePlaybackPause()
        XCTAssertTrue(controller.isPaused)
        now.addTimeInterval(3600)
        controller.refreshSleepTimer()
        XCTAssertEqual(controller.sleepTimerRemainingSeconds, 600)
        XCTAssertEqual(expiredCount, 0)

        // Resuming restores the remaining 600s deadline; jumping past it stops playback immediately.
        controller.togglePlaybackPause()
        XCTAssertTrue(controller.isSpeaking)
        XCTAssertEqual(controller.sleepTimerRemainingSeconds, 600)
        now.addTimeInterval(605)
        controller.refreshSleepTimer()
        XCTAssertFalse(controller.hasActivePlayback)
        XCTAssertEqual(controller.sleepTimerRemainingSeconds, 0)
        XCTAssertEqual(expiredCount, 1)
    }

    func testSleepTimerStrictWallClockDeadlineFiresAutomaticallyAndCancelsCleanly() async {
        let controller = ReaderSpeechController(synthesize: hangingSynthesis)
        defer { controller.stop() }
        let expired = expectation(description: "Sleep timer stopped playback at deadline")
        controller.onSleepTimerExpired = { expired.fulfill() }

        controller.speak("第一段\n第二段", voice: .bazong)
        controller.setSleepTimer(minutes: 20)
        XCTAssertEqual(controller.sleepTimerRemainingSeconds, 1200)
        controller.setSleepTimer(minutes: 0)
        XCTAssertEqual(controller.sleepTimerRemainingSeconds, 0)
        XCTAssertTrue(controller.isSpeaking)

        controller.setSleepTimer(seconds: 0.2)
        XCTAssertGreaterThan(controller.sleepTimerRemainingSeconds, 0)
        await fulfillment(of: [expired], timeout: 3)
        XCTAssertFalse(controller.hasActivePlayback)
        XCTAssertEqual(controller.sleepTimerRemainingSeconds, 0)

        XCTAssertEqual(ReaderSpeechController.formattedSleepTimerClock(seconds: 45), "00:45")
        XCTAssertEqual(ReaderSpeechController.formattedSleepTimerClock(seconds: 1200), "20:00")
        XCTAssertEqual(ReaderSpeechController.formattedSleepTimerClock(seconds: 3661), "1:01:01")
        XCTAssertEqual(ReaderSpeechController.formattedSleepTimerCaption(seconds: 45), "45 秒")
        XCTAssertEqual(ReaderSpeechController.formattedSleepTimerCaption(seconds: 1200), "20 分 00 秒")
        XCTAssertEqual(ReaderSpeechController.formattedSleepTimerCaption(seconds: 1199), "19 分 59 秒")
        XCTAssertEqual(ReaderSpeechController.formattedSleepTimerCaption(seconds: 3661), "1 小时 1 分 01 秒")
    }

    func testOfflineSynthesizerFallsBackAcrossMirrorsHandles200And206ResumeAndReportsProgress() async throws {
        let tokenData = Data("token-content".utf8)
        let modelData = Data((0..<4096).map { UInt8($0 & 0xff) })
        let files: [OfflineSpeechSynthesizer.ModelFile] = [
            .init(path: "tokens.txt", bytes: Int64(tokenData.count), checksum: sha256(tokenData)),
            .init(path: "dict/model.bin", bytes: Int64(modelData.count), checksum: sha256(modelData))
        ]
        let state = MockModelServerState(tokenData: tokenData, modelData: modelData)
        MockModelURLProtocol.state = state
        defer { MockModelURLProtocol.state = nil }

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockModelURLProtocol.self]
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("model-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let synthesizer = OfflineSpeechSynthesizer(
            directory: root.appendingPathComponent("model", isDirectory: true),
            mirrors: [
                URL(string: "https://broken.mirror.test/repo/")!,
                URL(string: "https://healthy.mirror.test/repo/")!
            ],
            files: files,
            sessionConfiguration: config
        )

        var observedStates: [OfflineSpeechSynthesizer.InstallationState] = []
        let observer = Task {
            for await item in await synthesizer.installationUpdates() {
                observedStates.append(item)
                if item == .installed { break }
            }
        }
        defer { observer.cancel() }

        try await synthesizer.install()
        _ = await observer.value

        let installed = await synthesizer.isInstalled
        XCTAssertTrue(installed)
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("model/dict/model.bin")), modelData)
        XCTAssertTrue(observedStates.contains { if case .downloading(let bytes) = $0 { return bytes > 0 }; return false })
        XCTAssertEqual(observedStates.last, .installed)
        XCTAssertTrue(state.sawRangeRequest)
    }

    func testOfflineSynthesizerAccepts200FullResponseWhenProxyIgnoresRangeHeader() async throws {
        let modelData = Data((0..<4096).map { UInt8(($0 * 7) & 0xff) })
        let files: [OfflineSpeechSynthesizer.ModelFile] = [
            .init(path: "model.bin", bytes: Int64(modelData.count), checksum: sha256(modelData))
        ]
        let state = MockModelServerState(tokenData: Data(), modelData: modelData, ignoreRangeWith200: true)
        MockModelURLProtocol.state = state
        defer { MockModelURLProtocol.state = nil }

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockModelURLProtocol.self]
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("model-200-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let synthesizer = OfflineSpeechSynthesizer(
            directory: root.appendingPathComponent("model", isDirectory: true),
            mirrors: [URL(string: "https://healthy.mirror.test/repo/")!],
            files: files,
            sessionConfiguration: config
        )

        try await synthesizer.install()
        let installed = await synthesizer.isInstalled
        XCTAssertTrue(installed)
        XCTAssertTrue(state.sawRangeRequest)
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("model/model.bin")), modelData)
    }

    func testOfflineSynthesizerCancellationResetsStateToUnavailable() async throws {
        let modelData = Data(repeating: 0x5A, count: 2048)
        let files: [OfflineSpeechSynthesizer.ModelFile] = [
            .init(path: "model.bin", bytes: Int64(modelData.count), checksum: sha256(modelData))
        ]
        let state = MockModelServerState(tokenData: Data(), modelData: modelData, stallRequests: true)
        MockModelURLProtocol.state = state
        defer { MockModelURLProtocol.state = nil }

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockModelURLProtocol.self]
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("model-cancel-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let synthesizer = OfflineSpeechSynthesizer(
            directory: root.appendingPathComponent("model", isDirectory: true),
            mirrors: [URL(string: "https://stalled.mirror.test/repo/")!],
            files: files,
            sessionConfiguration: config
        )

        let installTask = Task { try await synthesizer.install() }
        try await Task.sleep(nanoseconds: 50_000_000)
        await synthesizer.cancelInstallation()
        do {
            try await installTask.value
            XCTFail("Expected installation to be cancelled")
        } catch {
            // Cancelled cleanly.
        }
        let currentState = await synthesizer.currentInstallationState()
        XCTAssertEqual(currentState, .unavailable)
    }

    private func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

private final class MockModelServerState: @unchecked Sendable {
    private let lock = NSLock()
    let tokenData: Data
    let modelData: Data
    let stallRequests: Bool
    let ignoreRangeWith200: Bool
    private var modelAttempts = 0
    private(set) var sawRangeRequest = false

    init(tokenData: Data, modelData: Data, stallRequests: Bool = false, ignoreRangeWith200: Bool = false) {
        self.tokenData = tokenData
        self.modelData = modelData
        self.stallRequests = stallRequests
        self.ignoreRangeWith200 = ignoreRangeWith200
    }

    func nextModelAttempt(hasRange: Bool) -> Int {
        lock.lock()
        defer { lock.unlock() }
        if hasRange { sawRangeRequest = true }
        modelAttempts += 1
        return modelAttempts
    }
}

private final class MockModelURLProtocol: URLProtocol, @unchecked Sendable {
    private final class StateBox: @unchecked Sendable {
        private let lock = NSLock()
        private var value: MockModelServerState?
        var current: MockModelServerState? {
            get { lock.lock(); defer { lock.unlock() }; return value }
            set { lock.lock(); defer { lock.unlock() }; value = newValue }
        }
    }
    private static let stateBox = StateBox()
    static var state: MockModelServerState? {
        get { stateBox.current }
        set { stateBox.current = newValue }
    }
    private let cancelLock = NSLock()
    private var isCancelled = false

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let state = Self.state, let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        if state.stallRequests {
            DispatchQueue.global().asyncAfter(deadline: .now() + 5) { [weak self] in
                guard let self else { return }
                self.cancelLock.lock()
                let cancelled = self.isCancelled
                self.cancelLock.unlock()
                guard !cancelled else { return }
                self.client?.urlProtocol(self, didFailWithError: URLError(.timedOut))
            }
            return
        }
        if url.host == "broken.mirror.test" {
            let response = HTTPURLResponse(url: url, statusCode: 429, httpVersion: "HTTP/1.1", headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        if url.lastPathComponent == "tokens.txt" {
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: state.tokenData)
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        if url.lastPathComponent == "model.bin" {
            let range = request.value(forHTTPHeaderField: "Range")
            let attempt = state.nextModelAttempt(hasRange: range != nil)
            if attempt == 1 {
                // Simulate a real mid-stream connection drop after the first chunk arrives.
                let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                DispatchQueue.global().asyncAfter(deadline: .now() + 0.02) { [weak self] in
                    guard let self else { return }
                    self.client?.urlProtocol(self, didLoad: state.modelData.prefix(2048))
                    DispatchQueue.global().asyncAfter(deadline: .now() + 0.02) { [weak self] in
                        guard let self else { return }
                        self.client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost))
                    }
                }
                return
            }
            if attempt == 2, let range, range == "bytes=2048-", !state.ignoreRangeWith200 {
                let headers = ["Content-Range": "bytes 2048-\(state.modelData.count - 1)/\(state.modelData.count)"]
                let response = HTTPURLResponse(url: url, statusCode: 206, httpVersion: "HTTP/1.1", headerFields: headers)!
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: state.modelData.dropFirst(2048))
                client?.urlProtocolDidFinishLoading(self)
                return
            }
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: state.modelData)
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        let response = HTTPURLResponse(url: url, statusCode: 404, httpVersion: "HTTP/1.1", headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {
        cancelLock.lock()
        isCancelled = true
        cancelLock.unlock()
    }
}

private let hangingSynthesis: ReaderSpeechController.Synthesis = { _, _, _, _ in
    try await Task.sleep(nanoseconds: 60_000_000_000)
    return Data()
}

/// Answers each request with a short silent WAV file.
private actor SynthesisLog {
    private(set) var requests: [(text: String, voice: ZhLLVoice, trailing: TimeInterval?)] = []

    func clip(_ text: String, _ voice: ZhLLVoice, _ trailing: TimeInterval?) throws -> Data {
        requests.append((text, voice, trailing))
        let samples = 1_600
        var wave = Data()
        func append(_ value: some FixedWidthInteger) { withUnsafeBytes(of: value.littleEndian) { wave.append(contentsOf: $0) } }
        wave.append(contentsOf: "RIFF".utf8)
        append(UInt32(36 + samples * 2))
        wave.append(contentsOf: "WAVEfmt ".utf8)
        append(UInt32(16))
        append(UInt16(1))
        append(UInt16(1))
        append(UInt32(16_000))
        append(UInt32(32_000))
        append(UInt16(2))
        append(UInt16(16))
        wave.append(contentsOf: "data".utf8)
        append(UInt32(samples * 2))
        wave.append(Data(count: samples * 2))
        return wave
    }
}
