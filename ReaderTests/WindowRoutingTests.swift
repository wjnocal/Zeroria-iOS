import SwiftUI
import XCTest
@testable import NovelReader

extension WindowTests {
    func testCommandsRemainInTheirOwnWindow() {
        let window = ReaderWindowState()
        let other = ReaderWindowState(.profile)
        for area in AppleArea.allCases {
            window.open(.show(area))
            XCTAssertEqual(window.tab,area.id)
            XCTAssertNil(window.request)
            XCTAssertNil(window.panel)
        }
        for command: LibraryCommand in [.importFile,.searchShelf,.novelSearch,.mangaSearch] {
            window.open(command)
            XCTAssertEqual(window.tab,command.area?.id)
            XCTAssertEqual(window.request?.command,command)
            let initial = window.request?.id
            window.open(command)
            XCTAssertNotEqual(initial,window.request?.id)
            window.open(.show(.shelf))
            XCTAssertNil(window.request)
        }
        for command: LibraryCommand in [.cloud,.downloads,.help] {
            window.open(command)
            XCTAssertEqual(window.panel?.command,command)
            window.open(.show(.stats))
            XCTAssertEqual(window.tab,AppleArea.shelf.id)
            window.panel = nil
        }
        XCTAssertEqual(other.tab,AppleArea.profile.id)
        XCTAssertNil(other.request)
        XCTAssertNil(other.panel)
    }

    func testShelfSelectionSeedsNewWindowsOnly() throws {
        let name = "WindowTests." + UUID().uuidString
        let isolated = try XCTUnwrap(UserDefaults(suiteName:name))
        defer { isolated.removePersistentDomain(forName:name) }
        let first = ReaderWindowState(defaults:isolated)
        first.shelf.comics = true
        first.shelf.comicsFilter = "画集"
        let second = ReaderWindowState(defaults:isolated)
        XCTAssertTrue(second.shelf.comics)
        XCTAssertEqual(second.shelf.comicsFilter,"画集")
        second.shelf.reveal(.txt)
        second.shelf.novelsFilter = "在读"
        XCTAssertTrue(first.shelf.comics)
        XCTAssertEqual(first.shelf.novelsFilter,"全部")
        let next = ReaderWindowState(defaults:isolated)
        XCTAssertFalse(next.shelf.comics)
        XCTAssertEqual(next.shelf.novelsFilter,"在读")
        XCTAssertEqual(next.shelf.comicsFilter,"画集")
    }

    func testSystemFilesUseTheirOpeningWindowAndKeepTheOriginal() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at:root,withIntermediateDirectories:true)
        defer { try? fm.removeItem(at:root) }
        let library = LibraryStore(directoryOverride:root.appendingPathComponent("reader"))
        let page = ReaderWindowState(.stats), other = ReaderWindowState(.find)
        let text = Data("第一章 清晨\n细雨湿衣看不见。".utf8)
        let image = try Data(contentsOf:XCTUnwrap(Bundle.main.url(forResource:"River",withExtension:"png")))
        let comic = StoredZIP.create(entries:[("page2.png",image),("page10.png",image)])
        let textURL = root.appendingPathComponent("书一.txt")
        let comicURL = root.appendingPathComponent("画集.cbz")
        try text.write(to:textURL)
        try comic.write(to:comicURL)

        let first = await page.receive(textURL,into:library)
        XCTAssertEqual(first,.txt)
        XCTAssertEqual(page.tab,AppleArea.shelf.id)
        XCTAssertEqual(other.tab,AppleArea.find.id)
        XCTAssertEqual(library.books.first?.originalData,text)
        page.open(.show(.stats))
        let duplicate = await page.receive(textURL,into:library)
        XCTAssertNil(duplicate)
        XCTAssertEqual(page.tab,AppleArea.stats.id)
        let web = await page.receive(try XCTUnwrap(URL(string:"https://example.invalid/remote.txt")),into:library)
        XCTAssertNil(web)
        let second = await other.receive(comicURL,into:library)
        XCTAssertEqual(second,.comic)
        XCTAssertFalse(page.shelf.comics)
        XCTAssertTrue(other.shelf.comics)
        XCTAssertEqual(page.tab,AppleArea.stats.id)
        XCTAssertEqual(other.tab,AppleArea.shelf.id)
        XCTAssertEqual(library.books.count,2)
        XCTAssertFalse(library.isImporting)
        XCTAssertEqual(library.books.first?.originalData,comic)
        library.deleteBooks(Set(library.books.map(\.id)))
        try library.commit()
        XCTAssertEqual(try Data(contentsOf:comicURL),comic)
        XCTAssertEqual(try Data(contentsOf:textURL),text)
    }
}

#if targetEnvironment(macCatalyst)
extension WindowTests {
    func testPreviewMacWindowsOpenAndClose() async throws {
        try XCTSkipUnless(Bundle.main.bundleIdentifier?.hasSuffix(".appleparity") == true,
                          "仅在独立测试应用中开关窗口")
        let app = UIApplication.shared
        XCTAssertTrue(app.supportsMultipleScenes)
        guard app.supportsMultipleScenes else { return }
        let original = Set(app.openSessions.map(\.persistentIdentifier))
        let first = try XCTUnwrap(app.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        for _ in 0..<2 {
            app.activateSceneSession(for:UISceneSessionActivationRequest()) { error in
                XCTFail("打开测试窗口失败 " + error.localizedDescription)
            }
            var opened: UIWindowScene?
            for _ in 0..<70 {
                try await Task.sleep(for:.milliseconds(100))
                opened = app.connectedScenes.compactMap { $0 as? UIWindowScene }.first {
                    !original.contains($0.session.persistentIdentifier) && $0.keyWindow?.rootViewController != nil
                }
                if opened != nil { break }
            }
            let scene = try XCTUnwrap(opened)
            XCTAssertFalse(scene === first)
            XCTAssertGreaterThan(scene.keyWindow?.frame.width ?? 0,600)
            XCTAssertTrue(app.connectedScenes.contains(first))
            app.requestSceneSessionDestruction(scene.session,options:nil) { error in
                XCTFail("关闭测试窗口失败 " + error.localizedDescription)
            }
            for _ in 0..<60 {
                try await Task.sleep(for:.milliseconds(100))
                if !app.connectedScenes.contains(scene) { break }
            }
            XCTAssertFalse(app.connectedScenes.contains(scene))
            XCTAssertTrue(app.connectedScenes.contains(first))
            XCTAssertEqual(Set(app.openSessions.map(\.persistentIdentifier)),original)
        }
    }
}
#endif
