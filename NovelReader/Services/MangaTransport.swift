import Foundation

/// Fixed public API and private user-configured libraries only. No ambient
/// cookie, HTTP auth, redirect or disk cache. Rule sites use a pinned address.
struct MangaTransport: Sendable {
    typealias Request = @Sendable (URLRequest, Int) async throws -> Data
    let fetch: Request
    let throttle: Bool

    init(throttle: Bool = false, fetch: @escaping Request) {
        self.fetch = fetch
        self.throttle = throttle
    }
    static let live = MangaTransport(throttle: true) { request, limit in
        try await MangaTransfer().run(request, limit: limit)
    }

    func json(_ request: URLRequest, limit: Int = 5 * 1024 * 1024) async throws -> JSONObject {
        let data = try await fetch(request, limit)
        guard data.count <= limit, let result = try? JSONSerialization.jsonObject(with: data) as? JSONObject else {
            throw MangaError.invalid
        }
        return result
    }

    static func request(_ url: URL, referrer: String? = nil) throws -> URLRequest {
        guard url.scheme == "https", url.user == nil, url.password == nil, url.host != nil, url.fragment == nil else {
            throw MangaError.address
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 18)
        request.httpShouldHandleCookies = false
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1"
        request.setValue("wjnocal/Zeroria-iOS/\(version) (https://github.com/wjnocal/Zeroria-iOS)", forHTTPHeaderField: "User-Agent")
        if let referrer { request.setValue(referrer, forHTTPHeaderField: "Referer") }
        return request
    }

    static func url(_ raw: String, query: [(String, String)] = []) throws -> URL {
        guard var parts = URLComponents(string: raw), parts.scheme == "https", parts.user == nil,
              parts.password == nil, parts.host != nil, parts.fragment == nil else { throw MangaError.address }
        if !query.isEmpty {
            parts.queryItems = (parts.queryItems ?? []) + query.map { URLQueryItem(name: $0.0, value: $0.1) }
            parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        }
        guard let url = parts.url else { throw MangaError.address }
        return url
    }
}

actor MangaRate {
    static let shared = MangaRate()
    private var deadlines = [String: ContinuousClock.Instant]()

    func wait(_ id: String, ms: Int) async throws {
        let clock = ContinuousClock()
        while let after = deadlines[id], clock.now < after {
            try await clock.sleep(until: after)
        }
        try Task.checkCancellation()
        deadlines[id] = clock.now.advanced(by: .milliseconds(ms))
    }
}

private final class MangaTransfer: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    // Delegate callbacks are serialized. Cancellation only touches the session.
    private var continuation: CheckedContinuation<Data, Error>?
    private var buffer = Data()
    private var limit = 0
    private var error: Error?
    private var checkPermission = false

    func run(_ request: URLRequest, limit: Int) async throws -> Data {
        guard limit > 0, request.url?.scheme == "https" else { throw MangaError.address }
        self.limit = limit
        checkPermission = request.value(forHTTPHeaderField: "Range") == "bytes=0-0"
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpCookieAcceptPolicy = .never
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForResource = 45
        let session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
        let task = session.dataTask(with: request)
        defer { session.finishTasksAndInvalidate() }
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                self.continuation = continuation
                task.resume()
            }
        } onCancel: { task.cancel() }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 401 || status == 403 || status == 451 { error = MangaError.denied }
        else if !(200...299).contains(status) { error = MangaError.status(status) }
        else if checkPermission {
            if ![200, 206].contains(status) || response.mimeType?.lowercased().contains("html") == true { error = MangaError.denied }
            if error == nil { finish(.success(Data([1]))) }
            completionHandler(.cancel)
            return
        } else if response.expectedContentLength > limit { error = RuleError.tooLarge }
        completionHandler(error == nil ? .allow : .cancel)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard data.count <= limit - buffer.count else { error = RuleError.tooLarge; dataTask.cancel(); return }
        buffer.append(data)
    }
    private func finish(_ result: Result<Data, Error>) {
        let waiter = continuation
        continuation = nil
        waiter?.resume(with: result)
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError networkError: Error?) {
        if let error { finish(.failure(error)) }
        else if let networkError { finish(.failure((networkError as? URLError)?.code == .cancelled ? CancellationError() : MangaError.offline)) }
        else { finish(.success(buffer)) }
    }
}
