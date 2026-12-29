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

struct WebDAVClient {
    private let configuration: WebDAVConfiguration
    private let password: String
    private let baseURL: URL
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

    private func request(method: String, path: String, body: Data? = nil, headers: [String: String] = [:]) async throws -> (Data, HTTPURLResponse) {
        var request = URLRequest(url: url(for: path))
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.httpMethod = method
        request.httpBody = body
        request.timeoutInterval = 30
        let token = Data("\(configuration.username):\(password)".utf8).base64EncodedString()
        request.setValue("Basic \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("NovelReader-WebDAV/3.0", forHTTPHeaderField: "User-Agent")
        request.setValue("utf-8", forHTTPHeaderField: "Accept-Charset")
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return (data, http)
    }

    private func url(for path: String) -> URL {
        URL(string: path, relativeTo: baseURL)?.absoluteURL ?? baseURL
    }

    private static func rootURL(_ configuration: WebDAVConfiguration) throws -> URL {
        guard !configuration.username.isEmpty else { throw WebDAVError.missingCredentials }
        var raw = configuration.serverURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if !raw.hasSuffix("/") { raw += "/" }
        guard let url = URL(string: raw), url.host != nil else { throw WebDAVError.invalidURL }
        guard url.scheme?.lowercased() == "https" else { throw WebDAVError.insecureURL }
        return url
    }
}

enum WebDAVPasswordStore {
    private static let service = ReaderIdentity.keychainNamespace + ".webdav"
    private static let account = "default"

    static func load() -> String {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return "" }
        return String(data: data, encoding: .utf8) ?? ""
    }

    static func save(_ password: String) {
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(base as CFDictionary)
        guard !password.isEmpty else { return }
        var value = base
        value[kSecValueData as String] = Data(password.utf8)
        value[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(value as CFDictionary, nil)
    }
}
