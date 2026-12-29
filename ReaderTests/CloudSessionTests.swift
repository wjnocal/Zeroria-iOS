import XCTest
@testable import NovelReader

private final class CloudPeer {
    let journal: CloudJournal
    var state: CloudState
    var replica = CloudReplica(archive:LibraryArchive())
    var ledger: CloudLedger?
    var legacy: [String:CloudMap]?
    var wifi = true
    init(_ box: CloudFixture, _ root: URL, _ id:String, registered:Bool = true) {
        state = CloudState(account:"demo",device:id,enabled:registered)
        journal = CloudJournal(box.remote,directory:root.appendingPathComponent(id))
    }
    func run(_ action:CloudAction = .sync) async throws {
        let session = try CloudSession(journal:journal,state:state,replica:replica,wifi:wifi)
        let out = try await session.run(action)
        state = out.state
        replica = out.replica
        ledger = out.ledger
        legacy = out.legacy
    }
    func book(_ id:String = CloudSamples.book) throws -> BookRecord {
        try XCTUnwrap(replica.archive.books.first(where: { $0.syncID == id }))
    }
    func edit(_ id:String = CloudSamples.book, _ change:(inout BookRecord)->Void) throws {
        let index = try XCTUnwrap(replica.archive.books.firstIndex(where: { $0.syncID == id }))
        change(&replica.archive.books[index])
        replica.archive.books[index].updatedAt = .now
    }
    func choose(_ id:String, _ on:Bool = true) async throws {
        try await run(.assign(state.device,[id],on))
    }
    func enqueue(_ id:String, upload:Bool = false, continuous:Bool = false) {
        state.jobs[id] = CloudJob(id:id,direction:upload ? .upload : .download,continuous:continuous)
    }
}

