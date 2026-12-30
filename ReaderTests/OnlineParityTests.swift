import XCTest
import UIKit
@testable import NovelReader

final class OnlineParityTests: XCTestCase {
    private func result(_ value: String) -> OnlineBookResult {
        .init(sourceID: "sample", sourceName: "测试", bookName: "书\(value)", author: "读者",
              category: "", latestChapter: "", lastUpdateTime: "", status: "", url: "https://example.org/book/\(value)")
    }

    @MainActor func testOnlyOneWindowOwnsEachUpdate() throws {
        let center = UpdateCenter()
        let windows = (UUID(),UUID())
        let detail = OnlineBookDetail(result:result("2"),source:.init(id:"sample",name:"测试",baseURL:"https://example.org/"),
                                      title:"溪山",author:"读者",category:"",introduction:"",chapters:[])
        let a = BookUpdate(id:UUID(),detail:detail,last:nil)
        let b = BookUpdate(id:UUID(),detail:detail,last:nil)
        center.offers = [a,b]
        XCTAssertEqual(center.beginOffer(in:windows.0)?.id,a.id)
        XCTAssertNil(center.beginOffer(in:windows.1))
        center.endOffer(in:windows.1,viewed:true)
        XCTAssertEqual(center.offers.count,2)
        center.endOffer(in:windows.0,viewed:false)
        XCTAssertEqual(center.beginOffer(in:windows.1)?.id,a.id)
        // A button already accepted the first offer before its sheet finishes.
        center.offers.removeAll { $0.id == a.id }
        center.endOffer(in:windows.1,viewed:true)
        XCTAssertEqual(center.offers.map(\.id),[b.id])
        XCTAssertEqual(center.beginOffer(in:windows.0)?.id,b.id)
        center.endOffer(in:windows.0,viewed:true)
        XCTAssertNil(center.presentingWindow)
        XCTAssertTrue(center.offers.isEmpty)
    }

    func testRecentShelfIsLocalBoundedAndResolvesByURL() throws {
        var bytes = Data()
        let ref = OnlineChapterReference(title: "第一章", url: "https://example.org/1")
        for n in 0..<16 {
            bytes = RecentPreview(result: result(String(n)), chapter: ref, offset: n).saving(in: bytes)
        }
        let newest = RecentPreview(result: result("8"), chapter: ref, offset: 88)
        let saved = RecentPreview.decode(newest.saving(in: bytes))
        XCTAssertEqual(saved.count, 12)
        XCTAssertEqual(saved.first, newest)
        XCTAssertFalse(saved.contains { $0.result == result("3") })
        var detail = OnlineBookDetail(result: result("8"), source: .init(id: "sample", name: "测试", baseURL: "https://example.org/"),
                                      title: "试读", author: "读者", category: "", introduction: "",
                                      chapters: [.init(title: "第一章", url: "https://example.org/2"), ref])
        XCTAssertEqual(newest.index(in: detail), 1)
        detail.chapters[1].title = "替换章"
        XCTAssertNil(newest.index(in: detail))
    }

    func testTextTreatmentFreezesPerJobAndExcludesHeadings() throws {
        var config = DownloadTextOptions(filterAds: true, script: .traditional)
        let snapshot = try JSONEncoder().encode(config)
        let promo = "请记住本站：www.example.com"
        let raw = "书名\n\n这是一段中文。\n\n" + promo
        let expected = try config.apply(raw, title: "书名", source: "sample")
        XCTAssertEqual(expected, "书名\n\n這是一段中文。")
        XCTAssertEqual(try config.apply(raw, title: "书名", source: "fanqie").contains("example.com"), true)
        XCTAssertTrue(try config.apply(raw, title: "书名", source: "tomato").contains("example.com"))
        XCTAssertThrowsError(try config.apply(promo, title: "书名", source: "sample"))
        config.filterAds = false
        config.script = .simplified
        XCTAssertEqual(try config.apply("書名\n\n讀書", title: "書名", source: "sample"), "書名\n\n读书")
        let resumed = try JSONDecoder().decode(DownloadTextOptions.self, from: snapshot)
        XCTAssertEqual(try resumed.apply(raw, title: "书名", source: "sample"), expected)
        let dialogue = "她说：「请记住本站：www.example.com！」"
        XCTAssertEqual(DownloadTextOptions.clean(dialogue), dialogue)
        XCTAssertEqual(DownloadTextOptions.clean("故事结束。请收藏本站 example 点 com"), "故事结束。")
    }

    func testCacheIsolatesProfilesAccountsAndAge() async {
        let cache = NovelSearchCache()
        var source = OnlineBookSource(id: "sample", name: "测试", baseURL: "https://example.org/")
        let first = NovelSearchCache.Key(keyword: "题", source: source, session: "public")
        let other = NovelSearchCache.Key(keyword: "题", source: source, session: "account")
        let now = Date()
        await cache.save([result("1")], for: first, at: now)
        source.name = "改版"
        let saved = await cache.value(first, at: now.addingTimeInterval(44))
        let different = await cache.value(.init(keyword: "题", source: source, session: "public"))
        let account = await cache.value(other)
        let expired = await cache.value(first, at: now.addingTimeInterval(45))
        XCTAssertEqual(saved, [result("1")])
        XCTAssertNil(different)
        XCTAssertNil(account)
        XCTAssertNil(expired)
    }

