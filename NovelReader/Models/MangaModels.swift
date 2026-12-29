import Foundation

enum MangaError: LocalizedError, Equatable {
    case offline, denied, invalid, empty, changed, missing, disabled, address, noSpace, status(Int), restricted, noKeychain, wifi, damaged
    var errorDescription: String? {
        switch self {
        case .offline: "未能连接到漫画源，请检查网络后重试"
        case .denied: "此来源拒绝访问，请检查登录或访问权限"
        case .invalid: "返回的漫画资料不完整，请检查来源或更新规则"
        case .empty: "没有可读章节，可切换语言或查看原站"
        case .changed: "目录或图片已变化，旧记录已保留，请刷新后确认"
        case .missing: "来源不可用，请检查来源管理或从本机离线阅读"
        case .disabled: "此来源已关闭，收藏和进度仍然保留"
        case .address: "该地址不在已确认的 HTTPS 站点范围内"
        case .noSpace: "无法写入漫画资料，请检查剩余空间"
        case .status(let code): "来源响应异常（HTTP \(code)）"
        case .restricted: "仅支持公开的全年龄作品，部分作品需要在原站查看"
        case .noKeychain: "无法访问本机钥匙串，未保存连接信息"
        case .wifi: "仅在无线局域网下下载已开启，请连接 Wi-Fi 后继续"
        case .damaged: "图片缺失或损坏，请在离线管理中修复"
        }
    }
}

struct MangaWork: Codable, Identifiable, Hashable, Sendable {
    let source: String
    let key: String
    var id: String { source + ":" + key }
    var title: String
    var summary = ""
    var author = ""
    var zhTitle = ""
    var zhSummary = ""
    var aliases = [String]()
    var languages = [String]()
    var tags = [String]()
    var tagNames = [String: String]()
    var year = ""
    var status = ""
    var web: URL?
    var cover: URL?
    var creator = ""
    var series = ""
    var seriesTitle = ""
    var previous = ""
    var next = ""
    var pageCount = 0
    var views = 0
    var rank = 0

    var displayTitle: String { zhTitle.isEmpty ? title : zhTitle }
    var displaySummary: String { zhSummary.isEmpty ? summary : zhSummary }
    var isPixiv: Bool { source == "pixiv" }
    var isDex: Bool { source == "mangadex" }
    var personal: Bool { source.hasPrefix("komga-") || source.hasPrefix("kavita-") }
    var canSync: Bool { isDex || isPixiv }
    var canSaveOffline: Bool { isPixiv || source.hasPrefix("komga-") }
    var signature: String { Self.normalized(displayTitle) + "|" + Self.normalized(author) }
    var names: Set<String> { Set(([title, zhTitle] + aliases).map(Self.normalized).filter { !$0.isEmpty }) }
    static func normalized(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .widthInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .components(separatedBy: CharacterSet.alphanumerics.inverted).joined()
    }
}

struct MangaIssue: Codable, Identifiable, Hashable, Sendable {
    let id: String
    var title: String
    var volume = ""
    var number = ""
    var language = ""
    var group = ""
    var pages = 0
    var unavailable = false
    var published = ""
    var label: String {
        let prefix = volume.isEmpty ? "" : "卷 \(volume) · "
        let sequence = number.isEmpty || title.hasPrefix("第 \(number) 话") ? "" : "第 \(number) 话 "
        return prefix + sequence + title
    }
    var logicalID: String {
        guard !number.isEmpty, let numeric = Double(number), numeric.isFinite else { return "id:\(id)" }
        let v = Double(volume).map { String($0) } ?? volume
        return "number:\(v):\(numeric)"
    }

    static func prefer(_ issues: [Self], language: String, group: String = "") -> [Self] {
        guard language != "all" else { return issues }
        let matches = issues.filter { language == "zh" || language == "zh-hk" ? ["zh", "zh-hk"].contains($0.language) : $0.language == language }
        var order = [String](), selected = [String: Self]()
        func score(_ value: Self) -> Int {
            (value.unavailable ? 0 : 8) + (value.language == language ? 2 : 0) + (!group.isEmpty && value.group == group ? 4 : 0)
        }
        for item in matches {
            if let current = selected[item.logicalID] {
                if score(item) > score(current) { selected[item.logicalID] = item }
            } else {
                order.append(item.logicalID)
                selected[item.logicalID] = item
            }
        }
        return order.compactMap { selected[$0] }
    }

    static func chronological(_ input: [Self]) -> [Self] {
        guard input.count > 1, Set(input.map(\.volume)).count == 1 else { return input }
        var previous = Double.infinity
        for item in input {
            let line = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
            var token = item.number
            if token.isEmpty {
                guard let match = line.firstMatch(of: #/^(?:第\s*)?([0-9]+(?:\.[0-9]+)?)\s*(?:[話话章回集].*|$)/#) else { return input }
                token = String(match.1)
            }
            guard let value = Double(token), value >= 0, value < previous else { return input }
            previous = value
        }
        return Array(input.reversed())
    }
}

struct MangaPicture: Hashable, Sendable {
    let standard: URL
    var small: URL?
    var original: URL?
    var tall = false
    func url(saver: Bool, high: Bool = false) -> URL { high ? original ?? standard : saver ? small ?? standard : standard }
}

struct MangaPages: Sendable {
    var pictures: [MangaPicture]
    var revision = ""
    var strip: Bool { !pictures.isEmpty && pictures.filter(\.tall).count * 2 >= pictures.count }
}

struct MangaQuery: Hashable, Sendable {
    var text = ""
    var page = 0
    var cursor = ""
    var feed = "recommended"
    var language = "zh"
    var illustration = false
    var byTitle = false
    var artist = ""
    var series = ""
    var related = ""

    var encoded: String {
        text.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-._~"))) ?? ""
    }
}

struct MangaResults: Sendable {
    var works: [MangaWork]
    var next: String?
    var suggestions = [String]()
}

struct MangaDetails: Sendable {
    var work: MangaWork
    var issues: [MangaIssue]
}

typealias JSONObject = [String: Any]

extension Dictionary where Key == String, Value == Any {
    func string(_ field: String) -> String {
        if let s = self[field] as? String { return s.trimmingCharacters(in: .whitespacesAndNewlines) }
        if let n = self[field] as? NSNumber { return n.stringValue }
        return ""
    }
    func int(_ field: String, or fallback: Int = 0) -> Int { Int(string(field)) ?? fallback }
    func flag(_ field: String, or fallback: Bool = false) -> Bool { self[field] as? Bool ?? fallback }
    func object(_ field: String) -> JSONObject { self[field] as? JSONObject ?? [:] }
    func rows(_ field: String) -> [JSONObject] { self[field] as? [JSONObject] ?? [] }
}

extension String {
    var plainMangaText: String {
        replacingOccurrences(of: #"<[^>]*>"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: "&amp;", with: "&").replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">").replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&#39;", with: "'").replacingOccurrences(of: "&quot;", with: "\"")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
    var mangaChinese: String {
        range(of: #"[一-鿿]"#, options: .regularExpression) != nil && range(of: #"[ぁ-ヿ]"#, options: .regularExpression) == nil ? self : ""
    }
}
