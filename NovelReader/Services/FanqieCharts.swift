import Foundation

struct FanqieQuery: Hashable {
    let channel: PlazaChannel
    var fresh = false
    var category: BoardOption
    init(_ channel: PlazaChannel) {
        self.channel = channel
        category = channel == .male ? BoardOption(name:"东方仙侠",value:"1140") : BoardOption(name:"青春甜宠",value:"749")
    }

    var url: URL {
        URL(string:"https://fanqienovel.com/rank/\(channel == .male ? 1 : 0)_\(fresh ? 1 : 2)_\(category.value)")!
    }
}

struct FanqiePage {
    var books: [PlazaBook]
    var categories: [BoardOption]
    var incomplete = false
    let date = Date()
}

enum FanqieCharts {
    static let home = URL(string:"https://fanqienovel.com/")!
    private static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.httpMaximumConnectionsPerHost = 4
        c.timeoutIntervalForResource = 14
        c.httpAdditionalHeaders = ["User-Agent":"NovelReader/4.000"]
        c.urlCache = nil
        return URLSession(configuration:c)
    }()

    private static func read(_ url: URL) async throws -> String {
        try Task.checkCancellation()
        let (bytes, response) = try await session.bytes(from:url)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              response.url?.host == home.host else { throw URLError(.badServerResponse) }
        let detail = url.path.hasPrefix("/page/")
        let limit = detail ? 65_536 : 1_500_000
        var buffer = Data()
        defer { bytes.task.cancel() }
        for try await byte in bytes {
            buffer.append(byte)
            if buffer.count == limit { break }
        }
        return String(decoding:buffer,as:UTF8.self)
    }

    private static func clean(_ s: String?) -> String {
        guard let s, s != "null", !s.unicodeScalars.contains(where:{ (0xE000...0xF8FF).contains($0.value) || $0.value == 0xFFFD }) else { return "" }
        return s.trimmingCharacters(in:.whitespacesAndNewlines)
    }

    private static func amount(_ s: Any?, _ unit: String) -> String {
        guard let s, let n = Int(String(describing:s)), n > 0 else { return "" }
        return (n >= 10000 ? String(format:"%.1f万",Double(n)/10000) : String(n)) + unit
    }

    static func parse(_ html: String, query: FanqieQuery, picks: Bool) throws -> FanqiePage {
        let error = URLError(.cannotParseResponse)
        guard let start = html.range(of:"window.__INITIAL_STATE__=")?.upperBound,
              let end = html[start...].range(of:"</script>")?.lowerBound,
              let last = html[start..<end].range(of:"};",options:.backwards)?.lowerBound,
              let state = try JSONSerialization.jsonObject(with:Data(html[start...last].utf8)) as? [String:Any],
              let section = state[picks ? "home" : "rank"] as? [String:Any],
              let rows = section[picks ? (query.channel == .male ? "boyList" : "girlList") : "book_list"] as? [[String:Any]]
        else { throw error }
        let choices = section["rankCategoryTypeList"] as? [String:[[String:Any]]]
        let categories = (choices?[query.channel == .male ? "male" : "female"] ?? []).compactMap { item -> BoardOption? in
            guard let id = item["id"] as? String, id.range(of:"^[0-9]{1,9}$",options:.regularExpression) != nil,
                  let name = item["name"] as? String, !name.isEmpty else { return nil }
            return BoardOption(name:name,value:id)
        }
        var seen = Set<String>()
        var books = [PlazaBook]()
        for (i,row) in rows.enumerated() {
            guard let id = row["bookId"] as? String, id.range(of:"^[0-9]{10,22}$",options:.regularExpression) != nil,
                  seen.insert(id).inserted else { throw error }
            if !picks {
                guard let cat = row["pos_category_id"] ?? row["curent_category_id"], String(describing:cat) == query.category.value,
                      row["currentPos"] as? Int == i+1 else { throw error }
            }
            books.append(PlazaBook(id:"fq-"+id,rank:i+1,title:clean(row["bookName"] as? String),
                author:clean(row["author"] as? String),category:picks ? clean(row["category"] as? String) : query.category.name,
                words:amount(row["wordNumber"],"字"),intro:clean(row["abstract"] as? String),
                votes:amount(row["read_count"]," 在读"),fanqieCover:(row["thumbUri"] as? String).flatMap(URL.init(string:))))
        }
        if books.isEmpty && (picks || (section["total_num"] as? Int ?? 0) > 0) { throw error }
        return FanqiePage(books:books,categories:categories)
    }

    // Some rank labels use web-only glyphs. Use the public work page's plain text.
    static func detail(_ html: String, book: PlazaBook) -> PlazaBook? {
        func value(_ pattern: String) -> String {
            guard let regex = try? NSRegularExpression(pattern:pattern,options:.dotMatchesLineSeparators),
                  let hit = regex.firstMatch(in:html,range:NSRange(html.startIndex...,in:html)),
                  let range = Range(hit.range(at:1),in:html) else { return "" }
            return clean(String(html[range]).replacingOccurrences(of:"</p>",with:"\n")
                .replacingOccurrences(of:"<[^>]*>",with:"",options:.regularExpression)
                .replacingOccurrences(of:"&nbsp;",with:" ").replacingOccurrences(of:"&quot;",with:"\"")
                .replacingOccurrences(of:"&lt;",with:"<").replacingOccurrences(of:"&gt;",with:">")
                .replacingOccurrences(of:"&amp;",with:"&"))
        }
        let title = value("<h1[^>]*>(.*?)</h1>")
        guard !title.isEmpty else { return nil }
        return PlazaBook(id:book.id,rank:book.rank,title:title,author:value("class=\"author-name-text\"[^>]*>(.*?)</"),
            category:book.category,words:book.words,intro:value("class=\"page-abstract-content\"[^>]*>(.*?)</div>"),
            votes:book.votes,fanqieCover:book.fanqieCover)
    }

    static func fetch(_ query: FanqieQuery, picks: Bool) async throws -> FanqiePage {
        var page = try parse(await read(picks ? home : query.url),query:query,picks:picks)
        let books = page.books
        page.books = await withTaskGroup(of:PlazaBook?.self) { group in
            for book in books {
                group.addTask {
                    if !book.title.isEmpty && !book.author.isEmpty { return book }
                    guard let html = try? await read(book.url(query.channel)) else { return nil }
                    return detail(html,book:book)
                }
            }
            var result = [PlazaBook]()
            for await book in group { if let book { result.append(book) } }
            return result.sorted { $0.rank < $1.rank }
        }
        try Task.checkCancellation()
        page.incomplete = page.books.count < books.count
        if page.incomplete && page.books.isEmpty { throw URLError(.cannotParseResponse) }
        return page
    }
}
