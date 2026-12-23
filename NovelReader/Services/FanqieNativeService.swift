import Foundation

/// Native public-chapter client for Fanqie. It never executes page scripts and only
/// consumes the JSON state embedded in the work and reader pages.
final class FanqieNativeService: @unchecked Sendable {
    static let site = "https://fanqienovel.com"
    static let pagePrefix = site + "/page/"
    private static let directoryPrefix = site + "/api/reader/directory/detail?bookId="
    private static let readerPrefix = site + "/reader/"
    private static let desktopUA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/143.0.0.0 Safari/537.36"

    private let session: URLSession
    private let gate = FanqieRequestGate()

    init(session: URLSession = .shared) { self.session = session }

    static func result(from value: String) -> OnlineBookResult? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let match = trimmed.range(of: #"(?:https?://(?:www\.)?fanqienovel\.com/page/)?([0-9]{10,22})/?(?:[?#].*)?$"#, options: .regularExpression) else { return nil }
        let full = String(trimmed[match])
        let id = full.replacingOccurrences(of: #".*?([0-9]{10,22}).*"#, with: "$1", options: .regularExpression)
        return OnlineBookResult(sourceID: "fanqie", sourceName: "番茄小说", bookName: "番茄作品", author: "", category: "", latestChapter: "", lastUpdateTime: "", status: "", url: Self.pagePrefix + id)
    }

    func search(keyword: String) async throws -> [OnlineBookResult] {
        var output: [String: OnlineBookResult] = [:]
        var offset = 0
        for _ in 0..<3 {
            let response = try await requestJSON(path: "https://novel.snssdk.com/api/novel/channel/homepage/search/search/v1/", query: [("aid", "1967"), ("offset", String(offset)), ("q", keyword)])
            let data = response["data"] as? [String: Any] ?? response
            let rows = data["ret_data"] as? [[String: Any]] ?? []
            let before = output.count
            for row in rows {
                if let nested = row["book_data"] as? [[String: Any]] { nested.forEach { add($0, to: &output) }
                } else if let nested = row["book_data"] as? [String: Any] { add(nested, to: &output)
                } else { add(row, to: &output) }
            }
            let hasMore = data["has_more"] as? Bool ?? false
            let next = data["offset"] as? Int ?? offset
            guard hasMore, next > offset, output.count > before else { break }
            offset = next
        }
        return Array(output.values)
    }

    func metadata(for result: OnlineBookResult) async throws -> (OnlineBookResult, String) {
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
        for volume in volumes {
            for raw in volume {
                guard let item = raw as? [String: Any], let itemID = item["itemId"] as? String,
                      !itemID.isEmpty,
                      seen.count < allIDs.count, allIDs[seen.count] == itemID, seen.insert(itemID).inserted else { throw FanqieNativeError.invalidDirectory }
                let title = clean(item["title"] as? String)
                guard !title.isEmpty else { throw FanqieNativeError.invalidDirectory }
                guard isAvailable(item) else { continue }
                if chapters.isEmpty && ["版权信息页", "书封页", "封面", "书名页"].contains(title) { continue }
                chapters.append(OnlineChapterReference(title: title, url: Self.readerPrefix + itemID))
            }
        }
        guard seen.count == allIDs.count, !chapters.isEmpty else { throw FanqieNativeError.noReadableChapters }
        let source = OnlineBookSource(id: "fanqie", name: "番茄小说", baseURL: Self.site + "/", enabled: true,
                                      defaultSelected: true, mayRequireVerification: true, needProxy: false,
                                      comment: "番茄原生公开章节，锁定和试读章节不收录", search: nil, book: nil, toc: nil, chapter: nil, crawl: nil)
        return OnlineBookDetail(result: enriched, source: source, title: enriched.bookName, author: enriched.author,
                                category: enriched.category, introduction: intro, chapters: chapters)
    }

    func download(_ detail: OnlineBookDetail, existingContents: [String?],
                  progress: @MainActor @escaping (Int, Int, String) -> Void,
                  checkpoint: @MainActor @escaping (Int, String) throws -> Void) async throws -> BookRecord {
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

    private func add(_ row: [String: Any], to output: inout [String: OnlineBookResult]) {
        let id = clean(row["book_id"] as? String)
        guard !id.isEmpty, var result = Self.result(from: id) else { return }
        let name = clean(row["book_name"] as? String ?? row["title"] as? String)
        guard !name.isEmpty else { return }
        result.bookName = name
        result.author = clean(row["author"] as? String)
        result.category = clean(row["category"] as? String)
        result.latestChapter = clean(row["last_chapter_title"] as? String)
        output[result.url] = result
    }

    private func chapter(_ reference: OnlineChapterReference, bookID: String) async throws -> String {
        let state = try await pageState(url: reference.url)
        guard let reader = state["reader"] as? [String: Any], let item = reader["chapterData"] as? [String: Any],
              item["itemId"] as? String == reference.url.split(separator: "/").last.map(String.init),
              item["bookId"] as? String == bookID, clean(item["title"] as? String) == reference.title,
              isAvailable(item), let raw = item["content"] as? String else { throw FanqieNativeError.invalidChapter(reference.title) }
        let words = item["chapterWordNumber"] as? Int ?? Int(item["chapterWordNumber"] as? String ?? "") ?? 0
        let body = try FanqieTextDecoder.decode(raw, words: words)
        let length = body.filter { !$0.isWhitespace }.utf16.count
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
        await gate.wait()
        let authenticated = FanqieWebSession.shared.enabled && Self.isAuthenticatedEndpoint(url)
        let cookie = authenticated ? await FanqieWebSession.shared.cookieHeader(for: url) : nil
        if authenticated && cookie == nil { throw FanqieNativeError.sessionUnavailable }
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        request.httpShouldHandleCookies = false
        request.setValue(Self.desktopUA, forHTTPHeaderField: "User-Agent")
        request.setValue(Self.site, forHTTPHeaderField: "Referer")
        request.setValue("zh-CN,zh;q=0.9,en;q=0.8", forHTTPHeaderField: "Accept-Language")
        if let cookie { request.setValue(cookie, forHTTPHeaderField: "Cookie") }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { throw FanqieNativeError.unavailable }
        return data
    }

    private static func isAuthenticatedEndpoint(_ url: URL) -> Bool {
        guard url.host?.lowercased().hasSuffix("fanqienovel.com") == true else { return false }
        return url.path.hasPrefix("/reader/") || url.path == "/api/reader/directory/detail"
    }

    private func isAvailable(_ item: [String: Any]) -> Bool {
        guard item["isChapterLock"] as? Bool != true, (item["needPay"] as? Int ?? 0) == 0 else { return false }
        for key in ["isPreview", "isTrial"] {
            if let value = item[key], !(value is NSNull), !(value as? Bool == false), !(value as? String == "false" || value as? String == "0") { return false }
        }
        return true
    }

    private func clean(_ value: String?) -> String { (value ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
}

private actor FanqieRequestGate {
    private var last = Date.distantPast
    func wait() async {
        let delay = max(0, 0.65 - Date().timeIntervalSince(last))
        if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
        last = Date()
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
