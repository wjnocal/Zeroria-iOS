import Foundation
import Security

struct LocalVault: Sendable {
    private let service: String
    init(_ purpose: String) { service = ReaderIdentity.keychainNamespace + "." + purpose }
    private func query(_ key: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: key,
         kSecAttrSynchronizable as String: false]
    }
    func load<T: Decodable>(_ type: T.Type, key: String) throws -> T? {
        var match = query(key)
        match[kSecReturnData as String] = true
        match[kSecMatchLimit as String] = kSecMatchLimitOne
        var value: CFTypeRef?
        let status = SecItemCopyMatching(match as CFDictionary, &value)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = value as? Data else { throw MangaError.noKeychain }
        return try JSONDecoder().decode(T.self, from: data)
    }
    func save<T: Encodable>(_ data: T, key: String) throws {
        let match = query(key)
        let fields = [kSecValueData as String: try JSONEncoder().encode(data) as Any,
                      kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as Any]
        let result = SecItemUpdate(match as CFDictionary, fields as CFDictionary)
        if result == errSecItemNotFound {
            guard SecItemAdd(match.merging(fields) { _, new in new } as CFDictionary, nil) == errSecSuccess else {
                throw MangaError.noKeychain
            }
        } else if result != errSecSuccess { throw MangaError.noKeychain }
    }
    func remove(_ key: String) throws {
        let status = SecItemDelete(query(key) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw MangaError.noKeychain }
    }
}

struct PrivateLibrary: Codable, Sendable {
    enum Kind: String, Codable, CaseIterable { case komga = "Komga", kavita = "Kavita" }
    static let vault = LocalVault("comic-private")
    let type: Kind
    let root: URL
    let username: String
    let secret: String
    var streams: [String: OPDSItem] = [:]
    var id: String {
        let user = username.isEmpty ? secret : username
        return type.rawValue.lowercased() + "-" + AndroidBookArchive.sha256(Data((root.absoluteString + "|" + user).utf8)).prefix(24)
    }
    init(_ type: Kind, address: String, username: String = "", secret: String = "") throws {
        let raw = address.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = type == .komga && raw.hasSuffix("/") ? String(raw.dropLast()) : raw
        guard !base.contains("\\"), !base.contains("\r"), !base.contains("\n"), base.utf8.count <= 4096,
              let url = URL(string: base), url.host?.isEmpty == false, url.scheme == "https", url.fragment == nil,
              url.user == nil, url.password == nil, type == .kavita || url.query == nil,
              !url.path.components(separatedBy: "/").contains("..") else { throw MangaError.address }
        if type == .komga {
            guard !secret.isEmpty, !username.contains(":"), !secret.contains("\n"), !secret.contains("\r") else { throw MangaError.denied }
        }
        self.type = type
        self.root = url
        self.username = type == .komga ? username.trimmingCharacters(in: .whitespacesAndNewlines) : ""
        self.secret = type == .komga ? secret : ""
    }
    func allows(_ url: URL) -> Bool {
        guard url.scheme == "https", url.host?.lowercased() == root.host?.lowercased(), url.port == root.port,
              url.user == nil, url.password == nil, url.fragment == nil, !url.absoluteString.contains("\\") else { return false }
        if type == .kavita { return true }
        guard url.absoluteString.hasPrefix(root.absoluteString + "/api/v1/"),
              !url.path.contains("\\"), !url.path.split(separator: "/").contains(".."),
              !url.absoluteString.lowercased().contains("%2e") else { return false }
        return true
    }
    func image(_ url: URL) throws -> URLRequest {
        guard allows(url) else { throw MangaError.address }
        var request = try MangaTransport.request(url)
        if type == .komga {
            if username.isEmpty { request.setValue(secret, forHTTPHeaderField: "X-API-Key") }
            else {
                let token = Data((username + ":" + secret).utf8).base64EncodedString()
                request.setValue("Basic " + token, forHTTPHeaderField: "Authorization")
            }
        }
        return request
    }
}

