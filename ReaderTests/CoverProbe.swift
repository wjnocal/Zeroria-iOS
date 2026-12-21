import XCTest
@testable import NovelReader

final class CoverProbe: XCTestCase {
    @MainActor func testNoAmbiguousCovers() async {
        let lookup = QidianCoverLookup()
        XCTAssertNil(QidianCoverLookup.key("同名", "未知作者"))
        XCTAssertNotEqual(QidianCoverLookup.key("同名", "甲"), QidianCoverLookup.key("同名", "乙"))
        lookup.remember(["101","102"].map {
            PlazaBook(id:$0,rank:1,title:"同名",author:"甲",category:"",words:"",intro:"",votes:"")
        })
        let result = await lookup.cover(title:"《同名》",author:"甲")
        XCTAssertNil(result)
    }

    @MainActor func testLookup() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["READER_LIVE_TEST"] == "1", "起点封面联网验证")
        let lookup = QidianCoverLookup()
        for (title, author) in [("异度旅社","远瞳"), ("玄鉴仙族","季越人")] {
            let bytes = await lookup.cover(title:title,author:author)
            XCTAssertTrue(QidianCoverStore.validImage(try XCTUnwrap(bytes)),title)
        }
        let chart = try await QidianCharts().fetch(.monthly,channel:.male)
        XCTAssertGreaterThanOrEqual(chart.count,15)
        await withTaskGroup(of: Bool.self) { group in
            for row in chart.prefix(20) {
                group.addTask {
                    guard let bytes = await QidianCoverStore.shared.data(for: row.id) else { return false }
                    return QidianCoverStore.validImage(bytes)
                }
            }
            var count = 0
            for await result in group where result { count += 1 }
            XCTAssertEqual(count,min(20,chart.count))
        }
    }
}
