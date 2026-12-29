import Foundation

struct MangaDex {
    let http: MangaTransport
    private let includes = [("includes[]","cover_art"),("includes[]","author"),("includes[]","artist")]

    static func validID(_ id: String) -> Bool { UUID(uuidString: id) != nil && id.utf8.count == 36 }
    static func imageAllowed(_ url: URL) -> Bool {
        guard let host = try? RuleDomain.origin(url) else { return false }
        return host == "uploads.mangadex.org" || host.hasSuffix(".mangadex.network") || host.hasSuffix(".mangadex.org")
    }

    func api(_ path: String, _ items: [(String, String)] = []) async throws -> JSONObject {
        let url = try MangaTransport.url("https://api.mangadex.org/" + path, query: items)
        if http.throttle { try await MangaRate.shared.wait("dex", ms: 350) }
        let result = try await http.json(MangaTransport.request(url))
        guard result.string("result") == "ok" else { throw MangaError.invalid }
        return result
    }

    func search(_ query: MangaQuery) async throws -> MangaResults {
        guard (0..<500).contains(query.page), query.text.utf16.count <= 200 else { throw MangaError.invalid }
        let offset = Int(query.cursor) ?? (query.page * 20)
        guard (0...9980).contains(offset) else { throw MangaError.invalid }
        var items = [("limit","20"),("offset",String(offset)),("contentRating[]","safe")] + includes
        if !query.text.isEmpty { items.append(("title", query.text)) }
        else {
            let order = query.feed == "latest" ? "latestUploadedChapter" : query.feed == "rank" ? "followedCount" : "rating"
            items.append(("order[\(order)]","desc"))
        }
        for language in Self.languages(query.language) { items.append(("availableTranslatedLanguage[]", language)) }
        let root = try await api("manga", items)
        let rows = root.rows("data")
        guard root.int("offset", or: -1) == offset, rows.count <= 20, !rows.isEmpty || offset >= root.int("total") else {
            throw MangaError.invalid
        }
        let end = offset + rows.count
        return MangaResults(works: rows.compactMap(Self.parse),
                            next: !rows.isEmpty && end < min(10000, root.int("total")) ? String(end) : nil)
    }

    static func languages(_ code: String) -> [String] {
        switch code {
        case "zh", "zh-hk": return ["zh", "zh-hk"]
        case "all": return []
        default: return [code]
        }
    }

    static func parse(_ raw: JSONObject) -> MangaWork? {
        let id = raw.string("id"), a = raw.object("attributes")
        guard validID(id), a.string("contentRating") == "safe" else { return nil }
        let title = a.object("title"), summary = a.object("description"), aliases = a.rows("altTitles")
        func localized(_ items: [JSONObject], _ langs: [String]) -> String {
            for lang in langs where !lang.isEmpty {
                for item in items where !item.string(lang).isEmpty { return item.string(lang) }
            }
            return ""
        }
        let lang = a.string("originalLanguage")
        let base = localized([title] + aliases, [lang, lang + "-ro","en","ja","ko"])
        let fallback = title.keys.sorted().compactMap { title[$0] as? String }.first ?? ""
        let caption = base.isEmpty ? fallback : base
        guard !caption.isEmpty else { return nil }
        var value = MangaWork(source: "mangadex", key: id, title: caption)
        value.zhTitle = localized([title] + aliases, ["zh","zh-hk","zh-cn","zh-tw"])
        value.zhSummary = localized([summary], ["zh","zh-hk","zh-cn","zh-tw"]).plainMangaText
        value.summary = localized([summary], [lang,"en","ja","ko"]).plainMangaText
        value.aliases = ([title] + aliases).flatMap { $0.values.compactMap { $0 as? String } }.prefix(50).map { $0 }
        value.languages = (a["availableTranslatedLanguages"] as? [Any] ?? []).compactMap { $0 as? String }
        value.status = ["ongoing":"连载","completed":"完结","hiatus":"休刊","cancelled":"已停更"][a.string("status")] ?? ""
        value.year = a.string("year")
        value.web = URL(string: "https://mangadex.org/title/" + id)
        value.tags = a.rows("tags").compactMap {
            let name = localized([$0.object("attributes").object("name")], ["zh","zh-hk","en"])
            return name.isEmpty ? nil : name
        }
        var creators = [String]()
        for link in raw.rows("relationships") {
            let data = link.object("attributes")
            switch link.string("type") {
            case "cover_art":
                let name = data.string("fileName")
                if name.matchesRule("[A-Za-z0-9_-]+[.](?:jpg|png|jpeg|webp)") {
                    value.cover = URL(string: "https://uploads.mangadex.org/covers/\(id)/\(name).256.jpg")
                }
            case "author","artist":
                let name = data.string("name")
                if !name.isEmpty, !creators.contains(name) { creators.append(name) }
            default: break
            }
        }
        value.author = creators.joined(separator: " / ")
        return value
    }

