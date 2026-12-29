import Foundation
import Network
import Security

/// Rule/extension requests never share the browser, private libraries or
/// signed-directory URLSession. Resolve once, validate the entire answer,
/// and connect to that numeric IP with the original HTTPS server name.
enum ComicPublicHTTP {
    static func url(_ raw: String, relativeTo base: URL? = nil, hosts: Set<String>, upgradeImage: Bool = false) throws -> URL {
        guard !raw.isEmpty, raw.utf8.count <= 4096, !raw.contains("\\"), !raw.contains("#"),
              !raw.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
              !raw.hasPrefix("///") else { throw MangaError.address }
        let candidate = upgradeImage && raw.lowercased().hasPrefix("http://") ? "https" + raw.dropFirst(4) : raw
        guard let url = URL(string: String(candidate), relativeTo: base)?.absoluteURL,
              let host = url.host, hosts.contains(host), url.scheme == "https", url.user == nil, url.password == nil,
              url.port == nil, url.fragment == nil, url.absoluteString.utf8.count <= 8192 else { throw MangaError.address }
        let path = url.path.removingPercentEncoding ?? url.path
        guard !path.contains("\\"), !path.contains("\0"), !path.split(separator: "/").contains("..") else { throw MangaError.address }
        return url
    }

    static func check(_ ip: IPv4Address) throws {
        let a = Array(ip.rawValue)
        guard a.count == 4 else { throw RuleError.blocked }
        if a[0] == 198 && (18...19).contains(a[1]) { throw RuleError.virtualAddress }
        switch (a[0], a[1], a[2]) {
        case (0,_,_), (10,_,_), (100,64...127,_), (127,_,_), (169,254,_), (172,16...31,_),
             (192,0,0), (192,0,2), (192,88,99), (192,168,_), (198,51,100), (203,0,113), (224...255,_,_):
            throw RuleError.blocked
        default: return
        }
    }

    static func check(_ ip: IPv6Address) throws {
        let a = Array(ip.rawValue)
        guard a.count == 16, (0x20...0x3f).contains(a[0]) else { throw RuleError.blocked }
        switch (a[0],a[1],a[2],a[3]) {
        case (0x20,1,0,0...31), (0x20,1,0x0d,0xb8), (0x20,2,_,_), (0x3f,0xff,0...15,_): throw RuleError.blocked
        default: break
        }
    }

