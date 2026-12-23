// xcode: set sdk=iOS

import XCTest
import UIKit
import CoreFoundation
@testable import NovelReader

final class ReaderTests: XCTestCase {
    let book = BookRecord(title: "山 & 海", author: "张<三>", fileType: .epub, chapters: [
        Chapter(title: "第一章 初见", content: "明月几时有？\n\n把酒问青天。"),
        Chapter(title: "第二章 重逢", content: "长相思，在长安。")
    ])

    func testExportAndSyncRoundTrip() throws {
        let epub = BookExport.data(book, format: .epub)
        let restored = try EPUBParser.parse(data: epub, fallbackTitle: "无名")
        XCTAssertEqual(restored.title, book.title)
        XCTAssertEqual(restored.author, book.author)
        XCTAssertEqual(restored.chapters.map(\.content), book.chapters.map(\.content))
        let payload = try AndroidBookArchive.restore(from: AndroidBookArchive.create(book: book))
        XCTAssertEqual(payload.original, epub)
        XCTAssertEqual(payload.chapters.map(\.content), book.chapters.map(\.content))
        let txt = try TXTParser.parse(data: BookExport.data(book, format: .txt), fallbackTitle: book.title)
        XCTAssertEqual(txt.chapters.last?.content, book.chapters.last?.content)
    }

