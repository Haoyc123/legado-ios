import Foundation
import Testing
@testable import LegadoCore

struct SpeechClausesTests {
    @Test func quotationsAndSentencesBecomeSeparateClauses() {
        #expect(SpeechClauses.split("他推开门。她问：“你怎么还不睡？”没有人回答！") == ["他推开门。", "她问：", "“你怎么还不睡？”", "没有人回答！"])
        #expect(SpeechClauses.split("“走吧，”他说。") == ["“走吧，”", "他说。"])
        #expect(SpeechClauses.split("“天黑了。快走！”") == ["“天黑了。", "快走！”"])
        #expect(SpeechClauses.split("「先吃飯。」他說。") == ["「先吃飯。」", "他說。"])
    }

    @Test func quotedTermsStayInsideTheirSentence() {
        #expect(SpeechClauses.split("她把“自由”写在纸上。") == ["她把“自由”写在纸上。"])
        #expect(SpeechClauses.split("“梦想”是个好词。") == ["“梦想”是个好词。"])
    }

    @Test func repeatedMarksCloseOneClauseAndBareMarksAreDropped() {
        #expect(SpeechClauses.split("真的吗？！我……不知道...算了。") == ["真的吗？！", "我……", "不知道...", "算了。"])
        #expect(SpeechClauses.split("“……”\n。\n——") == [])
        #expect(SpeechClauses.split("") == [])
    }

    @Test func linesWithoutPunctuationAreSeparated() {
        #expect(SpeechClauses.split("第三章 渡口\n雨停了") == ["第三章 渡口", "雨停了"])
        #expect(SpeechClauses.split("圆周率是3.14左右。") == ["圆周率是3.14左右。"])
    }

    @Test func onlyOverlongSentencesAreCutAtTheLastComma() {
        let short = String(repeating: "风", count: 60) + "，" + String(repeating: "雨", count: 30) + "。"
        #expect(SpeechClauses.split(short) == [short])
        let first = String(repeating: "风", count: 40) + "，" + String(repeating: "雨", count: 40) + "，"
        let second = String(repeating: "雪", count: 50) + "。"
        #expect(SpeechClauses.split(first + second) == [first, second])
        let unbroken = String(repeating: "山", count: 250)
        #expect(SpeechClauses.split(unbroken).map(\.count) == [100, 100, 50])
        #expect(SpeechClauses.split(String(repeating: "山", count: 100) + "。”").count == 1)
    }

    @Test func pausesFollowTheMarkAndWhatComesNext() {
        let pacing = SpeechPacing()
        #expect(pacing.pause(after: "他推开门。", before: "天亮了。") == 0.6)
        #expect(pacing.pause(after: "“快走！”", before: "“好。”") == 0.6)
        #expect(pacing.pause(after: "“走吧，”", before: "他说。") == 0.3)
        #expect(pacing.pause(after: "她问：", before: "“你是谁？”", changesSpeaker: true) == 0.4)
        #expect(pacing.pause(after: "她喊", before: "“走！”", changesSpeaker: true) == 0.4)
        #expect(pacing.pause(after: "“你是谁？”", before: "没有人回答。", changesSpeaker: true) == 0.6)
        #expect(pacing.pause(after: "“走吧，”", before: "他说。", changesSpeaker: true) == 0.6)
        #expect(pacing.pause(after: "天亮了。", before: "“走吧。”", changesSpeaker: true, startsParagraph: true) == 0.9)
        #expect(pacing.pause(after: "第三章 渡口", before: "雨停了。", startsParagraph: true) == 0.9)
        #expect(pacing.pause(after: "天亮了。", before: nil) == 0.6)
        #expect(pacing.pause(after: "他慢慢地", before: nil) == 0.3)
    }

    @Test func phrasesEndAtCommasWithoutLeavingALoneCharacter() {
        #expect(SpeechClauses.phrases("小船靠岸时，天刚刚亮，雨停了。") == ["小船靠岸时，", "天刚刚亮，", "雨停了。"])
        #expect(SpeechClauses.phrases("是，我知道。") == ["是，我知道。"])
        #expect(SpeechClauses.phrases("我不去，你。") == ["我不去，你。"])
        #expect(SpeechClauses.phrases("风，花，雪，月。") == ["风，花，", "雪，月。"])
        #expect(SpeechClauses.phrases("没有逗号。") == ["没有逗号。"])
    }

    @Test func pacingIsStoredAndKeptInRange() throws {
        let suite = "pacing-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(SpeechPacing.stored(in: defaults) == SpeechPacing())
        var pacing = SpeechPacing()
        pacing.speed = 0.7
        pacing.comma = 0
        pacing.store(in: defaults)
        #expect(SpeechPacing.stored(in: defaults) == pacing)
        defaults.set(9, forKey: SpeechPacing.Field.speed.rawValue)
        #expect(SpeechPacing.stored(in: defaults).speed == 1.5)
        // Values saved before one decimal was the rule.
        defaults.set(0.85, forKey: SpeechPacing.Field.speed.rawValue)
        defaults.set(0.25, forKey: SpeechPacing.Field.comma.rawValue)
        #expect(SpeechPacing.stored(in: defaults).speed == 0.8)
        #expect(SpeechPacing.stored(in: defaults).comma == 0.3)
    }

    @Test func linesKnowWhereAParagraphStarts() {
        let lines = DialogueScript(text: "雨停了。天亮了。\n　　林安说：“走吧。别回头！”\n“好。”").lines(clauses: { _ in true })
        #expect(lines.map(\.text) == ["雨停了。", "天亮了。", "林安说：", "“走吧。", "别回头！”", "“好。”"])
        #expect(lines.map(\.startsParagraph) == [false, false, true, false, false, true])
    }

    @Test func selectedRolesAreDividedWithSourceOffsets() {
        let text = "雨停了。天亮了。\n林安说：“走吧。别回头！”"
        let script = DialogueScript(text: text)
        let lines = script.lines(clauses: { $0 != .narration })
        #expect(lines.map(\.text) == ["雨停了。天亮了。", "林安说：", "“走吧。", "别回头！”"])
        #expect(lines.map(\.offset) == ["雨停了", "林安说", "“走吧", "别回头"].map { (text as NSString).range(of: $0).location })
        #expect(lines.last?.role == .named("林安"))
        #expect(script.lines(clauses: { _ in true }).map(\.text).joined() == text.replacingOccurrences(of: "\n", with: ""))
    }
}
