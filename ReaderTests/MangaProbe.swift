import XCTest
@testable import NovelReader

final class MangaProbe: XCTestCase {
    override func setUpWithError() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["READER_LIVE_TEST"] == "1", "只读联网测试")
    }

    func testBangumiBooks() async throws {
        var work = MangaWork(source: "mangadex", key: "fixture", title: "ONE PIECE")
        work.zhTitle = "海贼王"
        work.author = "尾田栄一郎"
        work.year = "1997"
        let value = try await MangaEnrichment(http: .live).bangumi(work)
        XCTAssertNotNil(value?.web)
    }

    func testMangaDexCatalogAndPages() async throws {
        let source = MangaDex(http: .live)
        let result = try await source.search(MangaQuery(text: "cat", language: "en"))
        XCTAssertFalse(result.works.isEmpty)
        var loaded = false
        for item in result.works.prefix(4) {
            let detail = try await source.detail(item.key, language: "en")
            guard let issue = detail.issues.first(where: { !$0.unavailable && $0.pages > 1 }) else { continue }
            let pages = try await source.pages(issue)
            XCTAssertGreaterThanOrEqual(pages.pictures.count, 2)
            for image in pages.pictures.prefix(2) {
                let url = image.url(saver: true)
                XCTAssertTrue(MangaDex.imageAllowed(url))
                let data = try await source.http.fetch(MangaTransport.request(url), ComicLimits.image)
                XCTAssertNotNil(ComicParser.thumbnail(data, pixels: 64))
            }
            loaded = true
            break
        }
        XCTAssertTrue(loaded)
    }

    func testPixivPublicBrowseSearchArtistAndPages() async throws {
        let source = Pixiv(http: .live)
        let result = try await source.search(MangaQuery(text: "猫"))
        let item = try XCTUnwrap(result.works.first(where: { $0.pageCount > 1 }))
        let detail = try await source.detail(item.key)
        let pages = try await source.pages(XCTUnwrap(detail.issues.first))
        XCTAssertEqual(pages.pictures.count, item.pageCount)
        for image in pages.pictures.prefix(2) {
            let url = image.standard
            XCTAssertTrue(Pixiv.allowed(url))
            let data = try await source.http.fetch(MangaTransport.request(url, referrer: Pixiv.root), ComicLimits.image)
            XCTAssertNotNil(ComicParser.thumbnail(data, pixels: 64))
        }
        let chart = try await source.search(MangaQuery(feed: "weekly"))
        XCTAssertFalse(chart.works.isEmpty)
        let author = try await source.artist(item.creator, page: 1)
        XCTAssertTrue(author.works.allSatisfy { $0.creator == item.creator })
        XCTAssertFalse(author.works.isEmpty)
    }
}
