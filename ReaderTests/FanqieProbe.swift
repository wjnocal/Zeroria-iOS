import XCTest
@testable import NovelReader

final class FanqieProbe: XCTestCase {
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