    static func resolve(_ host: String) async throws -> [NWEndpoint.Host] {
        guard RuleDomain.isPublicName(host) else { throw RuleError.blocked }
        let result = try await Task.detached(priority: .utility) {
            var hints = addrinfo()
            hints.ai_family = AF_UNSPEC
            hints.ai_socktype = SOCK_STREAM
            hints.ai_protocol = IPPROTO_TCP
            var answer: UnsafeMutablePointer<addrinfo>?
            guard getaddrinfo(host, "443", &hints, &answer) == 0, let first = answer else { throw MangaError.offline }
            defer { freeaddrinfo(first) }
            var list = [NWEndpoint.Host]()
            while let row = answer {
                defer { answer = row.pointee.ai_next }
                guard let addr = row.pointee.ai_addr else { throw RuleError.blocked }
                var name = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                guard getnameinfo(addr, row.pointee.ai_addrlen, &name, socklen_t(name.count), nil, 0, NI_NUMERICHOST) == 0 else {
                    throw RuleError.blocked
                }
                let text = String(decoding: name.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
                if let ip = IPv4Address(text) { try check(ip); list.append(.ipv4(ip)) }
                else if let ip = IPv6Address(text) { try check(ip); list.append(.ipv6(ip)) }
                else { throw RuleError.blocked }
            }
            guard !list.isEmpty else { throw MangaError.offline }
            return list
        }.value
        try Task.checkCancellation()
        return result
    }

    static func get(_ initial: URL, hosts: Set<String>, limit: Int) async throws -> Data {
        var target = try url(initial.absoluteString, hosts: hosts)
        for hop in 0...5 {
            try Task.checkCancellation()
            guard let host = target.host else { throw MangaError.address }
            let candidates = try await resolve(host)
            var reply: Response?
            for ip in candidates.prefix(3) {
                do {
                    reply = try await Request(ip: ip, host: host, limit: limit).get(target)
                    break
                } catch MangaError.offline { try Task.checkCancellation() }
            }
            guard let reply else { throw MangaError.offline }
            if [301,302,303,307,308].contains(reply.status), let path = reply.location, hop < 5 {
                target = try url(path, relativeTo: target, hosts: hosts)
                continue
            }
            guard reply.status == 200 else { throw MangaError.status(reply.status) }
            return reply.data
        }
        throw MangaError.address
    }

    struct Response {
        let status: Int
        let location: String?
        let data: Data
        static func parse(_ bytes: Data, limit: Int) throws -> Response {
            let lineEnd = Data("\r\n".utf8)
            guard let split = bytes.range(of: Data("\r\n\r\n".utf8)), split.lowerBound < 32768,
                  let header = String(data: bytes.prefix(split.lowerBound), encoding: .isoLatin1) else { throw MangaError.invalid }
            let lines = header.components(separatedBy: "\r\n")
            let start = lines[0].split(separator: " ")
            guard start.count >= 2, start[0] == "HTTP/1.1" || start[0] == "HTTP/1.0", let status = Int(start[1]) else {
                throw MangaError.invalid
            }
            var fields = [String: String]()
            for line in lines.dropFirst() {
                guard let colon = line.firstIndex(of: ":") else { throw MangaError.invalid }
                let key = String(line[..<colon]).lowercased()
                guard ["content-length","content-encoding","transfer-encoding","location"].contains(key) else { continue }
                guard fields[key] == nil else { throw MangaError.invalid }
                fields[key] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            }
            guard status == 200 else { return Response(status: status, location: fields["location"], data: Data()) }
            guard (fields["content-encoding"] ?? "identity").lowercased() == "identity" else { throw MangaError.invalid }
            var startIndex = split.upperBound
            var data = Data()
            if let coding = fields["transfer-encoding"] {
                guard coding.lowercased() == "chunked", fields["content-length"] == nil else { throw MangaError.invalid }
                while true {
                    guard let line = bytes.range(of: lineEnd, in: startIndex..<bytes.count), line.lowerBound - startIndex <= 128,
                          let raw = String(data: bytes[startIndex..<line.lowerBound], encoding: .ascii)?.split(separator: ";").first,
                          let size = Int(raw, radix: 16), size >= 0, size <= limit - data.count else { throw MangaError.invalid }
                    startIndex = line.upperBound
                    guard bytes.count - startIndex >= size + 2 else { throw MangaError.invalid }
                    if size == 0 { break }
                    data.append(bytes[startIndex..<(startIndex + size)])
                    startIndex += size
                    guard bytes[startIndex] == 13 && bytes[startIndex + 1] == 10 else { throw MangaError.invalid }
                    startIndex += 2
                }
            } else {
                if let length = fields["content-length"], Int(length) != bytes.count - startIndex { throw MangaError.invalid }
                guard bytes.count - startIndex <= limit else { throw RuleError.tooLarge }
                data = Data(bytes[startIndex...])
            }
            return Response(status: status, location: nil, data: data)
        }
    }

    private final class Request: @unchecked Sendable {
        private let queue = DispatchQueue(label: "comic.https")
        private let connection: NWConnection
        private let limit: Int
        private var waiter: CheckedContinuation<Response, Error>?
        private var bytes = Data()
        private var cancelled = false

        init(ip: NWEndpoint.Host, host: String, limit: Int) {
            self.limit = limit
            let tls = NWProtocolTLS.Options()
            sec_protocol_options_set_tls_server_name(tls.securityProtocolOptions, host)
            sec_protocol_options_add_tls_application_protocol(tls.securityProtocolOptions, "http/1.1")
            sec_protocol_options_set_min_tls_protocol_version(tls.securityProtocolOptions, .TLSv12)
            let parameters = NWParameters(tls: tls, tcp: NWProtocolTCP.Options())
            connection = NWConnection(host: ip, port: .https, using: parameters)
        }

        func get(_ url: URL) async throws -> Response {
            guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false), let host = parts.host else { throw MangaError.invalid }
            let path = (parts.percentEncodedPath.isEmpty ? "/" : parts.percentEncodedPath) + (parts.percentEncodedQuery.map { "?" + $0 } ?? "")
            guard path.hasPrefix("/"), !path.contains("\r"), !path.contains("\n") else { throw MangaError.address }
            let raw = "GET \(path) HTTP/1.1\r\nHost: \(host)\r\nUser-Agent: Zeroria-Apple\r\nAccept: */*\r\nAccept-Encoding: identity\r\nConnection: close\r\n\r\n"
            return try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    queue.async { [self] in
                        self.waiter = continuation
                        if self.cancelled { self.end(.failure(CancellationError())); return }
                        self.queue.asyncAfter(deadline: .now() + 24) { [weak self] in self?.end(.failure(MangaError.offline)) }
                        self.connection.stateUpdateHandler = { [weak self] state in
                            guard let self else { return }
                            switch state {
                            case .ready:
                                self.connection.send(content: Data(raw.utf8), completion: .contentProcessed { [weak self] error in
                                    if error != nil { self?.end(.failure(MangaError.offline)) }
                                    else { self?.read() }
                                })
                            case .failed, .cancelled: self.end(.failure(MangaError.offline))
                            default: break
                            }
                        }
                        self.connection.start(queue: self.queue)
                    }
                }
            } onCancel: {
                self.queue.async { self.cancelled = true; self.end(.failure(CancellationError())) }
            }
        }
        private func read() {
            guard waiter != nil else { return }
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, complete, error in
                guard let self else { return }
                if let data {
                    guard data.count + self.bytes.count <= self.limit + 256 * 1024 else {
                        self.end(.failure(RuleError.tooLarge))
                        return
                    }
                    self.bytes.append(data)
                }
                if error != nil { self.end(.failure(MangaError.offline)) }
                else if complete { self.end(Result { try Response.parse(self.bytes, limit: self.limit) }) }
                else { self.read() }
            }
        }
        private func end(_ result: Result<Response, Error>) {
            let continuation = waiter
            waiter = nil
            connection.stateUpdateHandler = nil
            connection.cancel()
            continuation?.resume(with: result)
        }
    }
}
