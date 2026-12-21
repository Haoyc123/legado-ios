import Foundation

/// Splits prose into the short clauses an offline voice reads one at a time, each
/// followed by a fixed pause. Quoted speech stands alone, sentences end at their
/// final mark, and only an overlong sentence is cut again at a comma.
enum SpeechClauses {
    static let pause: TimeInterval = 0.3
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
