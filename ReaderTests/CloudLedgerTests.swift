import XCTest
@testable import NovelReader

enum CloudSamples {
    static let book = "22222222-2222-4222-8222-222222222222"
    static let android = "11111111-1111-4111-8111-111111111111"
    static let phone = "33333333-3333-4333-8333-333333333333"
    static let pad = "44444444-4444-4444-8444-444444444444"
    static let mac = "55555555-5555-4555-8555-555555555555"
    static let body = "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz"
    // Synthetic, reproducible 448-byte ZIP and three v2 events from docs/webdav-v2.md.
    static let zip = Data(base64Encoded: "UEsDBBQAAAAAAAAAIQDcOiHWPgAAAD4AAAAiAAAAcGF5bG9hZC9jaGFwdGVycy8wMDAwMC9jaGFwdGVyLnR4dDAxMjM0NTY3ODlBQkNERUZHSElKS0xNTk9QUVJTVFVWV1hZWmFiY2RlZmdoaWprbG1ub3BxcnN0dXZ3eHl6UEsDBBQAAAAAAAAAIQD3zLGmfgAAAH4AAAAJAAAAYm9vay5qc29ueyJmb3JtYXQiOjEsIm9yaWdpbmFsIjoiIiwiY292ZXIiOiIiLCJjaGFwdGVycyI6W3siaW5kZXgiOjAsInRpdGxlIjoi56ys5LiA56ugIiwicGF0aCI6InBheWxvYWQvY2hhcHRlcnMvMDAwMDAvY2hhcHRlci50eHQifV19UEsBAhQDFAAAAAAAAAAhANw6IdY+AAAAPgAAACIAAAAAAAAAAAAAAIABAAAAAHBheWxvYWQvY2hhcHRlcnMvMDAwMDAvY2hhcHRlci50eHRQSwECFAMUAAAAAAAAACEA98yxpn4AAAB+AAAACQAAAAAAAAAAAAAAgAF+AAAAYm9vay5qc29uUEsFBgAAAAACAAIAhwAAACMBAAAAAA==")!
    static let source = [
        #"{"schema":2,"id":"aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa","device":"11111111-1111-4111-8111-111111111111","seq":1,"time":1700000000000,"kind":"device","target":"11111111-1111-4111-8111-111111111111","data":{"name":"测试设备 A","options":{"progress":true}}}"#,
        #"{"schema":2,"id":"bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb","device":"11111111-1111-4111-8111-111111111111","seq":2,"time":1700000001000,"kind":"book","target":"22222222-2222-4222-8222-222222222222","data":{"id":"22222222-2222-4222-8222-222222222222","title":"测试书","author":"示例作者","fileType":"txt","comic":false,"archive":false,"size":448,"content":{"syncId":"22222222-2222-4222-8222-222222222222","title":"测试书","author":"示例作者","description":"","fileType":"txt","totalChapters":1,"chapterSplitMode":0,"createdAt":1700000000000,"contentHash":"c07d7cb15edad8732d0b0dc855105b148d58ea645b6742c2247864e145b53264"},"category":"未分类","finished":0,"progress":{"currentChapterIndex":0,"currentPageIndex":0,"currentPageStartOffset":0,"scrollY":0,"chapterTitle":"第一章"},"bookmarks":[],"notes":[]}}"#,
        #"{"schema":2,"id":"dddddddd-dddd-4ddd-8ddd-dddddddddddd","device":"11111111-1111-4111-8111-111111111111","seq":3,"time":1700000002000,"kind":"book","target":"22222222-2222-4222-8222-222222222222","parents":["bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb"],"data":{"progress":{"currentChapterIndex":0,"chapterTitle":"第一章","currentPageIndex":0,"currentPageStartOffset":29,"scrollY":0,"textAnchor":{"v":1,"unit":"utf16","offset":24,"length":62,"bodyHash":"d2c7887f76f1a6d0736a067d29ab730548f9d5c7663d3232b22c5a339468a064","before":24,"width":48,"contextHash":"25a8ba015c12dbb921f1e48a9175ee586d4d44bc1d0a40d03c4edce11d742aee"}}}}"#
    ]
    static func base() throws -> [CloudEvent] { try source.map { try CloudEvent(Data($0.utf8)) } }
    static func full() throws -> [CloudEvent] {
        if let data = ProcessInfo.processInfo.environment["CLOUD_REFERENCE"].flatMap({ Data(base64Encoded: $0) }) {
            let archive = try ZIPArchive(data: data)
            let payload = try XCTUnwrap(archive.data(for:"vector.json"))
            var count = 0
            let map = try CloudValue.parse(payload, limit: 256 * 1024, count: &count)
            XCTAssertEqual(map.text("zip"), zip.base64EncodedString())
            XCTAssertEqual(map.text("digest"), CloudValue.object(["noteText":"段/落\n😀","color":-3]).digest)
            return try map.records("events").map { try CloudEvent(CloudValue.bytes($0)) }
        }
        var log = try CloudLedger(base())
        try log.apply(log.event(device: phone, kind: "device", target: phone, data: ["name":"phone"]))
        let sample = try XCTUnwrap(log.books[book])
        for number in 2...100 {
            let name = "book-\(number)"
            var data = sample, content = sample.dict("content")
            content["syncId"] = .string(name)
            content["title"] = .string("Sample \(number)")
            data["content"] = .object(content)
            data["id"] = .string(name)
            data["title"] = content["title"]
            data["modified"] = nil
            var progress = sample.dict("progress")
            progress["textAnchor"] = nil
            data["progress"] = .object(progress)
            try log.apply(log.event(device: android, kind: "book", target: name, data: data))
        }
        try log.apply(log.event(device: android, kind: "select", target: phone, data: ["ids":.strings([book,"book-2","book-3"]), "on":true]))
        return log.history
    }
}

