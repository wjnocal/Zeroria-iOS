import XCTest
@testable import NovelReader

extension RuleTests {
    @MainActor func testLiveNovelsAreProbedWithoutChangingChoices() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["READER_LIVE_TEST"] == "1")
        let model = SourceAvailability()
        let source = try OnlineBookService()
        let selected = UserDefaults.standard.string(forKey: "online.selectedSources")
        let list = source.sources
        XCTAssertEqual(list.count, 32)
        await model.checkAll(list)
        XCTAssertFalse(model.checking)
        XCTAssertTrue(model.probing.isEmpty)
        XCTAssertEqual(selected, UserDefaults.standard.string(forKey: "online.selectedSources"))
        XCTAssertEqual(Set(model.records.keys), Set(list.map(\.id)))
        for item in list {
            let status = try XCTUnwrap(model.records[item.id])
            XCTAssertLessThanOrEqual(status.count, 1)
            print("PARITY_HEALTH", item.id, status.last?.rawValue ?? "未检测")
        }
    }
}