final class CloudSessionTests: XCTestCase {
    private var root:URL!
    private let id = CloudSamples.book
    override func setUp() { root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString) }
    override func tearDown() { try? FileManager.default.removeItem(at:root) }

    func testHundredBooksFourDevicesAndReverse() async throws {
        let box = CloudFixture()
        let source = try CloudSamples.full()
        await box.seed(source,zip:CloudSamples.zip)
        let oldPaths = ["manifest.json","comics.json","history/previous-manifest.json"].map { CloudDAV.root + $0 }
        for path in oldPaths { await box.file(path,Data("untouched".utf8)) }
        let before = await box.files
        let android = CloudPeer(box,root,CloudSamples.android)
        let phone = CloudPeer(box,root,CloudSamples.phone)
        let pad = CloudPeer(box,root,CloudSamples.pad,registered:false)
        let mac = CloudPeer(box,root,CloudSamples.mac,registered:false)
        try await pad.run(.preview)
        XCTAssertEqual(pad.ledger?.books.count,100)
        XCTAssertFalse(pad.state.enabled)
        let first = await box.files
        XCTAssertEqual(first,before)
        try await pad.run(.enable("iPad"))
        try await mac.run(.enable("Mac"))
        XCTAssertTrue(pad.replica.archive.books.isEmpty)
        XCTAssertEqual(mac.ledger?.devices[mac.state.device]?.selection,[])
        try await android.choose(id)
        try await android.run()
        try await phone.run()
        XCTAssertEqual(Set(phone.replica.archive.books.map(\.syncID)),[id,"book-2","book-3"])
        let skipped = source.filter { $0.kind == "book" && ![id,"book-2","book-3"].contains($0.target) }
        XCTAssertEqual(skipped.count,97)
        try await pad.run(.options(pad.state.device,id,["content":true,"progress":true,"category":false,"notes":false]))
        try await pad.choose(id)
        try await pad.run()
        mac.enqueue(id)
        try await mac.run(.retry)
        for peer in [android,phone,pad,mac] {
            XCTAssertTrue(peer.state.notifications.isEmpty, "\(peer.state.notifications)")
            XCTAssertEqual(try peer.book().currentPageStartOffset,24)
        }
        XCTAssertEqual(mac.ledger?.devices[mac.state.device]?.selection,[])
        try phone.edit { $0.currentPageStartOffset = 33; $0.category = "旅程" }
        try await phone.run()
        try await android.run()
        try await pad.run()
        try await mac.run()
        XCTAssertEqual(try android.book().currentPageStartOffset,33)
        XCTAssertEqual(try pad.book().currentPageStartOffset,33)
        XCTAssertEqual(try android.book().category,"旅程")
        XCTAssertEqual(try pad.book().category,"未分类")
        XCTAssertEqual(try mac.book().currentPageStartOffset,24)
        try await mac.choose(id)
        try await mac.run()
        XCTAssertEqual(try mac.book().currentPageStartOffset,33)
        try mac.edit { $0.currentPageStartOffset = 38 }
        try await mac.run()
        try await android.run()
        try await phone.run()
        XCTAssertEqual(try android.book().currentPageStartOffset,38)
        XCTAssertEqual(try phone.book().currentPageStartOffset,38)
        try await mac.choose(id,false)
        XCTAssertEqual(mac.replica.archive.books.count,1)
        let final = await box.files
        for (path,data) in before { XCTAssertEqual(final[path],data) }
        let reads = await box.requestCount("GET",CloudDAV.root+"objects/")
        XCTAssertEqual(reads,4, "每个设备只需验证一次共用对象，其余书不取正文")
        let writes = await box.requestCount("PUT",CloudDAV.root+"objects/")
        XCTAssertEqual(writes,0)
        let ledger = try XCTUnwrap(mac.ledger)
        XCTAssertEqual(ledger.books.count,100)
        XCTAssertEqual(ledger.books[id]?.dict("progress").num("currentPageStartOffset"),43)
        XCTAssertTrue(ledger.history.filter { skipped.map(\.target).contains($0.target) }.count == 97)
        let raw = "[" + ledger.history.map { String(decoding:$0.raw,as:UTF8.self) }.joined(separator:",") + "]"
        let exported = XCTAttachment(data:Data(raw.utf8),uniformTypeIdentifier:"public.json")
        exported.lifetime = .keepAlways
        exported.name = "Cloud-Apple-to-Android"
        add(exported)
    }

    func testOfflineDifferentFieldsConflictingPositionsAndNotes() async throws {
        let box = CloudFixture()
        await box.seed(try CloudSamples.base(),zip:CloudSamples.zip)
        let a = CloudPeer(box,root,CloudSamples.android)
        let b = CloudPeer(box,root,CloudSamples.phone,registered:false)
        try await a.choose(id)
        try await a.run()
        try a.edit { $0.notes = [ReadingNote(wireID:"note",chapterIndex:0,chapterTitle:"第一章",selectedText:"x",text:"草稿")] }
        try await a.run()
        try await b.run(.enable("phone"))
        try await b.choose(id)
        try await b.run()
        try a.edit { $0.category = "纪实" }
        try b.edit { $0.currentPageStartOffset = 11 }
        try await a.run()
        try await b.run()
        try await a.run()
        XCTAssertEqual(try a.book().currentPageStartOffset,11)
        XCTAssertEqual(try b.book().category,"纪实")
        XCTAssertTrue(b.state.conflicts.isEmpty)
        try a.edit { book in
            book.currentPageStartOffset = 21
            guard !book.notes.isEmpty else { return }
            book.notes[0].text = "A"
        }
        try b.edit { book in
            book.currentPageStartOffset = 31
            guard !book.notes.isEmpty else { return }
            book.notes[0].text = "B"
        }
        try await a.run()
        try await b.run()
        XCTAssertEqual(b.state.conflicts[id]?.fields,["progress"])
        XCTAssertEqual(try b.book().currentPageStartOffset,31)
        XCTAssertEqual(Set(try b.book().notes.map(\.text)),["A","B"])
        try await b.run(.resolve(id,.local))
        try await a.run()
        XCTAssertEqual(try a.book().currentPageStartOffset,31)
        XCTAssertEqual(Set(try a.book().notes.map(\.text)),["A","B"])
        XCTAssertTrue(b.state.conflicts.isEmpty)
        let count = await box.requestCount("PUT",CloudDAV.events)
        try await a.run()
        try await b.run()
        let next = await box.requestCount("PUT",CloudDAV.events)
        XCTAssertEqual(count,next)
    }
}

