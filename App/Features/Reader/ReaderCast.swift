import SwiftUI

/// Voices as saved in a cast. Only `zhLL` can still be played. The others stay
/// readable, so a cast saved with a removed engine keeps its names and corrections.
enum CastVoice: Codable, Hashable, Sendable {
    case system(String, Int)
    case edge(String)
    case http(Int64, String)
    case offline
    case zhLL(Int)

    init(_ voice: ZhLLVoice) { self = .zhLL(voice.rawValue) }

    var voice: ZhLLVoice? {
        guard case .zhLL(let id) = self else { return nil }
        return ZhLLVoice(rawValue: id)
    }
}

struct CastPart: Sendable {
    let line: DialogueScript.Line
    let voice: ZhLLVoice
}

struct ReaderCastProfile: Codable, Equatable {
    typealias Role = DialogueScript.Role
    var enabled = true
    // Read by versions which offered other engines, in case one is restored.
    var onlineVoices = false
    var offlineVoices: Bool? = true
    var manual: [Role: CastVoice] = [:]
    var automatic: [Role: CastVoice] = [:]
    var characters: [String] = []
    var aliases: [String: String] = [:]
    var voiceHints: [String: String]?
    var corrections: [String: [Int: Role]] = [:]
    var editedChapters: [String] = []

    /// The voice picked by the reader, unless its engine was removed.
    func choice(for role: Role) -> ZhLLVoice? { manual[role]?.voice }

    func voice(for role: Role) -> ZhLLVoice {
        choice(for: role) ?? automatic[role]?.voice ?? .narrator
    }

    mutating func correct(_ role: Role?, at position: Int, chapter: String) {
        corrections[chapter, default: [:]][position] = role
        editedChapters.removeAll { $0 == chapter }
        if corrections[chapter]?.isEmpty == true { corrections[chapter] = nil }
        else { editedChapters.append(chapter) }
        while editedChapters.count > 100 { corrections[editedChapters.removeFirst()] = nil }
    }

    /// Earlier versions took phrases such as “心中暗” for characters. Keep those the reader gave a voice or a line.
    mutating func forgetPhrases() {
        let kept = Set(manual.keys).union(corrections.values.flatMap(\.values))
        let phrases = Set(characters.filter { name in
            DialogueScript.isPhrase(name) && !kept.contains(.named(name))
                && aliases[name] == nil && !aliases.values.contains(name)
        })
        guard !phrases.isEmpty else { return }
        characters.removeAll(where: phrases.contains)
        for name in phrases {
            automatic[.named(name)] = nil
            voiceHints?[name] = nil
        }
    }

    mutating func allocate(names: [String], hints: [String: String] = [:]) {
        var known = Set(characters)
        for name in names where known.insert(name).inserted && characters.count < 256 { characters.append(name) }
        if !hints.isEmpty {
            var saved = voiceHints ?? [:]
            for (name, hint) in hints where known.contains(name) && saved[name] == nil && saved.count < 256 {
                saved[name] = hint
                // An automatic voice was only a guess until now.
                let role = Role.named(name)
                if let voice = automatic[role]?.voice, voice.isFemale != (hint == "她") { automatic[role] = nil }
            }
            voiceHints = saved
        }
        let roles: [Role] = [.narration, .dialogue] + characters.map(Role.named)
        var counts: [ZhLLVoice: Int] = [:]
        for role in roles {
            if let voice = choice(for: role) ?? automatic[role]?.voice { counts[voice, default: 0] += 1 }
        }
        // Other roles never change when another chapter introduces a new character.
        for role in roles where choice(for: role) == nil && automatic[role]?.voice == nil {
            var choices = ZhLLVoice.castingOrder
            if case .named(let name) = role, let hint = voiceHints?[name] {
                choices = choices.filter { $0.isFemale == (hint == "她") }
            }
            if role != .narration {
                // With only five speakers, keep the narrator out of the dialogue.
                let narrator = voice(for: .narration)
                choices = choices.filter { $0 != narrator }
            }
            guard let voice = choices.min(by: { counts[$0, default: 0] < counts[$1, default: 0] }) else { continue }
            automatic[role] = CastVoice(voice)
            counts[voice, default: 0] += 1
        }
    }
}

@MainActor
final class ReaderCast: ObservableObject {
    typealias Role = DialogueScript.Role
    @Published private(set) var profile = ReaderCastProfile()
    @Published private(set) var script: DialogueScript?
    private let defaults: UserDefaults
    private var storageKey = ""
    private var chapterKey = ""
    private var revision = 0
    private var analysis: Task<DialogueScript, Never>?

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    private static func key(_ address: String) -> String {
        var identity = address
        // The sandbox UUID may change on installation. Keep the path below
        // Documents, including its subfolders, so equal filenames stay distinct.
        if let file = URL(string: address), file.isFileURL,
           let root = file.path.range(of: "/Documents/") {
            identity = String(file.path[root.lowerBound...])
        }
        return "reader.voiceCast.v1." + DialogueScript.digest(identity)
    }

    static func transfer(from: String, to: String, defaults: UserDefaults = .standard) {
        let source = key(from), destination = key(to)
        guard source != destination, defaults.object(forKey: destination) == nil,
              let data = defaults.data(forKey: source),
              var profile = try? JSONDecoder().decode(ReaderCastProfile.self, from: data) else { return }
        // Text offsets are specific to one edition and source.
        profile.editedChapters = []
        profile.corrections = [:]
        if let data = try? JSONEncoder().encode(profile) { defaults.set(data, forKey: destination) }
    }

