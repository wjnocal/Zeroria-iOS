import XCTest
import CryptoKit
@testable import NovelReader

/// The same test file also builds against both 3.406 trees. Pass PREVIOUS_RELEASE
/// only to those copies. Fixtures stay in the isolated app, never the user's library.
@MainActor final class UpgradeTests: XCTestCase {
    private let sample = "春江🌿潮水连海平，海上明月共潮生。"
    private let shelf = "Library.json"
    private let proof = "upgrade-proof.json"

    private struct Receipt: Codable {
        var id: UUID
        var bookmark: UUID
        var note: UUID
        var original: String
        var cover: String
        var files: [String:String]
        var edition: Int
    }

    private var location: URL {
        #if targetEnvironment(macCatalyst)
        let fixture = "3.406-Mac"
        #else
        let fixture = "3.406"
        #endif
        return FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0]
            .appendingPathComponent("SyntheticUpgradeTests", isDirectory:true)
            .appendingPathComponent(fixture,isDirectory:true)
    }

    private func sha(_ data: Data) -> String { Data(SHA256.hash(data:data)).base64EncodedString() }

    private func snapshot(_ root:URL) throws -> [String:String] {
        var result: [String:String] = [:]
        for name in try FileManager.default.subpathsOfDirectory(atPath:root.path) where name != proof {
            let url = root.appendingPathComponent(name)
            if try url.resourceValues(forKeys:[.isRegularFileKey]).isRegularFile == true {
                result[name] = try sha(Data(contentsOf:url))
            }
        }
        return result
    }

    private func seed(_ root:URL) throws {
        let files = FileManager.default
        guard !files.fileExists(atPath:root.appendingPathComponent(shelf).path) else {
            XCTFail("An existing fixture must not be overwritten")
            return
        }
        try files.createDirectory(at:root,withIntermediateDirectories:true)
        var book = BookRecord(title:"春江",author:"试读",fileType:.txt,
                              chapters:[Chapter(title:"序",content:sample),Chapter(title:"尾章",content:"江畔")])
        let original = Data(sample.utf8)
        let cover = try Data(contentsOf:XCTUnwrap(Bundle.main.url(forResource:"River",withExtension:"png")))
        book.originalData = original
        book.coverData = cover
        book.category = "诗集"
        book.currentPageStartOffset = 4
        let mark = Bookmark(chapterIndex:0,pageStartOffset:4,chapterTitle:"序",summary:"潮水")
        let note = ReadingNote(chapterIndex:0,pageStartOffset:4,chapterTitle:"序",selectedText:"潮水",text:"试读笔记")
        book.bookmarks = [mark]
        book.notes = [note]
        try LibraryDisk(directory:root).save(LibraryArchive(books:[book]))
        let source = try XCTUnwrap(try OnlineBookService().sources.first { $0.id != "fanqie" })
        let result = OnlineBookResult(sourceID:source.id,sourceName:source.name,bookName:"远山",author:"示例",
                                      category:"试读",latestChapter:"",lastUpdateTime:"",status:"",url:"https://example.invalid")
        let references = ["上","下"].enumerated().map {
            OnlineChapterReference(title:$0.element,url:"https://example.invalid/\($0.offset)")
        }
        let detail = OnlineBookDetail(result:result,source:source,title:"远山",author:"示例",
                                      category:"",introduction:"",chapters:references)
        let job = OnlineDownloadJob(id:UUID(),detail:detail,state:.paused,completedIndices:[0],currentChapter:"上",
                                    createdAt:Date(),deliveredToLibrary:false,format:.txt)
        let folder = root.appendingPathComponent("queue/\(job.id.uuidString)")
        try files.createDirectory(at:folder.appendingPathComponent("chapters"),withIntermediateDirectories:true)
        try original.write(to:folder.appendingPathComponent("chapters/0.txt"),options:.atomic)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(job).write(to:folder.appendingPathComponent("job.json"),options:.atomic)
        let receipt = Receipt(id:book.id,bookmark:mark.id,note:note.id,original:sha(original),cover:sha(cover),
                              files:try snapshot(root),edition:0)
        XCTAssertTrue(receipt.files.keys.contains { $0.hasSuffix(".body") })
        try encoder.encode(receipt).write(to:root.appendingPathComponent(proof),options:.atomic)
        print("PARITY_UPGRADE seed",receipt.files.count)
    }

    #if PREVIOUS_RELEASE
    func testWriteOldFormat() throws {
        try XCTSkipUnless(Bundle.main.bundleIdentifier?.hasSuffix(".appleparity") == true)
        try seed(location)
    }
    #else
    func testUpgradeAndReopen() throws {
        let prepared = Bundle.main.bundleIdentifier?.hasSuffix(".appleparity") == true &&
            FileManager.default.fileExists(atPath:location.appendingPathComponent(proof).path)
        let root = prepared ? location : FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { if !prepared { try? FileManager.default.removeItem(at:root) } }
        if !prepared { try seed(root) }
        let url = root.appendingPathComponent(proof)
        var receipt = try JSONDecoder().decode(Receipt.self,from:Data(contentsOf:url))
        let stored = try snapshot(root)
        guard receipt.files == stored else {
            let changes = Set(receipt.files.keys).union(stored.keys).filter { receipt.files[$0] != stored[$0] }
            let kinds = changes.map { $0 == shelf ? "Library.json" : $0.hasPrefix("queue/") ? "queue" : "body" }.sorted()
            XCTFail("Fixture changed before opening: " + kinds.joined(separator: ", "))
            return
        }
        let old = LibraryStore(directoryOverride:root)
        XCTAssertNil(old.errorMessage)
        XCTAssertTrue(old.existingInstallation)
        let first = try XCTUnwrap(old.book(id:receipt.id))
        XCTAssertEqual(first.currentPageStartOffset,receipt.edition == 0 ? 4 : 8)
        XCTAssertEqual(first.chapters.first?.content,sample)
        // Reopening a migrated fixture must be read-only. Even setting the
        // same offset again advances lastReadAt and changes Library.json.
        if receipt.edition == 0 {
            old.updateProgress(bookID:receipt.id,chapterIndex:0,offset:8)
            try old.commit()
        }
        let reopened = LibraryStore(directoryOverride:root)
        XCTAssertNil(reopened.errorMessage)
        let book = try XCTUnwrap(reopened.book(id:receipt.id))
        XCTAssertEqual(book.currentPageStartOffset,8)
        XCTAssertEqual(book.category,"诗集")
        XCTAssertEqual(book.chapters.map(\.content),[sample,"江畔"])
        XCTAssertEqual(book.bookmarks.map(\.id),[receipt.bookmark])
        XCTAssertEqual(book.notes.map(\.id),[receipt.note])
        XCTAssertEqual(book.notes.first?.selectedText,"潮水")
        XCTAssertEqual(book.notes.first?.pageStartOffset,4)
        XCTAssertEqual(sha(try XCTUnwrap(book.originalData)),receipt.original)
        XCTAssertEqual(sha(try XCTUnwrap(book.coverData)),receipt.cover)
        let manager = OnlineDownloadManager(directory:root.appendingPathComponent("queue"))
        let job = try XCTUnwrap(manager.jobs.first)
        XCTAssertEqual(manager.jobs.count,1)
        XCTAssertEqual(job.state,.paused)
        XCTAssertEqual(job.completedIndices,[0])
        let after = try snapshot(root)
        for (file,digest) in stored where file.hasPrefix("queue/") { XCTAssertEqual(after[file],digest) }
        if receipt.edition != 0 { XCTAssertEqual(after,stored) }
        print("PARITY_UPGRADE",prepared ? "reinstalled" : "fresh",receipt.edition,stored.count,after.count)
        if receipt.edition == 0, testRun?.failureCount == 0 {
            receipt.files = after
            receipt.edition = 1
            try JSONEncoder().encode(receipt).write(to:url,options:.atomic)
        }
    }
    #endif
}
