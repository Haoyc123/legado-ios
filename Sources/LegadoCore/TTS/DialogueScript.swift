import Foundation
import CryptoKit

/// Source ranges always refer to the original UTF-16 document. A page break can
/// bisect a quotation without changing the speaker on the next page.
struct DialogueScript: Sendable {
    enum Role: Hashable, Codable, Sendable {
        case narration, dialogue, named(String)

        var label: String {
            switch self {
            case .narration: "旁白"
            case .dialogue: "未识别对白"
            case .named(let name): name
            }
        }
    }

    struct Cue: Sendable, Identifiable, Equatable {
        let range: NSRange
        let role: Role
        var id: Int { range.location }
    }

    struct Line: Sendable, Equatable {
        let text: String
        let role: Role
        let offset: Int
        var startsParagraph = false
    }

    let text: String
    let fingerprint: String
    let cues: [Cue]
    let voiceHints: [String: String]
    private let units: [UInt16]
    private static let attachment: UInt16 = 0xfffc

    init(text: String, names: Set<String> = [], aliases: [String: String] = [:]) {
        self.text = text
        fingerprint = Self.digest(text)

        // Keep the source offsets intact even for relative images and legacy
        // markup with quoted options. Speech never needs to resolve an image.
        var masked = Array(text.utf16)
        if text.contains("<") {
            for span in ChapterImageMarkup.ranges(in: text) {
                let range = NSRange(span, in: text)
                for index in range.location..<NSMaxRange(range) { masked[index] = Self.attachment }
            }
        }
        units = masked
        var parser = SpeakerReader(names: names.union(aliases.keys).union(aliases.values), aliases: aliases)
        cues = parser.read(String(decoding: masked, as: UTF16.self) as NSString)
        voiceHints = parser.voiceHints
    }

    /// One narrator reads everything, so no speaker has to be found.
    init(narrating text: String) {
        self.text = text
        fingerprint = ""
        voiceHints = [:]
        var masked = Array(text.utf16)
        if text.contains("<") {
            for span in ChapterImageMarkup.ranges(in: text) {
                let range = NSRange(span, in: text)
                for index in range.location..<NSMaxRange(range) { masked[index] = Self.attachment }
            }
        }
        units = masked
        let body = text as NSString
        var paragraphs: [Cue] = []
        var location = 0
        while location < body.length {
            let range = body.lineRange(for: NSRange(location: location, length: 0))
            paragraphs.append(Cue(range: range, role: .narration))
            location = NSMaxRange(range)
        }
        cues = paragraphs
    }

