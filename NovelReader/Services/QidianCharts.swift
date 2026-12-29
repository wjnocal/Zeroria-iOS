import Foundation
import WebKit

enum PlazaChannel: String, CaseIterable, Codable, Identifiable {
    case male = "男频", female = "女频"
    var id: String { rawValue }
    var host: String { self == .male ? "m.qidian.com" : "m.qdmm.com" }
}

enum PlazaList: String, CaseIterable, Codable {
    case newBooks, monthly
    func url(for channel: PlazaChannel) -> URL {
        let path: String
        switch (self, channel) {
        case (.monthly, _): path = "rank/yuepiao/"
        case (.newBooks, .male): path = "rank/newbook/"
        case (.newBooks, .female): path = "strongrec/"
        }
        return URL(string: "https://\(channel.host)/\(path)")!
    }

    static func month(_ date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        let parts = calendar.dateComponents([.year, .month], from: date)
        return String(format:"%04d%02d", parts.year!, parts.month!)
    }
}

struct PlazaBook: Codable, Identifiable, Hashable {
    let id: String
    let rank: Int
    let title: String
    let author: String
    let category: String
    let words: String
    let intro: String
    let votes: String
    var fanqieCover: URL?
    var isFanqie: Bool { id.hasPrefix("fq-") }
    func url(_ channel: PlazaChannel) -> URL {
        if isFanqie { return URL(string:"https://fanqienovel.com/page/\(id.dropFirst(3))")! }
        return URL(string: "https://\(channel.host)/book/\(id)/")!
    }
}

struct PlazaSnapshot: Codable {
    let books: [PlazaBook]
    let date: Date
    var boardName: String? = nil
    var currentMonth: Bool { PlazaList.month(date) == PlazaList.month(.now) }
}

enum PlazaError: LocalizedError {
    case unavailable, noMore
    var errorDescription: String? {
        switch self {
        case .unavailable: "起点暂未返回可用榜单，请稍后刷新或打开原榜。"
        case .noMore: "已展示当前可读的排名"
        }
    }
}

/// Render only public ranking pages. No private API, account or persistent cookies.
@MainActor final class QidianCharts {
    private var page: WKWebView?
    private var source: URL?
    private var generation = UUID()
    private var desktop: (BoardQuery, BoardStore)?
    private(set) var publicBoardName: String?

    func fetch(_ kind: PlazaList, channel: PlazaChannel, after: [PlazaBook] = []) async throws -> [PlazaBook] {
        let attempt = UUID()
        generation = attempt
        if after.isEmpty { desktop = nil; publicBoardName = nil }
        if desktop == nil {
            do { return try await mobile(kind, channel: channel, after: after, token: attempt) }
            catch { try Task.checkCancellation() }
        }
        guard generation == attempt else { throw CancellationError() }
        let slug = kind == .monthly ? "yuepiao" : channel == .male ? "signNewBkAll" : "signnewbook"
        guard let board = PublicBoard.available(channel).first(where: { $0.slug == slug }) else { throw PlazaError.unavailable }
        let query = BoardQuery(board: board, channel: channel)
        let store = desktop?.0 == query ? desktop!.1 : BoardStore()
        if store.page == nil { await store.load(query, refresh: true) }
        while let previous = store.page, previous.books.count <= after.count, !previous.nextPath.isEmpty {
            try Task.checkCancellation()
            guard attempt == generation else { throw CancellationError() }
            await store.load(query, more: true)
            if store.page?.books.count == previous.books.count { break }
        }
        try Task.checkCancellation()
        guard attempt == generation else { throw CancellationError() }
        guard store.message == nil, let rows = store.page?.books, !rows.isEmpty,
              rows.prefix(after.count).map(\.id) == after.map(\.id) else { throw PlazaError.unavailable }
        guard rows.count > after.count else { throw PlazaError.noMore }
        desktop = (query, store)
        publicBoardName = board.name
        return rows
    }

