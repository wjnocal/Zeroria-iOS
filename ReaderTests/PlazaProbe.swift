import XCTest
import WebKit
@testable import NovelReader

final class PlazaProbe: XCTestCase {
    @MainActor func testChartIntegrity() throws {
        func book(_ rank: Int, _ id: String) -> PlazaBook {
            PlazaBook(id:id,rank:rank,title:"测试",author:"作者",category:"",words:"",intro:"",votes:"50月票")
        }
        XCTAssertEqual(QidianCharts.contiguous([book(1,"123"),book(2,"124"),book(3,"124")]).count,2)
        XCTAssertEqual(QidianCharts.contiguous([book(1,"123"),book(3,"125")]).count,1)
        XCTAssertTrue(QidianCharts.contiguous([book(1,"bad-id")]).isEmpty)
        let stamp = try XCTUnwrap(ISO8601DateFormatter().date(from:"2026-12-31T16:00:00Z"))
        XCTAssertEqual(PlazaList.month(stamp.addingTimeInterval(-1)),"202612")
        XCTAssertEqual(PlazaList.month(stamp),"202701")
    }

    @MainActor func testBoardCatalog() throws {
        for channel in PlazaChannel.allCases {
            let boards = PublicBoard.available(channel)
            XCTAssertEqual(boards.count,14)
            XCTAssertEqual(Set(boards.map(\.slug)).count,boards.count)
            let monthly = try XCTUnwrap(boards.first(where: { $0.slug == "yuepiao" }))
            var q = BoardQuery(board:monthly,channel:channel)
            q.category = "21"
            q.period = "202611"
            let path = channel == .male ? "/rank/yuepiao/chn21/" : "/rank/yuepiao/chanId21/"
            XCTAssertEqual(q.path,path+"year2026-month11/")
            XCTAssertNotNil(q.next(path+"year2026-month11-page2/",count:20))
            XCTAssertNil(q.next("/rank/recom/page2/",count:20))
            XCTAssertNil(q.next(path+"year2026-month10-page2/",count:20))
            XCTAssertNil(q.next("https://example.org/rank/yuepiao/page2/",count:20))
        }
        XCTAssertNotNil(Bundle.main.url(forResource:"QidianBoardScript",withExtension:"txt"))
    }

    @MainActor func testBoardParser() async throws {
        let file = try XCTUnwrap(Bundle.main.url(forResource:"QidianBoardScript",withExtension:"txt"))
        let script = try String(contentsOf:file,encoding:.utf8)
        let fixture = """
        <meta charset="utf-8">
        <a data-filter-key="chanId" data-filter-value="86">古代言情</a>
        <ul><li data-rid="1"><span class="rank-tag">21</span>
        <div class="book-mid-info"><h2><a data-bid="123">测试作品</a></h2>
        <p class="author"><a class="name">甲</a><a>古代言情</a></p></div></li></ul>
        <a class="lbf-pagination-next" href="/rank/recom/chanId86/page3/">下一页</a>
        """
        let web = WKWebView()
        web.loadHTMLString(fixture,baseURL:URL(string:"https://www.qdmm.com/rank/recom/chanId86/page2/"))
        for _ in 0..<50 {
            try await Task.sleep(for:.milliseconds(100))
            if let value = try? await web.evaluateJavaScript(script) as? String, !value.isEmpty {
                let result = try JSONDecoder().decode(BoardPage.self,from:Data(value.utf8))
                XCTAssertEqual(result.books.first?.rank,21)
                XCTAssertEqual(result.books.first?.title,"测试作品")
                XCTAssertEqual(result.categories.first?.value,"86")
                XCTAssertEqual(result.periods.count,3)
                XCTAssertEqual(result.nextPath,"/rank/recom/chanId86/page3/")
                return
            }
        }
        XCTFail("未读取到本地测试榜单")
    }

    @MainActor func testBoardPages() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["READER_LIVE_TEST"] == "1","公开排行榜联网验证")
        for channel in PlazaChannel.allCases {
            let model = BoardStore()
            let board = try XCTUnwrap(PublicBoard.available(channel).first { $0.slug == "recom" })
            let query = BoardQuery(board:board,channel:channel)
            await model.load(query,refresh:true)
            let page = try XCTUnwrap(model.page,model.message ?? channel.rawValue)
            XCTAssertEqual(page.books.count,20)
            XCTAssertEqual(page.periods.count,3)
            XCTAssertFalse(page.categories.isEmpty)
            await model.load(query,more:true)
            XCTAssertEqual(model.page?.books.last?.rank,40,model.message ?? query.url.absoluteString)
        }
    }

    @MainActor func testOfficialCharts() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["READER_LIVE_TEST"] == "1", "起点公开榜单联网验证")
        let charts = QidianCharts()
        for channel in PlazaChannel.allCases {
            for kind in PlazaList.allCases {
                let rows = try await charts.fetch(kind,channel:channel)
                XCTAssertGreaterThanOrEqual(rows.count,10)
                XCTAssertEqual(rows.first?.rank,1)
                XCTAssertFalse(try XCTUnwrap(rows.first).author.isEmpty)
                if kind == .monthly {
                    XCTAssertTrue(rows.allSatisfy { $0.votes.contains("月票") })
                    let more = try await charts.fetch(kind,channel:channel,after:rows)
                    XCTAssertGreaterThan(more.count,rows.count)
                }
            }
        }
    }
}
