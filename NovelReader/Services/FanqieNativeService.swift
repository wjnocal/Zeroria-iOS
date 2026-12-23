import Foundation

/// Native public-chapter client for Fanqie. It never executes page scripts and only
/// consumes the JSON state embedded in the work and reader pages.
final class FanqieNativeService: @unchecked Sendable {
    static let site = "https://fanqienovel.com"
    static let pagePrefix = site + "/page/"
    private static let directoryPrefix = site + "/api/reader/directory/detail?bookId="
    private static let readerPrefix = site + "/reader/"
    private static let desktopUA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/143.0.0.0 Safari/537.36"

    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    private let session: URLSession
    private static let gate = FanqieRequestGate()

    init(session: URLSession = .shared) { self.session = session }

    static func result(from value: String) -> OnlineBookResult? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let match = trimmed.firstMatch(of: /^(?:https?:\/\/(?:www\.)?fanqienovel\.com\/page\/)?([0-9]{10,22})\/?(?:[?#].*)?$/) else { return nil }
        let id = String(match.1)
        return OnlineBookResult(sourceID: "fanqie", sourceName: "番茄小说", bookName: "番茄作品", author: "", category: "", latestChapter: "", lastUpdateTime: "", status: "", url: Self.pagePrefix + id)
    }

    func search(keyword: String) async throws -> [OnlineBookResult] {
        var output: [OnlineBookResult] = []
        var seen = Set<String>()
        var offset = 0
        for _ in 0..<3 {
            var page: [String: Any]?
            for host in ["novel.snssdk.com", "api-lf.fanqiesdk.com"] {
                try Task.checkCancellation()
                let endpoint = "https://\(host)/api/novel/channel/homepage/search/search/v1/"
                guard let response = try? await requestJSON(path: endpoint, query: [
                    ("aid", "1967"), ("offset", String(offset)), ("q", keyword)
                ]) else { continue }
                let payload = response["data"] as? [String: Any] ?? response
                if payload["ret_data"] is [[String: Any]] { page = payload; break }
            }
            try Task.checkCancellation()
            guard let data = page, let rows = data["ret_data"] as? [[String: Any]] else {
                if !output.isEmpty { break }
                throw FanqieNativeError.unavailable
            }
            let before = output.count
            for row in rows {
                let entries = row["book_data"] as? [[String: Any]] ?? [row["book_data"] as? [String: Any] ?? row]
                for entry in entries {
                    if let result = searchResult(entry), seen.insert(result.url).inserted { output.append(result) }
                }
            }
            let hasMore = data["has_more"] as? Bool ?? false
            let next = data["offset"] as? Int ?? offset
            guard hasMore, next > offset, output.count > before else { break }
            offset = next
        }
        return output
    }

    func metadata(for result: OnlineBookResult) async throws -> (OnlineBookResult, String) {
        guard Self.result(from: result.url)?.url == result.url else { throw FanqieNativeError.invalidWork }
        let state = try await pageState(url: result.url)
        guard let page = state["page"] as? [String: Any], let bookID = page["bookId"] as? String,
              result.url == Self.pagePrefix + bookID else { throw FanqieNativeError.invalidWork }
        let title = clean(page["bookName"] as? String)
        guard !title.isEmpty else { throw FanqieNativeError.invalidWork }
        var enriched = result
        enriched.bookName = title
        enriched.author = clean(page["author"] as? String)
        enriched.category = clean(page["category"] as? String)
        enriched.latestChapter = clean(page["lastChapterTitle"] as? String)
        return (enriched, clean(page["abstract"] as? String))
    }

    func detail(for result: OnlineBookResult) async throws -> OnlineBookDetail {
        let (enriched, intro) = try await metadata(for: result)
        guard let id = enriched.url.split(separator: "/").last else { throw FanqieNativeError.invalidWork }
        let response = try await requestJSON(path: Self.directoryPrefix + id)
        let data = response["data"] as? [String: Any] ?? response
        guard let allIDs = data["allItemIds"] as? [String], let volumes = data["chapterListWithVolume"] as? [[Any]] else { throw FanqieNativeError.invalidDirectory }
        var seen = Set<String>()
        var chapters: [OnlineChapterReference] = []
        var lockedChapterCount = 0
        var skippedChapterCount = 0
        for volume in volumes {
            for raw in volume {
                guard let item = raw as? [String: Any], let itemID = item["itemId"] as? String,
                      itemID.wholeMatch(of: /[0-9]{10,22}/) != nil,
                      seen.count < allIDs.count, allIDs[seen.count] == itemID, seen.insert(itemID).inserted else { throw FanqieNativeError.invalidDirectory }
                if let order = item["realChapterOrder"], Int(String(describing: order)) != seen.count {
                    throw FanqieNativeError.invalidDirectory
                }
                let title = clean(item["title"] as? String)
                guard !title.isEmpty else { throw FanqieNativeError.invalidDirectory }
                guard isAvailable(item) else {
                    lockedChapterCount += 1
                    continue
                }
                if chapters.isEmpty && ["版权信息", "版权信息页", "书封页", "封面", "书名页"].contains(title) {
                    skippedChapterCount += 1
                    continue
                }
                chapters.append(OnlineChapterReference(title: title, url: Self.readerPrefix + itemID))
            }
        }
        guard seen.count == allIDs.count else { throw FanqieNativeError.invalidDirectory }
        guard !chapters.isEmpty || lockedChapterCount > 0 else { throw FanqieNativeError.noReadableChapters }
        let source = OnlineBookSource(id: "fanqie", name: "番茄小说", baseURL: Self.site + "/", enabled: true,
                                      defaultSelected: true, mayRequireVerification: true, needProxy: false,
                                      comment: "番茄原生公开章节，锁定和试读章节不收录", search: nil, book: nil, toc: nil, chapter: nil, crawl: nil)
        return OnlineBookDetail(result: enriched, source: source, title: enriched.bookName, author: enriched.author,
                                category: enriched.category, introduction: intro, chapters: chapters,
                                lockedChapterCount: lockedChapterCount, skippedChapterCount: skippedChapterCount)
    }

    func download(_ detail: OnlineBookDetail, existingContents: [String?],
                  progress: @MainActor @escaping (Int, Int, String) -> Void,
                  checkpoint: @MainActor @escaping (Int, String) throws -> Void) async throws -> BookRecord {
        guard !detail.chapters.isEmpty else { throw FanqieNativeError.noReadableChapters }
        var contents = Array<String?>(repeating: nil, count: detail.chapters.count)
        for index in contents.indices where existingContents.indices.contains(index) { contents[index] = existingContents[index] }
        var completed = contents.compactMap { $0 }.count
        let bookID = detail.result.url.split(separator: "/").last.map(String.init) ?? ""
        for index in contents.indices where contents[index] == nil {
            try Task.checkCancellation()
            let body = try await chapter(detail.chapters[index], bookID: bookID)
            contents[index] = body
            completed += 1
            try await checkpoint(index, body)
            await progress(completed, contents.count, detail.chapters[index].title)
        }
        return BookRecord(title: detail.title, author: detail.author, fileType: .txt,
                          bookDescription: [detail.introduction, "来源：番茄小说\n\(detail.result.url)"].filter { !$0.isEmpty }.joined(separator: "\n\n"),
                          chapters: detail.chapters.indices.map { Chapter(title: detail.chapters[$0].title, content: contents[$0] ?? "") })
    }

    private func searchResult(_ row: [String: Any]) -> OnlineBookResult? {
        let id = clean(row["book_id"] as? String ?? (row["book_id"] as? NSNumber)?.stringValue)
        guard !id.isEmpty, var result = Self.result(from: id) else { return nil }
        let name = clean(row["book_name"] as? String ?? row["title"] as? String)
        guard !name.isEmpty else { return nil }
        result.bookName = name
        result.author = clean(row["author"] as? String)
        result.category = clean(row["category"] as? String)
        result.latestChapter = clean(row["last_chapter_title"] as? String)
        return result
    }

    private func chapter(_ reference: OnlineChapterReference, bookID: String) async throws -> String {
        guard reference.url.hasPrefix(Self.readerPrefix), let url = URL(string: reference.url),
              Self.isAuthenticatedEndpoint(url) else { throw FanqieNativeError.invalidDirectory }
        let state = try await pageState(url: reference.url)
        guard let reader = state["reader"] as? [String: Any], let item = reader["chapterData"] as? [String: Any],
              item["itemId"] as? String == reference.url.split(separator: "/").last.map(String.init),
              item["bookId"] as? String == bookID, clean(item["title"] as? String) == reference.title,
              isAvailable(item), let raw = item["content"] as? String else { throw FanqieNativeError.invalidChapter(reference.title) }
        let body = decodeBody(raw)
        let words = item["chapterWordNumber"] as? Int ?? 0
        let length = body.filter { !$0.isWhitespace }.count
        guard !body.isEmpty, words == 0 || length + max(8, words / 10) >= words,
              !body.contains("打开番茄小说APP"), !body.contains("本章未完，请点击下一页") else { throw FanqieNativeError.truncatedChapter(reference.title) }
        return reference.title + "\n\n" + body
    }

    private func pageState(url: String) async throws -> [String: Any] {
        guard let html = String(data: try await requestData(url: url), encoding: .utf8),
              let start = html.range(of: #"window\.__INITIAL_STATE__\s*=\s*"#, options: .regularExpression),
              let objectStart = html[start.upperBound...].firstIndex(of: "{"),
              let end = balancedObjectEnd(in: html, from: objectStart) else { throw FanqieNativeError.invalidPage }
        var json = String(html[objectStart...end])
        json = json.replacingOccurrences(of: #"(?<=[:,\[])\s*undefined(?=\s*[,}\]])"#, with: "null", options: .regularExpression)
        guard let value = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any] else { throw FanqieNativeError.invalidPage }
        return value
    }

    private func requestJSON(path: String, query: [(String, String)] = []) async throws -> [String: Any] {
        let data = try await requestData(path: path, query: query)
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (root["code"] as? Int ?? 0) == 0 || root["data"] != nil else { throw FanqieNativeError.unavailable }
        return root
    }

    private func requestData(url: String) async throws -> Data { try await requestData(path: url) }
    private func requestData(path: String, query: [(String, String)] = []) async throws -> Data {
        guard var components = URLComponents(string: path) else { throw FanqieNativeError.invalidPage }
        if !query.isEmpty { components.queryItems = query.map { URLQueryItem(name: $0.0, value: $0.1) } }
        guard let url = components.url else { throw FanqieNativeError.invalidPage }
        try await Self.gate.wait()
        let authenticated = FanqieWebSession.shared.enabled && Self.isAuthenticatedEndpoint(url)
        let cookie = authenticated ? await FanqieWebSession.shared.cookieHeader(for: url) : nil
        if authenticated && cookie == nil { throw FanqieNativeError.sessionUnavailable }
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        request.httpShouldHandleCookies = false
        request.setValue(Self.desktopUA, forHTTPHeaderField: "User-Agent")
        request.setValue(Self.site, forHTTPHeaderField: "Referer")
        request.setValue("zh-CN,zh;q=0.9,en;q=0.8", forHTTPHeaderField: "Accept-Language")
        if let cookie {
            guard cookie.utf8.allSatisfy({ (32...126).contains($0) }) else { throw FanqieNativeError.sessionUnavailable }
            request.cachePolicy = .reloadIgnoringLocalCacheData
            request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
            request.setValue(cookie, forHTTPHeaderField: "Cookie")
        }
        let (data, response) = try await session.data(for: request, delegate: NoRedirect())
        if authenticated, let http = response as? HTTPURLResponse,
           (300..<400).contains(http.statusCode) || [401, 403].contains(http.statusCode) {
            throw FanqieNativeError.sessionUnavailable
        }
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { throw FanqieNativeError.unavailable }
        return data
    }

    static func isAuthenticatedEndpoint(_ url: URL) -> Bool {
        url.absoluteString.wholeMatch(of: /https:\/\/fanqienovel\.com\/(?:reader\/[0-9]{10,22}|api\/reader\/directory\/detail\?bookId=[0-9]{10,22})/) != nil
    }

    private func isAvailable(_ item: [String: Any]) -> Bool {
        guard item["isChapterLock"] as? Bool == false,
              let pay = item["needPay"], String(describing: pay) == "0" else { return false }
        for key in ["isPreview", "isTrial"] {
            guard let value = item[key], !(value is NSNull) else { continue }
            if !["false", "0"].contains(String(describing: value).lowercased()) { return false }
        }
        return true
    }

    private func decodeBody(_ value: String) -> String {
        var text = value.replacingOccurrences(of: #"<script[^>]*>.*?</script>|<style[^>]*>.*?</style>|<noscript[^>]*>.*?</noscript>"#, with: "", options: [.regularExpression, .caseInsensitive])
        text = text.replacingOccurrences(of: #"<br\s*/?>|</p>|</div>|</section>|</h[1-6]>|</li>|</blockquote>"#, with: "\n", options: [.regularExpression, .caseInsensitive])
        text = text.replacingOccurrences(of: #"<img[^>]*>"#, with: "", options: [.regularExpression, .caseInsensitive])
        text = text.replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
        text = decodeGlyphs(text).replacingOccurrences(of: "&nbsp;", with: " ").replacingOccurrences(of: "&amp;", with: "&")
        return text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    private func decodeGlyphs(_ text: String) -> String {
        let glyphs = "D在主特家军然表场4要只v和_6别还g现儿岁__此象月3出战工相o男直失世F都平文什VO将真T那当_会立些u是十张学气大爱两命全后东性通被1它乐接而感车山公了常以何可话先pi叫轻M士w着变尔快l个说少色里安花远7难师放t报认面道S_克地度I好机U民写把万同水新没书电吃像斯5为y白几日教看但第加候作上拉住有法r事应位利你声身国问马女他Y比父xAHNsX边美对所金活回意到z从j知又因点Q三定8Rb正或夫向德听更_得告并本q过记L让打f人就者去原满体做经K走如孩cG给使物_最笑部_员等受k行一条果动光门头见往自解成处天能于名其发总母的死手入路进心来h时力多开已许d至由很界n小与Z想代么分生口再妈望次西风种带J_实情才这_E我神格长觉间年眼无不亲关结0友信下却重己老2音字m呢明之前高PB目太e9起稜她也W用方子英每理便四数期中C外样a海们任"
        var result = ""
        for ch in text {
            let scalar = ch.unicodeScalars.first?.value ?? 0
            if scalar >= 0xe000 && scalar <= 0xf8ff {
                let index = Int(scalar - 0xe3e8)
                if index >= 0 && index < glyphs.count {
                    result.append(glyphs[glyphs.index(glyphs.startIndex, offsetBy: index)])
                    continue
                }
            }
            result.append(ch)
        }
        return result
    }

    private func clean(_ value: String?) -> String { (value ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
}

private actor FanqieRequestGate {
    private var next = ContinuousClock.now
    func wait() async throws {
        while next > .now { try await Task.sleep(until: next, clock: .continuous) }
        try Task.checkCancellation()
        next = .now + .seconds(1)
    }
}

private enum FanqieNativeError: LocalizedError {
    case unavailable, sessionUnavailable, invalidPage, invalidWork, invalidDirectory, noReadableChapters, invalidChapter(String), truncatedChapter(String)
    var errorDescription: String? {
        switch self {
        case .unavailable: "番茄接口暂不可用，请稍后重试"
        case .sessionUnavailable: "番茄网页登录状态已失效，请重新登录后再试"
        case .invalidPage: "番茄网页没有返回有效作品数据"
        case .invalidWork: "番茄作品信息无效，请刷新重试"
        case .invalidDirectory: "番茄目录重复、乱序或缺章，请刷新重试"
        case .noReadableChapters: "当前没有可读章节，请确认番茄阅读权限"
        case .invalidChapter(let title): "番茄未返回有效章节：\(title)"
        case .truncatedChapter(let title): "番茄正文为空或疑似截断：\(title)"
        }
    }
}

private func balancedObjectEnd(in text: String, from start: String.Index) -> String.Index? {
    var depth = 0
    var quoted = false
    var escaped = false
    for index in text.indices[start...] {
        let ch = text[index]
        if quoted {
            if escaped { escaped = false }
            else if ch == "\\" { escaped = true }
            else if ch == "\"" { quoted = false }
            continue
        }
        if ch == "\"" { quoted = true }
        else if ch == "{" { depth += 1 }
        else if ch == "}" {
            depth -= 1
            if depth == 0 { return index }
        }
    }
    return nil
}