struct Komga {
    let library: PrivateLibrary
    let http: MangaTransport
    private func segment(_ value: String) throws -> String {
        guard value.matchesRule("[A-Za-z0-9_-]{1,150}") else { throw MangaError.invalid }
        return value
    }
    private func request(_ path: String) throws -> URLRequest {
        guard library.type == .komga else { throw MangaError.address }
        return try library.image(MangaTransport.url(library.root.absoluteString + "/api/v1/" + path))
    }
    private func parse(_ object: JSONObject) throws -> MangaWork {
        let id = try segment(object.string("id")), meta = object.object("metadata")
        let title = meta.string("title").isEmpty ? object.string("name") : meta.string("title")
        guard !title.isEmpty else { throw MangaError.invalid }
        // No private thumbnail URL is serialized into the shelf.
        return MangaWork(source: library.id, key: id, title: title, summary: meta.string("summary"),
                         author: "\(object.int("booksCount")) 册")
    }
    func cover(_ id: String) throws -> URL? { try request("series/\(segment(id))/thumbnail").url }

    func search(_ q: MangaQuery) async throws -> MangaResults {
        guard (0...9999).contains(q.page) else { throw MangaError.invalid }
        var request = try request("series/list?size=20&page=\(q.page)")
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(q.text.isEmpty ? [:] : ["fullTextSearch": q.text])
        let result = try await http.json(request)
        guard let rows = result["content"] as? [JSONObject] else { throw MangaError.invalid }
        let more = !rows.isEmpty && !result.flag("last", or: q.page + 1 >= result.int("totalPages", or: 1))
        return try MangaResults(works: rows.map(parse), next: more ? String(q.page + 1) : nil)
    }

    func detail(_ id: String) async throws -> MangaDetails {
        let path = try "series/" + segment(id)
        let work = try await parse(http.json(request(path)))
        guard work.key == id else { throw MangaError.changed }
        var issues = [MangaIssue](), seen = Set<String>()
        for page in 0..<100 {
            let root = try await http.json(request("\(path)/books?size=100&page=\(page)&sort=metadata.numberSort,asc"))
            guard let books = root["content"] as? [JSONObject], books.count <= 100 else { throw MangaError.invalid }
            for row in books {
                let key = try segment(row.string("id"))
                guard seen.insert(key).inserted else { throw MangaError.changed }
                let data = row.object("metadata")
                let caption = data.string("title").isEmpty ? row.string("name") : data.string("title")
                issues.append(MangaIssue(id: key, title: caption, number: data.string("number"), group: "Komga",
                                         pages: row.object("media").int("pagesCount"), unavailable: row.flag("deleted")))
            }
            if root.flag("last") || books.isEmpty || page + 1 >= root.int("totalPages", or: 1) { break }
            if page == 99 { throw RuleError.tooLarge }
        }
        return MangaDetails(work: work, issues: issues)
    }

    func pages(_ id: String, authorizeDownload: Bool = false) async throws -> MangaPages {
        let path = try "books/" + segment(id)
        if authorizeDownload {
            var permission = try request(path + "/file")
            permission.setValue("bytes=0-0", forHTTPHeaderField: "Range")
            guard try await !http.fetch(permission, 1).isEmpty else { throw MangaError.denied }
        }
        let book = try await http.json(request(path))
        let count = book.object("media").int("pagesCount")
        guard (1...50000).contains(count), !book.flag("deleted"), book.string("id") == id else { throw MangaError.empty }
        let version = [book.string("fileHash"), book.string("fileLastModified"), book.string("sizeBytes"), String(count)].joined(separator: "|")
        let pictures = try (1...count).map { number -> MangaPicture in
            guard let url = try request("\(path)/pages/\(number)").url else { throw MangaError.invalid }
            return MangaPicture(standard: url)
        }
        return MangaPages(pictures: pictures, revision: AndroidBookArchive.sha256(Data(version.utf8)))
    }
    func progress(_ id: String) async throws -> Int? {
        let value = try await http.json(request("books/" + segment(id))).object("readProgress").int("page")
        return value > 0 ? value - 1 : nil
    }
    /// Only invoked by the explicit "发送当前页" action. Never retry a write.
    func send(_ id: String, page: Int) async throws {
        guard (0..<50000).contains(page) else { throw MangaError.invalid }
        var request = try request("books/\(segment(id))/read-progress")
        request.httpMethod = "PATCH"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(["page": page + 1])
        _ = try await http.fetch(request, 64 * 1024)
    }
}

struct OPDSItem: Codable, Identifiable, Sendable {
    let title: String
    let location: URL
    let count: Int
    var id: String { AndroidBookArchive.sha256(Data(location.absoluteString.utf8)) }
}

