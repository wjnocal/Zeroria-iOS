import Foundation

/// DAV hrefs are untrusted input. Keep only the final UUID, never a URL to
/// fetch. Reject partial, malformed or ambiguous multistatus responses.
final class DAVListing: NSObject, XMLParserDelegate {
    static let maxBytes = 16 * 1024 * 1024
    private let directory: URL
    private var valid = false
    private var depth = 0
    private var response = false
    private var capture: String?
    private var buffer = ""
    private var href: String?
    private var names = Set<String>()
    private init(_ dir: URL) { directory = dir }

    static func parse(_ data: Data, directory: URL) throws -> Set<String> {
        guard data.count <= maxBytes, let xml = String(data:data, encoding:.utf8),
              !xml.contains("\u{0}"), !xml.localizedCaseInsensitiveContains("<!DOCTYPE"),
              !xml.localizedCaseInsensitiveContains("<!ENTITY") else { throw CloudError.listing }
        let delegate = DAVListing(directory)
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        parser.shouldResolveExternalEntities = false
        parser.externalEntityResolvingPolicy = .never
        parser.delegate = delegate
        guard parser.parse(), delegate.valid, delegate.depth == 0 else { throw CloudError.listing }
        return delegate.names
    }

    static func name(_ href: String, directory: URL) -> String? {
        guard !href.contains("\\"), !href.contains("?"), !href.contains("#"),
              !href.lowercased().contains("%2f"), !href.lowercased().contains("%5c"),
              let parts = URLComponents(string: href.replacingOccurrences(of:" ",with:"%20")),
              parts.user == nil, parts.password == nil, let path = parts.percentEncodedPath.removingPercentEncoding else { return nil }
        if parts.scheme != nil || parts.host != nil {
            guard (parts.scheme ?? directory.scheme)?.lowercased() == directory.scheme?.lowercased(),
                  parts.host?.lowercased() == directory.host?.lowercased(),
                  (parts.port ?? 443) == (directory.port ?? 443) else { return nil }
        }
        var leaf = path
        if path.hasPrefix("/") {
            guard let parent = URLComponents(url: directory, resolvingAgainstBaseURL: true)?.path, parent.hasSuffix("/"),
                  path.utf8.starts(with: parent.utf8) else { return nil }
            leaf = String(path.dropFirst(parent.count))
        }
        guard leaf.hasSuffix(".json"), CloudEvent.uuid(String(leaf.dropLast(5))) else { return nil }
        return leaf
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI ns: String?,
                qualifiedName: String?, attributes: [String:String] = [:]) {
        depth += 1
        guard depth <= 64, capture == nil else { parser.abortParsing(); return }
        if depth == 1 {
            valid = ns == "DAV:" && name == "multistatus"
            if !valid { parser.abortParsing() }
        } else if depth == 2 {
            response = ns == "DAV:" && name == "response"
            href = nil
        } else if depth == 3 && response && ns == "DAV:" && (name == "href" || name == "status") {
            if name == "href", href != nil { parser.abortParsing(); return }
            capture = name
            buffer = ""
        }
    }
    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if capture != nil {
            buffer += string
            if buffer.utf8.count > 16384 { parser.abortParsing() }
        }
    }
    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
        guard let s = String(data: CDATABlock, encoding: .utf8) else { parser.abortParsing(); return }
        self.parser(parser, foundCharacters: s)
    }
    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        if depth == 3 && capture != nil {
            let text = buffer.trimmingCharacters(in: .whitespacesAndNewlines)
            if capture == "href" { href = text }
            else if !text.matchesRule(#"HTTP/\S+\s+2\d\d(?:\s.*)?"#) { parser.abortParsing(); return }
            capture = nil
        } else if depth == 2 && response {
            guard let href, !href.isEmpty else { parser.abortParsing(); return }
            if let leaf = Self.name(href, directory: directory) { names.insert(leaf) }
            response = false
        }
        depth -= 1
    }
}

