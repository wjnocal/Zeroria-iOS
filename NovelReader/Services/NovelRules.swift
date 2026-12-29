import Foundation

enum RuleDomain {
    static func isPublicName(_ name: String) -> Bool {
        let parts = name.components(separatedBy: ".")
        guard name.utf8.count <= 253, parts.count >= 2, let suffix = parts.last,
              suffix.matchesRule("[a-z]{2,63}"), !["local","localhost","internal","lan","home","arpa","test","invalid","example","onion","localdomain"].contains(suffix) else { return false }
        return parts.allSatisfy { $0.matchesRule("[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?") }
    }

    static func origin(_ url: URL, cleartext: Bool = false) throws -> String {
        guard let host = url.host, isPublicName(host), url.user == nil, url.password == nil, url.port == nil,
              !url.absoluteString.contains("\\"), !url.absoluteString.contains("#"),
              url.scheme == "https" || (cleartext && url.scheme == "http") else { throw RuleError.blocked }
        return host
    }
    static func normalized(_ host: String) -> String {
        host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }
}

enum NovelRules {
    static let cleartext = [
        "xbiqugu":"ibiqugu.net", "mcxs":"mcxs.la", "nines":"99wx.info", "xbiquwk":"xbiquwk.com",
        "ujxsw":"ujxsw.org", "yeudusk":"yeudusk.com", "xhytd":"xhytd.com", "dongtanxs":"dongtanxs.com"
    ]
    static let fixed = ["tianxibook":"https://www.sososhu.com/?q=%s&site=xtxxs",
                        "xiaoshuohu":"https://www.sososhu.com/?q=%s&site=xshbook",
                        "quanben5":"@js:quanben5-search"]
    static let xpath = "//div[@class='onlypc']//div//a[not(text()='首页') and not(text()='上一页') and not(text()='下一页') and not(text()='尾页')]"
    private struct Envelope: Decodable { let api: Int; let version: Int; let rule: OnlineBookSource }