extension CloudSessionTests {
    func testQueueScopePauseAndAutomaticNewBooks() async throws {
        let box = CloudFixture()
        let phone = CloudPeer(box,root,CloudSamples.phone,registered:false)
        func text(_ title:String) -> BookRecord {
            BookRecord(title:title,author:"测试",fileType:.txt,chapters:[Chapter(title:"第一章",content:"仅测试")])
        }
        let old = text("启用之前")
        phone.replica.archive.books = [old]
        try await phone.run(.enable("phone"))
        try await phone.run(.device(phone.state.device,["options":.object(["newBooks":true])]))
        let fresh = text("启用之后")
        phone.replica.archive.books.append(fresh)
        try await phone.run()
        XCTAssertNil(phone.ledger?.books[old.syncID])
        XCTAssertNotNil(phone.ledger?.books[fresh.syncID])
        XCTAssertEqual(phone.ledger?.devices[phone.state.device]?.selection,[fresh.syncID])
        phone.enqueue(old.syncID,upload:true)
        phone.wifi = false
        try await phone.run(.retry)
        XCTAssertFalse(phone.state.jobs.isEmpty)
        let left = WebDAVConfiguration(serverURL:"https://NOT-REAL.invalid:443/dav", username:"a")
        let same = WebDAVConfiguration(serverURL:"https://not-real.invalid/dav/",username:"a")
        let right = WebDAVConfiguration(serverURL:same.serverURL,username:"b")
        XCTAssertEqual(left.accountID,same.accountID)
        XCTAssertNotEqual(left.accountID,right.accountID)
        let disk = CloudStorage(left,root:root)
        phone.state.account = left.accountID
        try disk.save(phone.state)
        XCTAssertTrue(try CloudStorage(right,root:root).load().jobs.isEmpty)
        XCTAssertEqual(try CloudStorage(same,root:root).load().jobs.count,1)
        phone.state.jobs = [:]
        try disk.save(phone.state)
        phone.wifi = true
        try await phone.run(.device(phone.state.device,["paused":true]))
        do { try await phone.run(); XCTFail("暂停期间不可传输") } catch CloudError.paused {}
        try await phone.run(.device(phone.state.device,["paused":false]))
        try await phone.run()
        XCTAssertNil(phone.ledger?.books[old.syncID])
        phone.enqueue(fresh.syncID,upload:true,continuous:false)
        try await phone.run(.retry)
        XCTAssertEqual(phone.ledger?.devices[phone.state.device]?.selection,[])
        XCTAssertEqual(phone.replica.archive.books.count,2)
    }

    func testRestoreTrashReassignAndUnsentProtection() async throws {
        let box = CloudFixture()
        await box.seed(try CloudSamples.base(),zip:CloudSamples.zip)
        let a = CloudPeer(box,root,CloudSamples.android)
        let b = CloudPeer(box,root,CloudSamples.phone,registered:false)
        try await b.run(.enable("phone"))
        for p in [a,b] { try await p.choose(id); try await p.run() }
        var prior = try XCTUnwrap(a.ledger?.books[id])
        try await a.run(.trash(id,false,prior.digest))
        let first = try XCTUnwrap(a.ledger?.trash[id])
        try await b.run()
        XCTAssertEqual(b.replica.archive.books.count,1)
        XCTAssertEqual(b.ledger?.devices[b.state.device]?.selection,[])
        try await a.run(.restore(id,first.id))
        XCTAssertEqual(a.ledger?.devices[a.state.device]?.selection,[])
        for p in [a,b] { try await p.choose(id); try await p.run() }
        try b.edit { $0.currentPageStartOffset = 42 }
        prior = try XCTUnwrap(a.ledger?.books[id])
        try await a.run(.trash(id,true,prior.digest))
        XCTAssertTrue(a.replica.archive.books.isEmpty)
        try await b.run()
        XCTAssertEqual(try b.book().currentPageStartOffset,42)
        XCTAssertNotNil(b.state.notifications[id])
        do { try await a.run(.restore(id,first.id)); XCTFail() } catch CloudError.expired {}
        let second = try XCTUnwrap(a.ledger?.trash[id])
        try await a.run(.restore(id,second.id))
        try await a.choose(id)
        try await a.run()
        XCTAssertEqual(try a.book().currentPageStartOffset,24)
    }