    func detail(_ id: String, language: String) async throws -> MangaDetails {
        guard Self.validID(id) else { throw MangaError.invalid }
        let meta = try await api("manga/\(id)", includes)
        guard let work = Self.parse(meta.object("data")), work.key == id else { throw MangaError.restricted }
        var output = [MangaIssue](), seen = Set<String>()
        var args = [("limit","100"),("order[volume]","asc"),("order[chapter]","asc"),
                    ("includes[]","scanlation_group"),("contentRating[]","safe")]
        for lang in Self.languages(language) { args.append(("translatedLanguage[]",lang)) }
        var offset = 0
        while offset < 10000 {
            try Task.checkCancellation()
            let result = try await api("manga/\(id)/feed", args + [("offset",String(offset))])
            let rows = result.rows("data")
            guard result.int("offset", or: -1) == offset, rows.count <= 100 else { throw MangaError.invalid }
            for row in rows {
                let key = row.string("id"), attrs = row.object("attributes")
                guard Self.validID(key), seen.insert(key).inserted else { continue }
                let rel = row.rows("relationships")
                if let owner = rel.first(where: { $0.string("type") == "manga" }), owner.string("id") != id { throw MangaError.changed }
                var issue = MangaIssue(id: key, title: attrs.string("title"))
                issue.language = attrs.string("translatedLanguage")
                issue.volume = attrs.string("volume")
                issue.number = attrs.string("chapter")
                issue.pages = max(0, attrs.int("pages"))
                issue.unavailable = attrs.flag("isUnavailable") || !attrs.string("externalUrl").isEmpty || issue.pages == 0
                issue.group = rel.first(where: { $0.string("type") == "scanlation_group" })?.object("attributes").string("name") ?? ""
                issue.published = attrs.string("publishedAt")
                if issue.title.isEmpty { issue.title = issue.number.isEmpty ? "单篇" : "第 \(issue.number) 话" }
                output.append(issue)
            }
            offset += rows.count
            if rows.isEmpty || offset >= result.int("total") { break }
        }
        return MangaDetails(work: work, issues: output)
    }

    func pages(_ issue: MangaIssue) async throws -> MangaPages {
        guard !issue.unavailable, Self.validID(issue.id) else { throw MangaError.denied }
        let root = try await api("at-home/server/\(issue.id)")
        let chapter = root.object("chapter"), hash = chapter.string("hash"), base = root.string("baseUrl")
        guard let url = URL(string: base), Self.imageAllowed(url), url.path.isEmpty || url.path == "/",
              url.query == nil, hash.matchesRule("[a-f0-9]{16,128}"),
              let names = chapter["data"] as? [String], (1...5000).contains(names.count) else { throw MangaError.invalid }
        let small = chapter["dataSaver"] as? [String] ?? []
        func image(_ folder: String, _ file: String) throws -> URL {
            guard file.matchesRule("[A-Za-z0-9_-]+[.](?i:jpg|jpeg|png|webp|gif|avif)") else { throw MangaError.address }
            return url.appendingPathComponent(folder).appendingPathComponent(hash).appendingPathComponent(file)
        }
        let images = try names.enumerated().map { offset, file in
            try MangaPicture(standard: image("data", file), small: small.count == names.count ? image("data-saver", small[offset]) : nil)
        }
        return MangaPages(pictures: images, revision: hash)
    }
}