final class CloudLedgerTests: XCTestCase {
    private let id = CloudSamples.book
    private let a = CloudSamples.android
    private let b = CloudSamples.phone

    func testProtocolVectorAndLateEvents() throws {
        let events = try CloudSamples.base()
        var ledger = try CloudLedger([events[2], events[1], events[2]])
        try ledger.apply(events[0])
        XCTAssertEqual(ledger.history.count, 3)
        XCTAssertEqual(ledger.devices[a]?.name, "测试设备 A")
        XCTAssertEqual(ledger.heads[id]?.count, 1)
        let book = try XCTUnwrap(ledger.books[id])
        XCTAssertEqual(CloudSamples.zip.count, 448)
        XCTAssertEqual(CloudValue.hash(CloudSamples.zip), book.dict("content").text("contentHash"))
        let progress = book.dict("progress")
        let location = CloudAnchor(id: id, index: 0, chapter: Chapter(title: "第一章", content: CloudSamples.body))
        XCTAssertEqual(progress.num("currentPageStartOffset"), 29)
        XCTAssertEqual(location.resolve(progress).local, 24)
        XCTAssertEqual(location.create(display: 29), progress.dict("textAnchor"))
        XCTAssertEqual(CloudValue.object(["noteText":"试读","syncId":"note-1","updatedAt":42]).digest,
                       "51c86b170539bbb993ccd8f2473dce4a166e25af690e047b4464d859e298e455")
        XCTAssertEqual(CloudValue.object(["noteText":"段/落\n😀","color":-3]).digest,
                       "5909564d8790a2d004a9a5dbcf72ce8d26442c5b7acfe9b0a847fadee8c34cc8")
    }
    func testOneHundredAndPerDevicePrivacy() throws {
        var ledger = try CloudLedger(CloudSamples.full().reversed())
        XCTAssertEqual(ledger.books.count,100)
        XCTAssertEqual(ledger.devices[b]?.selection, [id, "book-2", "book-3"])
        let flags: CloudMap = ["statistics":true, "profile":true, "newBooks":true,"layout":true]
        try ledger.apply(ledger.event(device:a,kind:"device",target:b,data:["options":.object(flags)]))
        let device = try XCTUnwrap(ledger.devices[b])
        for option in CloudOption.personal { XCTAssertFalse(device.on(option)) }
        XCTAssertTrue(device.on("layout"))
        XCTAssertFalse(device.on("archives"))
        XCTAssertTrue(device.on("progress"))
        XCTAssertFalse(device.fields(["id":"x","comic":true,"archive":true]).contains("content"))
        try ledger.apply(ledger.event(device:b, kind:"options", target:b, data:["id":"x", "options":.object(["progress":false, "profile":true])]))
        XCTAssertEqual(ledger.devices[b]?.overrides["x"], ["progress":false])
        try ledger.apply(ledger.event(device:b, kind:"options", target:b, data:["id":"x", "options":.object([:])]))
        XCTAssertNil(ledger.devices[b]?.overrides["x"])
    }
    func testInvalidEventsAndSpoofedOwners() throws {
        let original = CloudSamples.source[0]
        for invalid in [original + "null", original.replacingOccurrences(of: #""seq":1"#, with: #""seq":1,"seq":2"#),
                        original.replacingOccurrences(of: #""seq":1"#, with: #""seq":1.0"#),
                        original.replacingOccurrences(of: #""seq":1"#, with: #""seq":true"#),
                        original.replacingOccurrences(of: #""seq":1"#, with: #""seq":9007199254740991"#),
                        original.replacingOccurrences(of: #""kind":"device""#,with: #""kind":"future""#)] {
            XCTAssertThrowsError(try CloudEvent(Data(invalid.utf8)))
        }
        XCTAssertThrowsError(try CloudEvent(Data(original.utf8),filename:"different.json"))
        var ledger = try CloudLedger(CloudSamples.base())
        let bad = try ledger.event(device:a,kind:"book",target:id,data:["notes":.records([["syncId":"n","bookSyncId":"another"]])])
        XCTAssertThrowsError(try ledger.apply(bad))
    }
    func testBranchMergeAnnotationCopiesAndTrashOrder() throws {
        var ledger = try CloudLedger(CloudSamples.base())
        var note: CloudMap = ["syncId":"n","bookSyncId":.string(id),"noteText":"base","selectedText":"x"]
        try ledger.apply(ledger.event(device:a,kind:"book",target:id,data:["notes":.records([note])]))
        note["noteText"] = "来自手机"
        let x = try ledger.event(device:a,kind:"book",target:id,data:["notes":.records([note]), "progress":.object(["currentPageStartOffset":14])])
        note["noteText"] = "来自电脑"
        let y = try ledger.event(device:b,kind:"book",target:id,data:["notes":.records([note]), "progress":.object(["currentPageStartOffset":40])])
        let deletion = try ledger.event(device:a,kind:"book",target:id,data:["deletedNotes":.strings(["n"])])
        try ledger.apply(x)
        try ledger.apply(y)
        XCTAssertEqual(ledger.books[id]?.records("notes").count, 2)
        XCTAssertTrue(ledger.conflict(id))
        try ledger.apply(ledger.event(device:b, kind:"book", target:id, data:["category":"旅行"]))
        XCTAssertTrue(ledger.conflict(id))
        let solved = try ledger.event(device:a, kind:"book",target:id,data:["progress":x.payload["progress"]!])
        XCTAssertEqual(Set(solved.parents), [x.id,y.id])
        try ledger.apply(solved)
        XCTAssertFalse(ledger.conflict(id))
        let later = try CloudEvent(Data(String(decoding: deletion.raw,as: UTF8.self)
            .replacingOccurrences(of: #""seq":5"#, with: #""seq":8"#).utf8))
        try ledger.apply(later)
        XCTAssertEqual(ledger.books[id]?.records("notes").count, 2)
        let trash = try ledger.event(device:a,kind:"trash",target:id,data:["all":true])
        try ledger.apply(trash)
        try ledger.apply(ledger.event(device:b,kind:"book",target:id,data:["category":"取消"]))
        try ledger.apply(ledger.event(device:b,kind:"restore",target:id,data:["trashId":.string(x.id)]))
        XCTAssertFalse(ledger.trash.isEmpty)
        XCTAssertEqual(ledger.books[id]?.text("category"),"旅行")
        XCTAssertFalse(trash.canRestore(trash.date.addingTimeInterval(30 * 86400)))
        try ledger.apply(ledger.event(device:b,kind:"restore",target:id,data:["trashId":.string(trash.id)]))
        XCTAssertTrue(ledger.trash.isEmpty)
    }
    func testUTF16EmojiRelocationAndAmbiguity() throws {
        let raw = "   标题🍃\n\n" + CloudSamples.body + "😀" + String(CloudSamples.body.reversed())
        let item = CloudAnchor(id:id, index:0, chapter:Chapter(title:"标题🍃", content:raw))
        let display = 45
        let anchor = try XCTUnwrap(item.create(display:display))
        let p: CloudMap = ["textAnchor":.object(anchor),"currentPageStartOffset":.int(display),"scrollY":50]
        XCTAssertEqual(item.displayed(item.resolve(p).local), display)
        let moved = CloudAnchor(id:id, index:0, chapter:Chapter(title:"标题🍃", content:raw.replacingOccurrences(of:"012",with:"🌟012")))
        XCTAssertEqual(moved.resolve(p).local, item.resolve(p).local + 2)
        XCTAssertEqual(moved.resolve(p).scroll,0)
        let repeated = CloudAnchor(id:id, index:0, chapter:Chapter(title:"重复", content:String(repeating:"风",count:70)))
        XCTAssertNil(repeated.create(display:34)?["contextHash"])
        XCTAssertThrowsError(try CloudAnchor.locate(index:2,title:"同名",in:[Chapter(title:"同名",content:"a"),Chapter(title:"同名",content:"b")]))
        let split = CloudAnchor(id:id,index:0,chapter:Chapter(title:"",content:String(repeating:"a",count:11)+"😀"+CloudSamples.body))
        XCTAssertEqual(split.create(display:36)?.num("width"),49)
        XCTAssertNil(split.create(display:12))
    }
}