    static func unpack(_ data: Data, entry: RuleEntry? = nil) throws -> OnlineBookSource {
        let dict = try RuleJSON.object(data)
        try RuleJSON.require(dict, allowed: "rule version api", mandatory: "rule version api")
        guard let rule = dict["rule"] as? [String: Any] else { throw RuleError.invalid("缺少书源") }
        try RuleJSON.require(rule, allowed: "id name baseUrl search book toc chapter crawl enabled defaultSelected mayRequireVerification needProxy comment browserProfile",
                             mandatory: "id name baseUrl search toc chapter")
        let envelope = try JSONDecoder().decode(Envelope.self, from: data)
        let value = envelope.rule
        if let entry {
            guard entry.version == envelope.version, entry.api == envelope.api, value.id == entry.id,
                  value.name == entry.name, entry.sha256 == AndroidBookArchive.sha256(data) else { throw RuleError.digest }
        }
        guard envelope.version > 0, (1...2).contains(envelope.api), value.id != "fanqie",
              value.id.matchesRule("[a-z][a-z0-9_]{0,47}"),
              (1...80).contains(value.name.utf16.count), !value.name.trimmingCharacters(in: .whitespaces).isEmpty,
              (value.comment ?? "").utf16.count <= 1024,
              value.browserProfile == nil || (envelope.api == 2 && ["mobile","desktop"].contains(value.browserProfile!)),
              let root = URL(string: value.baseURL), root.path == "/", root.query == nil,
              value.baseURL == "\(root.scheme ?? "")://\(root.host ?? "")/",
              let search = value.search, let toc = value.toc, let chapter = value.chapter,
              toc.item?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false,
              chapter.content?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false else { throw RuleError.invalid("书源结构或浏览器类型") }
        let domain = RuleDomain.normalized(try RuleDomain.origin(root, cleartext: true))
        guard (root.scheme == "https" || cleartext[value.id] == domain),
              !["fanqienovel.com", "snssdk.com"].contains(where: { domain == $0 || domain.hasSuffix("." + $0) }) else { throw RuleError.blocked }

        let meta = "bookName author category latestChapter lastUpdateTime status timeoutMillis"
        let lists = ["search": meta + " disabled stripTitlePrefix minIntervalMillis url method data result nextPage cookies",
                     "book": meta + " url intro", "toc": "item list url baseUri nextPage isDesc timeoutMillis",
                     "chapter": "content title paragraphTagClosed filterTxt filterTag sameChapterOnly nextPage nextChapterLink nextPageInJs timeoutMillis",
                     "crawl": "timeoutMillis minIntervalMillis maxIntervalMillis maxRetries concurrency"]
        func noScript(_ string: String) throws {
            if string.range(of: #"(?i)@(?:java|js)\s*:|(?:java|vb)script\s*:|<\s*script\b"#, options: .regularExpression) != nil {
                throw RuleError.invalid("不支持脚本")
            }
        }
        try noScript(value.name)
        try noScript(value.comment ?? "")
        for (section, keys) in lists {
            guard let items = rule[section] as? [String: Any] else { continue }
            try RuleJSON.require(items, allowed: keys)
            for (key, raw) in items {
                if let n = raw as? Int {
                    if key == "timeoutMillis" && !(1000...120000).contains(n) { throw RuleError.invalid("超时") }
                    if key.hasSuffix("IntervalMillis") && !(0...60000).contains(n) { throw RuleError.invalid("间隔") }
                }
                guard var text = raw as? String else { continue }
                guard text.utf16.count <= (["url","baseUri","filterTxt","nextChapterLink"].contains(key) ? 2048 : 512) else {
                    throw RuleError.invalid("字段长度")
                }
                if key == "nextPageInJs" {
                    guard ["keyboardRight", #"//*[@id="readbg"]/script[4]@js:r=r.match(/nextpage = "(.*?)"/)[1]"#].contains(text) else { throw RuleError.incompatible }
                    continue
                }
                if section == "chapter" && key == "content" {
                    text = text.replacingOccurrences(of: #"@java:(?:base64\.decode\(\)|writelnBase64)$"#, with: "", options: .regularExpression)
                    guard !text.isEmpty else { throw RuleError.invalid("正文选择器") }
                }
                if section == "search", key == "url", text == fixed["quanben5"], value.id == "quanben5", domain == "quanben5.com" { continue }
                try noScript(text)
                if text.hasPrefix("//") && text != xpath { throw RuleError.incompatible }
                if key == "filterTxt" || key == "nextChapterLink" || (section == "book" && key == "url") {
                    if !text.isEmpty { _ = try NSRegularExpression(pattern: text) }
                }
            }
        }
        let form = search.data ?? [:]
        guard ["get","post"].contains(search.method ?? "get"), form.count <= 24, form.isEmpty || search.method == "post",
              search.cookies == nil || (value.id == "shuhaige" && domain == "shuhaige.net" && search.method == "post" && search.cookies == "waf_sc=''; HMACCOUNT=''"),
              (0...5).contains(value.crawl?.maxRetries ?? 2), (1...5).contains(value.crawl?.concurrency ?? 3),
              (value.crawl?.maxIntervalMillis ?? 1200) >= (value.crawl?.minIntervalMillis ?? 500) else { throw RuleError.invalid("抓取参数") }
        for (key, text) in form {
            guard key.matchesRule("[a-zA-Z0-9_.-]{1,64}"), text.utf16.count <= 512 else { throw RuleError.invalid("表单") }
            try noScript(text)
        }
        let searchURL = search.url ?? ""
        if search.disabled != true {
            guard !(search.bookName ?? "").isEmpty, !(search.result ?? "").isEmpty,
                  searchURL == fixed["quanben5"] || searchURL.contains("%s") || form.values.contains(where: { $0.contains("%s") }) else {
                throw RuleError.invalid("搜索模板")
            }
        }
        if searchURL == fixed["quanben5"] && (value.id != "quanben5" || domain != "quanben5.com") { throw RuleError.blocked }
        for path in [searchURL == fixed[value.id] ? nil : search.url, toc.url, toc.baseURI].compactMap({ $0 }) {
            guard let url = URL(string: path.replacingOccurrences(of: "%s", with: "1")),
                  url.scheme == root.scheme, RuleDomain.normalized(try RuleDomain.origin(url, cleartext: true)) == domain else { throw RuleError.blocked }
        }
        for pattern in [value.book?.url, chapter.nextChapterLink].compactMap({ $0 }) {
            let parts = pattern.components(separatedBy: "://")
            guard parts.count == 2, parts[0] == root.scheme || parts[0] == "https?", let slash = parts[1].firstIndex(of: "/") else { throw RuleError.blocked }
            let host = String(parts[1][..<slash]).replacingOccurrences(of: "\\.", with: ".").replacingOccurrences(of: "(?:www.)?", with: "")
            guard RuleDomain.normalized(host) == domain else { throw RuleError.blocked }
        }
        if !(toc.list ?? "").isEmpty && toc.baseURI == nil { throw RuleError.invalid("缺少目录前缀") }
        if [toc.baseURI, toc.url].compactMap({ $0 }).contains(where: { $0.contains("%s") }) {
            guard [toc.url, toc.baseURI].compactMap({ $0 }).allSatisfy({ $0.components(separatedBy: "%").count == 2 && $0.contains("%s") }),
                  let pattern = value.book?.url, try NSRegularExpression(pattern: pattern).numberOfCaptureGroups > 0 else { throw RuleError.invalid("目录占位符") }
        }
        return value
    }
}

extension OnlineBookSource {
    var browserAgent: String {
        browserProfile == "desktop" ?
            "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15" :
            "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"
    }
    func permits(_ url: URL, searching: Bool = false) -> Bool {
        guard let origin = URL(string: baseURL)?.host,
              let host = try? RuleDomain.origin(url, cleartext: true) else { return false }
        if searching, ["tianxibook","xiaoshuohu"].contains(id), host == "www.sososhu.com",
           url.scheme == "https", url.path == "/" { return true }
        guard RuleDomain.normalized(host) == RuleDomain.normalized(origin) else { return false }
        return url.scheme == "https" || NovelRules.cleartext[id] == RuleDomain.normalized(origin)
    }
}

actor NovelThrottle {
    static let shared = NovelThrottle()
    private var next = [String: Date]()
    func reserve(_ source: OnlineBookSource) async throws {
        guard let delay = source.search?.minIntervalMillis, delay > 0 else { return }
        let now = Date(), start = max(now, next[source.id] ?? now)
        next[source.id] = start.addingTimeInterval(Double(delay) / 1000)
        if start > now { try await Task.sleep(for: .seconds(start.timeIntervalSince(now))) }
        try Task.checkCancellation()
    }
}
