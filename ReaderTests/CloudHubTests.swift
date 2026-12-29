import XCTest
import SwiftUI
@testable import NovelReader

@MainActor final class CloudHubTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private let box = CloudFixture()
    private let config = WebDAVConfiguration(serverURL:CloudFixture.base.absoluteString,username:"sample",protocolVersion:0,scopedCredential:true)
    private let id = CloudSamples.book

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at:root)
    }

    private func bootstrap() async throws -> LibraryStore {
        let library = LibraryStore(directoryOverride:root)
        library.archive.webDAV = config
        library.cloud.testRemote = box.remote
        library.cloud.testWiFi = true
        library.cloud.testComics = MangaLibrary(directory:root)
        library.resetDAVContext()
        await box.seed(try CloudSamples.base(),zip:CloudSamples.zip)
        return library
    }

    func testPreviewEmptyEnrollmentPersistedAssignments() async throws {
        let library = try await bootstrap(), hub = library.cloud
        let original = await box.files
        await hub.execute(.preview)
        let readback = await box.files
        XCTAssertEqual(original,readback)
        XCTAssertEqual(hub.ledger?.books.count,1,hub.status)
        XCTAssertEqual(library.archive.webDAV?.protocolVersion,0)
        XCTAssertTrue(library.books.isEmpty)
        await hub.execute(.enable("本机"))
        XCTAssertTrue(hub.enabled,hub.status)
        XCTAssertTrue(hub.me?.selection.isEmpty == true)
        XCTAssertTrue(library.books.isEmpty)
        XCTAssertEqual(library.archive.webDAV?.protocolVersion,2)
        await hub.enqueue([id],.download,continuous:true)
        XCTAssertEqual(library.books.first?.currentPageStartOffset,24,hub.status)
        let device = try XCTUnwrap(hub.me?.id)
        await hub.execute(.options(device,id,["progress":false]))
        XCTAssertEqual(hub.me?.overrides[id]?["progress"],false)
        await hub.execute(.assign(device,[id],false))
        XCTAssertEqual(library.books.first?.chapters[0].content,CloudSamples.body)
        try library.commit()
        let restarted = LibraryStore(directoryOverride:root)
        restarted.cloud.testRemote = box.remote
        await restarted.cloud.execute(.preview)
        XCTAssertEqual(restarted.books.count,1)
        XCTAssertEqual(restarted.cloud.me?.id,device)
        XCTAssertEqual(restarted.cloud.me?.selection,[])
        XCTAssertEqual(restarted.cloud.me?.overrides[id]?["progress"],false)
    }

    func testDelayFailsClosedAndCancellationSurvivesRestart() async throws {
        let library = try await bootstrap(), hub = library.cloud
        await hub.execute(.enable("预览"))
        await box.setDelay(60)
        let task = Task { await hub.enqueue([id],.download,continuous:false) }
        try await Task.sleep(for:.milliseconds(25))
        library.archive.userName = "本地编辑"
        await task.value
        XCTAssertEqual(library.archive.userName,"本地编辑")
        XCTAssertTrue(library.books.isEmpty)
        XCTAssertEqual(hub.status,CloudError.stale.localizedDescription)
        XCTAssertNotNil(hub.state?.jobs[id])
        let retry = Task { await hub.execute(.retry) }
        try await Task.sleep(for:.milliseconds(25))
        hub.cancel(id)
        await retry.value
        await box.setDelay(0)
        XCTAssertNil(hub.state?.jobs[id])
        try library.commit()
        let reloaded = LibraryStore(directoryOverride:root)
        reloaded.cloud.testRemote = box.remote
        reloaded.cloud.testWiFi = true
        await reloaded.sync()
        XCTAssertTrue(reloaded.books.isEmpty)
        XCTAssertTrue(reloaded.cloud.state?.excluded.contains(id) == true)
    }

    func testChangingAccountInFlightCannotPublishOldSnapshot() async throws {
        let library = try await bootstrap(), hub = library.cloud
        await hub.execute(.enable("账号 A"))
        let first = try XCTUnwrap(hub.state)
        await box.setDelay(65)
        let request = Task { await hub.enqueue([id],.download,continuous:false) }
        try await Task.sleep(for:.milliseconds(25))
        var other = config
        other.username = "second"
        library.archive.webDAV = other
        library.resetDAVContext()
        hub.testRemote = CloudFixture().remote
        await request.value
        XCTAssertNotEqual(hub.state?.account,first.account)
        XCTAssertEqual(hub.state?.account,other.accountID)
        XCTAssertTrue(library.books.isEmpty)
        XCTAssertTrue(hub.state?.jobs.isEmpty == true)
        XCTAssertNil(hub.ledger)
        XCTAssertFalse(hub.enabled)
        await hub.execute(.preview)
        XCTAssertTrue(hub.ledger?.books.isEmpty == true)
        XCTAssertNotNil(try CloudStorage(config,root:root).load().jobs[id])
    }

    func testSavedAccountKeysAndReconnectExcludeForeignBooks() async throws {
        try XCTSkipUnless(ReaderIdentity.id.hasSuffix(".appleparity"),"只在隔离预览的钥匙串运行")
        let library = LibraryStore(directoryOverride:root)
        let hub = library.cloud
        hub.testRemote = box.remote
        hub.testWiFi = true
        var one = config, other = config
        one.username = UUID().uuidString
        other.username = UUID().uuidString
        let p = UUID().uuidString, q = UUID().uuidString
        defer { WebDAVPasswordStore.save("",for:one); WebDAVPasswordStore.save("",for:other) }
        try hub.connect(one,password:p)
        XCTAssertEqual(WebDAVPasswordStore.load(for:one),p)
        await hub.execute(.enable("账号 A"))
        let device = try XCTUnwrap(hub.me)
        await hub.execute(.device(device.id,["options":.object(["newBooks":true])]))
        try hub.connect(other,password:q)
        XCTAssertTrue(WebDAVPasswordStore.load(for:one).isEmpty)
        XCTAssertEqual(WebDAVPasswordStore.load(for:other),q)
        library.archive.books = [BookRecord(title:"B 的书",author:"",fileType:.txt,chapters:[Chapter(title:"一",content:"测试")])]
        try hub.connect(one,password:p)
        XCTAssertTrue(WebDAVPasswordStore.load(for:other).isEmpty)
        await library.sync()
        XCTAssertEqual(hub.ledger?.books.count,0)
        XCTAssertEqual(hub.me?.id,device.id)
        library.disconnect()
        XCTAssertNil(library.archive.webDAV)
        XCTAssertTrue(WebDAVPasswordStore.load(for:one).isEmpty)
        XCTAssertEqual(library.books.count,1)
        XCTAssertNil(hub.state)
    }

    func testUnreadableQueueDoesNotFallBackToLegacy() async throws {
        let library = try await bootstrap(), hub = library.cloud
        await hub.execute(.enable("预览"))
        let store = CloudStorage(config,root:root)
        let url = store.root.appendingPathComponent("state.json")
        let bytes = Data("invalid".utf8)
        try bytes.write(to:url)
        library.resetDAVContext()
        let original = await box.files
        await library.sync()
        hub.useLegacy()
        XCTAssertTrue(hub.blocked)
        XCTAssertEqual(try Data(contentsOf:url),bytes)
        XCTAssertEqual(library.archive.webDAV?.protocolVersion,2)
        let after = await box.files
        XCTAssertEqual(original,after)
    }
}

extension WindowTests {
    func testCloudShelfWindow() async throws {
        let library = LibraryStore()
        library.prepareCloudPreview()
        let hub = library.cloud
        await hub.execute(.enable(ReaderIdentity.platform))
        let id = try XCTUnwrap(library.books.first?.syncID)
        await hub.enqueue([id],.upload,continuous:true)
        XCTAssertEqual(hub.me?.selection,[id],hub.status)
        try await render(NavigationStack { CloudShelfView(hub:hub) }.environmentObject(library),name:"云端书架")
        try await render(NavigationStack { CloudBookDetail(hub:hub,id:id) }.environmentObject(library),name:"云端书籍")
        let me = try XCTUnwrap(hub.me)
        try await render(NavigationStack { CloudDeviceView(hub:hub,id:me.id) },name:"云端设备")
    }
}
