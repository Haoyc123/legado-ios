import Foundation
#if SWIFT_PACKAGE
import LegadoCore
#endif

/// 发现页自带的三个公开榜单。只有榜单，没有目录和正文；点书后到用户自己的书源里找能读的。
enum DiscoverBuiltIn {
    static let sources: [BookSource] = [qimao, jinjiang, shuqi]
    static let ids = Set(sources.map(\.id))
    static func contains(_ sourceID: String) -> Bool { ids.contains(sourceID) }

    private static let header = #"{"User-Agent":"Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"}"#

    private static func source(_ name: String, _ url: String, explore: [String], rule: ExploreRule) -> BookSource {
        var source = BookSource(bookSourceUrl: url, bookSourceName: name)
        source.header = header
        source.respondTime = 20_000
        source.exploreUrl = explore.joined(separator: "\n")
        source.ruleExplore = rule
        return source
    }

    static let qimao: BookSource = {
        let boards = [("大热榜", "hot"), ("新书榜", "new"), ("完结榜", "over"), ("收藏榜", "collect"), ("更新榜", "update")]
        func group(_ title: String, _ path: String) -> [String] {
            [title] + boards.map { "\($0.0)::https://www.qimao.com/paihang/\(path)/\($0.1)/date/" }
        }
        return source("七猫", "https://www.qimao.com", explore: group("男频", "boy") + group("女频", "girl"), rule: .init(
            bookList: "@css:li.rank-list-item",
            name: "@css:a.s-book-title@text",
            author: "@css:.s-book-info a[href*=zuozhe]@text",
            intro: "@css:.s-book-intro@text",
            // 小分类在前、大分类在后，再接状态和热度。
            kind: "@css:.s-book-info a[href*=shuku]:last-of-type@text&&@css:.s-book-info a[href*=shuku]@text&&@css:.s-book-info em:matches(连载中|已完结)@text&&@css:.rank-change-num@text",
            bookUrl: "@css:a.s-book-title@href",
            coverUrl: "@css:.pic img@src",
            wordCount: "@css:.s-book-info em:contains(万字)@text"
        ))
    }()

    static let jinjiang = source("晋江", "https://www.jjwxc.net", explore: [
        "总分榜::https://www.jjwxc.net/topten.php?orderstr=7&t=0",
        "月榜::https://www.jjwxc.net/topten.php?orderstr=5&t=0",
        "季榜::https://www.jjwxc.net/topten.php?orderstr=4&t=0"
    ], rule: .init(
        bookList: "@css:tr:has(a[href^=onebook.php])",
        name: "@css:a[href^=onebook.php]@text",
        author: "@css:a[href^=oneauthor.php]@text",
        intro: "@css:a[href^=onebook.php]@rel",
        kind: "@css:td:eq(3)@text&&@css:td:eq(4)@text",
        bookUrl: "@css:a[href^=onebook.php]@href",
        wordCount: "@css:td:eq(5)@text"
    ))

    /// 书旗只有公开书库，没有榜单；栏目名用网站筛选栏的原名。
    static let shuqi: BookSource = {
        func group(_ title: String, _ channel: Int, _ topics: [(String, Int)]) -> [String] {
            func url(_ topic: Int, _ state: Int) -> String {
                "https://www.shuqi.com/store?sz=\(channel)&fc=\(topic)&wd=10&tm=0&st=\(state)&page={{page}}"
            }
            return [title, "全部::\(url(0, 0))", "完结::\(url(0, 2))", "连载::\(url(0, 1))"]
                + topics.map { "\($0.0)::\(url($0.1, 0))" }
        }
        return source("书旗", "https://www.shuqi.com", explore:
            group("男频", 1, [("都市", 7), ("社会生活", 15), ("玄幻", 29), ("科幻", 34), ("悬疑", 41), ("历史", 45),
                             ("体育", 54), ("武侠", 58), ("游戏", 63), ("仙侠", 67), ("同人", 71)])
            + group("女频", 2, [("现代言情", 76), ("古代言情", 86), ("玄幻言情", 94), ("仙侠", 98), ("科幻", 102),
                               ("悬疑", 108), ("幻想言情", 122), ("浪漫青春", 127)]),
        rule: .init(
            bookList: "@css:li:has(img.cover)",
            name: "@css:h3@text",
            author: "@css:.store-tag a@text##作者：",
            intro: "@css:.store-des@text",
            kind: "@css:.store-tag span@text",
            bookUrl: "@css:a@href",
            coverUrl: "@css:img.cover@src"
        ))
    }()
}

enum DiscoverGender: String, Codable, Sendable {
    case male, female
    var title: String { self == .male ? "男频" : "女频" }
    var other: Self { self == .male ? .female : .male }

    static func of(_ title: String) -> Self? {
        let male = ["男频", "男生", "男性"].contains(where: title.contains)
        let female = ["女频", "女生", "女性"].contains(where: title.contains)
        return male == female ? nil : (male ? .male : .female)
    }
}

struct DiscoverColumn: Identifiable, Hashable, Codable, Sendable {
    let id: String
    /// 书源规则里的原名，不归类、不改名。
    let title: String
    let kind: ExploreKind
    let gender: DiscoverGender?
    var isRanking: Bool { ["榜", "排行", "排名"].contains(where: title.contains) }
}

struct DiscoverColumns: Hashable, Codable, Sendable {
    let all: [DiscoverColumn]
    let hasGenders: Bool

