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
