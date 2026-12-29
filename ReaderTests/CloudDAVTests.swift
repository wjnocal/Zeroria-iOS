import XCTest
@testable import NovelReader

actor CloudFixture {
    enum Fault { case offline, discard, collision, replay409, replay412, missingFolder, interrupted, nonConditional }
    nonisolated static let base = URL(string:"https://example.invalid/dav+/")!
    private(set) var files = [String: Data]()
    private(set) var attempts = [(String, String)]()
    private var fault: Fault?
    private var hide = Set<String>()
    private var delay = 0
    private var directories = Set<String>()
    nonisolated var remote: CloudDAV {
        CloudDAV(base:Self.base) { method,path,body,headers,limit in
            try await self.handle(method,path,body,headers)
        }
    }
    func requestCount(_ method:String, _ prefix:String) -> Int {
        attempts.filter { $0.0 == method && $0.1.hasPrefix(prefix) }.count
    }
    func set(_ fault: Fault?) { self.fault = fault }
    func setDelay(_ millis: Int) { delay = millis }
    func hidden(_ names: Set<String>) { hide = names }
    func file(_ name: String, _ data: Data?) { files[name] = data }
    func seed(_ events: [CloudEvent], zip: Data? = nil) {
        for event in events { files[CloudDAV.events + event.id + ".json"] = event.raw }
        if let zip { files[CloudDAV.root + "objects/" + CloudValue.hash(zip) + ".zip"] = zip }
    }
    func handle(_ method: String, _ path: String, _ body: Data?, _ headers: [String:String]) async throws -> (Int,Data) {
        attempts.append((method,path))
        if case .offline = fault { throw URLError(.notConnectedToInternet) }
        if delay > 0 { try await Task.sleep(for:.milliseconds(delay)) }
        if method == "GET" { return files[path].map { (200, $0) } ?? (404, Data()) }
        if method == "MKCOL" {
            if fault == .missingFolder { return (405,Data()) }
            return (directories.insert(path).inserted ? 201 : 405,Data())
        }
        if method == "PROPFIND" {
            if headers["Depth"] == "0" { return (directories.contains(path) ? 207 : 404, Data()) }
            guard path == CloudDAV.events && headers["Depth"] == "1" else { throw CloudError.listing }
            let names = files.keys.filter { $0.hasPrefix(path) && !hide.contains($0) }.sorted().reversed()
            let xml = names.map { "<d:response><d:href>/dav+/\($0)</d:href></d:response>" }.joined()
            return (207,Data(("<d:multistatus xmlns:d=\"DAV:\">"+xml+"</d:multistatus>").utf8))
        }
        guard method == "PUT", let body, headers["If-None-Match"] == "*",
              [CloudDAV.events,CloudDAV.root+"objects/",CloudDAV.root+"avatars/"].contains(where: path.hasPrefix) else {
            fault = .nonConditional
            throw CloudError.unsafe
        }
        if files[path] != nil { return (412,Data()) }
        if fault == .discard { return (201,Data()) }
        if fault == .collision { files[path] = Data([0]); return (409,Data()) }
        files[path] = body
        if fault == .interrupted { throw URLError(.networkConnectionLost) }
        return (fault == .replay409 ? 409 : fault == .replay412 ? 412 : 201, Data())
    }
}

