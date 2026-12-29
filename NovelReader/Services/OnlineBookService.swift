import CoreFoundation
import Foundation

struct OnlineSearchUpdate: Sendable {
    var message: String
    var completed: Int
    var total: Int
    var matches: [OnlineBookResult] = []
    var failed = false
    var sourceID = ""
    var failure: String?
}

final class OnlineBookService: @unchecked Sendable {
    private let searchCache = NovelSearchCache()
    private let parser: HTMLDOMParser
    private let session: URLSession
    private let fanqie: FanqieNativeService
    let sources: [OnlineBookSource]

    @MainActor
    init(bundle: Bundle = .main, session: URLSession = .shared) throws {
        self.session = session
        fanqie = FanqieNativeService(session: session)
        parser = HTMLDOMParser()
        let direct = bundle.url(forResource: "online_sources", withExtension: "json")
        let nested = bundle.url(forResource: "online_sources", withExtension: "json", subdirectory: "Resources")
        guard let url = direct ?? nested else { throw OnlineBookError.missingSourceFile }
        let builtins = try JSONDecoder().decode([OnlineBookSource].self, from: Data(contentsOf: url))
        sources = SourceCatalog.novels.currentNovels(from: builtins)
    }

    func search(
        keyword: String,
        sourceIDs: Set<String>,
        progress: @MainActor @escaping (OnlineSearchUpdate) -> Void
    ) async throws -> [OnlineBookResult] {
        let keyword = clean(keyword)
        guard !keyword.isEmpty else { throw OnlineBookError.emptySearch }
        let selected = sources.filter { $0.isSearchable && (sourceIDs.isEmpty || sourceIDs.contains($0.id)) }
        var results: [OnlineBookResult] = []
        try await withThrowingTaskGroup(of: (OnlineBookSource, [OnlineBookResult], String?).self) { group in
            var next = selected.makeIterator()
            func submit() {
                guard let source = next.next() else { return }
                group.addTask { [self] in
                    try Task.checkCancellation()
                    let identity = source.id == "fanqie" ? await FanqieWebSession.shared.searchIdentity() : "public"
                    let key = NovelSearchCache.Key(keyword: keyword, source: source, session: identity)
                    if let rows = await searchCache.value(key) { return (source, rows, nil) }
                    do {
                        let rows = Array(try await search(source: source, keyword: keyword).prefix(100))
                        try Task.checkCancellation()
                        await SourceAvailability.shared.record(source.id, outcome: .connected)
                        await searchCache.save(rows, for: key)
                        return (source, rows, nil)
                    } catch {
                        try Task.checkCancellation()
                        let status = SourceOutcome.classify(error)
                        await SourceAvailability.shared.record(source.id, outcome: status)
                        return (source, [], status.rawValue)
                    }
                }
            }
            for _ in 0..<min(5, selected.count) { submit() }
            var count = 0
            var seen = Set<String>()
            while let (source, rows, failure) = try await group.next() {
                try Task.checkCancellation()
                let batch = rows.filter { seen.insert($0.id).inserted }
                results += batch
                count += 1
                await progress(OnlineSearchUpdate(message: source.name, completed: count, total: selected.count, matches: batch,
                                                  failed: failure != nil, sourceID: source.id, failure: failure))
                submit()
            }
        }
        var seen = Set<String>()
        return results.filter { seen.insert($0.id).inserted }
    }