struct Kavita {
    let library: PrivateLibrary
    let http: MangaTransport
    func list(_ parent: OPDSItem? = nil) async throws -> [OPDSItem] {
        let url = parent?.location ?? library.root
        guard library.type == .kavita, library.allows(url) else { throw MangaError.address }
        let data = try await http.fetch(MangaTransport.request(url), 2 * 1024 * 1024)
        return try OPDSFeed(library: library, base: url).parse(data)
    }
    func detail(_ key: String) throws -> MangaDetails {
        guard let entry = library.streams[key], entry.id == key, entry.count > 0, library.allows(entry.location) else { throw MangaError.missing }
        let work = MangaWork(source: library.id, key: key, title: entry.title, author: "Kavita", pageCount: entry.count)
        return MangaDetails(work: work, issues: [MangaIssue(id: key, title: entry.title, group: "Kavita", pages: entry.count)])
    }
    func pages(_ key: String) throws -> MangaPages {
        guard let item = library.streams[key], item.id == key, (1...50000).contains(item.count) else { throw MangaError.missing }
        let images = try (0..<item.count).map { index -> MangaPicture in
            let url = try MangaTransport.url(item.location.absoluteString.replacingOccurrences(of: "PAGEINDEX", with: String(index)))
            guard library.allows(url) else { throw MangaError.address }
            return MangaPicture(standard: url)
        }
        return MangaPages(pictures: images)
    }
}

private final class OPDSFeed: NSObject, XMLParserDelegate {
    let library: PrivateLibrary
    let base: URL
    private var entries = [OPDSItem]()
    private var depth = 0
    private var title: String?
    private var inTitle = false
    private var selected: (URL, Int)?
    private var seen = Set<String>()
    init(library: PrivateLibrary, base: URL) { self.library = library; self.base = base }

    func parse(_ data: Data) throws -> [OPDSItem] {
        guard data.count <= 2 * 1024 * 1024, let text = String(data: data, encoding: .utf8),
              !text.contains("<!DOCTYPE"), !text.contains("<!ENTITY") else { throw MangaError.invalid }
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.externalEntityResolvingPolicy = .never
        parser.delegate = self
        guard parser.parse(), depth == 0 else { throw MangaError.invalid }
        return entries
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                qualifiedName: String?, attributes a: [String: String]) {
        depth += 1
        let tag = name.split(separator: ":").last
        if depth > 32 || entries.count > 1000 || (depth == 1 && tag != "feed") { parser.abortParsing(); return }
        if depth == 2, tag == "entry" { title = ""; selected = nil }
        if depth == 3, tag == "title", title != nil { inTitle = true }
        let next = depth == 2 && a["rel"] == "next"
        guard tag == "link", next || (depth == 3 && title != nil), var raw = a["href"], !raw.isEmpty else { return }
        raw = raw.replacingOccurrences(of: "%7B", with: "{", options: .caseInsensitive)
            .replacingOccurrences(of: "%7D", with: "}", options: .caseInsensitive)
        let stream = a["rel"]?.hasSuffix("/stream") == true && raw.contains("{pageNumber}")
        guard stream || next || a["type"]?.contains("atom+xml") == true, !raw.contains("PAGEINDEX") else { return }
        let path = raw.replacingOccurrences(of: "{pageNumber}", with: "PAGEINDEX").replacingOccurrences(of: "{maxWidth}", with: "1920")
        guard let url = URL(string: path, relativeTo: base)?.absoluteURL, library.allows(url) else { return }
        if next { add("下一页", url, 0) }
        else if stream, let count = Int(a["pse:count"] ?? a["count"] ?? ""), (1...50000).contains(count) {
            selected = (url, count)
        } else if !stream, selected == nil { selected = (url, 0) }
    }
    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if inTitle { title?.append(string) }
    }
    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        if depth == 3 { inTitle = false }
        if depth == 2, let title, let selected { add(title, selected.0, selected.1) }
        if depth == 2 { title = nil; selected = nil }
        depth -= 1
    }
    private func add(_ text: String, _ url: URL, _ count: Int) {
        let item = OPDSItem(title: text.plainMangaText, location: url, count: count)
        if seen.insert(item.id).inserted { entries.append(item) }
    }
}
