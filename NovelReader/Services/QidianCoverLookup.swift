import Foundation
import WebKit

/// Only identifiers and titles from public Qidian pages enter this index.
/// A title match alone is not enough: unrelated authors can use the same title.
@MainActor final class QidianCoverLookup {
    static let shared = QidianCoverLookup()

    struct Candidate: Decodable {
        let id: String
        let title: String
        let author: String
    }
    private var known = [String: Set<String>]()

    func remember(_ rows: [PlazaBook]) {
        for row in rows {
            guard let key = Self.key(row.title, row.author), QidianCoverStore.validID(row.id) else { continue }
            known[key, default: []].insert(row.id)
        }
    }

    static func key(_ title: String, _ author: String) -> String? {
        let name = OnlineBookResultGroup.normalizedTitle(title)
        let writer = OnlineBookResultGroup.normalizedTitle(author)
        guard !name.isEmpty, !writer.isEmpty, !["未知作者", "未知", "佚名", "匿名", "不详"].contains(writer) else { return nil }
        return name + "|" + writer
    }

    func cover(title: String, author: String) async -> Data? {
        guard let key = Self.key(title, author), title.count <= 100 else { return nil }
        if known[key] == nil {
            let results = await search(title)
            for row in results where Self.key(row.title, row.author) == key && QidianCoverStore.validID(row.id) {
                known[key, default: []].insert(row.id)
            }
        }
        guard let ids = known[key], ids.count == 1, let id = ids.first else { return nil }
        return await QidianCoverStore.shared.data(for: id)
    }

    private func search(_ title: String) async -> [Candidate] {
        var url = URLComponents(string: "https://m.qidian.com/search")!
        url.queryItems = [URLQueryItem(name:"kw",value:title)]
        guard let address = url.url else { return [] }
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let web = WKWebView(frame:CGRect(x:0,y:0,width:390,height:844),configuration:config)
        web.load(URLRequest(url:address,timeoutInterval:10))
        defer { web.stopLoading() }
        for _ in 0..<32 {
            do { try await Task.sleep(for:.milliseconds(300)) } catch { return [] }
            guard let actual = web.url, actual.scheme == "https", actual.host == "m.qidian.com",
                  ["search","so","soushu"].contains(actual.pathComponents.dropFirst().first ?? ""),
                  let value = try? await web.evaluateJavaScript(Self.script) as? String,
                  let rows = try? JSONDecoder().decode([Candidate].self, from:Data(value.utf8)),
                  !rows.isEmpty else { continue }
            return rows
        }
        return []
    }

    static let script = #"""
    (() => {
      const text = el => el?.textContent?.trim() || '';
      const rows = [];
      for (const a of document.querySelectorAll('a[data-bid]')) {
        const title = text(a.querySelector('h2'));
        const author = text(a.querySelector('p[class*="BookAuthor"]') || a.querySelectorAll('p')[1]);
        if (title && author) rows.push({id:a.dataset.bid,title,author});
      }
      return JSON.stringify(rows);
    })()
    """#
}
