import XCTest
@testable import NovelReader

final class FanqieProbe: XCTestCase {
    func testWebFontMapping() throws {
        XCTAssertEqual(try FanqieTextDecoder.decode("\u{e3e8}\u{e4a4}\u{e4a5}\u{e4a6}\u{e4a7}\u{e4a8}\u{e4f3}\u{e55b}"), "D知又内因点的任")
        XCTAssertEqual(try FanqieTextDecoder.decode("滴\u{e82f}🌱"), "滴㳠🌱")
        for value in ["\u{e3f6}", "\u{e55c}", "\u{e000}", "\u{fffd}", "\0", "&#xFFFD;"] {
            XCTAssertThrowsError(try FanqieTextDecoder.decode(value))
        }
    }

    func testPublicationMarkup() throws {
        let html = """
        <p>段&#xE4A6;&#\(0xe4f3);<b>文字</b><img src='https://a/novel-pic/aad03521991526745dcdb15505655a0c~x'>后</p>
        <script>
        隐藏文字
        </script><p>&lt;b&gt;&amp;lt;&nbsp;<IMG SRC=/novel-pic/17545bf43c11185ce69ebb516db74816?x></p>
        """
        XCTAssertEqual(try FanqieTextDecoder.decode(html), "段内的文字兜后\n\n<b>&lt; 𡤫")
        XCTAssertEqual(try FanqieTextDecoder.decode("甲<br>乙<p></p>...", words: 2), "甲\n\n乙")
    }

    func testRoutes() throws {
        var q = FanqieQuery(.male)
        XCTAssertEqual(q.url.path,"/rank/1_2_1140")
        let html = #"window.__INITIAL_STATE__={"rank":{"book_list":[{"bookId":"7077516958534470656","pos_category_id":1140,"currentPos":1,"author":"\ue123","bookName":"凡骨"}]}};</script>"#
        let book = try XCTUnwrap(FanqieCharts.parse(html,query:q,picks:false).books.first)
        XCTAssertEqual(book.author,"")
        XCTAssertEqual(book.url(.male).path,"/page/7077516958534470656")
        q = FanqieQuery(.female)
        q.fresh = true
        XCTAssertEqual(q.url.path,"/rank/0_1_749")
        XCTAssertThrowsError(try FanqieCharts.parse(html,query:q,picks:false))
    }

    @MainActor func testPublicCatalogAndFirstChapter() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["READER_LIVE_TEST"] == "1")
        try XCTSkipIf(FanqieWebSession.shared.enabled, "公开目录测试仅在未启用网页登录时运行")
        let service = try OnlineBookService()
        let results = try await service.search(keyword: "凡骨", sourceIDs: ["fanqie"]) { _ in }
        XCTAssertFalse(results.isEmpty)
        var detail = try await service.detail(forBookURL: "7077516958534470656")
        XCTAssertFalse(detail.chapters.isEmpty)
        detail.chapters = Array(detail.chapters.prefix(1))
        let preview = try await service.download(detail, progress: { _, _, _ in })
        XCTAssertEqual(preview.chapters.count, 1)
        XCTAssertGreaterThan(preview.chapters.first?.content.count ?? 0, 20)
    }

    func testPublicPages() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["READER_LIVE_TEST"] == "1")
        for channel in PlazaChannel.allCases {
            var q = FanqieQuery(channel)
            let picks = try await FanqieCharts.fetch(q,picks:true)
            XCTAssertGreaterThanOrEqual(picks.books.count,3)
            for fresh in [false,true] {
                q.fresh = fresh
                let page = try await FanqieCharts.fetch(q,picks:false)
                XCTAssertGreaterThan(page.categories.count,10)
                XCTAssertFalse(page.incomplete)
                let b = try XCTUnwrap(page.books.first)
                XCTAssertEqual(b.rank,1)
                XCTAssertFalse(b.title.isEmpty || b.author.isEmpty)
                let cover = await QidianCoverStore.shared.data(for:b.id,fanqieCover:b.fanqieCover)
                XCTAssertNotNil(cover)
            }
        }
    }
}
