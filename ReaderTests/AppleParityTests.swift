import XCTest
@testable import NovelReader

final class AppleParityTests: XCTestCase {
    private var sandbox: URL!
    override func setUpWithError() throws {
        sandbox = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: sandbox, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws {
        if let sandbox { try FileManager.default.removeItem(at: sandbox) }
    }

    func testUnreadableStoreNeverReplacedByEmptyArchive() throws {
        let disk = LibraryDisk(directory: sandbox)
        let chapter = Chapter(title: "春", content: "听雨🌿")
        let book = BookRecord(title: "旧书", author: "读者", fileType: .txt, chapters: [chapter])
        try disk.save(LibraryArchive(books: [book]))
        let url = sandbox.appendingPathComponent("Library.json")
        let previous = try Data(contentsOf: url)
        let other = LibraryDisk(directory: sandbox)
        let body = try XCTUnwrap(FileManager.default.contentsOfDirectory(
            at: sandbox.appendingPathComponent("BookBodies"), includingPropertiesForKeys: nil).first)
        try FileManager.default.removeItem(at: body)
        XCTAssertThrowsError(try other.load())
        XCTAssertThrowsError(try other.save(LibraryArchive()))
        XCTAssertEqual(try Data(contentsOf: url), previous)
        XCTAssertThrowsError(try other.save(.init(books: [book, book]), restoring: true))
        XCTAssertEqual(try Data(contentsOf: url), previous)
        try other.save(.init(books: [book]), restoring: true)
        XCTAssertEqual(try other.load().books.first?.chapters, [chapter])
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: sandbox.path)
            .contains(where: { $0.hasPrefix("Unreadable-") }))
    }

    @MainActor func testLegacyPhoneAndDesktopLibraryUpgrade() throws {
        for legacy in [true, false] {
            let location = sandbox.appendingPathComponent(legacy ? "phone" : "desktop")
            try FileManager.default.createDirectory(at: location, withIntermediateDirectories: true)
            var book = BookRecord(title: "春", author: "试读", fileType: .txt,
                                  chapters: [Chapter(title: "一", content: "江水🌿初平")])
            book.coverData = Data([1,2,3])
            book.originalData = Data("江水🌿初平".utf8)
            book.currentPageStartOffset = 4
            book.bookmarks = [Bookmark(chapterIndex: 0, chapterTitle: "一", summary: "江水")]
            book.notes = [ReadingNote(chapterIndex: 0, chapterTitle: "一", selectedText: "初平", text: "注")]
            let original = LibraryArchive(books: [book])
            if legacy {
                let encoder = JSONEncoder()
                encoder.dateEncodingStrategy = .iso8601
                try encoder.encode(original).write(to: location.appendingPathComponent("Library.json"))
            } else {
                try LibraryDisk(directory: location).save(original)
            }
            let store = LibraryStore(directoryOverride: location)
            XCTAssertNil(store.errorMessage)
            try store.commit()
            XCTAssertThrowsError(try store.restore(from: Data([0])))
            let reopened = try XCTUnwrap(try LibraryDisk(directory: location).load().books.first)
            XCTAssertEqual(book.id, reopened.id)
            XCTAssertEqual(book.originalData, reopened.originalData)
            XCTAssertEqual(book.coverData, reopened.coverData)
            XCTAssertEqual(reopened.notes.first?.selectedText, "初平")
            XCTAssertEqual(reopened.bookmarks.first?.id, book.bookmarks.first?.id)
            XCTAssertEqual(reopened.currentPageStartOffset, 4)
        }
    }

    func testBackgroundIdentifiersMatchTheInstalledApp() throws {
        let ids = try XCTUnwrap(Bundle.main.object(forInfoDictionaryKey: "BGTaskSchedulerPermittedIdentifiers") as? [String])
        XCTAssertTrue(ids.contains(ReaderIdentity.id + ".online-download"))
        XCTAssertTrue(ids.contains(ReaderIdentity.id + ".download.*"))
        if ReaderIdentity.id.hasSuffix(".appleparity") {
            XCTAssertNotEqual(ReaderIdentity.keychainNamespace, "com.wjnocal.novelreader")
        }
    }
}