    func testV1SelectiveMigrationAndRollback() async throws {
        let box = CloudFixture()
        let raw = try XCTUnwrap(CloudLedger(CloudSamples.base()).books[id])
        var first = raw.dict("content")
        first["pinnedAt"] = 900
        first["updatedAt"] = 500
        first["currentPageStartOffset"] = 12
        var removed = first
        removed["syncId"] = "gone"
        var changed = first
        changed["title"] = "后读版本"
        let v1 = try CloudValue.bytes(["schema":1,"books":.records([first,removed]),"profile":.object(["name":"不迁移"])])
        let v1c = try CloudValue.bytes(["schema":1,"books":.records([changed]),"tombstones":.records([
            ["type":"book","syncId":"gone","deletedAt":500],["type":"note","syncId":"n","deletedAt":400]]),
            "notes":.records([["syncId":"n","bookSyncId":.string(id),"updatedAt":400]])])
        await box.file(CloudDAV.root+"manifest.json",v1)
        await box.file(CloudDAV.root+"comics.json",v1c)
        await box.seed([],zip:CloudSamples.zip)
        let phone = CloudPeer(box,root,CloudSamples.phone,registered:false)
        try await phone.run(.migration)
        let selected = try XCTUnwrap(phone.legacy)
        XCTAssertEqual(selected.count,1)
        XCTAssertEqual(selected[id]?.text("title"),"后读版本")
        XCTAssertEqual(selected[id]?.records("notes"),[])
        try await phone.run(.enable("phone"))
        try await phone.run(.migrate(selected.mapValues(\.digest)))
        XCTAssertTrue(phone.replica.archive.books.isEmpty)
        XCTAssertTrue(phone.ledger?.groups.isEmpty == true)
        let migrated = try XCTUnwrap(phone.ledger?.history.last)
        XCTAssertEqual(migrated.kind,"import")
        try await phone.choose(id)
        try await phone.run()
        XCTAssertEqual(try phone.book().currentPageStartOffset,7)
        try phone.edit { $0.currentPageStartOffset = 39 }
        try await phone.run()
        let edited = try XCTUnwrap(phone.ledger?.history.last)
        let before = try XCTUnwrap(phone.ledger?.books[id])
        try await phone.run(.revert(id,migrated.id,before.digest))
        try await phone.run()
        XCTAssertEqual(try phone.book().currentPageStartOffset,7)
        let after = try XCTUnwrap(phone.ledger?.books[id])
        try await phone.run(.revert(id,edited.id,after.digest))
        try await phone.run()
        XCTAssertEqual(try phone.book().currentPageStartOffset,39)
        let files = await box.files
        XCTAssertEqual(files[CloudDAV.root+"manifest.json"],v1)
        XCTAssertEqual(files[CloudDAV.root+"comics.json"],v1c)
    }