    private func mobile(_ kind: PlazaList, channel: PlazaChannel, after: [PlazaBook], token: UUID) async throws -> [PlazaBook] {
        let url = kind.url(for: channel)
        let web: WKWebView
        if !after.isEmpty, source == url, let page {
            web = page
        } else {
            page?.stopLoading()
            let config = WKWebViewConfiguration()
            config.websiteDataStore = .nonPersistent()
            config.defaultWebpagePreferences.preferredContentMode = .mobile
            web = WKWebView(frame: CGRect(x:0,y:0,width:390,height:844), configuration: config)
            web.load(URLRequest(url:url,cachePolicy:.reloadIgnoringLocalCacheData,timeoutInterval:15))
            source = url
            page = web
        }
        var books = after
        var requestedMore = false
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(8))
        while clock.now < deadline {
            try await Task.sleep(for: .milliseconds(280))
            guard token == generation else { throw CancellationError() }
            guard let actual = web.url, actual.scheme == "https", actual.host == channel.host,
                  actual.path == url.path else { continue }
            guard let value = try? await web.evaluateJavaScript(Self.script) as? String,
                  let parsed = try? JSONDecoder().decode([PlazaBook].self, from: Data(value.utf8)),
                  let first = parsed.first else { continue }
            try Task.checkCancellation()
            if kind == .monthly, first.votes.isEmpty { continue }
            if after.isEmpty {
                guard first.rank == 1 else { continue }
                return Self.contiguous(parsed)
            }
            if first.rank == 1, first.id != after.first?.id { throw PlazaError.unavailable }
            books = Self.contiguous(books + parsed.filter { $0.rank > after.count })
            if books.count > after.count { return books }
            if !requestedMore || !web.isLoading {
                requestedMore = true
                _ = try? await web.evaluateJavaScript(Self.advance)
            }
        }
        throw requestedMore ? PlazaError.noMore : PlazaError.unavailable
    }

    static func contiguous(_ books: [PlazaBook]) -> [PlazaBook] {
        var result = [PlazaBook]()
        var seen = Set<String>()
        for book in books {
            guard book.rank == result.count + 1, !book.title.isEmpty, !book.id.isEmpty,
                  QidianCoverStore.validID(book.id), seen.insert(book.id).inserted else { break }
            result.append(book)
        }
        return result
    }

    private static let advance = #"""
    (() => {
        const last = [...document.querySelectorAll('.y-list__item')].at(-1);
        last?.scrollIntoView({block:'end'});
        window.scrollTo(0, document.documentElement.scrollHeight);
    })()
    """#

    static let script = #"""
    (() => {
      const text = el => el?.textContent?.replace(/\s+/g,' ').trim() || '';
      const rows = [];
      if (location.pathname.startsWith('/strongrec')) {
        for (const a of document.querySelectorAll('a.bookItem[data-bid]')) {
          const title = text(a.querySelector('h2'));
          const id = a.dataset.bid;
          const [intro,author] = [...a.querySelectorAll('p')].map(text);
          if (!title || !id || !author) continue;
          const category = text(a.querySelector('a[href*="/category/"]'));
          const words = [...a.querySelectorAll('em')].map(text).find(x=>x.endsWith('字')) || '';
          rows.push({id,rank:rows.length+1,title,author,category,words,votes:'',intro});
        }
        return JSON.stringify(rows);
      }
      for (const item of document.querySelectorAll('.y-list__item')) {
        const a = item.querySelector('a[href*="/book/"]');
        const id = a?.getAttribute('href')?.match(/\/book\/(\d+)/)?.[1];
        const h = a?.querySelector('h2');
        const title = text(h);
        const rank = Number(h?.getAttribute('title')?.match(/第(\d+)位/)?.[1] || text(h?.previousElementSibling));
        if (!id || !title || !rank) continue;
        const parts = [...a.querySelectorAll('p')];
        const [author='', category='', words=''] = text(parts.at(-1)).split(/\s*·\s*/);
        const votes = text(h?.nextElementSibling).match(/[\d,.]+(?:万|亿)?月票/)?.[0] || '';
        rows.push({id,rank,title,author,category,words,votes,intro:parts.length>1?text(parts[0]).slice(0,1200):''});
      }
      return JSON.stringify(rows);
    })()
    """#
}
