import Foundation

struct Pixiv {
    static let root = "https://www.pixiv.net/"
    let http: MangaTransport
    static func validID(_ value: String) -> Bool { value.matchesRule("[1-9][0-9]{0,15}") }
    static func workID(_ input: String, type: String = "artworks") -> String? {
        if validID(input) { return input }
        guard let url = URL(string: input), let host = try? RuleDomain.origin(url),
              host == "www.pixiv.net" || host == "pixiv.net" else { return nil }
        let path = url.pathComponents
        guard path.count >= 3, path[path.count - 2] == type, let id = path.last, validID(id) else { return nil }
        return id
    }
    static func allowed(_ url: URL) -> Bool {
        guard let host = try? RuleDomain.origin(url) else { return false }
        return host == "i.pximg.net" || host == "i-cf.pximg.net"
    }

    private static func picture(_ s: String) -> URL? {
        guard let url = URL(string: s), allowed(url) else { return nil }
        return url
    }

    func api(_ path: String, _ items: [(String, String)] = [], rank: Bool = false) async throws -> JSONObject {
        let url = try MangaTransport.url(Self.root + (rank ? "" : "ajax/") + path, query: items + (rank ? [] : [("lang","zh")]))
        guard url.host == "www.pixiv.net" else { throw MangaError.address }
        if http.throttle { try await MangaRate.shared.wait("pixiv", ms: 550) }
        let root = try await http.json(MangaTransport.request(url, referrer: Self.root), limit: 8 * 1024 * 1024)
        guard !root.flag("error"), rank || root["body"] != nil else { throw MangaError.denied }
        return root
    }

    static func parse(_ item: JSONObject, rank: Bool = false) -> MangaWork? {
        if rank {
            let flags = item.object("illust_content_type")
            guard flags.int("sexual", or: -1) == 0, !flags.flag("grotesque"),
                  !item.flag("is_masked", or: true) else { return nil }
        } else {
            guard item.int("xRestrict", or: -1) == 0, item.int("restrict", or: -1) == 0,
                  item.int("visibilityScope") == 0, !item.flag("isMasked"),
                  !item.flag("isUnlisted"), !item.flag("isLoginOnly") else { return nil }
        }
        let type = item.int(rank ? "illust_type" : "illustType", or: -1)
        let id = item.string(rank ? "illust_id" : "id"), pages = item.int(rank ? "illust_page_count" : "pageCount")
        let urls = item.object("urls")
        guard validID(id), [0, 1].contains(type), (1...1000).contains(pages),
              let cover = [item.string("url"), urls.string("small"), urls.string("regular")].compactMap(picture).first else { return nil }
        let text = item.string("title")
        var work = MangaWork(source: "pixiv", key: id, title: text.isEmpty ? "作品 " + id : text)
        work.web = URL(string: root + "artworks/" + id)
        work.cover = cover
        work.status = type == 1 ? "漫画" : "插画"
        work.pageCount = pages
        work.author = item.string(rank ? "user_name" : "userName")
        let creator = item.string(rank ? "user_id" : "userId")
        work.creator = validID(creator) ? creator : ""
        work.summary = item.string("description").plainMangaText
        let translation = item.object("titleCaptionTranslation")
        work.zhTitle = translation.string("workTitle").plainMangaText.mangaChinese
        work.zhSummary = translation.string("workCaption").plainMangaText.mangaChinese
        work.year = String(item.string("createDate").prefix(10))
        work.views = item.int(rank ? "view_count" : "viewCount")
        work.rank = item.int("rank")
        let tags = (item["tags"] as? [Any]) ?? (item.object("tags")["tags"] as? [Any] ?? [])
        for tag in tags {
            let data = tag as? JSONObject ?? [:]
            let name = (tag as? String) ?? data.string("tag")
            if ["R-18","R-18G","R18","R18G"].contains(name.uppercased()) { return nil }
            if !name.isEmpty && work.tags.count < 24 {
                work.tags.append(name)
                let labels = data.object("translation")
                work.tagNames[name] = ["zh","zh_tw","en"].map { labels.string($0).mangaChinese }.first { !$0.isEmpty }
            }
        }
        let nav = item.object("seriesNavData")
        if validID(nav.string("seriesId")) {
            work.series = nav.string("seriesId")
            work.seriesTitle = nav.string("title")
            let prev = nav.object("prev").string("id"), next = nav.object("next").string("id")
            if validID(prev) { work.previous = prev }
            if validID(next) { work.next = next }
        }
        return work
    }