    func testSettingsUnknownFieldsAvatarAndStatisticsAreIsolated() async throws {
        let box = CloudFixture()
        let a = CloudPeer(box,root,CloudSamples.android,registered:false)
        try await a.run(.enable("android"))
        let flags:CloudMap = ["font":true,"layout":true,"theme":true,"statistics":true,"profile":true]
        try await a.run(.device(a.state.device,["options":.object(flags)]))
        let unknown = try XCTUnwrap(a.ledger).event(device:"other",kind:"settings",target:"other",data:[
            "font":.object(["fontMode":77,"textSizeSp":25,"future":42]),
            "theme":.object(["themeMode":2,"followSystemTheme":true])])
        await box.seed([unknown])
        let picture = try Data(contentsOf:XCTUnwrap(Bundle.main.url(forResource:"River",withExtension:"png")))
        a.replica.archive.avatar = picture
        let excluded = ReadingEvent(bookID:nil,startedAt:.now,duration:10,syncID:"different",cloudAccount:"another-account")
        a.replica.archive.readingEvents = [excluded] + (0...500).map { i in
            ReadingEvent(bookID:nil,startedAt:.now,duration:3,syncID:"session-\(i)")
        }
        try await a.run()
        XCTAssertEqual(a.replica.archive.preferences.font,.serif)
        XCTAssertEqual(a.replica.archive.preferences.textSize,25)
        XCTAssertEqual(a.replica.archive.preferences.theme,.eyeCare)
        XCTAssertEqual(a.ledger?.stats.count,501)
        XCTAssertEqual(a.ledger?.history.filter { $0.kind == "statistics" }.count,2)
        XCTAssertNil(a.ledger?.stats["different"])
        a.replica.archive.preferences.textSize = 29
        try await a.run()
        XCTAssertEqual(a.ledger?.groups.dict("font").num("fontMode"),77)
        XCTAssertEqual(a.ledger?.groups.dict("font").num("textSizeSp"),29)
        XCTAssertEqual(a.ledger?.groups.dict("font").num("future"),42)
        let b = CloudPeer(box,root,CloudSamples.phone,registered:false)
        try await b.run(.enable("phone"))
        try await b.run()
        XCTAssertNil(b.replica.archive.avatar)
        XCTAssertTrue(b.replica.archive.readingEvents.isEmpty)
        try await b.run(.device(b.state.device,["options":.object(flags)]))
        try await b.run()
        XCTAssertEqual(b.replica.archive.avatar,picture)
        XCTAssertEqual(b.replica.archive.readingEvents.count,501)
        try await b.run()
        XCTAssertEqual(b.replica.archive.readingEvents.count,501)
        let hash = CloudValue.hash(picture)
        await box.file(CloudDAV.root+"avatars/\(hash).png",Data([1]))
        b.replica.archive.avatar = nil
        b.state.extras = [:]
        do { try await b.run(); XCTFail("损坏头像") } catch CloudError.corrupt {}
        XCTAssertNil(b.replica.archive.avatar)
    }
}

extension CloudSessionTests {
    func testConcurrentEditionsSeparatedAndNoAutomaticUploadOfCopy() async throws {
        let box = CloudFixture()
        await box.seed(try CloudSamples.base(),zip:CloudSamples.zip)
        let a = CloudPeer(box,root,CloudSamples.android)
        let b = CloudPeer(box,root,CloudSamples.phone,registered:false)
        try await a.choose(id)
        try await a.run()
        try await b.run(.enable("phone"))
        try await b.choose(id)
        try await b.run(.device(b.state.device,["options":.object(["newBooks":true])]))
        try await b.run()
        let original = try b.book().id
        try a.edit {
            $0.syncContentHash = nil
            $0.chapters[0].content += "新版本 A"
        }
        try b.edit {
            $0.syncContentHash = nil
            $0.chapters[0].content += "本地修改 B"
            $0.notes = [ReadingNote(chapterIndex:0,chapterTitle:"第一章",selectedText:"修改",text:"保留")]
        }
        try await a.run()
        try await b.run()
        XCTAssertTrue(b.state.conflicts[id]?.fields.contains("content") == true)
        try await b.run(.keepBoth(id))
        XCTAssertEqual(b.replica.archive.books.count,2)
        let retained = try XCTUnwrap(b.replica.archive.books.first { $0.id == original })
        XCTAssertTrue(retained.chapters[0].content.hasSuffix("本地修改 B"))
        XCTAssertEqual(retained.notes.first?.text,"保留")
        XCTAssertNotEqual(retained.syncID,id)
        XCTAssertTrue(try b.book().chapters[0].content.hasSuffix("新版本 A"))
        try await b.run()
        XCTAssertNil(b.ledger?.books[retained.syncID])
        XCTAssertEqual(b.ledger?.books.count,1)
    }
}
