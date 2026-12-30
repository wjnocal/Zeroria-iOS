import XCTest
import SwiftUI
@testable import NovelReader

final class GuideTests: XCTestCase {
    func testNewAndReturningCursorsAreIndependent() {
        var value = GuideProgress()
        value.start(existing:false,hasManga:false,hasCloud:false,hasSources:false,wide:true,openedNovel:false,openedComic:false)
        XCTAssertEqual(value.track.count,31)
        XCTAssertEqual(Set(value.track).count,31)
        XCTAssertEqual(value.track.prefix(6).map(\.id),GuideStep.basics.map(\.id))
        value.cursor = 16
        value.start(existing:true,hasManga:true,hasCloud:true,hasSources:false,wide:true,openedNovel:false,openedComic:true)
        XCTAssertEqual(value.cursor,16)
        XCTAssertEqual(value.track[value.cursor],.comicAdd)
        value.finish(skipping:false)
        XCTAssertEqual(value.reader,0)
        XCTAssertEqual(value.comic,0)
        value.start(existing:true,hasManga:false,hasCloud:false,hasSources:false,wide:true,openedNovel:false,openedComic:false)
        XCTAssertTrue(value.track.isEmpty)
        var previous = GuideProgress()
        previous.start(existing:true,hasManga:true,hasCloud:false,hasSources:true,wide:false,openedNovel:true,openedComic:true)
        XCTAssertEqual(previous.track,[.update,.more,.cloud])
        previous.finish(skipping:true)
        XCTAssertNil(previous.reader)
        XCTAssertNil(previous.comic)
        var known = GuideProgress()
        known.start(existing:true,hasManga:true,hasCloud:true,hasSources:true,wide:false,openedNovel:true,openedComic:true)
        XCTAssertTrue(known.track.isEmpty)
    }

    @MainActor func testFirstReadDefersUntilOpenedAndReplayDoesNotConsumeSteps() throws {
        let name = "reader-synthetic-" + UUID().uuidString
        let preferences = try XCTUnwrap(UserDefaults(suiteName:name))
        defer { preferences.removePersistentDomain(forName:name) }
        let initial = ReadingGuide(defaults:preferences)
        var value = GuideProgress()
        value.start(existing:false,hasManga:false,hasCloud:false,hasSources:false,wide:false,openedNovel:false,openedComic:false)
        initial.progress = value
        let before = ReadingGuide(defaults:preferences)
        before.openReader(comic:false)
        XCTAssertNil(before.current)
        initial.finish(skipping:false)
        let first = ReadingGuide(defaults:preferences)
        first.openReader(comic:false)
        XCTAssertEqual(first.current,.menu)
        first.next()
        let demo = ReadingGuide(defaults:preferences)
        let saved = demo.progress
        demo.replay()
        for _ in GuideStep.full { demo.next() }
        XCTAssertEqual(demo.current,.menu)
        demo.finish(skipping:true)
        XCTAssertEqual(demo.progress,saved)
        let after = ReadingGuide(defaults:preferences)
        after.openReader(comic:false)
        XCTAssertEqual(after.current,.chapters)
        after.back()
        XCTAssertEqual(after.current,.menu)
        after.finish(skipping:true)
        XCTAssertNil(after.progress.reader)
        XCTAssertEqual(after.progress.comic,0)
        let again = ReadingGuide(defaults:preferences)
        again.openReader(comic:true)
        XCTAssertEqual(again.current,.artwork)
        again.next(); again.next(); again.next()
        XCTAssertNil(again.progress.comic)
        XCTAssertNil(again.current)
    }

    func testPlacementAndClippingAcrossWindowSizes() {
        for (w,h) in [(320,568),(390,844),(844,390),(475,600),(635,800),(683,1032),(660,510),(1180,780),(1366,1024)] {
            let bounds = CGRect(x:0,y:0,width:w,height:h)
            for y in stride(from:-45,through:h,by:27) {
                let target = CGRect(x:18,y:y,width:w-36,height:44)
                let place = GuidePosition(bounds:bounds,frame:target)
                XCTAssertTrue(bounds.contains(place.card))
                if let hit = place.highlight {
                    XCTAssertTrue(bounds.contains(hit))
                    XCTAssertFalse(place.card.intersects(hit))
                    XCTAssertTrue(hit.intersects(target))
                }
            }
        }
    }