    func metadata(for result: OnlineBookResult) async throws -> (OnlineBookResult, String) {
        guard let source = sources.first(where: { $0.id == result.sourceID }) else {
            throw OnlineBookError.invalidSource(result.sourceID)
        }
        if source.id == "fanqie" { return try await fanqie.metadata(for: result) }
        let detailPage = try await request(urlString: result.url, source: source, timeout: source.book?.timeoutMillis)
        let bookRule = source.book
        let values = try await parser.details(
            html: detailPage.html,
            baseURL: detailPage.url.absoluteString,
            fields: [
                "metaTitle": "meta[property='og:novel:book_name'], meta[property='og:title'], h1",
                "metaAuthor": "meta[property='og:novel:author'], meta[name='author'], #info p:first-of-type",
                "metaLatest": "meta[property='og:novel:latest_chapter_name'], meta[property='og:novel:latest_chapter']",
                "title": bookRule?.bookName.orEmpty ?? "",
                "author": bookRule?.author.orEmpty ?? "",
                "category": bookRule?.category.orEmpty ?? "",
                "latest": bookRule?.latestChapter.orEmpty ?? "",
                "introduction": bookRule?.intro.orEmpty ?? ""
            ]
        )
        let pageTitle = clean(values["documentTitle"] ?? "").replacingOccurrences(
            of: #"[_\-—|｜].*$"#, with: "", options: .regularExpression
        )
        let title = firstNonempty(values["title"], result.bookName == "在线书籍" ? "" : result.bookName, values["metaTitle"], pageTitle)
        guard !title.isEmpty else { throw OnlineBookError.unsupportedPage("无法确认书名") }
        let author = cleanAuthor(firstNonempty(values["author"], result.author, values["metaAuthor"], "未知作者"))
        let category = firstNonempty(values["category"], result.category, "未分类")
        let introduction = clean(values["introduction"] ?? "")
        var enriched = result
        enriched.bookName = title
        enriched.author = author
        enriched.category = category
        enriched.latestChapter = firstNonempty(values["latest"], result.latestChapter, values["metaLatest"])
        return (enriched, introduction)
    }

    func detail(for item: OnlineBookResult) async throws -> OnlineBookDetail {
        do {
            let detail = try await loadDetail(item)
            try Task.checkCancellation()
            await SourceAvailability.shared.record(item.sourceID, outcome: .connected)
            return detail
        } catch {
            if !Task.isCancelled { await SourceAvailability.shared.record(item.sourceID, outcome: .classify(error)) }
            throw error
        }
    }

    private func loadDetail(_ item: OnlineBookResult) async throws -> OnlineBookDetail {
        if item.sourceID == "fanqie" { return try await fanqie.detail(for: item) }
        let (result, introduction) = try await metadata(for: item)
        guard let source = sources.first(where: { $0.id == result.sourceID }) else { throw OnlineBookError.invalidSource(result.sourceID) }
        let chapters = try await tableOfContents(source: source, bookURL: result.url)
        guard !chapters.isEmpty else { throw OnlineBookError.emptyTableOfContents }
        return OnlineBookDetail(
            result: result,
            source: source,
            title: result.bookName,
            author: result.author,
            category: result.category,
            introduction: introduction,
            chapters: chapters
        )
    }

    func detail(forBookURL value: String) async throws -> OnlineBookDetail {
        if let result = FanqieNativeService.result(from: value) { return try await fanqie.detail(for: result) }
        guard let url = URL(string: value.trimmingCharacters(in: .whitespacesAndNewlines)),
              let host = url.host?.replacingOccurrences(of: "www.", with: "") else {
            throw OnlineBookError.invalidURL
        }
        guard let source = sources.first(where: {
            guard let sourceHost = URL(string: $0.baseURL)?.host?.replacingOccurrences(of: "www.", with: "") else { return false }
            return $0.isEnabled && sourceHost.caseInsensitiveCompare(host) == .orderedSame
        }) else {
            throw OnlineBookError.invalidSource("没有匹配这个网址的可用书源")
        }
        guard source.id != "fanqie" else { throw OnlineBookError.invalidURL }
        let result = OnlineBookResult(
            sourceID: source.id, sourceName: source.name, bookName: "在线书籍", author: "",
            category: "", latestChapter: "", lastUpdateTime: "", status: "", url: url.absoluteString
        )
        return try await detail(for: result)
    }