final class CloudDAVTests: XCTestCase {
    private var folder: URL!
    override func setUp() {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    }
    override func tearDown() { try? FileManager.default.removeItem(at:folder) }
    func testHrefsAndXML() throws {
        let name = UUID().uuidString.lowercased() + ".json"
        let url = CloudFixture.base.appendingPathComponent(CloudDAV.events,isDirectory:true)
        let direct = "/dav+/\(CloudDAV.events)\(name)"
        for address in [direct, name, "https://example.invalid" + direct,
                        direct.replacingOccurrences(of:"+",with:"%2B"), name.replacingOccurrences(of:".",with:"%2e")] {
            XCTAssertEqual(DAVListing.name(address,directory:url),name)
        }
        for address in ["//wrong.invalid"+direct, "https://example.invalid:123"+direct,
                        "http://example.invalid"+direct, "../"+name, direct+"#stuff", name+"?q", "abc/"+name,
                        direct.replacingOccurrences(of:"+",with:" "), name.replacingOccurrences(of:".",with:"%252e"),
                        direct.replacingOccurrences(of:"events/",with:"events%2f"),direct.uppercased()] {
            XCTAssertNil(DAVListing.name(address,directory:url))
        }
        for xml in ["<!DOCTYPE multistatus><multistatus xmlns='DAV:'/>","<empty/>","<multistatus xmlns='DAV:'><response/></multistatus>",
                    "<multistatus xmlns='DAV:'><response><href>a</href><href>b</href></response></multistatus>",
                    "<multistatus xmlns='DAV:'><response><href>a</href><status>HTTP/1.1 403</status></response></multistatus>"] {
            XCTAssertThrowsError(try DAVListing.parse(Data(xml.utf8),directory:url))
        }
    }
    func testConditionalCreateValidationAndNoOverwrite() async throws {
        let event = try CloudSamples.base()[0]
        for fault: CloudFixture.Fault in [.replay409, .replay412, .interrupted, .collision, .discard] {
            let box = CloudFixture()
            await box.set(fault)
            do {
                try await box.remote.append(event)
                XCTAssertFalse([.discard,.collision].contains(fault))
                try await box.remote.append(event)
            } catch CloudError.collision { XCTAssertEqual(fault,.collision) }
              catch CloudError.lost { XCTAssertEqual(fault,.discard) }
            let writes = await box.requestCount("PUT",CloudDAV.events)
            XCTAssertEqual(writes,1)
        }
        let missing = CloudFixture()
        await missing.set(.missingFolder)
        do { try await missing.remote.prepare(); XCTFail("405 需核对目录") } catch WebDAVError.unexpectedStatus(405) {}
    }

    func testEventReplayIsolationAndIntegrity() async throws {
        let box = CloudFixture()
        let remote = box.remote
        let journal = CloudJournal(remote,directory:folder)
        let events = try CloudSamples.base()
        try await remote.prepare()
        try await remote.prepare()
        await box.seed(events)
        let ledger = try await journal.read()
        XCTAssertEqual(ledger.history.count,3)
        _ = try await journal.read()
        let reads = await box.requestCount("GET",CloudDAV.events)
        XCTAssertEqual(reads,3)
        let hidden = events[1].id + ".json"
        await box.hidden([CloudDAV.events + hidden])
        do { _ = try await journal.read(); XCTFail("目录不完整") } catch CloudError.lost {}
        await box.hidden([])
        try Data(repeating:65,count:100).write(to:journal.cache.appendingPathComponent(hidden))
        do { _ = try await journal.read(); XCTFail("损坏缓存") } catch CloudError.cache {}
        let second = CloudJournal(remote,directory:folder.appendingPathComponent("other"))
        let fresh = try await second.read()
        XCTAssertEqual(fresh.history.count,3)
        await box.setDelay(200)
        let job = Task { try await second.read() }
        job.cancel()
        do { _ = try await job.value; XCTFail("取消操作") } catch is CancellationError {}
    }

    func testWireGETAndByteLimits() async throws {
        let config = WebDAVConfiguration(serverURL: CloudFixture.base.absoluteString, username: "fixture")
        let session = Fixture.session()
        defer { session.invalidateAndCancel(); Fixture.respond = nil }
        let client = try WebDAVClient(configuration:config,password:"demo",session:session)
        let wire = CloudDAV(client:client)
        Fixture.respond = { request in
            XCTAssertEqual(request.url?.host,"example.invalid")
            XCTAssertEqual(request.url?.path,"/dav+/NovelReaderSync/test.json")
            XCTAssertFalse(request.httpShouldHandleCookies)
            XCTAssertNotNil(request.value(forHTTPHeaderField:"Authorization"))
            return (200, Data(repeating:3,count:100),0)
        }
        do { _ = try await wire.get(CloudDAV.root+"test.json",limit:99); XCTFail("长度上限") } catch CloudError.limit {}
        let bytes = try await wire.get(CloudDAV.root+"test.json",limit:100)
        XCTAssertEqual(bytes?.count,100)
        do { _ = try await client.get("https://other.invalid/a"); XCTFail("外域地址") } catch WebDAVError.invalidURL {}
    }
}
