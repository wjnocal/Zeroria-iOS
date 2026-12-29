import Foundation
import Security

enum WebDAVError: LocalizedError {
    case invalidURL
    case insecureURL
    case missingCredentials
    case unexpectedStatus(Int)
    case emptyBackup
    case concurrentModification

    var errorDescription: String? {
        switch self {
        case .invalidURL: "WebDAV 地址不正确"
        case .insecureURL: "为保护账号，请使用 HTTPS WebDAV 地址"
        case .missingCredentials: "请填写用户名和密码"
        case .unexpectedStatus(let status): "WebDAV 服务器返回状态码 \(status)"
        case .emptyBackup: "云端还没有 Zeroria 备份"
        case .concurrentModification: "服务器同步数据刚被其他设备更新，请重试"
        }
    }
}

struct WebDAVClient: Sendable {
    private let configuration: WebDAVConfiguration
    private let password: String
    let baseURL: URL
    private let session: URLSession

    init(configuration: WebDAVConfiguration, password: String, session: URLSession = .shared) throws {
        self.session = session
        guard !configuration.username.isEmpty, !password.isEmpty else { throw WebDAVError.missingCredentials }
        self.configuration = configuration
        self.password = password
        self.baseURL = try Self.rootURL(configuration)
    }

    func testConnection() async throws {
        let (_, response) = try await request(method: "PROPFIND", path: "", body: Data(), headers: ["Depth": "0"])
        guard response.statusCode == 207 || (200..<300).contains(response.statusCode) else {
            throw WebDAVError.unexpectedStatus(response.statusCode)
        }
    }

    func ensureDirectory(_ path: String) async throws {
        var current = ""
        for segment in path.split(separator: "/") where !segment.isEmpty {
            current += "\(segment)/"
            let (_, response) = try await request(method: "MKCOL", path: current, body: Data())
            if (200..<300).contains(response.statusCode) { continue }
            if response.statusCode == 405, try await exists(current) { continue }
            throw WebDAVError.unexpectedStatus(response.statusCode)
        }
    }

    func exists(_ path: String) async throws -> Bool {
        let (_, head) = try await request(method: "HEAD", path: path)
        if (200..<300).contains(head.statusCode) { return true }
        if head.statusCode == 404 { return false }
        guard head.statusCode == 405 else { return false }
        let (_, propfind) = try await request(method: "PROPFIND", path: path, body: Data(), headers: ["Depth": "0"])
        return propfind.statusCode == 207 || (200..<300).contains(propfind.statusCode)
    }

    func etag(_ path: String) async throws -> String? {
        let (_, head) = try await request(method: "HEAD", path: path)
        if head.statusCode == 404 { return nil }
        if (200..<300).contains(head.statusCode) { return head.value(forHTTPHeaderField: "ETag") }
        guard head.statusCode == 405 else { throw WebDAVError.unexpectedStatus(head.statusCode) }
        let (_, propfind) = try await request(method: "PROPFIND", path: path, body: Data(), headers: ["Depth": "0"])
        if propfind.statusCode == 404 { return nil }
        guard propfind.statusCode == 207 || (200..<300).contains(propfind.statusCode) else {
            throw WebDAVError.unexpectedStatus(propfind.statusCode)
        }
        return propfind.value(forHTTPHeaderField: "ETag")
    }

    func get(_ path: String) async throws -> Data? {
        let (data, response) = try await request(method: "GET", path: path)
        if response.statusCode == 404 { return nil }
        guard (200..<300).contains(response.statusCode) else { throw WebDAVError.unexpectedStatus(response.statusCode) }
        return data
    }

    func putAtomic(_ data: Data, path: String, ifMatch: String? = nil, createOnly: Bool = false) async throws {
        if createOnly { try await put(data, path: path, createOnly: true); return }
        // If-Match on MOVE applies to the temporary source, not the destination.
        if ifMatch != nil { try await put(data, path: path, ifMatch: ifMatch); return }
        let temporary = "\(path).cache-\(UUID().uuidString)"
        do {
            try await put(data, path: temporary)
            let moved = try await move(from: temporary, to: path, ifMatch: ifMatch, retryParent: true)
            if !moved {
                try await put(data, path: path, ifMatch: ifMatch)
                _ = try? await request(method: "DELETE", path: temporary)
            }
        } catch {
            _ = try? await request(method: "DELETE", path: temporary, body: Data())
            throw error
        }
    }

    private func put(_ data: Data, path: String, ifMatch: String? = nil, createOnly: Bool = false) async throws {
        var headers = ["Content-Type": "application/octet-stream"]
        if createOnly { headers["If-None-Match"] = "*" }
        if let ifMatch, !ifMatch.isEmpty { headers["If-Match"] = ifMatch }
        let (_, response) = try await request(method: "PUT", path: path, body: data, headers: headers)
        if response.statusCode == 412 { throw WebDAVError.concurrentModification }
        guard (200..<300).contains(response.statusCode) else { throw WebDAVError.unexpectedStatus(response.statusCode) }
    }