    func search(_ q: MangaQuery) async throws -> MangaResults {
        guard (0...999).contains(q.page), q.text.utf16.count <= 160, ![".",".."].contains(q.text) else { throw MangaError.invalid }
        let p = q.page + 1, type = q.illustration ? "illust" : "manga"
        if !q.artist.isEmpty { return try await artist(q.artist, page: p) }
        if !q.series.isEmpty { return try await series(q.series, page: p) }
        if !q.related.isEmpty {
            guard Self.validID(q.related) else { throw MangaError.invalid }
            let body = try await api("illust/\(q.related)/recommend/init", [("limit","18")]).object("body")
            return MangaResults(works: body.rows("illusts").compactMap { Self.parse($0) })
        }
        if let work = Self.workID(q.text) { return try await MangaResults(works: [detail(work).work]) }
        if let user = Self.workID(q.text, type: "users") { return try await artist(user, page: p) }
        if q.text.isEmpty && q.feed == "recommended" && p == 1 {
            if let response = try? await api("search/suggestion") {
                let body = response.object("body")
                let works = body.rows("thumbnails").compactMap { Self.parse($0) }.filter { ($0.status == "插画") == q.illustration }
                let suggestions = body.object("popularTags").rows(type).map { $0.string("tag") }.filter { !$0.isEmpty }
                if !works.isEmpty { return MangaResults(works: works, suggestions: suggestions) }
            }
            try Task.checkCancellation()
        }
        let term = q.text.isEmpty && q.feed == "latest" ? (q.illustration ? "イラスト" : "漫画") : q.text
        if term.isEmpty {
            let period = ["daily","weekly","monthly"].contains(q.feed) ? q.feed : "weekly"
            let result = try await api("ranking.php", [("mode",period),("content",type),("format","json"),("p",String(p))], rank: true)
            return MangaResults(works: result.rows("contents").compactMap { Self.parse($0, rank: true) },
                                next: result.int("next") > p ? String(p) : nil)
        }
        let path = "search/" + (q.illustration ? "illustrations/" : "manga/") + MangaQuery(text: term).encoded
        let body = try await api(path, [("word",term),("mode","safe"),("s_mode", q.byTitle ? "s_tc" : "s_tag"),
                                       ("type",type),("p",String(p))]).object("body")
        let group = body.object(type)
        guard group["data"] != nil else { throw MangaError.invalid }
        let suggestions = body["relatedTags"] as? [String] ?? body.rows("relatedTags").map { $0.string("tag") }
        return MangaResults(works: group.rows("data").compactMap { Self.parse($0) },
                            next: group.int("lastPage") > p ? String(p) : nil, suggestions: suggestions)
    }

    func artist(_ id: String, page: Int) async throws -> MangaResults {
        guard Self.validID(id), (1...1000).contains(page) else { throw MangaError.invalid }
        let body = try await api("user/\(id)/profile/all").object("body")
        let keys = (Array(body.object("illusts").keys) + Array(body.object("manga").keys))
            .filter(Self.validID).sorted { (Int($0) ?? 0) > (Int($1) ?? 0) }
        let subset = Array(keys.dropFirst((page - 1) * 24).prefix(24))
        guard !subset.isEmpty else { return MangaResults(works: []) }
        let args = [("work_category","illustManga"),("is_first_page",page == 1 ? "1" : "0")] + subset.map { ("ids[]",$0) }
        let works = try await api("user/\(id)/profile/illusts", args).object("body").object("works")
        let result = subset.compactMap { Self.parse(works.object($0)) }.filter { $0.creator == id }
        return MangaResults(works: result, next: keys.count > page * 24 ? String(page) : nil)
    }

    func series(_ id: String, page: Int) async throws -> MangaResults {
        guard Self.validID(id), (1...1000).contains(page) else { throw MangaError.invalid }
        let body = try await api("series/\(id)", [("p",String(page))]).object("body")
        var order = [String: Int]()
        for item in body.object("page").rows("series") { order[item.string("workId")] = item.int("order") }
        var works = body.object("thumbnails").rows("illust").compactMap { Self.parse($0) }.filter { order[$0.key] != nil }
        for index in works.indices { works[index].rank = order[works[index].key] ?? 0 }
        return MangaResults(works: works.sorted { $0.rank > $1.rank }, next: (order.values.min() ?? 0) > 1 ? String(page) : nil)
    }

    func detail(_ id: String) async throws -> MangaDetails {
        guard Self.validID(id) else { throw MangaError.invalid }
        let item = try await api("illust/" + id).object("body")
        guard let work = Self.parse(item), work.key == id else { throw MangaError.restricted }
        let issue = MangaIssue(id: id, title: "\(work.status) · 全 \(work.pageCount) 页", language: "原文",
                               group: work.author, pages: work.pageCount)
        return MangaDetails(work: work, issues: [issue])
    }

    func pages(_ issue: MangaIssue) async throws -> MangaPages {
        let current = try await detail(issue.id).work
        let result = try await api("illust/\(issue.id)/pages")
        let rows = result.rows("body")
        guard rows.count == current.pageCount, issue.pages == 0 || issue.pages == rows.count else { throw MangaError.changed }
        let pictures = try rows.map { item -> MangaPicture in
            let urls = item.object("urls")
            guard let url = Self.picture(urls.string("regular")) else { throw MangaError.address }
            return MangaPicture(standard: url, small: Self.picture(urls.string("small")), original: Self.picture(urls.string("original")),
                                tall: item.int("width") > 0 && Double(item.int("height")) > 2.6 * Double(item.int("width")))
        }
        let revision = AndroidBookArchive.sha256(Data(pictures.map { $0.standard.absoluteString }.joined(separator: "\n").utf8))
        return MangaPages(pictures: pictures, revision: revision)
    }
}
