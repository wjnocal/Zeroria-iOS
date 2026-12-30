import XCTest
import UIKit
@testable import NovelReader

final class Fixture: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var respond: ((URLRequest) -> (Int, Data, Double))?
    private var pending: DispatchWorkItem?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let (code, body, delay) = Self.respond!(request)
        let work = DispatchWorkItem { [self] in
            let response = HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: nil,
                                           headerFields: ["ETag": "\"revision\"", "Content-Type": "text/html; charset=UTF-8"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: body)
            client?.urlProtocolDidFinishLoading(self)
        }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }
    override func stopLoading() { pending?.cancel(); pending = nil }
    static func session() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [Fixture.self]
        return URLSession(configuration: config)
    }
}

final class IntegrationTests: XCTestCase {
    @MainActor private func coverFixture() -> Data {
        UIGraphicsImageRenderer(size: CGSize(width: 100, height: 150)).pngData { context in
            UIColor.systemBlue.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 100, height: 150))
        }
    }

    @MainActor func testCoverRetryCacheAndOffscreenCancellation() async throws {
        let image = coverFixture()
        let session = Fixture.session()
        let cache = URLCache(memoryCapacity: 2 << 20, diskCapacity: 0, diskPath: nil)
        let store = QidianCoverStore(session:session,cache:cache)
        var requests = [String]()
        Fixture.respond = { req in
            requests.append(req.url!.lastPathComponent)
            switch requests.count {
            case 1: return (503,Data(),0.04)
            case 2: return (200,Data("<html>错误页</html>".utf8),0)
            default: return (200,image,0)
            }
        }
        defer { session.invalidateAndCancel(); Fixture.respond = nil }
        let row = Task { await store.data(for:"123") }
        try await Task.sleep(for:.milliseconds(20))
        row.cancel()
        let detail = await store.data(for:"123")
        XCTAssertEqual(detail,image)
        XCTAssertEqual(requests,["180","180","300"])
        let cached = await store.data(for:"123")
        XCTAssertEqual(cached,image)
        XCTAssertEqual(requests.count,3)
    }

    @MainActor func testCoverBackfillPersistsWithoutReplacingUserEdits() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let library = LibraryStore(directoryOverride:dir)
        let origin = OnlineBookResult(sourceID:"test",sourceName:"测试",bookName:"江畔",author:"小周",
                                      category:"都市",latestChapter:"",lastUpdateTime:"",status:"",url:"https://example.invalid")
        let book = BookRecord(title:"江畔",author:"小周",fileType:.txt,category:"我的书单",
                              chapters:[Chapter(title:"第一章",content:"正文")],syncContentHash:"old",origin:origin)
        library.archive.books = [book]
        let image = coverFixture()
        await library.fillMissingCover(book.id) { title, author in
            XCTAssertEqual(title,"江畔")
            XCTAssertEqual(author,"小周")
            return image
        }
        try library.commit()
        let saved = try XCTUnwrap(LibraryStore(directoryOverride:dir).books.first)
        XCTAssertEqual(saved.coverData,image)
        XCTAssertEqual(saved.category,"我的书单")
        XCTAssertNil(saved.syncContentHash)
        XCTAssertEqual(try AndroidBookArchive.restore(from: AndroidBookArchive.create(book:saved)).coverData,image)
        await library.fillMissingCover(book.id) { _,_ in XCTFail("重复查询"); return nil }
        library.archive.books = [book]
        let manual = Data("自选封面".utf8)
        await library.fillMissingCover(book.id) { _,_ in
            library.updateBook(id:book.id) { $0.coverData = manual }
            return image
        }
        XCTAssertEqual(library.book(id:book.id)?.coverData,manual)
        library.archive.books = [book]
        await library.fillMissingCover(book.id) { _,_ in library.deleteBook(id:book.id); return image }
        XCTAssertTrue(library.books.isEmpty)
    }

    func testAndroidManifestRoundTrip() async throws {
        let id = UUID().uuidString.lowercased()
        let mark = UUID().uuidString.lowercased()
        let note = UUID().uuidString.lowercased()
        let book = BookRecord(title: "归园田居", author: "陶渊明", fileType: .txt, chapters: [
            Chapter(title: "其一", content: "少无适俗韵"), Chapter(title: "其二", content: "野外罕人事")])
        let zip = try AndroidBookArchive.create(book: book)
        let hash = AndroidBookArchive.sha256(zip)
        let stamp: Int64 = 1700000000123
        let root = "/dav/NovelReaderSync/"
        let manifest = root + "manifest.json"
        let avatar = Data("avatar".utf8)
        let image = AndroidBookArchive.sha256(avatar)
        let remote: [String: Any] = [
            "schema": 1, "profile": ["name":"小舟", "nameUpdatedAt":stamp, "avatarHash":image, "avatarUpdatedAt":stamp],
            "readerSettings":["updatedAt":stamp, "textSizeSp":23, "pageTurnMode":1],
            "books":[["syncId":id, "title":book.title, "author":book.author, "fileType":"txt", "contentHash":hash,
                      "currentChapterIndex":1, "currentPageStartOffset":7, "category":"诗", "updatedAt":stamp]],
            "bookmarks":[["syncId":mark, "bookSyncId":id, "chapterIndex":1,"updatedAt":stamp]],
            "notes":[["syncId":note, "bookSyncId":id, "noteText":"评论", "color":0, "selectedText":"少无", "chapterIndex":0, "pageStartOffset":4, "updatedAt":stamp]],
            "readingEvents":[["syncId":"event-1", "readingMillis":90000, "date":"2023-11-14"]],
            "folders":[["syncId":"folder-a", "name":"诗", "updatedAt":stamp]]
        ]
        var files = [manifest:try JSONSerialization.data(withJSONObject: remote), root+"objects/\(hash).zip":zip, root+"avatars/\(image).png":avatar]
        var race = true
        Fixture.respond = { req in
            let path = req.url!.path
            switch req.httpMethod {
            case "PROPFIND": return (207,Data(),0)
            case "MKCOL": return (201,Data(),0)
            case "PUT":
                if path == manifest {
                    XCTAssertEqual(req.value(forHTTPHeaderField: "If-Match"), "\"revision\"")
                    if race { race = false; return (412,Data(),0) }
                }
                if let stream = req.httpBodyStream {
                    stream.open()
                    defer { stream.close() }
                    var bytes = Data(), buffer = [UInt8](repeating: 0, count: 8192)
                    while true {
                        let count = stream.read(&buffer, maxLength: buffer.count)
                        if count <= 0 { break }
                        bytes.append(buffer, count: count)
                    }
                    files[path] = bytes
                } else { files[path] = req.httpBody }
                return (201,Data(),0)
            case "MOVE":
                files[URL(string:req.value(forHTTPHeaderField:"Destination")!)!.path] = files.removeValue(forKey:path)
                return (201,Data(),0)
            default: return (files[path] == nil ? 404 : 200, files[path] ?? Data(), 0)
            }
        }
        let session = Fixture.session()
        defer { session.invalidateAndCancel(); Fixture.respond = nil }
        let config = WebDAVConfiguration(serverURL:"https://example.invalid/dav", username:"test")
        var incomplete = book
        incomplete.title = "未完成"
        incomplete.pendingDownloadID = UUID()
        let first = try await AndroidSyncEngine.synchronize(archive: LibraryArchive(books:[incomplete]), configuration:config, password:"test", session:session)
        XCTAssertFalse(race)
        XCTAssertEqual(first.archive.userName, "小舟")
        XCTAssertEqual(first.archive.avatar, avatar)
        XCTAssertEqual(first.archive.preferences.textSize, 23)
        XCTAssertEqual(first.archive.readingEvents.first?.duration, 90)
        XCTAssertEqual(first.archive.books.count, 2)
        let saved = try XCTUnwrap(first.archive.books.first)
        XCTAssertEqual(saved.currentPageStartOffset, 3)
        XCTAssertEqual(saved.chapters.last?.content, "野外罕人事")
        XCTAssertEqual(saved.notes.first?.isComment, true)
        let wire = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(files[manifest])) as? [String:Any])
        let books = try XCTUnwrap(wire["books"] as? [[String:Any]])
        XCTAssertEqual(books.count, 1)
        XCTAssertEqual(books.first?["currentPageStartOffset"] as? Int, 7)
        XCTAssertEqual((wire["notes"] as? [[String:Any]])?.first?["pageStartOffset"] as? Int, 4)
        XCTAssertEqual(books.first?["syncId"] as? String, id)
        XCTAssertEqual((wire["bookmarks"] as? [[String:Any]])?.first?["syncId"] as? String, mark)
        XCTAssertEqual((wire["notes"] as? [[String:Any]])?.first?["bookSyncId"] as? String, id)
        do {
            _ = try await AndroidSyncEngine.synchronize(archive: LibraryArchive(books:[book]), configuration:config, password:"test", session:session)
            XCTFail("同名书进度冲突应先询问")
        } catch let issue as ProgressConflict { XCTAssertEqual(issue.remoteID.uuidString.lowercased(), id) }
        var local = first.archive
        local.books[0].notes = []
        local.syncMetadata?.tombstones = [SyncTombstone(type:"note", syncID:note, deletedAt: Date())]
        let next = try await AndroidSyncEngine.synchronize(archive:local, configuration:config, password:"test", session:session)
        XCTAssertEqual(next.archive.books.first?.notes.count, 0)
        XCTAssertEqual(next.archive.readingEvents.count, 1)
        XCTAssertEqual(next.downloadedBooks, 0)
        files[root+"objects/\(hash).zip"] = Data("broken".utf8)
        do {
            _ = try await AndroidSyncEngine.synchronize(archive:LibraryArchive(), configuration:config, password:"test", session:session)
            XCTFail("损坏的对象不应被导入")
        } catch is AndroidBookArchiveError {}
    }

    func testPlatformSpecificReleases() async throws {
        let session = Fixture.session()
        defer { session.invalidateAndCancel(); Fixture.respond = nil }
        Fixture.respond = { request in
            XCTAssertEqual(request.url?.path,"/repos/wjnocal/Zeroria-iOS/releases")
            return (200,Data("""
            [
                {"tag_name":"v3.411","draft":false,"prerelease":false,"assets":[{"name":"Zeroria-iOS.ipa","state":"uploaded"}]},
                {"tag_name":"3.409","draft":false,"prerelease":false,"assets":[{"name":"Zeroria-macOS.zip","state":"uploaded"}]},
                {"tag_name":"3.399","draft":false,"prerelease":false,"assets":[{"name":"Book.dmg","state":"uploaded"}]},
                {"tag_name":"v3.412","draft":false,"prerelease":false,"assets":[{"name":"Mac.dSYM.zip","state":"uploaded"}]},
                {"tag_name":"v3.413","draft":true,"prerelease":false,"assets":[{"name":"Book.dmg","state":"uploaded"}]},
                {"tag_name":"v3.419","draft":false,"prerelease":true,"assets":[{"name":"Book.IPA","state":"uploaded"}]},
                {"tag_name":"v3.420","draft":false,"prerelease":false,"assets":[{"name":"Source.zip","state":"uploaded"}]},
                {"tag_name":"v3.430","draft":false,"prerelease":false,"assets":[{"name":"App.pkg","state":"new"}]},
                {"tag_name":"v3.440","draft":false,"prerelease":false}
            ]
            """.utf8),0)
        }
        let phone = try await AppRelease.available(for:.mobile,session:session)
        let mac = try await AppRelease.available(for:.desktop,session:session)
        XCTAssertEqual(phone?.id,"v3.411")
        XCTAssertEqual(mac?.id,"3.409")
        XCTAssertEqual(mac?.page.absoluteString,"https://github.com/wjnocal/Zeroria-iOS/releases/tag/3.409")
        Fixture.respond = { _ in (200,Data("[]".utf8),0) }
        let absent = try await AppRelease.available(session:session)
        XCTAssertNil(absent)
    }

    func testReleaseCheck() async throws {
        let session = Fixture.session()
        defer { session.invalidateAndCancel(); Fixture.respond = nil }
        Fixture.respond = { request in
            XCTAssertEqual(request.url?.path, "/repos/wjnocal/Zeroria-iOS/releases/latest")
            return (200, Data(#"{"tag_name":"v3.410","draft":false,"prerelease":false}"#.utf8), 0)
        }
        let latest = try await AppRelease.latest(session: session)
        let release = try XCTUnwrap(latest)
        XCTAssertTrue(release.newer(than: "3.406"))
        XCTAssertFalse(release.newer(than: "3.410.0"))
        XCTAssertFalse(release.newer(than: "4.0"))
        XCTAssertNil(AppRelease.version("3.410-beta"))
        XCTAssertFalse(AppRelease(tag_name: "v5.0", body: nil, draft: false, prerelease: true).newer(than: "4.0"))
        Fixture.respond = { _ in (404, Data(), 0) }
        let missing = try await AppRelease.latest(session: session)
        XCTAssertNil(missing)
    }

    @MainActor func testFanqieSearchFallbackAndOrder() async throws {
        let session = Fixture.session()
        defer { session.invalidateAndCancel(); Fixture.respond = nil }
        Fixture.respond = { request in
            XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"))
            if request.url?.host == "novel.snssdk.com" { return (503, Data(), 0) }
            XCTAssertEqual(request.url?.host, "api-lf.fanqiesdk.com")
            let body = #"{"data":{"ret_data":[{"book_data":[{"book_id":"12345678901","book_name":"甲"},{"book_id":"12345678901","book_name":"重复"}]},{"book_id":12345678902,"book_name":"乙"}]}}"#
            return (200, Data(body.utf8), 0)
        }
        let service = try OnlineBookService(session: session)
        let results = try await service.search(keyword: "测试", sourceIDs: ["fanqie"]) { _ in }
        XCTAssertEqual(results.map(\.bookName), ["甲", "乙"])
    }

    @MainActor func testFanqieLinkCountsAndLegacyQueue() async throws {
        let id = "1234567890123456789"
        XCTAssertNil(FanqieNativeService.result(from: "https://example.invalid/\(id)"))
        XCTAssertEqual(FanqieNativeService.result(from: id)?.url, "https://fanqienovel.com/page/" + id)
        let session = Fixture.session()
        let previous = FanqieWebSession.shared.enabled
        FanqieWebSession.shared.setEnabled(false)
        defer {
            FanqieWebSession.shared.setEnabled(previous)
            session.invalidateAndCancel()
            Fixture.respond = nil
        }
        Fixture.respond = { request in
            XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"))
            let page = #"window.__INITIAL_STATE__={"page":{"bookId":"1234567890123456789","bookName":"测试"}}"#
            let toc = """
            {"data":{"allItemIds":["10000000001","10000000002","10000000003","10000000004"],"chapterListWithVolume":[[
                {"title":"封面","itemId":"10000000001","isChapterLock":false,"needPay":0},
                {"title":"开始","itemId":"10000000002","isChapterLock":false,"needPay":0,"realChapterOrder":"2"},
                {"title":"锁定","itemId":"10000000003","isChapterLock":true,"needPay":"1"},
                {"title":"预览","itemId":"10000000004","isChapterLock":false,"needPay":0,"isPreview":true}
            ]]}}
            """
            if request.url?.path == "/reader/10000000002" {
                let chapter = #"window.__INITIAL_STATE__={"reader":{"chapterData":{"bookId":"1234567890123456789","title":"开始","itemId":"10000000002","isChapterLock":false,"needPay":0,"content":"<p>测试文字</p>"}}}"#
                return (200, Data(chapter.utf8), 0)
            }
            return (200, Data((request.url!.path.hasPrefix("/page/") ? page : toc).utf8), 0)
        }
        let service = try OnlineBookService(session: session)
        let detail = try await service.detail(forBookURL: "https://www.fanqienovel.com/page/\(id)?from=share")
        XCTAssertEqual(detail.chapters.map(\.title), ["开始"])
        XCTAssertEqual(detail.lockedChapterCount, 2)
        XCTAssertEqual(detail.skippedChapterCount, 1)
        let downloaded = try await service.download(detail, progress: { _, _, _ in })
        XCTAssertTrue(downloaded.chapters.first?.content.contains("测试文字") == true)
        XCTAssertTrue(FanqieNativeService.isAuthenticatedEndpoint(URL(string: detail.chapters[0].url)!))
        XCTAssertFalse(FanqieNativeService.isAuthenticatedEndpoint(URL(string: "https://badfanqienovel.com/reader/10000000002")!))
        XCTAssertFalse(FanqieNativeService.isAuthenticatedEndpoint(URL(string: detail.result.url)!))
        var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(detail)) as? [String: Any])
        legacy.removeValue(forKey: "lockedChapterCount")
        legacy.removeValue(forKey: "skippedChapterCount")
        let restored = try JSONDecoder().decode(OnlineBookDetail.self, from: JSONSerialization.data(withJSONObject: legacy))
        XCTAssertEqual(restored.lockedChapterCount + restored.skippedChapterCount, 0)
    }

    @MainActor func testRepairCompletedAndPausedFanqieBooks() async throws {
        let session = Fixture.session()
        let enabled = FanqieWebSession.shared.enabled
        FanqieWebSession.shared.setEnabled(false)
        defer {
            FanqieWebSession.shared.setEnabled(enabled)
            session.invalidateAndCancel()
            Fixture.respond = nil
        }
        let service = try OnlineBookService(session: session)
        let source = try XCTUnwrap(service.sources.first { $0.id == "fanqie" })
        let result = try XCTUnwrap(FanqieNativeService.result(from: "1234567890123"))
        let references = ["甲", "乙"].enumerated().map { index, title in
            OnlineChapterReference(title: title, url: "https://fanqienovel.com/reader/1234567890\(index)")
        }
        let detail = OnlineBookDetail(result: result, source: source, title: "测试", author: "甲",
                                      category: "", introduction: "", chapters: references)
        for state in [OnlineDownloadState.completed, .paused] {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: dir) }
            let library = LibraryStore(directoryOverride: dir)
            let count = state == .completed ? 2 : 1
            let old = references.prefix(count).map { Chapter(title: $0.title, content: "错字") }
            var book = BookRecord(title: "测试", author: "甲", fileType: .epub, chapters: old, origin: result)
            book.pendingDownloadID = state == .paused ? book.id : nil
            book.currentChapterIndex = count - 1
            book.notes = [ReadingNote(chapterIndex: 0, chapterTitle: "甲", selectedText: "字", text: "批注")]
            book.syncContentHash = "old"
            library.archive.books = [book]
            let job = OnlineDownloadJob(id: book.id, detail: detail, state: state,
                                        completedIndices: Set(0..<count), currentChapter: "", createdAt: Date(),
                                        deliveredToLibrary: state == .completed, format: .epub)
            let queue = dir.appendingPathComponent("queue")
            let root = queue.appendingPathComponent(job.id.uuidString)
            try FileManager.default.createDirectory(at: root.appendingPathComponent("chapters"), withIntermediateDirectories: true)
            try Data("错字".utf8).write(to: root.appendingPathComponent("chapters/0.txt"))
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            try encoder.encode(job).write(to: root.appendingPathComponent("job.json"))
            let manager = OnlineDownloadManager(directory: queue, service: service)
            manager.attach(library: library)
            var failSecond = true
            Fixture.respond = { request in
                let id = request.url!.lastPathComponent
                let title = id.hasSuffix("0") ? "甲" : "乙"
                let body = failSecond && title == "乙" ? "\u{e000}" : "\u{e4a6}\u{e4f3}"
                let page = """
                window.__INITIAL_STATE__={"reader":{"chapterData":{"itemId":"\(id)","bookId":"1234567890123","title":"\(title)","isChapterLock":false,"needPay":0,"content":"<p>\(body)</p>"}}}
                """
                return (200, Data(page.utf8), 0)
            }
            func repair() async throws {
                manager.repairText(job.id)
                for _ in 0..<300 where manager.repairs[job.id] != nil { try await Task.sleep(for: .milliseconds(20)) }
            }
            if state == .completed {
                try await repair()
                XCTAssertEqual(library.books.first?.chapters, old)
                XCTAssertNotNil(manager.jobs.first?.errorMessage)
            }
            failSecond = false
            try await repair()
            let fixed = try XCTUnwrap(library.books.first)
            XCTAssertEqual(fixed.chapters.map(\.id), old.map(\.id))
            XCTAssertEqual(fixed.chapters.first?.content, "甲\n\n内的")
            XCTAssertEqual(fixed.currentChapterIndex, count - 1)
            XCTAssertEqual(fixed.notes, book.notes)
            XCTAssertNil(fixed.syncContentHash)
            XCTAssertEqual(manager.jobs.first?.state, state)
            let reloaded = OnlineDownloadManager(directory: queue, service: service)
            XCTAssertEqual(reloaded.jobs.first?.needsTextRepair, false)
            XCTAssertEqual(reloaded.jobs.first?.completedCount, count)
            if state == .paused {
                reloaded.attach(library: library)
                reloaded.retry(job.id)
                reloaded.foreground()
                for _ in 0..<300 where reloaded.jobs.first?.state != .completed { try await Task.sleep(for: .milliseconds(20)) }
                XCTAssertEqual(library.books.first?.chapters.map(\.content), ["甲\n\n内的", "乙\n\n内的"])
                XCTAssertNil(library.books.first?.pendingDownloadID)
            }
        }
    }

    @MainActor func testSearchProgressAndResume() async throws {
        var requests = [String:Int]()
        Fixture.respond = { request in
            let path = request.url!.path
            requests[path, default:0] += 1
            var html: String
            switch path {
            case "/modules/article/waps.php":
                html = "<div id='checkform'><table><tr><td class='even'><a href='/book'>归园田居</a></td><td></td><td>陶渊明</td></tr></table></div>"
            case "/search.html":
                html = "<div id='sitembox'><dl><dd><h3><a href='/book'>《归园田居》</a></h3></dd></dl></div>"
            case "/book":
                html = "<h1>归园田居</h1><div id='list'><dl>" + (1...4).map { "<dd><a href='/\($0)'>第\($0)章</a></dd>" }.joined() + "</dl></div>"
            default:
                html = "<div id='content'>正文\(path)<br>下一段<div class='ads'>广告</div></div>"
            }
            return (200, Data(html.utf8), path == "/2" ? 0.85 : (path == "/1" ? 0.15 : 0))
        }
        let session = Fixture.session()
        defer { session.invalidateAndCancel(); Fixture.respond = nil }
        let service = try OnlineBookService(session: session)
        var batches = [Int]()
        let results = try await service.search(keyword: "归园田居", sourceIDs:["xbiqugu","shuhaige"]) { batches.append($0.completed) }
        XCTAssertEqual(batches,[1,2])
        XCTAssertEqual(OnlineBookResultGroup.grouped(results).count, 1)
        XCTAssertEqual(OnlineBookResultGroup.grouped(results).first?.results.count, 2)
        var detail = try await service.detail(for: XCTUnwrap(results.first { $0.sourceID == "xbiqugu" }))
        XCTAssertEqual(detail.chapters.count, 4)
        detail.category = "古典文学"
        detail.result.category = detail.category
        detail.source.crawl = .init(minIntervalMillis:0,maxIntervalMillis:0, maxRetries:0, concurrency:4)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let library = LibraryStore(directoryOverride:dir)
        let queue = dir.appendingPathComponent("Queue")
        let manager = OnlineDownloadManager(directory:queue,service:service)
        manager.attach(library:library)
        let id = manager.enqueue(detail,format:.epub)
        for _ in 0..<100 where library.books.isEmpty { try await Task.sleep(for:.milliseconds(10)) }
        XCTAssertEqual(library.books.first?.category, "未分类")
        XCTAssertEqual(library.books.first?.origin?.category, "古典文学")
        XCTAssertEqual(library.books.first?.chapters.count,1)
        XCTAssertEqual(library.books.first?.pendingDownloadID,id)
        XCTAssertGreaterThan(manager.jobs[0].completedCount, 1)
        library.updateProgress(bookID:id,chapterIndex:0,offset:2)
        manager.pause(id)
        try library.commit()
        let reopened = LibraryStore(directoryOverride:dir)
        let resumed = OnlineDownloadManager(directory:queue,service:service)
        resumed.attach(library:reopened)
        XCTAssertEqual(resumed.jobs.first?.state,.paused)
        resumed.retry(id)
        for _ in 0..<250 where resumed.jobs.first?.state != .completed { try await Task.sleep(for:.milliseconds(10)) }
        XCTAssertEqual(resumed.jobs.first?.state,.completed)
        XCTAssertEqual(requests["/1"],1)
        let saved = try XCTUnwrap(reopened.book(id:id))
        XCTAssertEqual(saved.category,"未分类")
        XCTAssertFalse(reopened.categories.contains("古典文学"))
        XCTAssertEqual(saved.fileType,.epub)
        XCTAssertNil(saved.pendingDownloadID)
        XCTAssertEqual(saved.currentPageStartOffset,2)
        XCTAssertEqual(saved.chapters.map(\.content),(1...4).map { "正文/\($0)\n\n下一段" })
    }
}
