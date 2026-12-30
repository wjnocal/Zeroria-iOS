import Foundation

struct OnlineBookSource: Codable, Identifiable, Hashable, Sendable {
    var id: String
    var name: String
    var baseURL: String
    var enabled: Bool?
    var defaultSelected: Bool?
    var mayRequireVerification: Bool?
    var needProxy: Bool?
    var comment: String?
    var search: SearchRule?
    var book: BookRule?
    var toc: TocRule?
    var chapter: ChapterRule?
    var crawl: CrawlRule?
    var browserProfile: String?

    var isEnabled: Bool { enabled ?? true }
    var requiresProxy: Bool { needProxy ?? false }
    var isSearchable: Bool {
        isEnabled && search?.disabled != true && !(search?.result ?? "").isEmpty
    }

    enum CodingKeys: String, CodingKey {
        case id, name, enabled, defaultSelected, mayRequireVerification, needProxy, comment, search, book, toc, chapter, crawl, browserProfile
        case baseURL = "baseUrl"
    }

    struct SearchRule: Codable, Hashable, Sendable {
        var disabled: Bool?
        var stripTitlePrefix: Bool?
        var minIntervalMillis: Int?
        var cookies: String?
        var timeoutMillis: Int?
        var url: String?
        var method: String?
        var data: [String: String]?
        var result: String?
        var bookName: String?
        var author: String?
        var category: String?
        var latestChapter: String?
        var lastUpdateTime: String?
        var status: String?
        var nextPage: String?
    }

    struct BookRule: Codable, Hashable, Sendable {
        var timeoutMillis: Int?
        var url: String?
        var bookName: String?
        var author: String?
        var intro: String?
        var category: String?
        var latestChapter: String?
        var lastUpdateTime: String?
        var status: String?
    }

    struct TocRule: Codable, Hashable, Sendable {
        var url: String?
        var baseURI: String?
        var list: String?
        var timeoutMillis: Int?
        var item: String?
        var nextPage: String?
        var isDescending: Bool?

        enum CodingKeys: String, CodingKey {
            case url, item, nextPage, list, timeoutMillis
            case baseURI = "baseUri"
            case isDescending = "isDesc"
        }
    }

    struct ChapterRule: Codable, Hashable, Sendable {
        var title: String?
        var content: String?
        var paragraphTagClosed: Bool?
        var filterText: String?
        var filterTag: String?
        var nextPage: String?
        var nextPageInJS: String?
        var nextChapterLink: String?
        var sameChapterOnly: Bool?
        var timeoutMillis: Int?

        enum CodingKeys: String, CodingKey {
            case title, content, sameChapterOnly, timeoutMillis, paragraphTagClosed, filterTag, nextPage, nextChapterLink
            case filterText = "filterTxt"
            case nextPageInJS = "nextPageInJs"
        }
    }

    struct CrawlRule: Codable, Hashable, Sendable {
        var timeoutMillis: Int?
        var minIntervalMillis: Int?
        var maxIntervalMillis: Int?
        var minInterval: Int?
        var maxInterval: Int?
        var maxRetries: Int?
        var concurrency: Int?

        var timeout: Int { timeoutMillis ?? 15_000 }
        var minimumDelay: Int { minIntervalMillis ?? minInterval ?? 500 }
        var maximumDelay: Int { max(maxIntervalMillis ?? maxInterval ?? 1_200, minimumDelay) }
        var retries: Int { maxRetries ?? 2 }
        var parallelism: Int { max(1, min(concurrency ?? 3, 5)) }
    }
}

struct OnlineBookResult: Identifiable, Codable, Hashable, Sendable {
    var id: String { "\(sourceID)|\(url)" }
    var sourceID: String
    var sourceName: String
    var bookName: String
    var author: String
    var category: String
    var latestChapter: String
    var lastUpdateTime: String
    var status: String
    var url: String

    var displayAuthor: String { author.isEmpty ? "未知作者" : author }
    var displayLatestChapter: String { latestChapter.isEmpty ? "最新章节未知" : latestChapter }
}

struct OnlineChapterReference: Identifiable, Codable, Hashable, Sendable {
    var id: String { url }
    var title: String
    var url: String
}

