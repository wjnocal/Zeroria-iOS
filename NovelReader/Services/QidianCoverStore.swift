import Foundation
import ImageIO

/// A row disappearing must not cancel the same book's request in another row,
/// the detail sheet, or the shelf. Only cache complete, decodable images.
actor QidianCoverStore {
    static let shared = QidianCoverStore()
    private let session: URLSession
    private let cache: URLCache
    private var running = [String: Task<Data?, Never>]()

    init(session: URLSession? = nil, cache: URLCache? = nil) {
        self.cache = cache ?? URLCache(memoryCapacity: 8 << 20, diskCapacity: 64 << 20, diskPath: "QidianCovers")
        let config = URLSessionConfiguration.ephemeral
        config.httpMaximumConnectionsPerHost = 4
        config.timeoutIntervalForRequest = 7
        config.timeoutIntervalForResource = 15
        config.urlCache = nil
        self.session = session ?? URLSession(configuration: config)
    }

    func clear() { cache.removeAllCachedResponses() }

    func data(for id: String, fanqieCover: URL? = nil) async -> Data? {
        guard !Task.isCancelled else { return nil }
        let urls: [URL]
        if id.hasPrefix("fq-") {
            guard let url = fanqieCover, url.scheme == "https", let host = url.host,
                  url.user == nil, url.password == nil, (url.port ?? 443) == 443,
                  host.hasSuffix(".byteimg.com") || host.hasSuffix(".fqnovelpic.com") else { return nil }
            urls = Array(repeating:url,count:3)
        } else {
            guard Self.validID(id) else { return nil }
            urls = ["180","180","300"].map { URL(string:"https://bookcover.yuewen.com/qdbimg/349573/\(id)/\($0)")! }
        }
        if let task = running[id] { return await task.value }
        let task = Task { await fetch(urls) }
        running[id] = task
        let result = await task.value
        running[id] = nil
        return result
    }

    nonisolated static func validID(_ value: String) -> Bool {
        (1...16).contains(value.utf8.count) && value.utf8.allSatisfy { (48...57).contains($0) }
    }

    private func fetch(_ urls: [URL]) async -> Data? {
        let key = URLRequest(url:urls[0])
        let previous = cache.cachedResponse(for: key)
        if let previous, let date = previous.userInfo?["saved"] as? Date,
           Date().timeIntervalSince(date) < 7 * 86400, Self.validImage(previous.data) {
            return previous.data
        }
        for (attempt, url) in urls.enumerated() {
            if attempt > 0 {
                try? await Task.sleep(for: .milliseconds((attempt == 1 ? 400 : 1400) + Int.random(in: 0...240)))
            }
            var request = URLRequest(url: url)
            request.cachePolicy = .reloadIgnoringLocalCacheData
            guard let (bytes, response) = try? await session.data(for: request),
                  let http = response as? HTTPURLResponse else { continue }
            if http.statusCode == 429 || http.statusCode == 403 { break }
            guard http.statusCode == 200, Self.validImage(bytes) else { continue }
            cache.storeCachedResponse(CachedURLResponse(response: response, data: bytes,
                userInfo: ["saved": Date()], storagePolicy: .allowed), for: key)
            return bytes
        }
        if let old = previous?.data, Self.validImage(old) { return old }
        return nil
    }

    nonisolated static func validImage(_ bytes: Data) -> Bool {
        guard bytes.count <= 2_000_000, let source = CGImageSourceCreateWithData(bytes as CFData, nil),
              CGImageSourceGetStatus(source) == .statusComplete,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              (80...1600).contains(width), (100...2400).contains(height), height > width,
              CGImageSourceCreateImageAtIndex(source, 0, nil) != nil else { return false }
        return CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete
    }
}
