import XCTest
@testable import NovelReader

final class CloudBooksTests: XCTestCase {
    private let id = CloudSamples.book
    private var root: CloudMap { get throws { try XCTUnwrap(CloudLedger(CloudSamples.base()).books[id]) } }
    private var all: Set<String> { Set(CloudOption.fields) }

    func testInstallSameZipAndAnchorRoundTrip() throws {
        let cloud = try root
        let one = try CloudBook.install(cloud,local:nil,fields:all,bytes:CloudSamples.zip)
        guard case .novel(let record) = one else { return XCTFail() }
        XCTAssertEqual(record.currentPageStartOffset,24)
        XCTAssertEqual(record.chapters[0].content,CloudSamples.body)
        let same = try one.export()
        XCTAssertNil(same.bytes)
        XCTAssertEqual(same.data.dict("content").text("contentHash"),cloud.dict("content").text("contentHash"))
        XCTAssertEqual(same.data.dict("progress").dict("textAnchor"),cloud.dict("progress").dict("textAnchor"))
        var updated = record
        updated.currentPageStartOffset = 38
        let outgoing = try CloudBook.novel(updated).export(fields:["progress"])
        XCTAssertNil(outgoing.data["content"])
        XCTAssertEqual(outgoing.data.dict("progress").num("currentPageStartOffset"),43)
    }

    func testDamageAndContentConflicts() throws {
        for path in ["../payload/unsafe", "payload/../escape","payload//unsafe","payload/a"] {
            var cloud = try root
            var content = cloud.dict("content")
            content["totalChapters"] = 2
            let rows: [CloudMap] = [0,1].map { ["index":.int($0),"path":.string(path),"title":"同名"] }
            let metadata = try CloudValue.bytes(["format":1,"chapters":.records(rows)])
            let bytes = StoredZIP.create(entries:[("book.json",metadata),(path,Data("x".utf8))])
            content["contentHash"] = .string(CloudValue.hash(bytes))
            cloud["content"] = .object(content)
            XCTAssertThrowsError(try CloudBook.install(cloud,local:nil,fields:all,bytes:bytes))
        }
        var cloud = try root
        let item = try CloudBook.install(cloud,local:nil,fields:all,bytes:CloudSamples.zip)
        XCTAssertThrowsError(try CloudBook.install(cloud,local:item,fields:all,bytes:Data([1])))
        var p = cloud.dict("progress")
        p["chapterTitle"] = "未知章节"
        cloud["progress"] = .object(p)
        XCTAssertThrowsError(try CloudBook.install(cloud,local:item,fields:["progress"]))
        let local = BookRecord(wireID:id,title:"内容冲突",author:"甲",fileType:.txt,chapters:[Chapter(title:"第一章",content:"另一版")])
        let merge = try CloudMerge(local:CloudBook.novel(local).export().data,remote:cloud,base:CloudBaseline(),fields:all)
        XCTAssertTrue(merge.blocked.contains("content"))
        XCTAssertTrue(merge.patch.isEmpty)
        XCTAssertTrue(merge.pull.isEmpty)
    }
    func testNotesBookmarkAndReplyIdentity() throws {
        var sample = BookRecord(title:"江畔",author:"作者",fileType:.txt,chapters:[Chapter(title:"题",content:"一🌟二")])
        let top = ReadingNote(wireID:"author-a",chapterIndex:0,pageStartOffset:1,chapterTitle:"题",selectedText:"🌟",text:"原笔记")
        let child = ReadingNote(chapterIndex:0,pageStartOffset:1,chapterTitle:"题",selectedText:"🌟",text:"补充",androidColor:0,parentID:top.id)
        sample.notes = [top,child]
        let item = try CloudBook.novel(sample).export()
        let returned = try CloudBook.install(item.data,local:nil,fields:all,bytes:item.bytes)
        guard case .novel(let other) = returned else { return XCTFail() }
        XCTAssertEqual(other.notes.first { $0.isComment }?.parentID,other.notes.first { !$0.isComment }?.id)
        XCTAssertTrue(other.notes.allSatisfy { $0.pageStartOffset == 1 })
        var base = CloudBaseline()
        base.remember(item.data,item.data,fields:all)
        var left = item.data, right = item.data
        var local = try XCTUnwrap(item.data.records("notes").first(where: { $0.text("syncId") == "author-a" }))
        var remote = local
        local["noteText"] = "左"
        remote["noteText"] = "右"
        left["notes"] = .records([local])
        right["notes"] = .records([remote])
        let merge = CloudMerge(local:left,remote:right,base:base,fields:all)
        XCTAssertTrue(merge.pull.contains("notes"))
        XCTAssertEqual(merge.patch.records("notes").first?.text("syncId"),"note-copy-"+local.digest)
        left["notes"] = .records([])
        let del = CloudMerge(local:left,remote:right,base:base,fields:all,removed:["note:author-a"])
        XCTAssertTrue(del.pull.contains("notes"))
        XCTAssertTrue(del.patch.ids("deletedNotes").isEmpty)
        let explicit = CloudMerge(local:left,remote:item.data,base:base,fields:all,removed:["note:author-a"])
        XCTAssertEqual(explicit.patch.ids("deletedNotes"),["author-a"])
    }

    func testArchiveAndPublicComicBoundaries() throws {
        let picture = try Data(contentsOf:XCTUnwrap(Bundle.main.url(forResource:"River",withExtension:"png")))
        let input = StoredZIP.create(entries:[("1.png",picture),("2.png",picture)])
        var book = try ComicParser.parse(data:input,fallbackTitle:"图集")
        book.currentChapterIndex = 1
        let packed = try CloudBook.novel(book).export()
        XCTAssertEqual(packed.data.dict("content").num("archivePages"),2)
        XCTAssertEqual(packed.data.dict("progress").num("currentPageIndex"),1)
        let pages = try ZIPArchive(data:XCTUnwrap(packed.bytes))
        XCTAssertEqual(Set(pages.paths()),["p0","p1"])
        let restored = try CloudBook.install(packed.data,local:nil,fields:all,bytes:packed.bytes)
        guard case .novel(let copy) = restored else { return XCTFail() }
        XCTAssertEqual(copy.currentChapterIndex,1)
        let source = UUID().uuidString.lowercased(), first = UUID().uuidString.lowercased(), next = UUID().uuidString.lowercased()
        let work = MangaWork(source:"mangadex",key:source,title:"画集",web:URL(string:"https://example.invalid/private"))
        var m = MangaFavorite(work:work,issues:[MangaIssue(id:first,title:"一",pages:5),MangaIssue(id:next,title:"二",pages:3)])
        m.read(m.issues[1],page:1,count:3)
        let pub = try CloudBook.online(m).export()
        XCTAssertNil(pub.bytes)
        XCTAssertFalse(String(decoding:try CloudValue.bytes(pub.data),as:UTF8.self).contains("example.invalid"))
        var remote = pub.data, p = remote.dict("progress")
        p["currentChapterIndex"] = 0
        p["currentPageIndex"] = 77
        remote["progress"] = .object(p)
        guard case .online(let after) = try CloudBook.install(remote,local:nil,fields:all) else { return XCTFail() }
        XCTAssertEqual(after.current,next)
        XCTAssertEqual(after.page,2)
        p["remoteChapterId"] = "missing"
        remote["progress"] = .object(p)
        XCTAssertThrowsError(try CloudBook.install(remote,local:nil,fields:all))
        for source in ["komga-local","kavita-local","catalog-example","custom-source"] {
            m.work = MangaWork(source:source,key:"local",title:"private")
            XCTAssertThrowsError(try CloudBook.online(m).export())
        }
    }
}