    @MainActor func testComicArchiveImportAndSyncRoundTrip() throws {
        let pixel = UIGraphicsImageRenderer(size: CGSize(width: 12, height: 18)).pngData { ctx in
            ctx.fill(CGRect(x: 0, y: 0, width: 12, height: 18))
        }
        let archive = StoredZIP.create(entries: [
            ("pages/10.png", pixel), ("pages/2.png", pixel), ("__MACOSX/._01.png", pixel),
            ("pages/corrupt.png", Data("bad data".utf8))
        ])
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".cbz")
        try archive.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let comic = try BookImporter.importBook(from: url)
        XCTAssertEqual(comic.fileType, .comic)
        XCTAssertEqual(comic.chapters.map(\.title), ["第 1 页", "第 2 页"])
        XCTAssertEqual(comic.chapters.map(\.content), ["image:pages/2.png", "image:pages/10.png"])
        XCTAssertEqual(comic.comicExtension, "cbz")
        XCTAssertEqual(BookExport.data(comic, format: .comic), archive)
        XCTAssertThrowsError(try ComicParser.parse(data: StoredZIP.create(entries: []), fallbackTitle: "空"))
        let library = LibraryStore()
        library.archive.books = [comic]
        library.updateProgress(bookID: comic.id, chapterIndex: 1)
        let backup = try library.backupData()
        library.archive.books = []
        try library.restore(from: backup)
        XCTAssertEqual(library.books.first?.currentChapterIndex, 1)
        XCTAssertEqual(library.books.first?.originalData, archive)
    }

    @MainActor func testComicEPUBSpineAndMixedPages() throws {
        let png = UIGraphicsImageRenderer(size: CGSize(width: 30, height: 50)).pngData { _ in }
        let opf = """
        <package><manifest>
        <item id="a" href="pg/p.xhtml" media-type="application/xhtml+xml"/>
        <item id="b" href="other.png" media-type="image/png"/>
        </manifest><spine><itemref idref="a"/><itemref idref="b"/></spine></package>
        """
        let page = #"<p>前言</p><svg><image xlink:href="../images/a%20b.png#anchor"/></svg>"#
        let archive = StoredZIP.create(entries: [
            ("META-INF/container.xml", Data(#"<rootfile full-path="OPS/book.opf"/>"#.utf8)),
            ("OPS/book.opf", Data(opf.utf8)), ("OPS/other.png", png),
            ("OPS/images/a b.png", png), ("OPS/pg/p.xhtml", Data(page.utf8))
        ])
        let comic = try EPUBParser.parse(data: archive, fallbackTitle: "测试漫画")
        XCTAssertEqual(comic.syncFileType, "epub-comic")
        XCTAssertEqual(comic.comicExtension, "epub")
        XCTAssertEqual(comic.coverData, png)
        let restored = try AndroidBookArchive.restore(from: AndroidBookArchive.create(book: comic))
        XCTAssertEqual(restored.original, archive)
        XCTAssertEqual(restored.chapters.map(\.content), ["text:前言", "image:OPS/images/a b.png", "image:OPS/other.png"])
        for chapter in restored.chapters.dropFirst() {
            XCTAssertNotNil(ComicParser.pageImage(from: archive, reference: chapter.content))
        }
        let prose = page.replacingOccurrences(of: "前言", with: String(repeating: "正文", count: 150))
        let novel = StoredZIP.create(entries: [
            ("META-INF/container.xml", Data(#"<rootfile full-path="OPS/book.opf"/>"#.utf8)),
            ("OPS/book.opf", Data(opf.utf8)), ("OPS/other.png", png),
            ("OPS/images/a b.png", png), ("OPS/pg/p.xhtml", Data(prose.utf8))
        ])
        XCTAssertEqual(try EPUBParser.parse(data: novel, fallbackTitle: "插图").fileType, .epub)
    }

    @MainActor func testAvatarCropClampsAndExportsPreview() throws {
        let size = CGSize(width: 200, height: 100)
        let image = UIGraphicsImageRenderer(size: size).image { ctx in
            UIColor.red.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 100, height: 100))
            UIColor.blue.setFill()
            ctx.fill(CGRect(x: 100, y: 0, width: 100, height: 100))
        }
        let left = AvatarCrop(zoom: 2, offset: CGSize(width: 10, height: 10))
        let right = AvatarCrop(zoom: 2, offset: CGSize(width: -10, height: -10))
        XCTAssertEqual(left.frame(for: size, side: 100), CGRect(x: 0, y: 0, width: 400, height: 200))
        XCTAssertEqual(right.frame(for: size, side: 100), CGRect(x: -300, y: -100, width: 400, height: 200))
        XCTAssertNotEqual(left.render(image), right.render(image))
        XCTAssertEqual(UIImage(data: left.render(image))?.size, CGSize(width: 480, height: 480))
    }

    @MainActor func testPagination() throws {
        let chapter = Chapter(title: "第一章", content: String(repeating: "临江仙。🌙 草木有本心，何求美人折？\n", count: 200))
        for width in [320.0, 349.0, 370.0] {
            for font in [15.0, 19.0, 28.0] {
                let p = ReaderPreferences(textSize: font, mode: .paged)
                let size = CGSize(width: width, height: 630)
                let layout = ReadingLayout(chapter: chapter, notes: [], preferences: p, size: size)
                XCTAssertGreaterThan(layout.ranges.count, 1)
                XCTAssertEqual(layout.ranges.indices.map { layout.text($0).string }.joined(), chapter.title + "\n" + chapter.content)
                for page in layout.ranges.indices {
                    XCTAssertEqual(layout.page(at: layout.offset(page)), page)
                    let view = UITextView(usingTextLayoutManager: false)
                    view.textContainer.lineFragmentPadding = 0
                    view.textContainerInset = .zero
                    view.attributedText = layout.text(page)
                    let height = view.sizeThatFits(CGSize(width: width, height: 10000)).height
                    XCTAssertLessThanOrEqual(height, size.height + 2, "width \(width), font \(font), page \(page)")
                }
            }
        }
    }

    @MainActor func testContinuousPageDensity() {
        let short = "烟雨江南。🌧️\n\n"
        let long = String(repeating: "两岸青山相对出，孤帆一片日边来。", count: 21)
        let body = String(repeating: short + long + "\n\n" + short + "次段。\n\n\n", count: 26)
        let chapter = Chapter(title: "第八章", content: body)
        for (width, height, font) in [(331.0, 614.0, 17.0), (358, 710, 21), (307, 529, 29)] {
            let size = CGSize(width: width, height: height)
            let layout = ReadingLayout(chapter:chapter, notes:[], preferences:ReaderPreferences(textSize:font), size:size)
            XCTAssertEqual(layout.ranges.indices.map { layout.text($0).string }.joined(),chapter.title + "\n" + body)
            for i in layout.ranges.indices.dropLast() {
                let probe = UITextView(usingTextLayoutManager:false)
                probe.textContainer.lineFragmentPadding = 0
                probe.textContainerInset = .zero
                probe.attributedText = layout.text(i)
                let used = probe.sizeThatFits(CGSize(width:width,height:10000)).height
                XCTAssertGreaterThan(used, height * 0.79, "第 \(i+1) 页仅使用 \(used) / \(height)")
                XCTAssertLessThanOrEqual(used, height + 1)
                XCTAssertEqual(layout.page(at: layout.offset(i)), i)
            }
        }
    }

    @MainActor func testChapterWindowGrowsAndReflows() throws {
        let size = CGSize(width: 330, height: 600)
        let view = UIScrollView(frame: CGRect(origin:.zero, size:size))
        var copy = book
        copy.chapters = [book.chapters[0]]
        func surface(_ chapter: Int, offset: Int = 0, font: Double = 19) -> ContinuousReader {
            ContinuousReader(book:copy,chapter:chapter,offset:offset,scrollY:offset > 0 ? 99999 : 0,request:0,
                             preferences:ReaderPreferences(textSize:font, mode:.scroll),size:size,
                             toggle:{},changed:{_,_,_ in},select:{_ in})
        }
        let driver = surface(0).makeCoordinator()
        driver.install(view,restorePixels:false)
        XCTAssertEqual(driver.leaves.count,1)
        let line = "翻到邻章仍可连续阅读，不应重复文字。\n\n"
        copy.chapters += (1...50).map { Chapter(title:"第\($0)章", content:String(repeating:line,count:42)) }
        driver.parent = surface(0)
        driver.fill(view)
        XCTAssertEqual(driver.leaves.map(\.index),[0,1])
        XCTAssertEqual(view.contentOffset.y,0)
        for i in 1...25 {
            let leaf = try XCTUnwrap(driver.leaves.first { $0.index == i })
            view.contentOffset.y = leaf.text.frame.maxY - 800
            driver.fill(view)
            XCTAssertEqual(leaf.text.frame.maxY - view.contentOffset.y,800,accuracy:0.5)
            XCTAssertLessThanOrEqual(driver.leaves.count,4)
        }
        for font in [15.0,25.0] {
            let mark = line.utf16.count * 21
            driver.parent = surface(24, offset:mark, font:font)
            driver.install(view,restorePixels:true)
            let leaf = try XCTUnwrap(driver.leaves.first { $0.index == 24 })
            let manager = leaf.text.layoutManager
            let glyph = manager.glyphIndexForCharacter(at:mark + leaf.layout.prefix)
            let rect = manager.lineFragmentRect(forGlyphAt:glyph,effectiveRange:nil)
            XCTAssertEqual(leaf.text.frame.minY + rect.minY,view.contentOffset.y,accuracy:1)
        }
    }

    @MainActor func testSources() throws {
        let service = try OnlineBookService()
        XCTAssertEqual(service.sources.count, 32)
        XCTAssertEqual(service.sources.filter(\.isSearchable).count, 26)
        XCTAssertEqual(service.sources.filter { $0.id == "fanqie" && $0.isSearchable }.count, 1)
    }

    func testChineseTextFormats() throws {
        let text = "第一回 初見\n這是一個人的故事。\n第二回 重逢\n故人來了。"
        for encoding in [String.Encoding.utf16, .utf32, .utf8,
                         .init(rawValue:CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.big5.rawValue))),
                         .init(rawValue:CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))] {
            let parsed = try TXTParser.parse(data:XCTUnwrap(text.data(using:encoding)),fallbackTitle:"初見")
            XCTAssertEqual(parsed.chapters.count,2)
            XCTAssertEqual(parsed.chapters.first?.content,"這是一個人的故事。")
        }
        let long = String(repeating:"春江潮水连海平🌅",count:5000)
        let split = try TXTParser.parse(data:Data(long.utf8),fallbackTitle:"春江")
        XCTAssertGreaterThan(split.chapters.count,1)
        XCTAssertEqual(split.chapters.map(\.content).joined(),long)
        var online = book
        online.fileType = .txt
        online.origin = OnlineBookResult(sourceID:"a",sourceName:"测试书源",bookName:book.title,author:book.author,
                                         category:"",latestChapter:"",lastUpdateTime:"",status:"",url:"https://example.invalid/123")
        let data = BookExport.data(online,format:.txt)
        XCTAssertEqual(TXTParser.androidSource(in:data)?.url,online.origin?.url)
        let parsed = try TXTParser.parse(data:data,fallbackTitle:"1")
        XCTAssertEqual(parsed.author,book.author)
        XCTAssertEqual(parsed.chapters.count,2)
        XCTAssertEqual(online.syncFileType,"online-txt")
    }

    func testResplitKeepsReadingLocationAndNotes() throws {
        let samples = ["第一章", "第二章", "第2章", "2、标题", "Chap.2", "第二节", "第2卷", "楔子"]
        for (mode, heading) in zip(ChapterSplit.allCases, samples) {
            let parsed = try TXTParser.parse(data: Data("开头\n\(heading)\n春风拂过".utf8), fallbackTitle: "本地书", split: mode)
            XCTAssertEqual(parsed.chapters.last?.title, heading)
        }
        let data = Data("1、春\n春风\n2、秋\n秋雨".utf8)
        var local = try TXTParser.parse(data: data, fallbackTitle: "诗")
        local.originalData = data
        let offset = (local.chapters[0].content as NSString).range(of: "秋雨").location
        local.currentPageStartOffset = offset
        local.notes = [ReadingNote(chapterIndex: 0, pageStartOffset: offset, chapterTitle: "诗", selectedText: "秋雨", text: "批注")]
        local.bookmarks = [Bookmark(chapterIndex: 0, pageStartOffset: offset, chapterTitle: "诗", summary: "秋雨")]
        let updated = try TXTParser.resplit(local, using: .numbered)
        XCTAssertEqual(updated.chapterSplitMode, 3)
        XCTAssertEqual(updated.currentChapterIndex, 1)
        XCTAssertEqual(updated.notes.first?.chapterTitle, "2、秋")
        XCTAssertEqual(updated.bookmarks.first?.pageStartOffset, 0)
        XCTAssertEqual(try TXTParser.resplit(updated, using: .automatic).currentPageStartOffset, offset)
        local.originalData = Data("正文已改".utf8)
        XCTAssertThrowsError(try TXTParser.resplit(local, using: .numbered))
    }

    func testSafeChapterAlignment() {
        func titles(_ names:[String]) -> [OnlineChapterReference] { names.map { .init(title:$0,url:$0) } }
        let chapters = book.chapters
        let candidate = titles(["第十章 初见","第十一章 重逢","第十二章 采莲（上）","第十二章 采莲（下）","第十四章 越过缺口"])
        XCTAssertEqual(ChapterMatcher.additions(chapters,candidate).map(\.title),["第十二章 采莲（上）","第十二章 采莲（下）"])
        XCTAssertTrue(ChapterMatcher.additions(chapters,titles(["第一章 重逢","第二章 其他","第三章 重逢","第四章 不确定"])).isEmpty)
        XCTAssertTrue(ChapterMatcher.additions(chapters,titles(["第一章 不相干","第二章 新书"])).isEmpty)
    }

    @MainActor func testSessionFoldersAndBackup() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let library = LibraryStore(directoryOverride:dir)
        library.archive.books = [book]
        let cal = Calendar.current
        let midnight = cal.startOfDay(for: Date())
        library.recordReadingSession(bookID:book.id,startedAt:midnight.addingTimeInterval(-65),until:midnight.addingTimeInterval(125))
        library.recordReadingSession(bookID:book.id,startedAt:midnight,until:midnight.addingTimeInterval(1))
        XCTAssertEqual(library.archive.readingEvents.map(\.duration),[65,125])
        XCTAssertEqual(library.minutesRead(on:midnight),2)
        library.editFolder(name:"古诗")
        library.updateBook(id:book.id) { $0.category = "古诗" }
        library.editFolder("古诗",name:"诗词",pin:true)
        XCTAssertEqual(library.books.first?.category,"诗词")
        library.dissolveFolder("诗词")
        XCTAssertEqual(library.books.first?.category,"未分类")
        XCTAssertEqual(library.archive.syncMetadata?.tombstones.first?.type,"folder")
        library.archive.webDAV = .init(serverURL:"https://private.invalid/",username:"private-user")
        let backup = try library.backupData()
        XCTAssertFalse(String(decoding:backup,as:UTF8.self).contains("private-user"))
        library.archive.books = []
        try library.restore(from:backup)
        XCTAssertEqual(library.books.first?.title,book.title)
        XCTAssertEqual(library.archive.webDAV?.username,"private-user")
        try library.commit()
        XCTAssertEqual(LibraryStore(directoryOverride:dir).books.first?.chapters,book.chapters)
        let legacy = JSONEncoder()
        legacy.dateEncodingStrategy = .iso8601
        try library.restore(from:legacy.encode(library.archive))
        XCTAssertEqual(library.books.first?.id,book.id)
    }

    @MainActor func testDiskMigrationAndProgressWrites() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
        let legacy = JSONEncoder()
        legacy.dateEncodingStrategy = .iso8601
        try legacy.encode(LibraryArchive(books:[book])).write(to:dir.appendingPathComponent("Library.json"))
        let library = LibraryStore(directoryOverride:dir)
        XCTAssertEqual(library.books.first?.id,book.id)
        try library.commit()
        let bodies = dir.appendingPathComponent("BookBodies")
        let names = try FileManager.default.contentsOfDirectory(atPath:bodies.path)
        XCTAssertEqual(names.count,1)
        library.updateProgress(bookID:book.id,chapterIndex:1,offset:2)
        try library.commit()
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath:bodies.path),names)
        library.updateBook(id:book.id) { $0.chapters.append(Chapter(title:"第三章",content:"终章")) }
        try library.commit()
        let restored = LibraryStore(directoryOverride:dir)
        XCTAssertEqual(restored.books.first?.chapters.count,3)
        XCTAssertEqual(restored.books.first?.currentPageStartOffset,2)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath:bodies.path).count,1)
    }
}