    private static let adultWords = ["成人", "情色", "色情", "高辣", "禁忌", "肉文", "辣文", "高H", "R18", "R-18", "18禁", "18+", "NSFW", "无码", "乱伦", "重口", "调教"]
    static func isAdult(_ title: String) -> Bool {
        adultWords.contains { title.localizedCaseInsensitiveContains($0) }
    }

    /// 没有网址的条目只当分组标题：不显示，但用来判断后面的栏目属于男频还是女频。
    init(kinds: [ExploreKind], names: [ExploreKind: String] = [:]) {
        var heading: String?
        var columns: [DiscoverColumn] = []
        for (index, kind) in kinds.enumerated() {
            let title = (names[kind] ?? kind.title).trimmingCharacters(in: .whitespacesAndNewlines)
            guard kind.navigableURL != nil else {
                if kind.controlKind == .groupHeader { heading = title }
                continue
            }
            guard !title.isEmpty, !Self.isAdult(title), heading.map(Self.isAdult) != true else { continue }
            columns.append(.init(id: "\(index):\(kind.id)", title: title, kind: kind,
                                 gender: DiscoverGender.of(title) ?? heading.flatMap(DiscoverGender.of)))
        }
        let genders = Set(columns.compactMap(\.gender))
        all = columns
        hasGenders = genders.count == 2
    }

    func visible(for gender: DiscoverGender) -> [DiscoverColumn] {
        hasGenders ? all.filter { $0.gender == nil || $0.gender == gender } : all
    }

    /// 卡片下面再放一个栏目：优先名字带完结或推荐的，没有就取下一个。
    static func companion(of selected: DiscoverColumn, in columns: [DiscoverColumn]) -> DiscoverColumn? {
        let others = columns.filter { $0.id != selected.id }
        if let match = others.first(where: { column in
            ["完结", "完本", "全本", "推荐"].contains(where: column.title.contains)
        }) { return match }
        guard let index = columns.firstIndex(of: selected) else { return others.first }
        return columns.indices.contains(index + 1) ? columns[index + 1] : others.first
    }
}

/// 列表里显示的字段。书源没给的一律为 nil，页面直接隐藏。
struct DiscoverBookText: Equatable, Sendable {
    var topic: String?
    /// 大分类，完整榜单按它筛选；只有一个分类时和 topic 相同。
    var category: String?
    var status: String?
    var heat: String?
    var words: String?
    var intro: String?
    var latest: String?
    var isFinished: Bool { status.map { ["完", "全本"].contains(where: $0.contains) } ?? false }

    private static let statuses: Set<String> = ["连载中", "连载", "已完结", "完结", "完本", "已完本", "全本", "完成", "已完成"]

    init(_ book: SearchBook) {
        // 网页图标字体的私有区字符（如七猫热度后面的箭头）不是文字。
        var kind = book.kind?.filter { !$0.unicodeScalars.contains { (0xE000...0xF8FF).contains($0.value) } }
            .replacingOccurrences(of: "\u{00A0}", with: " ")
            .replacingOccurrences(of: #"(?<=[0-9.万亿])\s+(?=[万亿热人点收推])"#, with: "", options: .regularExpression) ?? ""
        var topics: [String] = []
        // 晋江的「原创-言情-近代现代-爱情」：前两段每本都差不多，只留后面的。
        var dashed: [String] = []
        if let range = kind.range(of: #"\p{Han}+-\p{Han}+-\p{Han}+(-\p{Han}+)*"#, options: .regularExpression) {
            dashed = Array(kind[range].components(separatedBy: "-").dropFirst(2))
            kind.removeSubrange(range)
        }
        for part in kind.components(separatedBy: CharacterSet(charactersIn: ",，|/·、;；\n\t ")) {
            let tag = part.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !tag.isEmpty else { continue }
            if Self.statuses.contains(tag) { status = status ?? tag }
            else if tag.range(of: #"^[0-9.,]+[万亿]?\s*(热度|人气|点击|在读|阅读|收藏|推荐)$"#, options: .regularExpression) != nil { heat = heat ?? tag }
            else if tag.range(of: #"^[0-9.]+万?字$"#, options: .regularExpression) != nil { words = words ?? Self.wordCount(tag) }
            else if tag.range(of: #"[0-9]"#, options: .regularExpression) == nil, tag.count <= 14, !topics.contains(tag),
                    !DiscoverColumns.isAdult(tag) { topics.append(tag) }
        }
        topic = topics.first
        category = topics.count > 1 ? topics[1] : topics.first
        if let era = dashed.first {
            topic = dashed.joined(separator: "-")
            category = era
        }
        words = Self.wordCount(book.wordCount) ?? words
        intro = BookIntroContent.summary(book.intro)?
            .replacingOccurrences(of: #"\s+"#, with: "", options: .regularExpression)
        if intro?.isEmpty == true { intro = nil }
        let chapter = book.latestChapterTitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        latest = chapter.isEmpty ? nil : chapter
    }

    /// 有的书源作者栏带着「作者：」。
    static func author(_ value: String) -> String {
        value.replacingOccurrences(of: #"^\s*作\s*者\s*[：:]\s*"#, with: "", options: .regularExpression)
    }

    static func wordCount(_ value: String?) -> String? {
        // 「1055K」是文件大小，不是字数。
        guard let value, value.range(of: #"[0-9]\s*[KkMm]"#, options: .regularExpression) == nil,
              let range = value.range(of: #"[0-9.,]+"#, options: .regularExpression),
              let number = Double(value[range].replacingOccurrences(of: ",", with: "")), number > 0 else { return nil }
        let count = value.contains("万") ? number * 10_000 : number
        return count >= 10_000 ? "\(Int(count / 10_000))万字" : "\(Int(count))字"
    }
}
