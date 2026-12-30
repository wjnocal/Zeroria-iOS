import XCTest
@testable import NovelReader

private actor PrivateFixture {
    let png: Data
    var requests = [URLRequest]()
    var changed = false
    var reject = false
    var slow = false
    init(_ png: Data) { self.png = png }
    func configure(slow: Bool = false, changed: Bool = false, reject: Bool = false) {
        self.changed = changed; self.reject = reject; self.slow = slow
    }
    func pageCounts() -> [Int] {
        (1...3).map { number in requests.filter { $0.url?.path.hasSuffix("/pages/\(number)") == true }.count }
    }
    func answer(_ request: URLRequest, _ limit: Int) async throws -> Data {
        requests.append(request)
        guard let url = request.url, url.host == "sample.invalid", url.scheme == "https" else { throw MangaError.address }
        let path = url.path
        if path.contains("opds") {
            if path.hasSuffix("library") {
                return Data("""
                <feed xmlns:pse="http://vaemendis.net/opds-pse/ns">
                  <entry><title>图画</title><link rel="http://vaemendis.net/opds-pse/stream" href="/img/{pageNumber}?w={maxWidth}" pse:count="3"/></entry>
                  <entry><title>越界</title><link type="application/atom+xml" href="https://another.invalid/catalog"/></entry>
                  <entry><title>明文</title><link type="application/atom+xml" href="http://sample.invalid/catalog"/></entry>
                  <link rel="next" href="/opds/next"/>
                </feed>
                """.utf8)
            }
            return Data(#"<feed><entry><title>漫画</title><link type="application/atom+xml" href="library"/></entry></feed>"#.utf8)
        }
        if path.hasPrefix("/img/") { return png }
        guard path.hasPrefix("/root/api/v1/"), request.value(forHTTPHeaderField: "X-API-Key") != nil else { throw MangaError.denied }
        if path.contains("/pages/") {
            if slow { try await Task.sleep(for: .milliseconds(170)) }
            return png
        }
        if path.hasSuffix("/file") {
            guard !reject, request.value(forHTTPHeaderField: "Range") == "bytes=0-0" else { throw MangaError.denied }
            return Data([1])
        }
        if path.hasSuffix("/read-progress") {
            guard request.httpMethod == "PATCH" else { throw MangaError.invalid }
            return Data()
        }
        let series: JSONObject = ["id":"abc","metadata":["title":"样册","summary":"三页"],"booksCount":1]
        let book: JSONObject = ["id":"ch","metadata":["title":"第一卷"],"readProgress":["page":2],
                                "media":["pagesCount":3],"fileHash":changed ? "second" : "initial","sizeBytes":png.count]
        let root: JSONObject
        if path.hasSuffix("/series/list") { root = ["last":true, "content":[series]] }
        else if path.hasSuffix("/series/abc") { root = series }
        else if path.hasSuffix("/abc/books") { root = ["last":true,"content":[book]] }
        else if path.hasSuffix("/books/ch") { root = book }
        else { throw MangaError.invalid }
        return try JSONSerialization.data(withJSONObject: root)
    }
}

final class MangaIntegrationTests: XCTestCase {
    private var folder: URL!
    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: folder) }

    @MainActor func testSafePrivateConnectionsAndExplicitProgress() async throws {
        let fixture = PrivateFixture(ComicTests.page())
        let http = MangaTransport { try await fixture.answer($0, $1) }
        XCTAssertThrowsError(try PrivateLibrary(.komga, address: "http://sample.invalid", secret: "test"))
        XCTAssertThrowsError(try PrivateLibrary(.kavita, address: "https://a:b@sample.invalid/"))
        let library = try PrivateLibrary(.komga, address: "https://sample.invalid/root/", secret: "fixture-only")
        XCTAssertThrowsError(try library.image(XCTUnwrap(URL(string: "https://sample.invalid/root2/api/v1/series"))))
        let source = Komga(library: library, http: http)
        let results = try await source.search(MangaQuery(text: "样册"))
        let item = try XCTUnwrap(results.works.first)
        let data = try await source.detail(item.key)
        let issue = try XCTUnwrap(data.issues.first)
        let info = try await source.pages(issue.id)
        XCTAssertEqual(info.pictures.count, 3)
        let progress = try await source.progress(issue.id)
        XCTAssertEqual(progress, 1)
        let initial = await fixture.requests
        XCTAssertFalse(initial.contains { $0.httpMethod == "PATCH" })
        try await source.send(issue.id, page: 2)
        let all = await fixture.requests
        XCTAssertEqual(all.filter { $0.httpMethod == "PATCH" }.count, 1)
        let body = try XCTUnwrap(all.last?.httpBody)
        XCTAssertEqual(try JSONDecoder().decode([String: Int].self, from: body)["page"], 3)
        let cfg = try PrivateLibrary(.kavita, address: "https://sample.invalid/opds/root?access=fixture-only")
        let opds = Kavita(library: cfg, http: http)
        let root = try await opds.list()
        XCTAssertEqual(root.map(\.title), ["漫画"])
        let catalog = try await opds.list(root[0])
        XCTAssertEqual(catalog.map(\.title), ["图画","下一页"])
        var saved = cfg
        saved.streams[catalog[0].id] = catalog[0]
        let stored = Kavita(library: saved, http: http)
        let stream = try stored.detail(catalog[0].id)
        XCTAssertFalse(stream.work.canSync)
        let pageList = try stored.pages(stream.work.key)
        XCTAssertEqual(pageList.pictures.count, 3)
        let request = try saved.image(pageList.pictures[0].standard)
        XCTAssertEqual(request.url?.path, "/img/0")
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
        let firstPage = try await http.fetch(request, ComicLimits.image)
        XCTAssertNotNil(ComicParser.imageExtension(firstPage))
        let json = String(decoding: try JSONEncoder().encode([stream.work, item]), as: UTF8.self)
        XCTAssertFalse(json.contains("sample.invalid"))
        XCTAssertFalse(json.contains("fixture-only"))
    }

    func testKavitaStreamPrefixesFollowNamespaceScope() async throws {
        let doc = Data("""
        <feed xmlns="http://www.w3.org/2005/Atom" xmlns:pages="http://vaemendis.net/opds-pse/ns">
          <entry><title>Volume 1</title>
            <link rel="http://vaemendis.net/opds-pse/stream" type="image/jpeg"
              href="/image?chapterId=1&amp;pageNumber={pageNumber}" p5:count="3" xmlns:p5="http://vaemendis.net/opds-pse/ns"/>
          </entry>
          <entry xmlns:pages="urn:other"><title>Unrelated</title>
            <link rel="http://vaemendis.net/opds-pse/stream" href="/other/{pageNumber}" pages:count="35"/>
          </entry>
          <entry><title>Volume 2</title>
            <link rel="http://vaemendis.net/opds-pse/stream" href="/second/%7BpageNumber%7D" pages:count="4"/>
          </entry>
          <entry><title>Plain</title>
            <link rel="http://vaemendis.net/opds-pse/stream" href="/legacy/{pageNumber}" count="1"/>
          </entry>
          <entry xmlns:pse="urn:unrelated"><title>Wrong namespace</title>
            <link rel="http://vaemendis.net/opds-pse/stream" href="/not-pages/{pageNumber}" pse:count="12"/>
          </entry>
        </feed>
        """.utf8)
        var cfg = try PrivateLibrary(.kavita, address: "https://sample.invalid/api/opds/fixture")
        let http = MangaTransport { _, _ in doc }
        let entries = try await Kavita(library: cfg, http: http).list()
        XCTAssertEqual(entries.map(\.title), ["Volume 1", "Volume 2", "Plain"])
        XCTAssertEqual(entries.map(\.count), [3, 4, 1])
        let volume = try XCTUnwrap(entries.first { $0.title == "Volume 1" })
        cfg.streams[volume.id] = volume
        let pages = try Kavita(library: cfg, http: http).pages(volume.id)
        XCTAssertEqual(pages.pictures.map(\.standard.query), (0...2).map { "chapterId=1&pageNumber=\($0)" })
    }

    @MainActor func testPrivateKeychainRoundTrip() throws {
        let vault = LocalVault("test-" + UUID().uuidString)
        let link = try PrivateLibrary(.komga, address: "https://sample.invalid/root", username: "test", secret: UUID().uuidString)
        defer { try? vault.remove(link.id) }
        let library = MangaLibrary(directory: folder, vault: vault)
        try library.connect(link)
        let next = MangaLibrary(directory: folder, vault: vault)
        XCTAssertEqual(next.provider(link.id)?.library?.secret, link.secret)
        let json = try String(contentsOf: folder.appendingPathComponent("Manga/Library.json"), encoding: .utf8)
        XCTAssertFalse(json.contains(link.secret))
        XCTAssertFalse(json.contains("sample.invalid"))
        try next.disconnect(link.id)
        XCTAssertNil(try vault.load(PrivateLibrary.self, key: link.id))
    }

    @MainActor func testOfflinePauseRestartRepairAndPermissions() async throws {
        let png = ComicTests.page()
        let fixture = PrivateFixture(png)
        let library = try PrivateLibrary(.komga, address: "https://sample.invalid/root", secret: "fixture-only")
        let http = MangaTransport { try await fixture.answer($0, $1) }
        let provider = MangaProvider(id: library.id, name: "Komga", library: library, http: http)
        let work = try await provider.details("abc", language: "all")
        var manager = MangaOffline(directory: folder, wifi: true)
        let issue = try XCTUnwrap(work.issues.first)
        let id = MangaOfflineJob.key(work.work, issue)
        func wait(until predicate: (MangaOfflineJob) -> Bool) async throws -> MangaOfflineJob {
            for _ in 0..<250 {
                if let job = manager.jobs.first, predicate(job) { return job }
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTFail("任务状态异常 \(manager.jobs.first?.message ?? "-")")
            throw MangaError.invalid
        }
        XCTAssertThrowsError(try manager.enqueue(work.work, issues: [issue], source: provider, confirmed: false))
        let dex = MangaWork(source: "mangadex", key: "blocked", title: "只读")
        XCTAssertThrowsError(try manager.enqueue(dex, issues: [issue], source: MangaProvider(id: "mangadex", name: "MangaDex"), confirmed: true))
        await fixture.configure(reject: true)
        try manager.enqueue(work.work, issues: [issue], source: provider, confirmed: true)
        _ = try await wait { $0.status == .failed }
        let first = await fixture.pageCounts()
        XCTAssertEqual(first, [0,0,0])
        await fixture.configure(slow: true)
        try manager.resume(id, provider: provider)
        _ = try await wait { $0.receipts.count == 1 }
        manager.pause(id)
        XCTAssertEqual(manager.jobs[0].status, .paused)
        manager = MangaOffline(directory: folder, wifi: true)
        await fixture.configure()
        try manager.resume(id, provider: provider)
        let job = try await wait { $0.status == .completed }
        let requests = await fixture.pageCounts()
        XCTAssertEqual(requests[0], 1)
        let cache = MangaCache(directory: folder)
        await cache.store(png, source: provider.id, key: "test")
        try await cache.clear()
        let saved = try await manager.image(job, page: 1)
        XCTAssertEqual(saved, png)
        let bad = folder.appendingPathComponent("Manga/Offline/Pages/\(id)/1.img")
        try Data([1,2,3]).write(to: bad)
        let holes = try await manager.verifyFiles(job)
        XCTAssertEqual(holes, 1)
        await fixture.configure(changed: true)
        try manager.resume(id, provider: provider)
        let held = try await wait { $0.status == .failed }
        XCTAssertEqual(held.receipts.count, 2)
        await fixture.configure()
        try manager.resume(id, provider: provider)
        let fixed = try await wait { $0.status == .completed }
        let rebuilt = try await manager.image(fixed, page: 1)
        XCTAssertEqual(rebuilt, png)
        let counts = await fixture.pageCounts()
        XCTAssertEqual(counts, [1, requests[1] + 1, 1])
        try await manager.remove(fixed)
        XCTAssertTrue(manager.jobs.isEmpty)
    }

    @MainActor func testTrialHistoryFollowAndChangedDirectory() throws {
        let library = MangaLibrary(directory: folder)
        XCTAssertFalse(library.state.scheduled)
        XCTAssertFalse(library.state.bangumi)
        let work = MangaWork(source: "mangadex", key: "book", title: "示例")
        let chapters = [MangaIssue(id: "v1", title: "第一话", volume: "1", number: "1", language: "zh", pages: 8),
                        MangaIssue(id: "v2", title: "第一話", volume: "1", number: "1.0", language: "zh-hk", pages: 8)]
        var item = MangaFavorite(work: work, issues: chapters)
        item.read(chapters[0], page: 3, count: 8)
        library.put(item)
        XCTAssertTrue(library.books.isEmpty)
        XCTAssertEqual(library.item(work.id)?.page, 3)
        library.put(item, collect: true)
        XCTAssertThrowsError(try item.accept(MangaDetails(work: work, issues: [])))
        XCTAssertThrowsError(try item.accept(MangaDetails(work: work, issues: [chapters[1]])))
        XCTAssertEqual(item.page, 3)
        let more = chapters + [MangaIssue(id: "v3", title: "第二话", volume: "1", number: "2", language: "zh"),
                               MangaIssue(id: "v4", title: "第二話", volume: "1", number: "2", language: "zh-hk")]
        try item.accept(MangaDetails(work: work, issues: more))
        XCTAssertEqual(item.unread.count, 1)
        XCTAssertEqual(MangaIssue.prefer(more, language: "zh-hk").map(\.id), ["v2","v4"])
        library.put(item)
        let reopened = MangaLibrary(directory: folder)
        XCTAssertEqual(reopened.books.first?.current, "v1")
        XCTAssertEqual(reopened.books.first?.page, 3)
        let full = MangaLibrary(directory: folder, writer: { _, _ in throw CocoaError(.fileWriteOutOfSpace) })
        full.forget(item.id)
        XCTAssertNotNil(full.error)
        XCTAssertEqual(MangaLibrary(directory: folder).books.count, 1)
    }
}