    private func move(from: String, to: String, ifMatch: String?, retryParent: Bool) async throws -> Bool {
        var headers = ["Destination": url(for: to).absoluteString, "Overwrite": "T"]
        if let ifMatch, !ifMatch.isEmpty { headers["If-Match"] = ifMatch }
        let (_, response) = try await request(method: "MOVE", path: from, body: Data(), headers: headers)
        if response.statusCode == 412 { throw WebDAVError.concurrentModification }
        if response.statusCode == 409, retryParent {
            let parent = to.split(separator: "/", omittingEmptySubsequences: false).dropLast().joined(separator: "/") + "/"
            if !parent.isEmpty { try await ensureDirectory(parent) }
            return try await move(from: from, to: to, ifMatch: ifMatch, retryParent: false)
        }
        if [405, 409, 501].contains(response.statusCode) { return false }
        guard (200..<300).contains(response.statusCode) else { throw WebDAVError.unexpectedStatus(response.statusCode) }
        return true
    }

    func request(method: String, path: String, body: Data? = nil, headers: [String: String] = [:],
                 limit: Int? = nil) async throws -> (Data, HTTPURLResponse) {
        guard !path.hasPrefix("/"), !path.contains(":"), !path.contains("\\"), !path.contains("?"),
              !path.contains("#"), !path.contains("%"), !path.split(separator: "/").contains("..") else {
            throw WebDAVError.invalidURL
        }
        var request = URLRequest(url: url(for: path))
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.httpShouldHandleCookies = false
        request.httpMethod = method
        request.httpBody = body
        request.timeoutInterval = 30
        let token = Data("\(configuration.username):\(password)".utf8).base64EncodedString()
        request.setValue("Basic \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("NovelReader-WebDAV/3.0", forHTTPHeaderField: "User-Agent")
        request.setValue("utf-8", forHTTPHeaderField: "Accept-Charset")
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        let ceiling = limit ?? (path.hasSuffix(".zip") ? ComicLimits.archive + 16_777_216 : 16_777_216)
        return try await DAVTransfer(limit: ceiling).run(request, configuration: session.configuration)
    }

    private func url(for path: String) -> URL {
        URL(string: path, relativeTo: baseURL)?.absoluteURL ?? baseURL
    }

    private static func rootURL(_ configuration: WebDAVConfiguration) throws -> URL {
        guard !configuration.username.isEmpty else { throw WebDAVError.missingCredentials }
        var raw = configuration.serverURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if !raw.hasSuffix("/") { raw += "/" }
        guard let url = URL(string: raw), url.host?.isEmpty == false, url.user == nil, url.password == nil,
              url.query == nil, url.fragment == nil, !raw.contains("\\"), !configuration.username.contains(":") else {
            throw WebDAVError.invalidURL
        }
        guard url.scheme?.lowercased() == "https" else { throw WebDAVError.insecureURL }
        return url
    }
}

enum WebDAVPasswordStore {
    // Retain the pre-v2 service and account so an upgrade can use the saved password.
    private static let vault = LocalVault("webdav")
    private static let account = "default"
    static func load(for configuration: WebDAVConfiguration? = nil) -> String {
        let key = configuration.flatMap { $0.scopedCredential == true ? $0.accountID : nil } ?? account
        guard let data = try? vault.read(key) else { return "" }
        return String(data: data, encoding: .utf8) ?? ""
    }
    @discardableResult static func save(_ password: String, for configuration: WebDAVConfiguration? = nil) -> Bool {
        let key = configuration.flatMap { $0.scopedCredential == true ? $0.accountID : nil } ?? account
        do {
            if password.isEmpty { try vault.remove(key) }
            else { try vault.write(Data(password.utf8), key: key) }
            return load(for: configuration) == password
        } catch { return false }
    }
}

/// One task per delegate. The serial delegate queue owns response and buffer
/// state. A cancelled operation invalidates only its own transport.
private final class DAVTransfer: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    let limit: Int
    private var bytes = Data()
    private var failure: Error?
    private var pending: CheckedContinuation<(Data, HTTPURLResponse), Error>?

    init(limit: Int) { self.limit = limit }

    func run(_ request: URLRequest, configuration: URLSessionConfiguration) async throws -> (Data, HTTPURLResponse) {
        try Task.checkCancellation()
        configuration.httpCookieStorage = nil
        configuration.httpCookieAcceptPolicy = .never
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let task = session.dataTask(with: request)
        let result = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (waiter: CheckedContinuation<(Data, HTTPURLResponse), Error>) in
                if Task.isCancelled { waiter.resume(throwing: CancellationError()); return }
                pending = waiter
                task.resume()
                if Task.isCancelled { task.cancel() }
            }
        } onCancel: {
            if task.state == .running { task.cancel() }
        }
        try Task.checkCancellation()
        return result
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        if response.expectedContentLength > limit && dataTask.currentRequest?.httpMethod != "HEAD" { failure = CloudError.limit }
        completionHandler(failure == nil ? .allow : .cancel)
    }
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard data.count <= limit - bytes.count else { failure = CloudError.limit; dataTask.cancel(); return }
        bytes.append(data)
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let waiter = pending
        pending = nil
        if let error = failure ?? error {
            if (error as? URLError)?.code == .cancelled { waiter?.resume(throwing: CancellationError()) }
            else { waiter?.resume(throwing: error) }
        } else if let response = task.response as? HTTPURLResponse {
            waiter?.resume(returning: (bytes, response))
        } else { waiter?.resume(throwing: URLError(.badServerResponse)) }
    }
}