struct OnlineBookDetail: Identifiable, Codable, Sendable {
    var id: String { result.id }
    var result: OnlineBookResult
    var source: OnlineBookSource
    var title: String
    var author: String
    var category: String
    var introduction: String
    var chapters: [OnlineChapterReference]
    var lockedChapterCount: Int = 0
    var skippedChapterCount: Int = 0

    enum CodingKeys: String, CodingKey {
        case result, source, title, author, category, introduction, chapters
        case lockedChapterCount, skippedChapterCount
    }

    init(result: OnlineBookResult, source: OnlineBookSource, title: String, author: String,
         category: String, introduction: String, chapters: [OnlineChapterReference],
         lockedChapterCount: Int = 0, skippedChapterCount: Int = 0) {
        self.result = result
        self.source = source
        self.title = title
        self.author = author
        self.category = category
        self.introduction = introduction
        self.chapters = chapters
        self.lockedChapterCount = lockedChapterCount
        self.skippedChapterCount = skippedChapterCount
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        result = try values.decode(OnlineBookResult.self, forKey: .result)
        source = try values.decode(OnlineBookSource.self, forKey: .source)
        title = try values.decode(String.self, forKey: .title)
        author = try values.decode(String.self, forKey: .author)
        category = try values.decode(String.self, forKey: .category)
        introduction = try values.decode(String.self, forKey: .introduction)
        chapters = try values.decode([OnlineChapterReference].self, forKey: .chapters)
        lockedChapterCount = try values.decodeIfPresent(Int.self, forKey: .lockedChapterCount) ?? 0
        skippedChapterCount = try values.decodeIfPresent(Int.self, forKey: .skippedChapterCount) ?? 0
    }
}

struct OnlineBookResultGroup: Identifiable, Hashable, Sendable {
    var id: String
    var title: String
    var author: String
    var results: [OnlineBookResult]

    var latestChapter: String {
        results.lazy.map(\.latestChapter).first(where: { !$0.isEmpty }) ?? ""
    }

    /// Later sources fill the existing row without changing its identity,
    /// scroll position or order. Reuse the title key across search batches.
    struct Batches {
        private var index = [String:Int]()
        private(set) var rows = [OnlineBookResultGroup]()

        mutating func append(_ results: [OnlineBookResult]) {
            for result in results {
                let key = normalizedTitle(result.bookName)
                guard !key.isEmpty else { continue }
                if let i = index[key] {
                    guard !rows[i].results.contains(where:{ $0.sourceID == result.sourceID }) else { continue }
                    if !result.author.isEmpty, rows[i].results.allSatisfy({ $0.author.isEmpty }) {
                        rows[i].author = result.author
                    }
                    rows[i].results.append(result)
                } else {
                    index[key] = rows.count
                    rows.append(.init(id:key,title:result.bookName,author:result.displayAuthor,results:[result]))
                }
            }
        }
    }

    static func grouped(_ results: [OnlineBookResult]) -> [Self] {
        var groups = Batches()
        groups.append(results)
        return groups.rows
    }

    static func normalizedTitle(_ value: String) -> String {
        value.folding(options: [.caseInsensitive, .widthInsensitive], locale: .current)
            .unicodeScalars
            .filter { CharacterSet.alphanumerics.contains($0) }
            .map(String.init)
            .joined()
    }
}

enum OnlineBookError: LocalizedError {
    case missingSourceFile
    case invalidSource(String)
    case invalidURL
    case httpStatus(Int)
    case emptySearch
    case emptyTableOfContents
    case emptyChapter(String)
    case unsupportedPage(String)

    var errorDescription: String? {
        switch self {
        case .missingSourceFile: "找不到 Android 兼容书源配置"
        case .invalidSource(let message): "书源规则无效：\(message)"
        case .invalidURL: "书籍或书源地址不正确"
        case .httpStatus(let status): "网站请求失败：HTTP \(status)"
        case .emptySearch: "请输入书名或作者"
        case .emptyTableOfContents: "没有解析到目录，请尝试其他书源"
        case .emptyChapter(let title): "《\(title)》正文为空"
        case .unsupportedPage(let message): "网页解析失败：\(message)"
        }
    }
}

extension Optional where Wrapped == String {
    var orEmpty: String { self ?? "" }
}
