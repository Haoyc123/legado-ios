import Foundation

/// How fast an offline voice speaks and how long it rests, in seconds. The rests
/// do not scale with the speed.
struct SpeechPacing: Equatable, Sendable {
    var speed = 0.85
    var sentence = 0.6
    /// Zero leaves commas to the model instead of reading the parts separately.
    var comma = 0.25
    /// Between “她问：” and the words it introduces.
    var quotation = 0.4
    var speaker = 0.7
    var paragraph = 0.9

    /// One short rest after every sentence, for voices without their own settings.
    static let uniform = Self(speed: 1, sentence: 0.3, comma: 0, quotation: 0.3, speaker: 0.3, paragraph: 0.3)

    enum Field: String, CaseIterable {
        case speed = "zhLLSpeed"
        case sentence = "zhLLSentencePause"
        case comma = "zhLLCommaPause"
        case quotation = "zhLLQuotationPause"
        case speaker = "zhLLSpeakerPause"
        case paragraph = "zhLLParagraphPause"

        var path: WritableKeyPath<SpeechPacing, Double> {
            switch self {
            case .speed: \.speed
            case .sentence: \.sentence
            case .comma: \.comma
            case .quotation: \.quotation
            case .speaker: \.speaker
            case .paragraph: \.paragraph
            }
        }

        var range: ClosedRange<Double> { self == .speed ? 0.5...1.5 : 0...2 }
    }

    static func stored(in defaults: UserDefaults = .standard) -> Self {
        var pacing = Self()
        for field in Field.allCases {
            guard let value = (defaults.object(forKey: field.rawValue) as? NSNumber)?.doubleValue, value.isFinite else { continue }
            pacing[keyPath: field.path] = min(max(value, field.range.lowerBound), field.range.upperBound)
        }
        return pacing
    }

    func store(in defaults: UserDefaults = .standard) {
        for field in Field.allCases { defaults.set(self[keyPath: field.path], forKey: field.rawValue) }
    }

    /// The rest between a clause and the one read after it. A quotation keeps its
    /// own rest although the speaker changes; otherwise the longest one applies.
    func pause(after clause: String, before next: String?, changesSpeaker: Bool = false, startsParagraph: Bool = false) -> TimeInterval {
        let ending = SpeechClauses.ending(of: clause)
        if startsParagraph { return max(paragraph, sentence, changesSpeaker ? speaker : 0) }
        if ending != .sentence, !SpeechClauses.closesQuotation(clause), let next, SpeechClauses.opensQuotation(next) {
            return quotation
        }
        // Without a mark before the end, a page break has cut the sentence.
        let isUnfinished = ending == .comma || (ending == .none && next == nil)
        let rest = isUnfinished ? (comma > 0 ? comma : min(sentence, 0.3)) : sentence
        return changesSpeaker ? max(rest, speaker) : rest
    }
}

/// Splits prose into the short clauses an offline voice reads one at a time, each
/// followed by a pause. Quoted speech stands alone, sentences end at their
/// final mark, and only an overlong sentence is cut again at a comma.
enum SpeechClauses {
    private static let limit = 100
    private static let finals: Set<Character> = ["。", "！", "？", "…", "!", "?"]
    private static let commas: Set<Character> = ["，", "；", "、", "：", "~", "～", ",", ";"]
    private static let closing: Set<Character> = ["”", "’", "」", "』", "）", "》", "】", ")", "\""]
    private static let quotation = try! NSRegularExpression(
        pattern: #"“[^“”\n]+?[-—。！？，、’；…~;'.!?]”|「[^「」\n]+?[-—。！？，、』；…~;'.!?]」"#
    )

    static func split(_ text: String) -> [String] {
        var clauses: [String] = []
        var remaining = text[...]
        while !remaining.isEmpty {
            let cut = end(in: remaining)
            let clause = remaining[..<cut].trimmingCharacters(in: .whitespacesAndNewlines)
            if isSpoken(clause) { clauses.append(clause) }
            remaining = remaining[cut...]
        }
        return clauses
    }