struct CloudDAV: Sendable {
    typealias Exchange = @Sendable (_ method: String, _ path: String, _ body: Data?, _ headers: [String:String], _ limit: Int) async throws -> (Int, Data)
    static let root = "NovelReaderSync/"
    static let events = root + "v2/events/"
    static let objectLimit = ComicLimits.archive + 16 * 1024 * 1024
    static let avatarLimit = 16 * 1024 * 1024
    private let folder: URL
    private let send: Exchange
    init(client: WebDAVClient) {
        self.init(base: client.baseURL) { method, path, body, headers, limit in
            let (bytes, response) = try await client.request(method:method,path:path,body:body,headers:headers,limit:limit)
            return (response.statusCode,bytes)
        }
    }
    init(base: URL, send: @escaping Exchange) {
        folder = base.appendingPathComponent(Self.events, isDirectory:true)
        self.send = send
    }
    private func call(_ method: String, _ path: String, _ body: Data? = nil,
                      _ headers: [String:String] = [:], limit: Int = DAVListing.maxBytes) async throws -> (Int, Data) {
        try Task.checkCancellation()
        let (code, data) = try await send(method,path,body,headers,limit)
        guard data.count <= limit else { throw CloudError.limit }
        try Task.checkCancellation()
        return (code,data)
    }
    func prepare() async throws {
        for part in ["","v2/","v2/events/","objects/","avatars/","tmp/","history/"] {
            let path = Self.root + part
            let (code, _) = try await call("MKCOL",path,Data())
            if (200..<300).contains(code) { continue }
            if code == 405 {
                let (status, _) = try await call("PROPFIND",path,Data(),["Depth":"0"])
                if (200..<300).contains(status) { continue }
            }
            throw WebDAVError.unexpectedStatus(code)
        }
    }
    func list(absentOK: Bool) async throws -> Set<String> {
        let (code, bytes) = try await call("PROPFIND",Self.events,Data(),["Depth":"1"])
        if code == 404 && absentOK { return [] }
        guard (200..<300).contains(code) else { throw WebDAVError.unexpectedStatus(code) }
        return try DAVListing.parse(bytes,directory:folder)
    }
    func get(_ path: String, limit: Int) async throws -> Data? {
        let (code,bytes) = try await call("GET",path,limit:limit)
        if code == 404 { return nil }
        guard code == 200 else { throw WebDAVError.unexpectedStatus(code) }
        return bytes
    }
    private func create(_ data: Data, _ path: String, limit: Int) async throws {
        guard data.count <= limit else { throw CloudError.limit }
        if let old = try await get(path,limit:limit) {
            guard old == data else { throw CloudError.collision }
            return
        }
        let headers = ["If-None-Match":"*", "Content-Type":path.hasSuffix(".json") ? "application/json" : "application/octet-stream"]
        let code: Int
        do {
            (code,_) = try await call("PUT",path,data,headers)
        } catch let error as URLError {
            // Connection loss may occur after the server committed. Check
            // first. Do not mint a new event or issue an unconditional PUT.
            if let existing = try await get(path,limit:limit) {
                guard existing == data else { throw CloudError.collision }
                return
            }
            throw error
        }
        guard (200..<300).contains(code) || code == 409 || code == 412 else { throw WebDAVError.unexpectedStatus(code) }
        guard let check = try await get(path,limit:limit) else { throw CloudError.lost }
        guard check == data else { throw CloudError.collision }
    }
    func append(_ event: CloudEvent) async throws {
        try await create(event.raw,Self.events + event.id + ".json",limit:CloudEvent.maxBytes)
    }
    func object(_ hash: String, avatar: Bool = false) async throws -> Data {
        guard CloudEvent.validHash(hash) else { throw CloudError.corrupt }
        let path = avatar ? "avatars/\(hash).png" : "objects/\(hash).zip"
        guard let bytes = try await get(Self.root + path,limit:avatar ? Self.avatarLimit : Self.objectLimit) else { throw CloudError.missing }
        guard CloudValue.hash(bytes) == hash else { throw CloudError.corrupt }
        return bytes
    }
    func upload(_ bytes: Data, hash: String, avatar: Bool = false) async throws {
        guard !bytes.isEmpty, CloudValue.hash(bytes) == hash else { throw CloudError.corrupt }
        let path = avatar ? "avatars/\(hash).png" : "objects/\(hash).zip"
        try await create(bytes,Self.root + path,limit:avatar ? Self.avatarLimit : Self.objectLimit)
    }
}


/// A cache entry persists the received bytes and digest in a single atomic
/// replacement. An incomplete listing never invalidates a local ledger.
struct CloudJournal: Sendable {
    let remote: CloudDAV
    let cache: URL
    init(_ remote: CloudDAV, directory: URL) {
        self.remote = remote
        cache = directory.appendingPathComponent("Events",isDirectory:true)
    }
    private func store(_ event: CloudEvent) throws {
        var bytes = Data(CloudValue.hash(event.raw).utf8)
        bytes.append(event.raw)
        try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        try bytes.write(to: cache.appendingPathComponent(event.id + ".json"), options: .atomic)
    }
    private func cached(_ name: String) throws -> Data {
        let location = cache.appendingPathComponent(name)
        let size = try location.resourceValues(forKeys:[.fileSizeKey]).fileSize ?? 0
        guard (65...CloudEvent.maxBytes + 64).contains(size) else { throw CloudError.cache }
        let bytes = try Data(contentsOf:location)
        let raw = Data(bytes.dropFirst(64))
        guard bytes.prefix(64).elementsEqual(CloudValue.hash(raw).utf8) else { throw CloudError.cache }
        return raw
    }
    func read(absentOK: Bool = false) async throws -> CloudLedger {
        let names = try await remote.list(absentOK: absentOK)
        let fm = FileManager.default
        let existing = fm.fileExists(atPath:cache.path) ? try fm.contentsOfDirectory(atPath:cache.path) : []
        let known = Set(existing.filter { $0.hasSuffix(".json") })
        guard known.isSubset(of:names) else { throw CloudError.lost }
        var all = [CloudEvent](), bytes = 0, count = 0
        var fresh = Set<String>()
        for name in names.sorted() {
            try Task.checkCancellation()
            let data: Data
            if known.contains(name) { data = try cached(name) }
            else {
                guard let new = try await remote.get(CloudDAV.events + name, limit: CloudEvent.maxBytes) else { throw CloudError.lost }
                data = new
                fresh.insert(name)
            }
            bytes += data.count
            guard bytes <= CloudLedger.limit else { throw CloudError.limit }
            let event = try CloudEvent(data,filename:name)
            count += event.count
            guard count <= 750_000 else { throw CloudError.limit }
            all.append(event)
        }
        let ledger = try CloudLedger(all)
        for event in all where fresh.contains(event.id + ".json") { try store(event) }
        return ledger
    }
    func append(_ event: CloudEvent, to ledger: CloudLedger) async throws -> CloudLedger {
        var checked = ledger
        try checked.apply(event)
        try await remote.append(event)
        try store(event)
        return checked
    }
}