    func download(
        _ detail: OnlineBookDetail,
        existingContents: [String?] = [],
        existingImages: [Int: [ChapterImage]] = [:],
        options: DownloadTextOptions = .legacy,
        progress: @MainActor @escaping (_ completed: Int, _ total: Int, _ title: String) -> Void,
        checkpoint: @MainActor @escaping (_ index: Int, _ chapter: Chapter) throws -> Void = { _, _ in }
    ) async throws -> BookRecord {
        if detail.source.id == "fanqie" {
            return try await fanqie.download(detail, existingContents: existingContents, options: options, progress: progress) { index, body in
                try checkpoint(index, Chapter(title: detail.chapters[index].title, content: body))
            }
        }
        let total = detail.chapters.count
        guard total > 0 else { throw OnlineBookError.emptyTableOfContents }
        var images = existingImages
        let parallelism = detail.source.crawl?.parallelism ?? 3
        var contents = Array<String?>(repeating: nil, count: total)
        for index in contents.indices where existingContents.indices.contains(index) {
            if let saved = existingContents[index], !saved.isEmpty { contents[index] = saved }
        }
        var completed = contents.compactMap { $0 }.count
        let pending = contents.indices.filter { contents[$0] == nil }
        var nextPendingIndex = 0

        try await withThrowingTaskGroup(of: (Int, Chapter).self) { group in
            func addNextTask() {
                guard nextPendingIndex < pending.count else { return }
                let index = pending[nextPendingIndex]
                nextPendingIndex += 1
                let reference = detail.chapters[index]
                group.addTask { [self] in
                    var chapter = try await downloadChapter(reference, source: detail.source)
                    chapter.content = try options.apply(chapter.content, title: reference.title, source: detail.source.id)
                    return (index, chapter)
                }
            }

            for _ in 0..<min(parallelism, pending.count) { addNextTask() }
            while let (index, content) = try await group.next() {
                contents[index] = content.content
                images[index] = content.images
                completed += 1
                try Task.checkCancellation()
                try await checkpoint(index, content)
                await progress(completed, total, detail.chapters[index].title)
                addNextTask()
            }
        }

        try Task.checkCancellation()
        let chapters = detail.chapters.indices.map {
            Chapter(title: detail.chapters[$0].title, content: contents[$0] ?? "", images: images[$0])
        }
        return BookRecord(
            title: detail.title,
            author: detail.author,
            fileType: .txt,
            bookDescription: [detail.introduction, "来源：\(detail.source.name)\n\(detail.result.url)"]
                .filter { !$0.isEmpty }.joined(separator: "\n\n"),
            chapters: chapters
        )
    }