    func testWrongOrDamagedCheckpointNotPublished() throws {
        let ref = OnlineChapterReference(title: "重名", url: "https://example.org/1")
        let chapter = Chapter(title: "重名", content: "春日初晴。")
        let checkpoint = try NovelCheckpoint(reference: ref, chapter: chapter)
        let data = try JSONEncoder().encode(checkpoint)
        XCTAssertEqual(try JSONDecoder().decode(NovelCheckpoint.self, from: data).validated(for: ref), chapter)
        XCTAssertNil(checkpoint.validated(for: .init(title: "重名", url: "https://example.org/2")))
        let damaged = Data(String(decoding: data, as: UTF8.self).replacingOccurrences(of: "春日", with: "改动").utf8)
        XCTAssertNil(try JSONDecoder().decode(NovelCheckpoint.self, from: damaged).validated(for: ref))
    }

    @MainActor func testTrialDoesNotInsertBookAndPreservesPictures() async throws {
        let session = Fixture.session()
        let library = LibraryStore()
        let service = try OnlineBookService(session: session)
        let pixel = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 44)).pngData { _ in }
        var count = 0
        Fixture.respond = { request in
            if request.url?.path == "/book" { return (200, Data("<a href='/wrong'>目录变动</a>".utf8), 0) }
            if request.url?.path == "/page.png" { count += 1; return (200, pixel, 0) }
            return (200, Data("<div id='body'>开篇<img data-src='/page.png'><img src='https://other.example.org/x'>结尾</div>".utf8), 0)
        }
        defer { session.invalidateAndCancel(); Fixture.respond = nil }
        let source = OnlineBookSource(id: "sample", name: "测试", baseURL: "https://example.org/",
                                      toc: .init(item: "a"), chapter: .init(content: "#body"),
                                      crawl: .init(minIntervalMillis: 0, maxIntervalMillis: 0, maxRetries: 0))
        var item = result("1")
        item.url = "https://example.org/book"
        let detail = OnlineBookDetail(result: item, source: source, title: "题", author: "作者", category: "", introduction: "",
                                      chapters: [.init(title: "章", url: "https://example.org/1")])
        let chapter = try await service.preview(detail, at: 0)
        XCTAssertEqual(count, 1)
        XCTAssertEqual(chapter.images?.first?.bytes, pixel)
        XCTAssertEqual(chapter.content, "开篇\n\n\u{fffc}\n\n结尾")
        XCTAssertTrue(library.books.isEmpty)
        let job = OnlineDownloadJob(id: UUID(), detail: detail, state: .paused, completedIndices: [0],
                                    currentChapter: "", createdAt: Date(), deliveredToLibrary: false)
        do {
            try await service.checkResumeDirectory(job)
            XCTFail("目录已改变，应当停止续传")
        } catch { XCTAssertTrue(error.localizedDescription.contains("目录")) }
    }
}

extension OnlineParityTests {
    func testSearchBatchesKeepStableOrderAndFirstSource() throws {
        let first = (1...100).map { index in
            var match = result("\(index)")
            match.author = ""
            return match
        }
        var index = OnlineBookResultGroup.Batches()
        index.append(first)
        let order = index.rows.map(\.id)
        for i in 2...32 {
            let later = (1...100).reversed().map { number in
                var match = result("\(number)")
                match.bookName = "《\(match.bookName)》"
                match.sourceID = "source\(i)"
                match.author = "作者\(i)"
                return match
            }
            index.append(later + [later[0]])
            XCTAssertEqual(index.rows.map(\.id),order)
            XCTAssertEqual(index.rows.first?.author,"作者2")
            XCTAssertEqual(index.rows.last?.results.count,i)
        }
        XCTAssertEqual(index.rows.flatMap(\.results).count,3200)
        XCTAssertEqual(index.rows.compactMap { $0.results.first },first)
    }

    @MainActor func testInterruptedSearchCannotPublishIntoNewQuery() async throws {
        let session = Fixture.session()
        defer { session.invalidateAndCancel(); Fixture.respond = nil }
        let model = OnlineSearchModel(service:try OnlineBookService(session:session))
        let store = LibraryStore(), updates = UpdateCenter()
        let issued = expectation(description:"旧查询已发出")
        Fixture.respond = { req in
            if req.url?.path == "/modules/article/waps.php" {
                issued.fulfill()
                let html = "<div id='checkform'><table><tr><td class='even'><a href='/a'>不应出现</a></td><td></td><td>旧作者</td></tr></table></div>"
                return (200,Data(html.utf8),1)
            }
            let html = "<div id='sitembox'><dl><dd><h3><a href='/b'>新查询</a></h3></dd></dl></div>"
            return (200,Data(html.utf8),0.01)
        }
        model.search(keyword:"旧查询",sourceIDs:["xbiqugu"],library:store,updates:updates)
        await fulfillment(of:[issued],timeout:6)
        model.search(keyword:"新查询",sourceIDs:["shuhaige"],library:store,updates:updates)
        for _ in 0..<100 where model.isSearching { try await Task.sleep(for:.milliseconds(100)) }
        try await Task.sleep(for:.milliseconds(1150))
        XCTAssertFalse(model.isSearching)
        XCTAssertNil(model.errorMessage)
        XCTAssertTrue(model.failedSources.isEmpty)
        XCTAssertEqual(model.groupedResults.map(\.title),["新查询"])
        XCTAssertEqual(model.lastQuery,"新查询")
        XCTAssertTrue(store.books.isEmpty)
        model.reset()
        XCTAssertTrue(model.groupedResults.isEmpty)
    }
}