    func testSplitPreservesPreferredColumnCount() {
        let preference = 4
        XCTAssertLessThan(ReaderWidth.columns(width:310,preferred:preference),4)
        XCTAssertEqual(ReaderWidth.columns(width:1024,preferred:preference),4)
        XCTAssertEqual(ReaderWidth.columns(width:1024,preferred:preference,largeText:true),1)
        XCTAssertEqual(ReaderWidth.columns(width:375),3)
        XCTAssertEqual(ReaderWidth.columns(width:600),4)
        XCTAssertEqual(ReaderWidth.columns(width:820),5)
        XCTAssertEqual(ReaderWidth.columns(width:1032),6)
        XCTAssertEqual(ReaderWidth.columns(width:1200),7)
        XCTAssertEqual(ReaderWidth.gridLimit(columns:1,preferred:4),ReaderWidth.list)
        XCTAssertEqual(ReaderWidth.gridLimit(columns:2,preferred:2),360)
        XCTAssertEqual(ReaderWidth.gridLimit(columns:3,preferred:4),540)
        XCTAssertEqual(ReaderWidth.gridLimit(columns:4,preferred:4),720)
        XCTAssertEqual(ReaderWidth.gridLimit(columns:6,preferred:0),ReaderWidth.shelf)
        XCTAssertLessThanOrEqual(ReaderWidth.columns(width:1900),8)
        XCTAssertEqual(AppleArea.allCases.map(\.title),["书架","发现","广场","足迹","我的"])
        XCTAssertEqual(LibraryCommand.searchShelf.area,.shelf)
        XCTAssertEqual(LibraryCommand.mangaSearch.area,.find)
        XCTAssertNil(LibraryCommand.cloud.area)
    }
}

extension GuideTests {
    @MainActor func testRepeatedCommentActionsAndStaleEditing() throws {
        let store = LibraryStore()
        let quote = String(repeating:"原文🌤",count:128)
        let book = BookRecord(title:"示例",author:"",fileType:.txt,chapters:[Chapter(title:"一",content:quote)])
        store.archive.books = [book]
        for i in 1...5 {
            let input = ReaderSelection(offset:0,text:quote,comment:true)
            try store.submitNote(input,bookID:book.id,chapter:0,page:0,color:.yellow,text:"\(i)")
            try store.submitNote(input,bookID:book.id,chapter:0,page:0,color:.yellow,text:"\(i)")
            XCTAssertEqual(store.books[0].notes.count,i)
            XCTAssertEqual(store.books[0].notes.last?.selectedText,quote)
        }
        let first = store.books[0].notes[0]
        let edit = ReaderSelection(offset:0,text:quote,comment:true,editing:first)
        store.deleteNote(bookID:book.id,noteID:first.id)
        XCTAssertThrowsError(try store.submitNote(edit,bookID:book.id,chapter:0,page:0,color:.yellow,text:"changed"))
        XCTAssertEqual(store.books[0].notes.count,4)
    }
}

extension WindowTests {
    func testNativeAreas() async throws {
        let store = LibraryStore()
        for area in AppleArea.allCases {
            try await render(ReadingWorkspace(previewArea:area).environmentObject(store)
                .environmentObject(OnlineDownloadManager.shared).environmentObject(UpdateCenter()).tint(Color.pine),
                name:"主栏目-" + area.title,settle:0.57)
        }
    }

    func testNativeTourAndResizing() async throws {
        let store = LibraryStore()
        let guide = ReadingGuide()
        for (i,step) in [GuideStep.navigation,.comics,.sources,.cloud,.install,.account,.menu,.typography,.thumbnails].enumerated() {
            guide.replay([step])
            let sample = ReadingWorkspace(previewArea:.shelf,previewGuide:guide)
                .environmentObject(store).environmentObject(OnlineDownloadManager.shared).environmentObject(UpdateCenter()).tint(Color.pine)
            try await render(sample.preferredColorScheme(i % 2 == 1 ? .dark : .light),name:"教程-" + step.id,settle:0.58)
        }
        XCTAssertTrue(store.books.isEmpty)
        XCTAssertTrue(store.archive.readingEvents.isEmpty)
    }
}