    private func search(source: OnlineBookSource, keyword: String) async throws -> [OnlineBookResult] {
        if source.id == "fanqie" { return try await fanqie.search(keyword: keyword) }
        guard let rule = source.search, let resultSelector = rule.result, !resultSelector.isEmpty else { return [] }
        try await NovelThrottle.shared.reserve(source)
        let firstPage = try await requestSearch(source: source, keyword: keyword)
        var pages = [firstPage]
        var visited = Set<String>()
        var output: [OnlineBookResult] = []

        var pageIndex = 0
        while pageIndex < pages.count && pageIndex < 20 {
            let page = pages[pageIndex]
            pageIndex += 1
            guard visited.insert(page.url.absoluteString).inserted else { continue }
            let extraction = try await parser.searchRows(
                html: preprocessSearchHTML(page.html, source: source),
                baseURL: page.url.absoluteString,
                resultSelector: resultSelector,
                fields: [
                    "bookName": rule.bookName.orEmpty,
                    "url": rule.bookName.orEmpty,
                    "author": rule.author.orEmpty,
                    "category": rule.category.orEmpty,
                    "latestChapter": rule.latestChapter.orEmpty,
                    "lastUpdateTime": rule.lastUpdateTime.orEmpty,
                    "status": rule.status.orEmpty
                ],
                nextPageSelector: rule.nextPage.orEmpty
            )
            for row in extraction.rows {
                var name = clean(row["bookName"] ?? "")
                if rule.stripTitlePrefix == true { name = name.replacingOccurrences(of: #"^\[[^\]]*\]\s*"#, with: "", options: .regularExpression) }
                let url = clean(row["url"] ?? "")
                guard !name.isEmpty, !url.isEmpty else { continue }
                output.append(OnlineBookResult(
                    sourceID: source.id, sourceName: source.name, bookName: name,
                    author: cleanAuthor(row["author"] ?? ""), category: clean(row["category"] ?? ""),
                    latestChapter: clean(row["latestChapter"] ?? ""), lastUpdateTime: clean(row["lastUpdateTime"] ?? ""),
                    status: clean(row["status"] ?? ""), url: url
                ))
            }
            if output.count >= 100 { return Array(output.prefix(100)) }
            for url in extraction.pageURLs where !visited.contains(url) && !pages.contains(where: { $0.url.absoluteString == url }) {
                if pages.count >= 20 { break }
                try await NovelThrottle.shared.reserve(source)
                pages.append(try await request(urlString: url, source: source, searching: true))
            }
        }
        return output
    }

    private func tableOfContents(source: OnlineBookSource, bookURL: String) async throws -> [OnlineChapterReference] {
        guard let rule = source.toc, let itemSelector = rule.item, !itemSelector.isEmpty else {
            throw OnlineBookError.invalidSource("\(source.name) 缺少目录规则")
        }
        let firstURL = resolveTableOfContentsURL(source: source, bookURL: bookURL)
        var pageURLs = [firstURL]
        var visited = Set<String>()
        var chapters: [OnlineChapterReference] = []
        var knownChapterURLs = Set<String>()

        var pageIndex = 0
        while pageIndex < pageURLs.count && pageIndex < 500 {
            let url = pageURLs[pageIndex]
            pageIndex += 1
            guard visited.insert(url).inserted else { continue }
            let page = try await request(urlString: url, source: source, timeout: rule.timeoutMillis)
            var extraction = try await parser.links(
                html: page.html, baseURL: page.url.absoluteString,
                itemSelector: itemSelector, nextPageSelector: rule.nextPage.orEmpty,
                catalog: rule.list.orEmpty, template: rule.baseURI.orEmpty,
                bookID: extractBookIdentifier(source: source, bookURL: bookURL) ?? ""
            )
            if source.id == "wxsy" { extraction.items = trimWXHiddenChapters(extraction.items, html: page.html) }
            let ordered = rule.isDescending == true ? Array(extraction.items.reversed()) : extraction.items
            for chapter in ordered where knownChapterURLs.insert(chapter.url).inserted { chapters.append(chapter) }
            for next in extraction.pages where !visited.contains(next) && !pageURLs.contains(next) {
                if pageURLs.count >= 500 { throw OnlineBookError.unsupportedPage("目录分页超过 500 页") }
                pageURLs.append(next)
            }
        }
        return chapters
    }

    func checkResumeDirectory(_ job: OnlineDownloadJob) async throws {
        let expected = job.detail.chapters
        guard !expected.isEmpty else { throw OnlineBookError.emptyTableOfContents }
        let current: [OnlineChapterReference]
        if job.detail.source.id == "fanqie" {
            current = try await fanqie.detail(for: job.detail.result).chapters
        } else {
            current = try await tableOfContents(source: job.detail.source, bookURL: job.detail.result.url)
        }
        guard let start = current.firstIndex(of: expected[0]),
              job.appendingTo != nil || start == 0,
              current.dropFirst(start).starts(with: expected) else {
            throw OnlineBookError.unsupportedPage("原站目录有变化，已保留断点，请核对目录后再下载")
        }
    }

    func preview(_ detail: OnlineBookDetail, at index: Int) async throws -> Chapter {
        guard detail.chapters.indices.contains(index) else { throw OnlineBookError.emptyTableOfContents }
        var single = detail
        single.chapters = [detail.chapters[index]]
        let sample = try await download(single, progress: { _, _, _ in })
        guard let first = sample.chapters.first else { throw OnlineBookError.emptyTableOfContents }
        return first
    }

    private func downloadChapter(_ reference: OnlineChapterReference, source: OnlineBookSource) async throws -> Chapter {
        let attempts = min(6, max(1, (source.crawl?.retries ?? 2) + 1))
        var lastError: Error = OnlineBookError.emptyChapter(reference.title)
        for _ in 0..<attempts {
            do {
                var pageURLs = [reference.url]
                var visited = Set<String>()
                var sections: [String] = []
                var images: [ChapterImage] = []
                var imageBytes = 0
                var pageIndex = 0
                while pageIndex < pageURLs.count && pageIndex < 50 {
                    try Task.checkCancellation()
                    let url = pageURLs[pageIndex]
                    pageIndex += 1
                    guard visited.insert(url).inserted else { continue }
                    try await throttle(source)
                    let page = try await request(urlString: url, source: source, timeout: source.chapter?.timeoutMillis)
                    let extraction = try await parser.chapter(html: page.html, baseURL: page.url.absoluteString, rule: source.chapter ?? .init())
                    if !extraction.body.isEmpty {
                        let parts = extraction.body.components(separatedBy: "\u{fffc}")
                        var text = parts.first ?? ""
                        for (index, part) in parts.dropFirst().enumerated() {
                            if images.count < 24, imageBytes < 24 * 1024 * 1024, let path = extraction.images[safe: index],
                               let bytes = try? await illustration(path, on: page.url) {
                                images.append(ChapterImage(bytes: bytes))
                                imageBytes += bytes.count
                                text += "\u{fffc}"
                            }
                            text += part
                        }
                        try Task.checkCancellation()
                        sections.append(text)
                    }
                    var nextLinks = extraction.nextPageLinks
                    if let jsRule = source.chapter?.nextPageInJS, !jsRule.isEmpty,
                       let next = nextURLFromJSRule(jsRule, html: page.html, baseURL: page.url) {
                        nextLinks.insert((next, ""), at: 0)
                    }
                    for link in nextLinks where shouldFollowChapterPage(
                        link.url, text: link.text, firstURL: reference.url, currentURL: url,
                        source: source, requiresSameShape: source.chapter?.sameChapterOnly == true || source.chapter?.nextPage.orEmpty.isEmpty == true
                    ) && !visited.contains(link.url) && !pageURLs.contains(link.url) {
                        pageURLs.append(link.url)
                    }
                    if pageURLs.count > 50 { throw OnlineBookError.unsupportedPage("章节分页超过 50 页") }
                }
                let body = normalizeParagraphs(sections.joined(separator: "\n\n"))
                guard !body.isEmpty else { throw OnlineBookError.emptyChapter(reference.title) }
                return Chapter(title: reference.title, content: body, images: images.isEmpty ? nil : images)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                lastError = error
                try await throttle(source)
            }
        }
        try Task.checkCancellation()
        await SourceAvailability.shared.record(source.id, outcome: .classify(lastError))
        throw lastError
    }

    private func illustration(_ address: String, on page: URL) async throws -> Data {
        guard let url = URL(string: address), url.scheme == "https", url.host?.lowercased() == page.host?.lowercased(),
              url.user == nil, url.password == nil, url.port == nil || url.port == 443 else { throw OnlineBookError.invalidURL }
        var request = URLRequest(url: url, timeoutInterval: 10)
        request.httpShouldHandleCookies = false
        request.setValue(page.absoluteString, forHTTPHeaderField: "Referer")
        let (bytes, response) = try await session.data(for: request, delegate: NoRedirect())
        guard (response as? HTTPURLResponse)?.statusCode == 200, bytes.count <= 8 * 1024 * 1024,
              BookExport.imageFormat(bytes) != nil, ComicParser.thumbnail(bytes, pixels: 48) != nil else {
            throw URLError(.cannotDecodeContentData)
        }
        return bytes
    }

    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
    }

    private func requestSearch(source: OnlineBookSource, keyword: String) async throws -> FetchedPage {
        guard let rule = source.search else { throw OnlineBookError.invalidSource(source.name) }
        let searchURL = rule.url.orEmpty.hasPrefix("@js:")
            ? dynamicSearchURL(source: source, keyword: keyword)
            : rule.url.orEmpty.replacingOccurrences(of: "%s", with: formEncode(keyword))
        if rule.method?.lowercased() == "post" {
            let data = (rule.data ?? [:]).mapValues { $0 == "%s" ? keyword : $0 }
            return try await request(urlString: searchURL, source: source, method: "POST", form: data, timeout: rule.timeoutMillis, searching: true)
        }
        return try await request(urlString: searchURL, source: source, timeout: rule.timeoutMillis, searching: true)
    }

    private func request(
        urlString: String,
        source: OnlineBookSource,
        method: String = "GET",
        form: [String: String] = [:], timeout: Int? = nil, searching: Bool = false, redirects: Int = 0
    ) async throws -> FetchedPage {
        guard redirects <= 5, let url = URL(string: urlString), source.permits(url, searching: searching) else { throw OnlineBookError.invalidURL }
        var request = URLRequest(url: url)
        request.httpShouldHandleCookies = false
        request.httpMethod = method
        request.timeoutInterval = Double(timeout ?? source.crawl?.timeout ?? 15_000) / 1000
        request.setValue(source.browserAgent, forHTTPHeaderField: "User-Agent")
        if searching, source.id == "shuhaige", let cookie = source.search?.cookies,
           cookie == "waf_sc=''; HMACCOUNT=''" { request.setValue(cookie, forHTTPHeaderField: "Cookie") }
        request.setValue(source.baseURL, forHTTPHeaderField: "Referer")
        if method == "POST" {
            request.httpBody = Data(form.map { "\(formEncode($0.key))=\(formEncode($0.value))" }.sorted().joined(separator: "&").utf8)
            request.setValue("application/x-www-form-urlencoded; charset=utf-8", forHTTPHeaderField: "Content-Type")
        }
        let (data, response) = try await session.data(for: request, delegate: NoRedirect())
        guard data.count <= 5 * 1024 * 1024 else { throw RuleError.tooLarge }
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        if [301,302,303,307,308].contains(http.statusCode),
           let location = http.value(forHTTPHeaderField: "Location"),
           let target = URL(string: location, relativeTo: url)?.absoluteURL,
           !(url.scheme == "https" && target.scheme != "https") {
            let keepMethod = [307,308].contains(http.statusCode) && target.host == url.host
            return try await self.request(urlString: target.absoluteString, source: source,
                                          method: keepMethod ? method : "GET", form: keepMethod ? form : [:],
                                          timeout: timeout, searching: searching, redirects: redirects + 1)
        }
        guard (200..<300).contains(http.statusCode) else { throw OnlineBookError.httpStatus(http.statusCode) }
        let finalURL = http.url ?? url
        return FetchedPage(url: finalURL, html: decodeHTML(data, encodingName: http.textEncodingName))
    }

    private func resolveTableOfContentsURL(source: OnlineBookSource, bookURL: String) -> String {
        let pattern = firstNonempty(source.toc?.url, source.toc?.baseURI, "")
        guard !pattern.isEmpty, let identifier = extractBookIdentifier(source: source, bookURL: bookURL) else { return bookURL }
        return pattern.replacingOccurrences(of: "%s", with: identifier)
    }

    private func extractBookIdentifier(source: OnlineBookSource, bookURL: String) -> String? {
        let pattern = source.book?.url.orEmpty ?? ""
        guard pattern.contains("("), let expression = try? NSRegularExpression(pattern: pattern),
              let match = expression.firstMatch(in: bookURL, range: NSRange(bookURL.startIndex..., in: bookURL)),
              match.numberOfRanges > 1, let range = Range(match.range(at: 1), in: bookURL) else { return nil }
        return String(bookURL[range])
    }

    private func dynamicSearchURL(source: OnlineBookSource, keyword: String) -> String {
        guard source.id == "quanben5" else { return source.baseURL }
        let alphabet = Array("PXhw7UT1B0a9kQDKZsjIASmOezxYG4CHo5Jyfg2b8FLpEvRr3WtVnlqMidu6cN")
        let encoded = formEncode(keyword).replacingOccurrences(of: "+", with: "%20")
        var encrypted = ""
        for character in encoded {
            let shifted = alphabet.firstIndex(of: character).map { alphabet[($0 + 3) % alphabet.count] } ?? character
            encrypted.append(alphabet.randomElement()!); encrypted.append(shifted); encrypted.append(alphabet.randomElement()!)
        }
        return "https://quanben5.com/?c=book&a=search.json&callback=search&keywords=\(encoded)&b=\(formEncode(encrypted))"
    }

    private func preprocessSearchHTML(_ html: String, source: OnlineBookSource) -> String {
        guard source.id == "quanben5",
              let regex = try? NSRegularExpression(pattern: #"search\((\{.*\})\)\s*;?"#, options: .dotMatchesLineSeparators),
              let match = regex.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)),
              let range = Range(match.range(at: 1), in: html),
              let data = String(html[range]).data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let content = json["content"] as? String else { return html }
        return content
    }

