import Foundation

struct MappedManga: Sendable {
    typealias Fetch = @Sendable (URL, Set<String>, Int) async throws -> Data
    let source: String
    let rule: ComicRule
    let fetch: Fetch
    let throttle: Bool

    init(source: String, rule: ComicRule, fixture: Fetch? = nil) {
        self.source = source
        self.rule = rule
        self.fetch = fixture ?? { try await ComicPublicHTTP.get($0, hosts: $1, limit: $2) }
        self.throttle = fixture == nil
    }

    func get(_ url: URL, image: Bool = false) async throws -> Data {
        let set: Set<String> = image ? rule.hosts : [rule.host]
        let allowed = try ComicPublicHTTP.url(url.absoluteString, hosts: set)
        if throttle { try await MangaRate.shared.wait("rule:" + rule.host, ms: rule.minIntervalMs ?? 200) }
        return try await fetch(allowed, set, image ? ComicLimits.image : 2 * 1024 * 1024)
    }

    private func identifier(_ input: String, owner: String? = nil) throws -> String {
        var key = input
        if rule.adapter == "htmlV1", input.contains("/") {
            let base = try MangaTransport.url(rule.origin + "/")
            let url = try ComicPublicHTTP.url(input, relativeTo: base, hosts: [rule.host])
            let pieces = url.path.split(separator: "/")
            if let owner, rule.pages.path.contains("{work}/{chapter}"), pieces.count >= 2,
               pieces[pieces.count-2] != owner { throw MangaError.changed }
            key = String(pieces.last ?? "")
        }
        guard key.matchesRule(#"[\p{L}\p{N}_~-][\p{L}\p{N}_.~-]{0,127}"#) else { throw MangaError.invalid }
        return key
    }

    private func url(_ endpoint: ComicEndpoint, _ work: String, _ chapter: String = "") throws -> URL {
        let id = try identifier(work)
        guard id == work else { throw MangaError.invalid }
        var raw = rule.origin + endpoint.path.replacingOccurrences(of: "{work}", with: MangaQuery(text: id).encoded)
        if !chapter.isEmpty {
            let ch = try identifier(chapter)
            guard ch == chapter else { throw MangaError.invalid }
            raw = raw.replacingOccurrences(of: "{chapter}", with: MangaQuery(text: ch).encoded)
        }
        return try ComicPublicHTTP.url(raw, hosts: [rule.host])
    }

    static func language(_ raw: String) -> String {
        let code = raw.lowercased().replacingOccurrences(of: "_", with: "-")
        switch code {
        case "zh-cn","zh-hans","cn","zh","简中","简体","中文": return "zh"
        case "zh-hk","zh-hant","zh-tw","tw","繁中","繁体": return "zh-hk"
        default: return code.matchesRule("[a-z]{2,3}(-[a-z0-9]{2,8})?") ? code : ""
        }
    }

    typealias Row = [String: String]
    private func parse(_ row: Row, id: String, base: URL) throws -> MangaWork {
        let lang = Self.language(row["language"] ?? "")
        let title = row["title"] ?? "", zh = row["zhTitle"] ?? ""
        guard (!title.isEmpty || !zh.isEmpty), title.utf16.count <= 512, zh.utf16.count <= 512 else { throw MangaError.invalid }
        var work = MangaWork(source: source, key: id, title: title.isEmpty ? zh : title,
                             summary: row["description"] ?? "", author: row["author"] ?? "",
                             zhTitle: zh, zhSummary: row["zhSummary"] ?? "", year: row["year"] ?? "")
        if !lang.isEmpty { work.languages = [lang] }
        if lang.hasPrefix("zh") {
            if work.zhTitle.isEmpty { work.zhTitle = work.title.mangaChinese }
            if work.zhSummary.isEmpty { work.zhSummary = work.summary.mangaChinese }
        }
        if let web = row["web"], !web.isEmpty {
            work.web = try ComicPublicHTTP.url(web, relativeTo: base, hosts: [rule.host])
        }
        // An out-of-scope thumbnail is not permission to fetch it. It does not
        // invalidate the other works, whose page hosts are checked independently.
        if let link = row["cover"], !link.isEmpty {
            work.cover = try? ComicPublicHTTP.url(link, relativeTo: base, hosts: rule.hosts, upgradeImage: true)
        }
        return work
    }

    func search(_ query: MangaQuery) async throws -> MangaResults {
        guard (0...10000).contains(query.page), !query.text.isEmpty, query.text.utf16.count <= 768,
              query.cursor.utf16.count <= 768, ![".",".."].contains(query.text), ![".",".."].contains(query.cursor) else {
            throw MangaError.invalid
        }
        let ep = rule.search
        let raw = ep.path.replacingOccurrences(of: "{query}", with: query.encoded)
            .replacingOccurrences(of: "{page}", with: String(query.page + (ep.firstPage ?? 1)))
            .replacingOccurrences(of: "{offset}", with: String(query.page * (ep.pageSize ?? 20)))
            .replacingOccurrences(of: "{cursor}", with: MangaQuery(text: query.cursor).encoded)
        let address = try ComicPublicHTTP.url(rule.origin + raw, hosts: [rule.host])
        let result = try await StaticComicMap.parse(get(address), rule: rule, endpoint: ep, limit: 200)
        var books = [MangaWork](), seen = Set<String>()
        for row in result.entries {
            let id = try identifier(row["id"] ?? "")
            if seen.insert(id).inserted { books.append(try parse(row, id: id, base: address)) }
        }
        var next: String?
        if ep.next != nil {
            if !["","false","0"].contains(result.next.lowercased()) {
                guard result.next.utf16.count <= 768 else { throw MangaError.invalid }
                if ep.path.contains("{cursor}") {
                    if result.next != query.cursor { next = result.next }
                } else { next = String(query.page + 1) }
            }
        } else if (ep.path.contains("{page}") || ep.path.contains("{offset}")) && result.entries.count >= ep.pageSize ?? 20 {
            next = String(query.page + 1)
        }
        return MangaResults(works: books, next: next)
    }

    func detail(_ id: String) async throws -> MangaDetails {
        let location = try url(rule.details, id), listURL = try url(rule.chapters, id)
        let data = try await get(location)
        guard let row = try StaticComicMap.parse(data, rule: rule, endpoint: rule.details, limit: 1, detail: true).entries.first else {
            throw MangaError.invalid
        }
        if let raw = row["id"], try identifier(raw) != id { throw MangaError.changed }
        let work = try parse(row, id: id, base: location)
        let bytes = try await location == listURL ? data : get(listURL)
        let rows = try StaticComicMap.parse(bytes, rule: rule, endpoint: rule.chapters, limit: 10_000).entries
        var issues = [MangaIssue](), seen = Set<String>()
        for item in rows {
            let key = try id + ":" + identifier(item["id"] ?? "", owner: id)
            guard seen.insert(key).inserted, let title = item["title"], (1...512).contains(title.utf16.count),
                  (item["volume"] ?? "").utf16.count <= 32, (item["number"] ?? "").utf16.count <= 32,
                  (item["group"] ?? "").utf16.count <= 120 else { throw MangaError.invalid }
            issues.append(MangaIssue(id: key, title: title, volume: item["volume"] ?? "", number: item["number"] ?? "",
                                     language: Self.language(item["language"] ?? ""), group: item["group"] ?? "",
                                     pages: min(5000, max(0, Int(item["pageCount"] ?? "") ?? 0))))
        }
        guard !issues.isEmpty else { throw MangaError.empty }
        return MangaDetails(work: work, issues: MangaIssue.chronological(issues))
    }

    func pages(_ id: String) async throws -> MangaPages {
        let pair = id.components(separatedBy: ":")
        guard pair.count == 2 else { throw MangaError.invalid }
        let address = try url(rule.pages, pair[0], pair[1])
        let rows = try await StaticComicMap.parse(get(address), rule: rule, endpoint: rule.pages, limit: 5000).entries
        var images = [MangaPicture]()
        for (i, item) in rows.enumerated() {
            let raw = item["url"] ?? ""
            if raw.isEmpty, rule.adapter == "htmlV1", i > 0, i == rows.count - 1 { break }
            guard !raw.isEmpty else { throw MangaError.damaged }
            let url = try ComicPublicHTTP.url(raw, relativeTo: address, hosts: rule.hosts, upgradeImage: true)
            images.append(MangaPicture(standard: url))
        }
        guard !images.isEmpty else { throw MangaError.empty }
        return MangaPages(pictures: images)
    }
}
