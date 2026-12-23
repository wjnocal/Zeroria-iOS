import Foundation
import WebKit
import Combine

struct PublicBoard: Codable, Hashable, Identifiable {
    let name: String
    let slug: String
    let group: String
    var id: String { slug }

    static func available(_ channel: PlazaChannel) -> [Self] {
        guard let url = Bundle.main.url(forResource:"QidianBoards",withExtension:"json"),
              let data = try? Data(contentsOf:url),
              let catalog = try? JSONDecoder().decode([String:[Self]].self,from:data) else { return [] }
        return catalog[channel == .male ? "male" : "female"] ?? []
    }
}

struct BoardOption: Codable, Hashable, Identifiable {
    let name, value: String
    var id: String { value }
}

struct BoardQuery: Hashable {
    let board: PublicBoard
    let channel: PlazaChannel
    var category = ""
    var period = ""
    var host: String { channel == .male ? "www.qidian.com" : "www.qdmm.com" }
    var base: String { "/rank/\(board.slug)/" }
    var path: String {
        var result = base
        if !category.isEmpty { result += (channel == .male ? "chn" : "chanId") + category + "/" }
        if !period.isEmpty {
            if board.slug == "yuepiao" {
                result += "year\(period.prefix(4))-month\(period.suffix(2))/"
            } else {
                result += (channel == .male ? "datetype" : "dateType") + period + "/"
            }
        }
        return result
    }
    var url: URL { URL(string:"https://\(host)\(path)")! }

    func next(_ link: String, count: Int) -> URL? {
        let prefix = board.slug == "yuepiao" && !period.isEmpty ? String(path.dropLast()) + "-" : path
        guard !link.isEmpty, link.hasPrefix(prefix), count > 0, count % 20 == 0,
              link.range(of:"^/rank/[a-zA-Z]+/(?:[a-zA-Z]+[0-9]+/)*(?:year[0-9]{4}-month[0-9]{2}-)?page[0-9]+/$", options:.regularExpression) != nil,
              link.hasSuffix("page\(count / 20 + 1)/") else { return nil }
        return URL(string:"https://\(host)\(link)")
    }

    static func months(_ date: Date = .now) -> [BoardOption] {
        var calendar = Calendar(identifier:.gregorian)
        calendar.timeZone = TimeZone(identifier:"Asia/Shanghai")!
        return (1...11).compactMap { offset in
            guard let d = calendar.date(byAdding:.month,value:-offset,to:date) else { return nil }
            let code = PlazaList.month(d)
            return BoardOption(name:"\(code.prefix(4))年\(code.suffix(2))月",value:code)
        }
    }
}

struct BoardPage: Codable {
    let books: [PlazaBook]
    let categories, periods: [BoardOption]
    let nextPath: String
}

@MainActor final class BoardStore: ObservableObject {
    private struct Cache: Codable { let page: BoardPage; let date: Date }
    @Published private(set) var page: BoardPage?
    @Published private(set) var date: Date?
    @Published private(set) var loading = false
    @Published private(set) var message: String?
    private var query: BoardQuery?
    private var generation = UUID()
    private var resource: WKWebView?
    private let session = WKWebsiteDataStore.nonPersistent()

    func load(_ request: BoardQuery, more: Bool = false, refresh: Bool = false) async {
        let url: URL
        if more {
            guard !loading, request == query, let page,
                  let next = request.next(page.nextPath,count:page.books.count) else { return }
            url = next
        } else { url = request.url }
        let token = UUID()
        generation = token
        resource?.stopLoading()
        resource = nil
        loading = true
        message = nil
        defer { if generation == token { loading = false; resource = nil } }
        let file = URL.cachesDirectory.appendingPathComponent("board-v1-" + request.host + request.path.replacingOccurrences(of:"/",with:"_") + ".json")
        if !more {
            if request != query { page = nil; date = nil }
            query = request
            if page == nil, let bytes = try? Data(contentsOf:file),
               let cached = try? JSONDecoder().decode(Cache.self,from:bytes),
               !cached.page.books.isEmpty, cached.page.books.count == QidianCharts.contiguous(cached.page.books).count {
                page = cached.page
                date = cached.date
                QidianCoverLookup.shared.remember(cached.page.books)
            }
            if !refresh, let date, Date().timeIntervalSince(date) < 900 { return }
        }
        do {
            let config = WKWebViewConfiguration()
            config.websiteDataStore = session
            config.defaultWebpagePreferences.preferredContentMode = .desktop
            let web = WKWebView(frame:CGRect(x:0,y:0,width:1200,height:900),configuration:config)
            resource = web
            defer { web.stopLoading() }
            guard let scriptURL = Bundle.main.url(forResource:"QidianBoardScript",withExtension:"txt") else { throw PlazaError.unavailable }
            let script = try String(contentsOf:scriptURL,encoding:.utf8)
            let navigation = URLRequest(url:url,cachePolicy:.reloadIgnoringLocalCacheData,timeoutInterval:12)
            web.load(navigation)
            let start = ContinuousClock.now
            var retried = false
            let deadline = start.advanced(by:.seconds(18))
            while ContinuousClock.now < deadline {
                try await Task.sleep(for:.milliseconds(350))
                guard token == generation else { return }
                if !retried, !web.isLoading, ContinuousClock.now > start.advanced(by:.seconds(3)),
                   web.title?.isEmpty != false {
                    retried = true
                    web.load(navigation)
                    continue
                }
                guard let actual = web.url, actual.scheme == "https", actual.host == url.host,
                      actual.path == url.path,
                      let value = try? await web.evaluateJavaScript(script) as? String,
                      let incoming = try? JSONDecoder().decode(BoardPage.self,from:Data(value.utf8)),
                      !incoming.books.isEmpty, (incoming.books.count >= 20 || !web.isLoading) else { continue }
                guard generation == token, !Task.isCancelled else { return }
                let prior = more ? page : nil
                let combined = (prior?.books ?? []) + incoming.books
                guard QidianCharts.contiguous(combined).count == combined.count else {
                    message = "排名已变化，请刷新榜单。"; return
                }
                let newPage = BoardPage(books:combined, categories:prior?.categories ?? incoming.categories,
                                        periods:prior?.periods ?? incoming.periods,nextPath:incoming.nextPath)
                page = newPage
                if !more {
                    let stamp = Date()
                    date = stamp
                    try? JSONEncoder().encode(Cache(page:newPage,date:stamp)).write(to:file,options:.atomic)
                }
                QidianCoverLookup.shared.remember(incoming.books)
                return
            }
            throw PlazaError.unavailable
        } catch {
            if generation == token && !Task.isCancelled {
                message = page == nil ? PlazaError.unavailable.localizedDescription : "读取失败，已保留上次结果。"
            }
        }
    }
}