extension MangaIntegrationTests {
    func testAmbiguousAndPrivateEnrichment() async throws {
        var work = MangaWork(source: "mangadex", key: "a", title: "River")
        work.summary = "A river"
        work.year = "2020"
        let record: JSONObject = ["type":1, "id":1, "name":"River","name_cn":"大江","date":"2020-05-01","nsfw":false]
        XCTAssertEqual(MangaEnrichment.match(work, records: [record])?.title, "大江")
        XCTAssertNil(MangaEnrichment.match(work, records: [record,record]))
        work.year = "2019"
        XCTAssertNil(MangaEnrichment.match(work, records: [record]))
        let translator = MangaEnrichment(http: MangaTransport { request, _ in
            XCTAssertEqual(request.url?.absoluteString, "https://example.invalid/translate")
            XCTAssertEqual(request.httpMethod, "POST")
            let data = try XCTUnwrap(request.httpBody)
            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? JSONObject)
            XCTAssertEqual(json.string("q"), "A river")
            return Data(#"{"translatedText":"一条河"}"#.utf8)
        })
        do {
            _ = try await translator.translate(work, address: "https://example.invalid", confirmed: false)
            XCTFail("未获授权")
        } catch MangaError.denied { }
        let result = try await translator.translate(work, address: "https://example.invalid", confirmed: true)
        XCTAssertTrue(result.machine)
        XCTAssertEqual(result.summary, "一条河")
        XCTAssertThrowsError(try MangaEnrichment.endpoint("https://example.invalid/translate?token=example"))
        work = MangaWork(source: "komga-local", key: "a", title: "本地")
        do {
            _ = try await translator.translate(work, address: "https://example.invalid", confirmed: true)
            XCTFail("私库信息不可发送")
        } catch MangaError.denied { }
    }

