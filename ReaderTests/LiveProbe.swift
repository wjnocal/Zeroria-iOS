import XCTest
@testable import NovelReader

final class LiveProbe: XCTestCase {
    @MainActor func testPublicDomainSource() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["READER_LIVE_TEST"] == "1", "可选联网测试，设置 READER_LIVE_TEST=1 启用")
        let service = try OnlineBookService()
        let rows = try await service.search(keyword:"三国演义",sourceIDs:["xbiqugeinfo"]) { _ in }
        let row = try XCTUnwrap(rows.first { $0.author == "罗贯中" && $0.bookName == "三国演义" })
        var book = try await service.detail(for:row)
        XCTAssertGreaterThanOrEqual(book.chapters.count, 100)
        book.chapters = Array(book.chapters.prefix(1))
        let sample = try await service.download(book,progress:{ _,_,_ in })
        let text = try XCTUnwrap(sample.chapters.first?.content)
        XCTAssertTrue(text.contains("天下大势") || text.contains("桃园") || text.contains("刘备"))
        XCTAssertGreaterThan(text.count, 1000)
    }
}