    private func nextURLFromJSRule(_ rule: String, html: String, baseURL: URL) -> String? {
        if rule == "keyboardRight",
           let key = html.firstMatch(of: /key\s*={2,3}\s*39\s*\)\s*\{?\s*(?:window\.)?location(?:\.href)?\s*=\s*([\w$]+)/),
           let regex = try? NSRegularExpression(pattern: NSRegularExpression.escapedPattern(for: String(key.1)) + #"\s*=\s*['"]([^'"]+_\d+\.html)['"]"#),
           let match = regex.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)),
           let range = Range(match.range(at: 1), in: html) {
            return URL(string: String(html[range]), relativeTo: baseURL)?.absoluteURL.absoluteString
        }
        guard let marker = rule.range(of: ".match(/") ?? rule.range(of: "match(/") else { return nil }
        let suffix = rule[marker.upperBound...]
        var escaped = false
        var pattern = ""
        for character in suffix {
            if character == "/", !escaped { break }
            pattern.append(character)
            escaped = character == "\\" && !escaped
            if character != "\\" { escaped = false }
        }
        pattern = pattern.replacingOccurrences(of: #"\/"#, with: "/")
        guard !pattern.isEmpty, let expression = try? NSRegularExpression(pattern: pattern, options: .dotMatchesLineSeparators),
              let match = expression.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)),
              match.numberOfRanges > 1, let range = Range(match.range(at: 1), in: html) else { return nil }
        return URL(string: String(html[range]), relativeTo: baseURL)?.absoluteURL.absoluteString
    }

    private func shouldFollowChapterPage(
        _ value: String, text: String, firstURL: String, currentURL: String,
        source: OnlineBookSource, requiresSameShape: Bool
    ) -> Bool {
        guard value != currentURL, let next = URL(string: value), let first = URL(string: firstURL),
              next.host?.caseInsensitiveCompare(first.host ?? "") == .orderedSame else { return false }
        if let pattern = source.chapter?.nextChapterLink, !pattern.isEmpty,
           value.range(of: pattern, options: .regularExpression) != nil { return false }
        if value.range(of: #"[-_]\d\.html?$"#, options: .regularExpression) == nil,
           text.range(of: #"(下一章|没有了|>>|书末页)"#, options: .regularExpression) != nil { return false }
        guard requiresSameShape else { return true }
        let baseStem = first.deletingPathExtension().lastPathComponent.replacingOccurrences(of: #"[-_]\d+$"#, with: "", options: .regularExpression)
        let nextStem = next.deletingPathExtension().lastPathComponent.replacingOccurrences(of: #"[-_]\d+$"#, with: "", options: .regularExpression)
        return !baseStem.isEmpty && baseStem == nextStem
    }

    private func trimWXHiddenChapters(_ chapters: [OnlineChapterReference], html: String) -> [OnlineChapterReference] {
        let start = matchCount(#"\.section-list\.ycxsid\s*>\s*li:nth-child\(\d+\)\s*\{\s*display\s*:\s*none"#, in: html)
        let end = matchCount(#"\.section-list\.ycxsid\s*>\s*li:nth-last-child\(\d+\)\s*\{\s*display\s*:\s*none"#, in: html)
        guard start + end < chapters.count else { return [] }
        return Array(chapters.dropFirst(start).dropLast(end))
    }

    private func throttle(_ source: OnlineBookSource) async throws {
        let minimum = max(0, min(60_000, source.crawl?.minimumDelay ?? 500))
        let maximum = min(60_000, source.crawl?.maximumDelay ?? 1_200)
        let milliseconds = Int.random(in: minimum...max(minimum, maximum))
        try await Task.sleep(nanoseconds: UInt64(milliseconds) * 1_000_000)
    }

    private func formEncode(_ value: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._* "))
        return value.addingPercentEncoding(withAllowedCharacters: allowed)?.replacingOccurrences(of: " ", with: "+") ?? value
    }

    private func decodeHTML(_ data: Data, encodingName: String?) -> String {
        if let encodingName {
            let cf = CFStringConvertIANACharSetNameToEncoding(encodingName as CFString)
            if cf != kCFStringEncodingInvalidId {
                let encoding = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cf))
                if let value = String(data: data, encoding: encoding) { return value }
            }
        }
        let gb18030 = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
        let big5 = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.big5.rawValue)))
        for encoding in [String.Encoding.utf8, gb18030, big5, .isoLatin1] {
            if let value = String(data: data, encoding: encoding), !value.isEmpty { return value }
        }
        return String(decoding: data, as: UTF8.self)
    }

    private func clean(_ value: String) -> String {
        value.replacingOccurrences(of: "\u{00A0}", with: " ")
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func cleanAuthor(_ value: String) -> String {
        clean(value).replacingOccurrences(of: #"^(作者|作 者)[:：\s]*"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"^作者"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func normalizeParagraphs(_ value: String) -> String {
        value.components(separatedBy: .newlines).map(clean).filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    private func firstNonempty(_ values: String?...) -> String {
        values.lazy.map { self.clean($0 ?? "") }.first { !$0.isEmpty } ?? ""
    }

    private func matchCount(_ pattern: String, in value: String) -> Int {
        (try? NSRegularExpression(pattern: pattern, options: .caseInsensitive))?
            .numberOfMatches(in: value, range: NSRange(value.startIndex..., in: value)) ?? 0
    }
}

private struct FetchedPage {
    var url: URL
    var html: String
}