    enum Ending { case sentence, comma, none }

    static func ending(of clause: String) -> Ending {
        guard let mark = clause.last(where: { !closing.contains($0) && !$0.isWhitespace }) else { return .none }
        if finals.contains(mark) || clause.hasSuffix("...") { return .sentence }
        return commas.contains(mark) || mark == "—" ? .comma : .none
    }

    static func opensQuotation(_ clause: String) -> Bool {
        clause.first.map { "“「『".contains($0) } ?? false
    }

    static func closesQuotation(_ clause: String) -> Bool {
        clause.last.map { "”」』".contains($0) } ?? false
    }

    /// Divides a clause whose pauses are all written as “，”. A lone character stays
    /// with its neighbour, since the model does not read one well by itself.
    static func phrases(_ clause: String) -> [String] {
        func words(_ text: Substring) -> Int { text.reduce(0) { $0 + ($1.isLetter || $1.isNumber ? 1 : 0) } }
        var phrases: [String] = []
        var remaining = clause[...]
        var cursor = clause.startIndex
        while let comma = clause[cursor...].firstIndex(of: "，") {
            cursor = clause.index(after: comma)
            if words(remaining[..<cursor]) > 1, words(remaining[cursor...]) > 1 {
                phrases.append(String(remaining[..<cursor]))
                remaining = remaining[cursor...]
            }
        }
        return phrases + [String(remaining)]
    }

    static func isSpoken(_ text: some StringProtocol) -> Bool {
        text.contains { $0.isLetter || $0.isNumber || $0.isSymbol }
    }

    /// The end of the first clause. Always advances for non-empty text.
    static func end(in words: Substring) -> String.Index {
        // A paragraph never needs more than this to find its first clause.
        let horizon = words.index(words.startIndex, offsetBy: limit * 4, limitedBy: words.endIndex) ?? words.endIndex
        var region = words[..<horizon]
        if let quote = firstQuotation(in: region), quote.lowerBound > region.startIndex,
           isSpoken(region[..<quote.lowerBound]) {
            region = region[..<quote.lowerBound]
        }
        var cursor = region.startIndex
        var length = 0
        var comma: String.Index?
        while cursor < region.endIndex {
            let character = region[cursor]
            let next = region.index(after: cursor)
            if character.isNewline { return next }
            if finals.contains(character) || region[cursor...].hasPrefix("...") {
                var end = next
                while end < words.endIndex, finals.contains(words[end]) || closing.contains(words[end]) || words[end] == "." {
                    words.formIndex(after: &end)
                }
                return end
            }
            length += 1
            if commas.contains(character) {
                comma = next
                while let end = comma, end < words.endIndex, closing.contains(words[end]) { comma = words.index(after: end) }
            }
            // “走吧，”他说 ends the quotation without a final mark.
            if (character == "”" || character == "」"), let quote = firstQuotation(in: region), quote.upperBound == next {
                return next
            }
            if length >= limit, next < region.endIndex {
                if let comma { return comma }
                // Keep closing marks with the words they follow.
                var end = next
                while end < words.endIndex, finals.contains(words[end]) || closing.contains(words[end]) {
                    words.formIndex(after: &end)
                }
                return end
            }
            cursor = next
        }
        return region.endIndex
    }

    private static func firstQuotation(in text: Substring) -> Range<String.Index>? {
        guard text.contains(where: { $0 == "”" || $0 == "」" }) else { return nil }
        let source = String(text)
        guard let match = quotation.firstMatch(in: source, range: NSRange(source.startIndex..., in: source)),
              let range = Range(match.range, in: source) else { return nil }
        let lower = source.distance(from: source.startIndex, to: range.lowerBound)
        let count = source.distance(from: range.lowerBound, to: range.upperBound)
        let start = text.index(text.startIndex, offsetBy: lower)
        return start..<text.index(start, offsetBy: count)
    }
}