    static func digest(_ string: String) -> String {
        SHA256.hash(data: Data(string.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    /// Words around speech which can stand where a name does, such as 心中暗 in “心中暗道”.
    static func isPhrase(_ name: String) -> Bool { SpeakerReader.isPhrase(name) }

    private func clipped(_ range: NSRange) -> NSRange? {
        guard range.location >= 0, range.location < units.count, range.length > 0 else { return nil }
        var start = range.location
        var end = start + min(range.length, units.count - start)
        // A stale selection can land inside a UTF-16 surrogate pair.
        if UTF16.isTrailSurrogate(units[start]) { start += 1 }
        if UTF16.isLeadSurrogate(units[end - 1]) { end -= 1 }
        return end > start ? NSRange(location: start, length: end - start) : nil
    }

    func excerpt(_ range: NSRange) -> String {
        guard let valid = clipped(range) else { return "" }
        let part = units[valid.location..<NSMaxRange(valid)]
        let speech = part.contains(Self.attachment)
            ? String(decoding: part.filter { $0 != Self.attachment }, as: UTF16.self)
            : String(decoding: part, as: UTF16.self)
        return speech.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Roles accepted by `clauses` are divided into short clauses, so an offline
    /// voice starts quickly and pauses between them.
    func lines(in selection: NSRange? = nil, overrides: [Int: Role] = [:],
               clauses: (Role) -> Bool = { _ in false }) -> [Line] {
        guard let window = clipped(selection ?? NSRange(location: 0, length: units.count)) else { return [] }
        var lower = 0, upper = cues.count
        while lower < upper {
            let mid = (lower + upper) / 2
            if NSMaxRange(cues[mid].range) <= window.location { lower = mid + 1 }
            else { upper = mid }
        }
        var lines: [Line] = []
        for cue in cues.dropFirst(lower) {
            if cue.id >= NSMaxRange(window) { break }
            var overlap = NSIntersectionRange(cue.range, window)
            while overlap.length > 0, SpeakerReader.isPadding(units[overlap.location]) {
                overlap.location += 1
                overlap.length -= 1
            }
            guard overlap.length > 0 else { continue }
            let words = excerpt(overlap)
            let role = overrides[cue.id] ?? cue.role
            let byClause = clauses(role)
            var remaining = words[...]
            var offset = overlap.location
            while !remaining.isEmpty {
                let cut = byClause ? SpeechClauses.end(in: remaining) : Self.speechBreak(in: remaining)
                let part = remaining[..<cut]
                if part.contains(where: { $0.isLetter || $0.isNumber || $0.isSymbol }) {
                    let text = cut == words.endIndex && offset == overlap.location
                        ? words : part.trimmingCharacters(in: .whitespacesAndNewlines)
                    lines.append(Line(text: text, role: role, offset: offset, startsParagraph: startsParagraph(at: offset)))
                }
                guard cut != words.endIndex else { break }
                let next = remaining[cut...].drop(while: \.isWhitespace)
                // Reconcile the visible text with the original source. A single
                // image can span thousands of UTF-16 units between spoken words.
                var consumed = remaining[..<next.startIndex].utf16.count
                while offset < NSMaxRange(overlap) {
                    if units[offset] != Self.attachment {
                        if consumed == 0 { break }
                        consumed -= 1
                    }
                    offset += 1
                }
                remaining = next
            }
        }
        return lines
    }

    private func startsParagraph(at offset: Int) -> Bool {
        var index = offset
        while index > 0 {
            index -= 1
            let unit = units[index]
            if unit == 10 || unit == 13 || unit == 0x2029 { return true }
            guard unit == Self.attachment || UnicodeScalar(unit).map(CharacterSet.whitespaces.contains) == true else { return false }
        }
        return false
    }

    /// Keep network requests short without changing the identity of a cue.
    /// Character indices keep combining marks, flags and ZWJ emoji together.
    private static func speechBreak(in words: Substring) -> String.Index {
        let limit = 240
        guard let hard = words.index(words.startIndex, offsetBy: limit, limitedBy: words.endIndex),
              hard != words.endIndex else { return words.endIndex }
        let window = words[words.index(words.startIndex, offsetBy: limit / 3)..<hard]
        let finalMarks = "。！？!?…."
        let pauses = "，、；：,;:"
        let closing = "”’」』）》】)\""
        let mark = window.lastIndex { finalMarks.contains($0) }
            ?? window.lastIndex { pauses.contains($0) }
            ?? window.lastIndex(where: \.isWhitespace)
        var cut = mark.map { words.index(after: $0) } ?? hard
        while cut < hard, closing.contains(words[cut]) || finalMarks.contains(words[cut]) {
            words.formIndex(after: &cut)
        }
        // Leave a word with punctuation which would otherwise be stranded.
        if cut == hard, closing.contains(words[hard]) || finalMarks.contains(words[hard]) {
            repeat { words.formIndex(before: &cut) }
            while cut > window.startIndex && (closing.contains(words[cut]) || finalMarks.contains(words[cut]))
        }
        return cut
    }
}

private struct SpeakerReader {
    typealias Role = DialogueScript.Role
    private static let openers: [unichar: unichar] = [
        0x201c: 0x201d, 0x2018: 0x2019, 0x300c: 0x300d, 0x300e: 0x300f, 34: 34, 0xff02: 0xff02
    ]
    private static let padding = CharacterSet.whitespacesAndNewlines.union(.init(charactersIn: "\u{fffc}"))
    private static let stops = CharacterSet(charactersIn: "，。！？；：、,.:!?;…—\t\n\r”」』“「『‘’\"")
    private static let header = try! NSRegularExpression(pattern: #"""
        ^(?: 第\s*[\d零〇一二三四五六七八九十百千万两]+\s*[章节卷回部篇集話话]
           | 卷[\d一二三四五六七八九十]+ | (?i:chapter\s+\d+)
           | (?:序章|楔子|尾声|後記|后记|番外)(?:\s|[：:]|$) )
        """#, options: .allowCommentsAndWhitespace)
    private static let speech = try! NSRegularExpression(pattern: #"""
        (?: 苦笑|冷笑|微笑|大笑|轻轻|不禁|忽然|突然|微微|冷冷|低声|小声|轻声|大声|沉声|厉声|高声|柔声|缓缓|平静|淡淡|轻笑|笑着
          | 开口|继续|连忙|急忙|随口|接着|又|也|忙|便|才|只|地|着|笑|喊|问|答|怒|叹|反|追|回|叫|喝|低|惊
          | 补充|抢先|忍不住|压低声音|轻|厉|冷|急|忙不迭|輕聲|低聲|笑著 ){0,5}
        (?: 询问|回答|说道|问道|答道|笑道|喊道|叹道|说完|开口|说|问|道|喊|答|叫|吼|喝|嚷|嘀咕|解释|提醒|呢喃
          | 低语|回应|反驳|打断|叹息|表示|命令|嘱咐|吩咐|喊着|问着|說|問|說道|問道|說著|說着|说着|回答道
          | 低语道|解释道|补充道|喃喃道|喃喃自语|开口道|喊了声|应道|应声|应了一声|回应道|嘟囔道|嘱咐道
          | 开玩笑道|反驳道|提醒道|吩咐道|安慰道|安慰|劝道|嘀咕道|喝道|應道|嘆道 )$
        """#, options: .allowCommentsAndWhitespace)
    private static let action = try! NSRegularExpression(pattern: #"""
        (?: 微微|轻轻|连忙|又|也|咧嘴 )?
        (?: 笑了笑|笑了|苦笑|轻笑|一笑|微笑|抿嘴|摆了摆手|挥了挥手|摇了摇头|摇摇头|点了点头|点点头|抬起头
          | 低下头|抬头|低头|转过身|转身|皱眉|皱了皱眉|皱起眉头|皱起眉|叹了口气|叹气|看了他一眼|看了她一眼|点头|摇头|回头
          | 起身|沉默片刻|顿了顿|停了停|冷哼一声|一愣|一怔|愣了愣|咬牙|咳嗽一声|笑出声|點頭|搖頭 )(?:后|着|道)?$
        """#, options: .allowCommentsAndWhitespace)
    private static let nonNames: Set<String> = [
        "有人","众人","所有人","两人","他们","她们","我们","你们","大家","对方","有人在","有人又","没有人",
        "这时","此时","这才","突然","然后","于是","只见","只听","只好","心里","心中","有人说","似乎","声音",
        "其实","接着","这样","那样","一句话","一句","一声","轻声","低声","大声","抬头","回头","点头","摇头",
        "沉默","不禁","只是","但是","如果","怎么","应该","正在","继续","终于","连忙","连连","缓缓","笑着",
        "刚才","刚刚","那人","那个人","男人","女人","少年","少女","开口","看到","什么","只有","自己","一边",
        "这里","时间","日期","地点","作者","正文","提示","注释","注意","说明","目录","手机","电话","短信","消息",
        "说话","说着","声音传来","突然间","传来","门外","屋里","想起","不知","知道","听到","听见","听说",
        "如下","比如","例如","来源","标题","书名","本章","本书","系统","公告","备注","关键字","关键词","简介","旁白","场景"
    ]
    /// What follows the subject in 林晚心中暗道 and 林晚话没说完. A single 默 may end a name.
    private static let innerSpeech = try! NSRegularExpression(pattern: #"""
        (?: 的?(?:心中|心里|心裡|心下|心头|心頭|心底|心内|心內|口中|口里|嘴里|嘴裡|嘴上|嘴中)
              (?:暗自|暗暗|默默|默念|默想|暗想|暗|默|想|又|也|不由|不禁)*
          | 心想|暗自|暗暗|默默|默念|暗想|暗忖|暗
          | 的?[话話](?:音|还|還|都|刚|剛|才|没|沒|未|一)* )$
        """#, options: .allowCommentsAndWhitespace)
    private static let phrase = try! NSRegularExpression(pattern: #"""
        ^(?: [话話] | 心[中里裡下头頭底内內想道说說念] | 口[中里] | 嘴[里裡上中] | 脑[中里海] | 眼[中里]
           | 暗[自暗中想叹嘆骂罵忖笑喜道] | 默[默念想] )
        """#, options: .allowCommentsAndWhitespace)
    private var names: Set<String>
    private let aliases: [String: String]
    private var recent: [String] = []
    private var lastLine = -10
    private var byPronoun: [String: String] = [:]
    private(set) var voiceHints: [String: String] = [:]
    private var conflictingHints: Set<String> = []
    private var unambiguousSpeaker: String?
    private static let titles: [String: String] = [
        "女士": "她", "小姐": "她", "姑娘": "她", "夫人": "她", "太太": "她", "公主": "她",
        "师姐": "她", "师妹": "她", "師姐": "她", "師妹": "她", "姐姐": "她", "妹妹": "她",
        "妈妈": "她", "媽媽": "她", "母亲": "她", "母親": "她", "阿姨": "她", "奶奶": "她",
        "先生": "他", "公子": "他", "少爷": "他", "少爺": "他", "王爷": "他", "王爺": "他",
        "师兄": "他", "师弟": "他", "師兄": "他", "師弟": "他", "哥哥": "他", "弟弟": "他",
        "爸爸": "他", "父亲": "他", "父親": "他", "叔叔": "他", "爷爷": "他", "爺爺": "他"
    ]
    private var quotes: [unichar] = []
    private var continuedRole = Role.dialogue
    private var nextTurn: String?

    init(names: Set<String>, aliases: [String: String]) {
        self.names = names
        self.aliases = aliases
    }

    static func isPhrase(_ name: String) -> Bool {
        phrase.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)) != nil
    }

    private static func withoutInnerSpeech(_ clause: String) -> String {
        guard let match = innerSpeech.firstMatch(in: clause, range: NSRange(clause.startIndex..., in: clause)),
              let range = Range(match.range, in: clause) else { return clause }
        return String(clause[..<range.lowerBound])
    }

    static func isPadding(_ unit: UInt16) -> Bool {
        guard let scalar = UnicodeScalar(unit) else { return false }
        return padding.contains(scalar)
    }

    private mutating func resetScene() {
        recent.removeAll()
        byPronoun.removeAll()
        unambiguousSpeaker = nil
        quotes.removeAll()
        nextTurn = nil
    }

    mutating func read(_ body: NSString) -> [DialogueScript.Cue] {
        names.formUnion(Self.recurringNames(in: body as String))
        var output: [DialogueScript.Cue] = [], location = 0, line = 0
        func emit(_ start: Int, _ end: Int, _ role: Role) {
            var from = start, to = end
            while from < to && Self.isPadding(body.character(at: from)) { from += 1 }
            while to > from && Self.isPadding(body.character(at: to - 1)) { to -= 1 }
            guard from < to else { return }
            if role == .narration, let last = output.last, last.role == role, last.id >= location {
                // Keep an inline quotation used as a title with the surrounding sentence.
                output[output.count - 1] = .init(range: NSRange(location: last.id, length: to - last.id), role: role)
            } else {
                output.append(.init(range: NSRange(location: from, length: to - from), role: role))
            }
        }

        while location < body.length {
            if Task.isCancelled { break }
            let range = body.lineRange(for: NSRange(location: location, length: 0))
            defer { location = NSMaxRange(range); line += 1 }
            var first = location, end = NSMaxRange(range)
            while first < end && Self.isPadding(body.character(at: first)) { first += 1 }
            while end > first && Self.isPadding(body.character(at: end - 1)) { end -= 1 }
            guard first < end else { resetScene(); continue }

            let prefix = body.substring(with: NSRange(location: first, length: min(36, end - first)))
            if Self.header.firstMatch(in: prefix, range: NSRange(prefix.startIndex..., in: prefix)) != nil {
                resetScene()
                emit(first, end, .narration)
                continue
            }
            if line - lastLine > 2 { recent.removeAll(); byPronoun.removeAll() }
            let carried = nextTurn
            nextTurn = nil
            var start = first, cursor = first
            if let colon = prefix.firstIndex(where: { $0 == "：" || $0 == ":" }),
               let subject = labelSubject(String(prefix[..<colon])) {
                // A fresh speaker label also lets us recover from an unmatched
                // quote in the previous paragraph.
                quotes.removeAll()
                let split = first + colon.utf16Offset(in: prefix) + 1
                var content = split
                while content < end, Self.isPadding(body.character(at: content)) { content += 1 }
                if content == end {
                    nextTurn = subject
                } else if Self.openers[body.character(at: content)] == nil {
                    // A script label governs the whole line, including quoted words within it.
                    emit(first, split, .narration)
                    emit(content, end, identify(subject, line: line, attribution: String(prefix[..<colon])) ?? .dialogue)
                    continue
                }
            }
            var continuation = !quotes.isEmpty
            if continuation, Self.openers[body.character(at: start)] == quotes.first { cursor += 1 }
            while cursor < end {
                if cursor.isMultiple(of: 4096), Task.isCancelled { return output }
                let char = body.character(at: cursor)
                if char == 34, cursor > first, body.character(at: cursor - 1) == 92 {
                    cursor += 1
                    continue
                }
                if char == quotes.last {
                    quotes.removeLast()
                    if quotes.isEmpty {
                        let role = continuation ? continuedRole : infer(body, start: start, end: cursor + 1, line: line,
                            paragraph: range, carried: start == first ? carried : nil)
                        emit(start, cursor + 1, role)
                        start = cursor + 1
                        continuation = false
                    }
                } else if let closing = Self.openers[char], quotes.count < 16 {
                    if quotes.isEmpty {
                        emit(start, cursor, .narration)
                        start = cursor
                    }
                    quotes.append(closing)
                }
                cursor += 1
            }
            if !quotes.isEmpty {
                if !continuation {
                    continuedRole = infer(body, start: start, end: end, line: line, paragraph: range, carried: start == first ? carried : nil)
                }
                emit(start, end, continuedRole)
            } else if start == first, let carried {
                emit(start, end, identify(carried, line: line) ?? .dialogue)
            } else { emit(start, end, .narration) }
        }
        learnHints(from: output.filter { $0.role == .narration }.map { body.substring(with: $0.range) })
        return output
    }

    // MARK: 他 or 她 in the narration

    /// People without a name, and thoughts or perceptions whose content may be about somebody else.
    private static let distractions = try! NSRegularExpression(pattern: #"""
        男人|女人|男子|女子|男生|女生|男孩|女孩|少年|少女|老人|老头|老者|老太|姑娘|妇人|孩子|小孩|家伙|医生|护士|师[兄弟姐妹傅父]|師[兄弟姐妹傅父]
        |[妈爸爹娘媽]|父亲|母亲|父親|母親|哥|姐|弟|妹|叔|婶|爷|奶|对方|對方|那人|有人|众人|眾人|别人|一[个個名位]人
        |他|她|想|觉得|覺得|知道|发现|發現|看到|看见|看見|只见|瞧见|听|聽|说|說|问|問|告诉|告訴|以为|以為|记得|記得|怀疑|懷疑|担心|擔心|害怕|梦见|夢見
        """#, options: .allowCommentsAndWhitespace)

    /// 林晚没有回答。她看着窗外。 tells who 她 is, as long as nobody else was mentioned in between.
    /// One stray pronoun does not decide: the other one has to be clearly rarer.
    private mutating func learnHints(from narration: [String]) {
        var votes: [String: [String: Int]] = [:]
        for paragraph in narration {
            if Task.isCancelled { return }
            var subject: String?
            // Whom each pronoun was used for so far. 母亲来了。林晚在她身边很安心，她… is still about the mother.
            var owners: [String: String] = [:]
            for clause in paragraph.components(separatedBy: Self.clauseEnds.union(Self.sentenceEnds)) {
                let words = clause.trimmingCharacters(in: Self.padding)
                guard !words.isEmpty else { continue }
                let topic = topic(of: words)
                if let topic, topic == "他" || topic == "她" {
                    if let person = subject, owners[topic, default: person] == person,
                       !["他们", "她们", "他們", "她們"].contains(where: words.contains) {
                        votes[person, default: [:]][topic, default: 0] += 1
                        owners[topic] = person
                    } else { subject = nil }
                    // Whoever else this clause mentions may be the next 他 or 她.
                    if let mark = words.range(of: topic), isDistracting(String(words[mark.upperBound...]), besides: subject) { subject = nil }
                } else if let topic {
                    let rest = words.range(of: topic).map { words.replacingCharacters(in: $0, with: "，") } ?? words
                    subject = isDistracting(rest, besides: topic) ? nil : topic
                } else if isDistracting(words, besides: subject) { subject = nil }
                for pronoun in ["他", "她"] where owners[pronoun] == nil && words.contains(pronoun) { owners[pronoun] = "" }
            }
        }
        for (subject, count) in votes {
            let name = canonical(subject)
            guard voiceHints[name] == nil, !conflictingHints.contains(name) else { continue }
            let she = count["她", default: 0], he = count["他", default: 0]
            if max(she, he) > min(she, he) * 2 { voiceHints[name] = she > he ? "她" : "他" }
        }
    }

    private func isDistracting(_ words: String, besides subject: String?) -> Bool {
        Self.distractions.firstMatch(in: words, range: NSRange(words.startIndex..., in: words)) != nil
            || names.contains { $0 != subject && words.contains($0) }
    }

    private func canonical(_ subject: String) -> String {
        var name = subject, seen = Set<String>()
        while let target = aliases[name], !target.isEmpty, seen.insert(name).inserted { name = target }
        return name
    }

    private mutating func infer(_ text: NSString, start: Int, end: Int, line: Int,
                                paragraph: NSRange, carried: String?) -> Role {
        let reported = reportedSpeaker(text, start: start, end: end, line: line, paragraph: paragraph, carried: carried)
        guard reported == .dialogue else { return reported }
        // Most speech has no reporting verb. The narration around it in the
        // same paragraph is about the speaker: “走吧。”林安站起身。
        let from = max(paragraph.location, start - 160)
        var before = text.substring(with: NSRange(location: from, length: start - from)).trimmingCharacters(in: Self.padding)
        if let quote = before.lastIndex(where: { "”」』＂\"".contains($0) }) { before = String(before[before.index(after: quote)...]) }
        let after = text.substring(with: NSRange(location: end, length: min(80, NSMaxRange(paragraph) - end))).trimmingCharacters(in: Self.padding)
        let words = text.substring(with: NSRange(location: start, length: end - start))
        let leadsIn = before.last.map { "：:，,".contains($0) } ?? false
        let subjects = leadsIn ? [subjectBefore(before)] : [subjectAfter(after), subjectBefore(before)]
        for case let subject? in subjects where !Self.addresses(subject, in: words) {
            if let role = identify(subject, line: line) { return role }
        }
        return .dialogue
    }

    /// The speaker named by a reporting verb, an action clause or the turn of a conversation.
    private mutating func reportedSpeaker(_ text: NSString, start: Int, end: Int, line: Int,
                                          paragraph: NSRange, carried: String?) -> Role {
        let left = max(paragraph.location, start - 48)
        let before = text.substring(with: NSRange(location: left, length: start - left)).trimmingCharacters(in: Self.padding)
        let after = text.substring(with: NSRange(location: end, length: min(40, NSMaxRange(paragraph) - end))).trimmingCharacters(in: Self.padding)
        let colon = before.hasSuffix("：") || before.hasSuffix(":")
        let lead = before.trimmingCharacters(in: CharacterSet(charactersIn: "：:，, "))
        let previous = lead.components(separatedBy: Self.stops)
        let last = previous.last ?? ""
        let tail = after.components(separatedBy: Self.stops).first ?? ""
        var person = speaker(in: last)
        // A reporting verb may have its subject in the preceding action clause.
        if person == "", previous.count > 1 { person = actor(in: previous[previous.count - 2]) ?? "" }
        if person == nil, colon { person = labelSubject(last) }
        if let candidate = person ?? carried ?? speaker(in: tail) {
            let attribution = person != nil ? last : (carried == nil ? tail : "")
            return identify(candidate, line: line, attribution: attribution) ?? .dialogue
        }
        if !colon, let preceding = before.last, !"。！？!?".contains(preceding) {
            if "”」』’\"＂".contains(preceding), lastLine == line, let name = recent.last { return .named(name) }
            // 他皱眉，“你又来晚了！” is speech, while 所谓，“梦想”而已 is a quoted term.
            if "，,".contains(preceding), Self.endsSentence(text, start: start, end: end) {
                if let candidate = actor(in: last), let role = identify(candidate, line: line) { return role }
                if lastLine == line, let name = recent.last { return .named(name) }
                return .dialogue
            }
            return .narration
        }
        if let candidate = actor(in: tail), let role = identify(candidate, line: line) { return role }
        if let head = after.first, head.isLetter, !colon {
            // “梦想”是… is a quoted term. “等一下！”门突然开了。 is speech.
            return Self.endsSentence(text, start: start, end: end) ? .dialogue : .narration
        }
        if before.isEmpty, recent.count == 2, line == lastLine + 1, let prior = recent.first,
           !Self.addresses(prior, in: text.substring(with: NSRange(location: start, length: end - start))) {
            return identify(prior, line: line) ?? .dialogue
        }
        return .dialogue
    }

    // MARK: Speech without a reporting verb

    private static let clauseEnds = CharacterSet(charactersIn: "，,；;：:、")
    private static let sentenceEnds = CharacterSet(charactersIn: "。！？!?…")
    /// 门外传来一个声音：“…” belongs to somebody the sentence does not name.
    private static let unseen = ["传来", "傳來", "响起", "響起"]
    private static let vague = ["有人", "众人", "眾人", "所有", "两人", "兩人", "二人", "几人", "幾人", "大家", "他们", "他們", "她们", "她們",
                                "一个", "一個", "一名", "一位", "一道", "一声", "一聲", "那人", "对方", "對方", "旁边", "旁邊", "身后", "身後"]
    /// Openings of a clause which only tells when or why the subject of the next clause speaks.
    private static let settings = ["看到", "看着", "看著", "看", "听到", "聽到", "听着", "听", "见到", "见", "見", "闻言", "聞言", "说完", "說完", "说着", "说罢",
                                   "说到", "说话", "随着", "隨著", "想到", "面对", "面對", "话音", "話音", "此时", "此刻", "这时", "這時", "望着"]
    private static let sights = ["就看到", "却看到", "便看到", "只看到", "就见", "却见", "便见", "只见", "就听到", "就听", "却听", "却发现", "就发现"]
    private static let listening = ["听到", "聽到", "听着", "听完", "听了", "察觉", "察覺", "感觉到", "感覺到"]
    private static let openings = ["只见", "只見", "却见", "就见", "此时的", "此刻的", "此时", "此刻", "这时", "這時", "忽然", "突然", "随后", "隨後", "接着", "然后", "然後",
                                   "于是", "但是", "可是", "不过", "而", "但", "可"]

    /// A known name or a pronoun which a clause is about.
    private func topic(of clause: String) -> String? {
        var words = Substring(clause.trimmingCharacters(in: Self.padding))
        while let opening = Self.openings.first(where: { words.hasPrefix($0) }), words.count > opening.count {
            words = words.dropFirst(opening.count)
        }
        guard !Self.vague.contains(where: { words.hasPrefix($0) }) else { return nil }
        for length in stride(from: min(words.count, 8), through: 1, by: -1) {
            let name = String(words.prefix(length))
            if names.contains(name) { return name }
        }
        if let first = words.first, first == "他" || first == "她" { return String(first) }
        // 松了一口气的林安 is about 林安, 看着对面的林安 is not.
        if let mark = words.range(of: "的") {
            let modifier = words[..<mark.lowerBound], rest = words[mark.upperBound...]
            if !modifier.contains(where: { "看望盯瞧见見".contains($0) }),
               !modifier.prefix(2).contains(where: { "對对向朝给給把被听聽跟和與与让讓使令".contains($0) }) {
                for length in stride(from: min(rest.count, 8), through: 2, by: -1) where names.contains(String(rest.prefix(length))) {
                    return String(rest.prefix(length))
                }
            }
        }
        return nil
    }

    private func subjectBefore(_ narration: String) -> String? {
        let sentences = narration.components(separatedBy: Self.sentenceEnds).filter { !$0.trimmingCharacters(in: Self.padding).isEmpty }
        guard let last = sentences.last, !Self.unseen.contains(where: last.contains) else { return nil }
        var pronoun: String?
        for (index, sentence) in sentences.suffix(3).reversed().enumerated() {
            // An earlier sentence only tells who 他 or 她 is.
            if index > 0, pronoun == nil { return nil }
            let clauses = sentence.components(separatedBy: Self.clauseEnds).filter { !$0.isEmpty }
            for (position, clause) in clauses.enumerated().reversed() {
                let words = clause.trimmingCharacters(in: Self.padding)
                if pronoun == nil, position == clauses.count - 1 {
                    if Self.vague.contains(where: { words.hasPrefix($0) }) { return nil }
                    // 林安正要开口，就看到叶青抬起手。“…” is said by 叶青.
                    if let sight = Self.sights.first(where: { words.hasPrefix($0) }) {
                        return topic(of: String(words.dropFirst(sight.count))).flatMap { $0 == "他" || $0 == "她" ? nil : $0 }
                    }
                }
                guard let subject = topic(of: clause) else { continue }
                if subject == "他" || subject == "她" { pronoun = pronoun ?? subject; continue }
                // 林安的话让叶青笑了。“…” is said by 叶青.
                if let mark = words.firstIndex(where: { "让讓使令".contains($0) }), let affected = topic(of: String(words[words.index(after: mark)...])) {
                    return affected
                }
                return subject
            }
        }
        // 他 alone may be anybody who was mentioned before.
        return nil
    }

    private func subjectAfter(_ narration: String) -> String? {
        guard let first = narration.first, first.isLetter else { return nil }
        let sentence = narration.components(separatedBy: Self.sentenceEnds).first ?? ""
        let clauses = sentence.components(separatedBy: Self.clauseEnds)
        guard let opening = clauses.first, !Self.unseen.contains(where: opening.contains) else { return nil }
        // “没事。”林安听到这话 is about the listener.
        guard !Self.listening.contains(where: opening.contains) || Self.settings.contains(where: { opening.hasPrefix($0) }) else { return nil }
        var subject = topic(of: opening)
        // “走吧。”林安说完转身 can name somebody for the first time.
        if subject == nil, let speech = ["说完", "說完", "说罢", "說罷", "说着", "說著"].lazy.compactMap({ opening.range(of: $0) }).first {
            let name = opening[..<speech.lowerBound].trimmingCharacters(in: Self.padding)
            if valid(name) { return name }
        }
        if subject == nil, clauses.count > 1, Self.settings.contains(where: { opening.hasPrefix($0) }) { subject = topic(of: clauses[1]) }
        return subject == "他" || subject == "她" ? nil : subject
    }

    /// Nobody calls out to themselves: “李安，快走！” is not said by 李安.
    private static func addresses(_ name: String, in words: String) -> Bool {
        guard name.count > 1 else { return false }
        var search = words.startIndex..<words.endIndex
        while let found = words.range(of: name, range: search) {
            let opens = found.lowerBound == words.startIndex || !words[words.index(before: found.lowerBound)].isLetter
            let closes = found.upperBound == words.endIndex || !words[found.upperBound].isLetter
            if opens && closes { return true }
            search = found.upperBound..<words.endIndex
        }
        return false
    }

    private static let surnames = Set("""
        赵钱孙李周吴郑王冯陈褚卫蒋沈韩杨朱秦尤许吕张孔曹严魏陶姜戚谢邹喻柏窦章苏潘葛范彭郎鲁韦昌苗凤俞柳鲍史唐薛雷贺倪汤滕殷罗毕郝邬乐傅\
        齐康伍余顾孟黄穆萧尹姚邵汪毛狄臧戴宋庞熊纪舒屈项祝董梁杜阮蓝闵贾娄颜郭梅盛林钟徐邱骆蔡田樊胡凌霍虞柯管卢莫裘缪解应丁邓洪包\
        左石崔龚程裴陆翁荀甄封芮储靳邴松段侯武刘景詹龙叶司韶黎蓟薄宿白蒲鄂索赖卓蔺屠池乔闻翟谭姬申冉桑桂牛燕冀尚温庄柴瞿阎慕连茹宦艾\
        容古易廖耿匡寇广阙欧沃蔚夏聂晁敖冷辛那简饶曾沙养鞠丰关查荆红游权盖楚赫岳帅况亢归海墨佟年洛君夜上官司徒诸葛东方南宫皇甫\
        趙錢孫吳鄭馮陳衛蔣韓楊許呂張嚴謝鄒蘇範魯韋鳳湯羅畢鄔樂齊顧黃蕭龐紀項藍閔賈婁顏鍾駱盧應鄧陸儲劉龍葉賴喬聞譚莊閻連歐聶
        """.filter { $0.isLetter })
    private static let commonWords: Set<String> = [
        "应该","應該","上面","上来","上去","上前","上次","上官","司机","东西","東西","东方","東方","南方","海面","海上","白天","白色","红色","石头",
        "牛肉","那么","那麼","那里","那裡","那些","那边","那样","那是","那个","那個","那种","那就","那天","那时","那我","那你","那他","那她","关于","关上",
        "关系","查看","简直","简单","解释","解决","解開","容易","广场","冷静","冷冷","冷笑","冷汗","温柔","温度","尚未","尚且","古怪","盖上","包括","包裹",
        "包围","管理","管他","管家","左右","左手","左边","年轻","年輕","年纪","夜晚","夜里","夜色","君子","归根","权力","游戏","红着","丰富","养着","沙发",
        "连忙","连连","连续","连同","连着","許多","许多","许久","严重","严肃","钱财","王爷","王爺","周围","周圍","周遭","张开","张口","顾不","顾着","余下",
        "余光","毕竟","畢竟","童年","龙头","项目","祝福","章节","应声","应对","司徒","乐意","黄色","黄昏","蓝色","景象","封印","程度","段时","尤其","史上",
        "盛大","纪念","田里","林子","林中","梅花","桂花","胡乱","胡说","洪水","石壁","石块","陆续","陸續","闻言","聞言","闻到","申请","贺喜","孔洞","毛孔"
    ]

    /// Strings which open clauses again and again and are followed by different words. They start with a
    /// surname, or have three letters which always appear together and do not end like a place or a thing.
    private static func recurringNames(in text: String) -> Set<String> {
        var counts: [String: Int] = [:]
        // Names called out in speech are forms of address, such as 李师兄.
        let narration = text.replacingOccurrences(of: "[“「『][^”」』]*[”」』]", with: "\n", options: .regularExpression)
        for clause in narration.components(separatedBy: stops) {
            let words = clause.trimmingCharacters(in: padding).prefix(4)
            guard words.count >= 2, words.allSatisfy(\.isLetter) else { continue }
            for length in 2...4 where words.count >= length { counts[String(words.prefix(length)), default: 0] += 1 }
        }
        var longest: [String: Int] = [:], variety: [String: Int] = [:]
        for (words, count) in counts where words.count > 2 {
            let shorter = String(words.dropLast())
            longest[shorter] = max(longest[shorter] ?? 0, count)
            variety[shorter, default: 0] += 1
        }
        return Set(counts.compactMap { name, count -> String? in
            guard count >= 3, name.count < 4, longest[name, default: 0] * 5 < count * 3, let first = name.first,
                  !commonWords.contains(String(name.prefix(2))), !nonNames.contains(name), !nonNames.contains(String(name.prefix(2))), !isPhrase(name),
                  !name.contains(where: { "的了着是在也就都又不和与把被这那他她它我你一上下中里地得说道想看听".contains($0) }) else { return nil }
            // A two-letter opening of a longer name is not a name of its own, nor 李安笑 a longer name.
            if name.count == 3, let short = counts[String(name.prefix(2))], count * 5 < short * 4 { return nil }
            if surnames.contains(first) { return name }
            return name.count == 3 && variety[name, default: 0] >= 3
                && !name.contains(where: { "门門窗房屋楼樓院山水风風雨路车車机機手脚腳头頭脸臉眼声聲音光天地时時候间間事话話心".contains($0) }) ? name : nil
        })
    }

    private static func endsSentence(_ text: NSString, start: Int, end: Int) -> Bool {
        guard end - start >= 3, let mark = UnicodeScalar(text.character(at: end - 2)) else { return false }
        return "。！？!?…".unicodeScalars.contains(mark)
    }

    private func labelSubject(_ label: String) -> String? {
        var name = label.trimmingCharacters(in: Self.padding)
        guard name.rangeOfCharacter(from: Self.stops) == nil else { return nil }
        if let opening = name.firstIndex(where: { $0 == "（" || $0 == "(" }),
           name.hasSuffix("）") || name.hasSuffix(")") {
            name = name[..<opening].trimmingCharacters(in: Self.padding)
        }
        if name.hasPrefix("【"), name.hasSuffix("】") { name = String(name.dropFirst().dropLast()) }
        if names.contains(name) { return name }
        let person = Self.withoutInnerSpeech(name)
        if person != name { return subject(in: person) }
        return speaker(in: name) ?? actor(in: name) ?? (valid(name) ? name : nil)
    }

    /// Return a subject even when it is a pronoun. An empty subject still marks
    /// reported speech, so “有人说” or “问道” cannot become a character name.
    private func speaker(in clause: String) -> String? {
        let value = clause.trimmingCharacters(in: Self.padding)
        guard let match = Self.speech.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)),
              let suffix = Range(match.range, in: value) else { return nil }
        // A known name may end with a modifier such as 笑 in 林笑道.
        var split = suffix.lowerBound
        while !names.isEmpty, split < value.endIndex {
            value.formIndex(after: &split)
            let candidate = String(value[..<split])
            if names.contains(candidate),
               Self.speech.firstMatch(in: value, options: .anchored, range: NSRange(split..., in: value)) != nil {
                return candidate
            }
        }
        let lead = String(value[..<suffix.lowerBound])
        return actor(in: lead) ?? subject(in: lead)
    }

    private func actor(in clause: String) -> String? {
        guard let match = Self.action.firstMatch(in: clause, range: NSRange(clause.startIndex..., in: clause)),
              let suffix = Range(match.range, in: clause) else { return nil }
        return subject(in: String(clause[..<suffix.lowerBound]))
    }

    private func subject(in clause: String) -> String {
        var subject = clause.trimmingCharacters(in: Self.padding)
        for word in ["只听见","只听","只见","这时","此时","忽然","随后","接着","却见","就听","突然","然后","于是","原来是"] where subject.hasPrefix(word) {
            subject.removeFirst(word.count)
        }
        if names.contains(subject) { return subject }
        subject = Self.withoutInnerSpeech(subject)
        if names.contains(subject) { return subject }
        // 林晚心道 names 林晚, while 叶无心道 can name 叶无心.
        if subject.hasSuffix("心"), names.contains(String(subject.dropLast())) { return String(subject.dropLast()) }
        // Remove the person being addressed before consulting known names.
        if let receiver = subject.firstIndex(where: { "对向朝看冲望對".contains($0) }),
           receiver != subject.startIndex, subject.index(after: receiver) != subject.endIndex {
            var prefix = String(subject[..<receiver])
            if names.contains(prefix) { return prefix }
            for modifier in ["微笑着", "笑着", "笑著", "轻声", "低声", "转身", "转头", "回头", "又"] where prefix.hasSuffix(modifier) {
                prefix.removeLast(modifier.count)
            }
            if valid(prefix) || prefix == "他" || prefix == "她" { return prefix }
            // An unknown speaker addressing a familiar character is still unknown.
            return subject
        }
        // Look at the bounded clause, never scan the whole chapter's growing cast.
        if !names.isEmpty && !valid(subject) {
            var i = subject.startIndex
            while i < subject.endIndex {
                subject.formIndex(after: &i)
                let candidate = String(subject[i...])
                if names.contains(candidate) { return candidate }
            }
        }
        return subject
    }

    private func valid(_ value: String) -> Bool {
        guard !value.isEmpty else { return false }
        if names.contains(value) { return true }
        guard !Self.nonNames.contains(value), !Self.isPhrase(value), let first = value.first, value.allSatisfy({ $0.isLetter || $0 == "·" }) else { return false }
        if first.isASCII { return first.isUppercase && (2...16).contains(value.count) }
        if value.count == 1 { return "甲乙丙丁".contains(first) }
        return (2...4).contains(value.count) && !"这那有一他她它你我只又也就正都却从把被很的".contains(first)
            && !value.contains("的") && !value.hasSuffix("地") && !value.hasSuffix("着")
    }

    private mutating func noteHint(_ pronoun: String, for name: String) {
        guard !conflictingHints.contains(name) else { return }
        if let previous = voiceHints[name], previous != pronoun {
            // Once contradicted, suppress the hint for the entire chapter, even
            // if a later scene repeats just one of the two pronouns.
            conflictingHints.insert(name)
            voiceHints[name] = nil
        } else {
            voiceHints[name] = pronoun
        }
    }

    private mutating func identify(_ subject: String, line: Int, attribution: String = "") -> Role? {
        let person = subject.trimmingCharacters(in: Self.padding)
        let previous = unambiguousSpeaker
        unambiguousSpeaker = nil
        // Avoid inferring from an addressee, from the words spoken, or from
        // automatic two-person alternation. Only inspect the reporting clause.
        let isolated = !attribution.isEmpty && !attribution.contains(where: { "对對向朝看冲望答".contains($0) })
        let pronoun = person == "她" || person == "他"
        var name: String
        if pronoun, aliases[person] == nil {
            guard let resolved = byPronoun[person] ?? (recent.count == 1 ? recent.first : nil),
                  recent.contains(resolved) else { return nil }
            if isolated, recent.count == 1, previous == resolved, line - lastLine <= 1 {
                noteHint(person, for: resolved)
            }
            guard byPronoun[person == "她" ? "他" : "她"] != resolved else { return nil }
            name = resolved
            byPronoun[person] = name
        } else {
            guard valid(person) else { return nil }
            name = canonical(person)
            if let hint = pronoun ? person : Self.titles[String(person.suffix(2))] {
                noteHint(hint, for: name)
            }
        }
        if isolated { unambiguousSpeaker = name }
        names.insert(name)
        recent.removeAll { $0 == name }
        recent.append(name)
        if recent.count > 2 { recent.removeFirst() }
        lastLine = line
        return .named(name)
    }
}