    #if DEBUG
    @MainActor func testMangaSearchDoesNotMixStaleResults() async throws {
        let model = MangaSearchModel()
        let delayed = MangaTransport { request, limit in
            try? await Task.sleep(for: .milliseconds(100))
            return try await MangaPreview.transport.fetch(request, limit)
        }
        let old = MangaProvider(id: "mangadex", name: "sample", http: delayed)
        let new = MangaProvider(id: "mangadex", name: "sample", http: MangaPreview.transport)
        model.load(MangaQuery(text: "山河"), providers: [old])
        await Task.yield()
        model.load(MangaQuery(text: "来信"), providers: [new])
        try await Task.sleep(for: .milliseconds(350))
        XCTAssertFalse(model.loading)
        XCTAssertEqual(model.results.map(\.displayTitle), ["海上来信"])
        model.cancel(clear: true)
        XCTAssertTrue(model.results.isEmpty)
        XCTAssertFalse(model.attempted)
    }
    #endif
}

#if targetEnvironment(macCatalyst)
extension MangaIntegrationTests {
    func testMacDeviceBoundSecret() throws {
        let label = UUID().uuidString
        let bytes = Data(UUID().uuidString.utf8)
        let vault = DeviceSecret("test", label, directory: folder)
        try vault.write(bytes)
        XCTAssertEqual(try DeviceSecret("test", label, directory: folder).read(), bytes)
        let blob = try Data(contentsOf: vault.file)
        XCTAssertNil(blob.range(of: bytes))
        let other = DeviceSecret("other", label, directory: folder)
        try blob.write(to: other.file)
        XCTAssertThrowsError(try other.read())
        try vault.write(Data([43]))
        XCTAssertEqual(try vault.read(), Data([43]))
        try vault.remove()
        XCTAssertNil(try vault.read())
    }
}
#endif
