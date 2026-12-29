import Foundation

struct MangaProvider: Identifiable, Sendable {
    let id: String
    let name: String
    var enabled = true
    var aggregate = false
    var mapped: MappedManga?
    var library: PrivateLibrary?
    var http: MangaTransport = .live
    var revision = 0
    var canAggregate: Bool { id != "pixiv" && library?.type != .kavita }
    var imageNamespace: String { id + "@" + String(revision) }

    func find(_ query: MangaQuery) async throws -> MangaResults {
        guard enabled else { throw MangaError.disabled }
        if id == "mangadex" { return try await MangaDex(http: http).search(query) }
        if id == "pixiv" { return try await Pixiv(http: http).search(query) }
        if let library, library.type == .komga { return try await Komga(library: library, http: http).search(query) }
        if let mapped { return try await mapped.search(query) }
        throw MangaError.missing
    }

    func details(_ key: String, language: String) async throws -> MangaDetails {
        guard enabled else { throw MangaError.disabled }
        if id == "mangadex" { return try await MangaDex(http: http).detail(key, language: language) }
        if id == "pixiv" { return try await Pixiv(http: http).detail(key) }
        if let library {
            if library.type == .komga { return try await Komga(library: library, http: http).detail(key) }
            return try Kavita(library: library, http: http).detail(key)
        }
        if let mapped { return try await mapped.detail(key) }
        throw MangaError.missing
    }

    func pages(_ issue: MangaIssue, offline: Bool = false) async throws -> MangaPages {
        guard enabled else { throw MangaError.disabled }
        guard !issue.unavailable else { throw MangaError.denied }
        if id == "pixiv" { return try await Pixiv(http: http).pages(issue) }
        if let library, library.type == .komga { return try await Komga(library: library, http: http).pages(issue.id, authorizeDownload: offline) }
        guard !offline else { throw MangaError.denied }
        if id == "mangadex" { return try await MangaDex(http: http).pages(issue) }
        if let library { return try Kavita(library: library, http: http).pages(issue.id) }
        if let mapped { return try await mapped.pages(issue.id) }
        throw MangaError.missing
    }

    func cover(_ work: MangaWork) throws -> URL? {
        guard work.source == id else { return nil }
        if let library, library.type == .komga { return try Komga(library: library, http: http).cover(work.key) }
        return work.cover
    }

    func image(_ url: URL, cached: Bool = true, localNetwork: Bool = false, cache: MangaCache = .shared) async throws -> Data {
        guard enabled else { throw MangaError.disabled }
        let request: URLRequest?
        if id == "mangadex" {
            guard MangaDex.imageAllowed(url) else { throw MangaError.address }
            request = try MangaTransport.request(url)
        } else if id == "pixiv" {
            guard Pixiv.allowed(url) else { throw MangaError.address }
            request = try MangaTransport.request(url, referrer: Pixiv.root)
        } else if let library { request = try library.image(url) }
        else if let mapped {
            _ = try ComicPublicHTTP.url(url.absoluteString, hosts: mapped.rule.hosts)
            request = nil
        } else { throw MangaError.missing }
        let cacheKey = imageNamespace + "/" + url.absoluteString
        if cached, let hit = await cache.value(id, key: cacheKey) { return hit }
        try Task.checkCancellation()
        let bytes: Data
        if var request {
            if localNetwork { request.allowsCellularAccess = false; request.allowsExpensiveNetworkAccess = false }
            bytes = try await http.fetch(request, ComicLimits.image)
        }
        else if let mapped { bytes = try await mapped.get(url, image: true) }
        else { throw MangaError.address }
        try Task.checkCancellation()
        guard ComicParser.imageExtension(bytes) != nil else { throw MangaError.damaged }
        if cached { await cache.store(bytes, source: id, key: cacheKey) }
        return bytes
    }

    func probe() async throws {
        guard enabled else { throw MangaError.disabled }
        if let mapped {
            let url = try ComicPublicHTTP.url(mapped.rule.origin + (mapped.rule.probePath ?? "/"), hosts: [mapped.rule.host])
            _ = try await mapped.get(url)
        } else if let library, library.type == .kavita { _ = try await Kavita(library: library, http: http).list() }
        else { _ = try await find(MangaQuery(feed: id == "pixiv" ? "weekly" : "recommended")) }
    }
}

actor MangaCache {
    static let shared = MangaCache()
    private let root: URL
    private let limit: Int
    private let fm = FileManager.default
    private var used: Int?

    init(directory: URL? = nil, limit: Int = 256 * 1024 * 1024) {
        let base = directory ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent(ReaderIdentity.id)
        self.root = base.appendingPathComponent("MangaImages", isDirectory: true)
        self.limit = limit
    }
    private func directory(_ id: String) -> URL {
        root.appendingPathComponent(AndroidBookArchive.sha256(Data(id.utf8)), isDirectory: true)
    }
    private func path(_ id: String, key: String) -> URL {
        directory(id).appendingPathComponent(AndroidBookArchive.sha256(Data(key.utf8)))
    }
    func value(_ id: String, key: String) -> Data? {
        let url = path(id, key: key)
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe), ComicParser.imageExtension(data) != nil else { return nil }
        try? fm.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
        return data
    }
    private func files(_ id: String?) -> [(URL, Int, Date)] {
        let start = id.map(directory) ?? root
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        guard let walker = fm.enumerator(at: start, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles]) else { return [] }
        var items = [(URL, Int, Date)]()
        for case let item as URL in walker {
            guard let values = try? item.resourceValues(forKeys: keys), values.isRegularFile == true else { continue }
            items.append((item, values.fileSize ?? 0, values.contentModificationDate ?? .distantPast))
        }
        return items
    }
    func size(_ id: String? = nil) -> Int { files(id).reduce(0) { $0 + $1.1 } }
    func store(_ data: Data, source: String, key: String) {
        guard data.count <= limit, !data.isEmpty else { return }
        let url = path(source, key: key)
        do {
            var total = used ?? size()
            if let old = try? url.resourceValues(forKeys: [.fileSizeKey]) { total -= old.fileSize ?? 0 }
            try fm.createDirectory(at: directory(source), withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
            total += data.count
            if total > limit {
                for (file, count, _) in files(nil).sorted(by: { $0.2 < $1.2 }) where total > limit * 9 / 10 && file != url {
                    if (try? fm.removeItem(at: file)) != nil { total -= count }
                }
            }
            used = total
        } catch { used = nil }
    }
    func clear(_ id: String? = nil) throws {
        let folder = id.map(directory) ?? root
        if fm.fileExists(atPath: folder.path) { try fm.removeItem(at: folder) }
        used = nil
    }
}