    func open(_ book: Book) {
        let key = Self.key(book.bookUrl)
        guard storageKey != key else { return }
        cancelAnalysis()
        storageKey = key
        script = nil
        profile = defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(ReaderCastProfile.self, from: $0) } ?? .init()
        profile.forgetPhrases()
        profile.allocate(names: [])
    }

    var overrides: [Int: Role] { profile.corrections[chapterKey] ?? [:] }
    var roles: [Role] {
        [.narration, .dialogue] + profile.characters.filter { profile.aliases[$0] == nil }.map(Role.named)
    }

    func cancelAnalysis() {
        analysis?.cancel()
        analysis = nil
        revision &+= 1
    }

    private func change(_ update: (inout ReaderCastProfile) -> Void) {
        var next = profile
        update(&next)
        guard next != profile else { return }
        profile = next
        if !storageKey.isEmpty, let data = try? JSONEncoder().encode(next) {
            defaults.set(data, forKey: storageKey)
        }
    }

    func setEnabled(_ enabled: Bool) {
        change { $0.enabled = enabled }
    }

    func assign(_ voice: ZhLLVoice?, to role: Role) {
        change {
            $0.manual[role] = voice.map(CastVoice.init)
            $0.allocate(names: [])
        }
    }

    func correct(_ role: Role?, for cue: DialogueScript.Cue) {
        guard script != nil else { return }
        change { $0.correct(role, at: cue.id, chapter: chapterKey) }
    }

    func add(_ name: String, aliases: [String]) {
        change { next in
            next.allocate(names: [name])
            next.aliases = next.aliases.filter { $0.value != name && $0.key != name }
            for alias in aliases.prefix(32) where !alias.isEmpty && alias != name {
                guard next.aliases[alias] == nil else { continue }
                next.aliases[alias] = name
            }
        }
        cancelAnalysis()
        script = nil
    }

    func forget(_ name: String) {
        change { next in
            next.characters.removeAll { $0 == name }
            next.aliases = next.aliases.filter { $0.value != name && $0.key != name }
            next.voiceHints?[name] = nil
            next.manual[.named(name)] = nil
            next.automatic[.named(name)] = nil
            for chapter in next.editedChapters {
                next.corrections[chapter] = next.corrections[chapter]?.filter { $0.value != .named(name) }
            }
        }
        cancelAnalysis()
        script = nil
    }

    func isPrepared(content: String, chapter: String) -> Bool {
        guard let script, script.text == content else { return false }
        return DialogueScript.digest(chapter + script.fingerprint) == chapterKey
    }

    @discardableResult
    func prepare(content: String, chapter: String) async -> Bool {
        if let script, script.text == content {
            chapterKey = DialogueScript.digest(chapter + script.fingerprint)
            return true
        }
        cancelAnalysis()
        script = nil
        let version = revision
        let names = Set(profile.characters), aliases = profile.aliases
        let work = Task.detached(priority: .userInitiated) { DialogueScript(text: content, names: names, aliases: aliases) }
        analysis = work
        let parsed = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
        guard !Task.isCancelled, !work.isCancelled, version == revision else { return false }
        analysis = nil
        chapterKey = DialogueScript.digest(chapter + parsed.fingerprint)
        let newNames = parsed.cues.compactMap { cue -> String? in
            guard case .named(let name) = cue.role else { return nil }
            return name
        }
        change { $0.allocate(names: newNames, hints: parsed.voiceHints) }
        script = parsed
        return true
    }

    /// The sentences of a chapter for one voice, with the source offsets a cast has.
    static func narration(of text: String, voice: ZhLLVoice, range: NSRange?, startAt: Int = 0) -> [CastPart] {
        lines(of: DialogueScript(narrating: text), range: range, startAt: startAt).map { CastPart(line: $0, voice: voice) }
    }

    /// The first sentence which begins inside the range. The end of a sentence from above the screen is left out.
    static func firstSentence(of parts: [CastPart], startingIn visible: NSRange) -> Int? {
        parts.first { $0.line.offset >= visible.location }.map(\.line.offset).flatMap { $0 < NSMaxRange(visible) ? $0 : nil }
    }

    private static func lines(of script: DialogueScript, overrides: [Int: Role] = [:],
                              range: NSRange?, startAt: Int) -> [DialogueScript.Line] {
        var lines = script.lines(in: range, overrides: overrides, clauses: { _ in true })
        if range == nil, startAt > 0, startAt < script.text.utf16.count,
           let index = lines.lastIndex(where: { $0.offset <= startAt }), lines[index].offset < startAt {
            // Keep prior lines for the back button, but do not replay text above the viewport.
            let end = lines.indices.contains(index + 1) ? lines[index + 1].offset : script.text.utf16.count
            let tail = script.lines(in: NSRange(location: startAt, length: end - startAt), overrides: overrides, clauses: { _ in true })
            lines.replaceSubrange(index...index, with: tail)
        }
        return lines
    }

    func parts(range: NSRange?, startAt: Int = 0) -> [CastPart] {
        guard let script else { return [] }
        let profile = profile
        func resolve(_ role: Role) -> Role {
            if case let .named(alias) = role, let name = profile.aliases[alias] { return .named(name) }
            return role
        }
        return Self.lines(of: script, overrides: overrides, range: range, startAt: startAt).map { line in
            let role = resolve(line.role)
            let part = DialogueScript.Line(text: line.text, role: role, offset: line.offset, startsParagraph: line.startsParagraph)
            return CastPart(line: part, voice: profile.voice(for: role))
        }
    }
}
