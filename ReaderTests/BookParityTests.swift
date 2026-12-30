import XCTest
import UIKit
@testable import NovelReader

final class BookParityTests: XCTestCase {
    private var directory: URL!
    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws {
        if let directory { try FileManager.default.removeItem(at: directory) }
    }

    @MainActor func testWidePageReflowAndSelection() throws {
        let sample = "窗前一夜雨🌙，天明听鸟声。👨‍👧\n"
        let chapter = Chapter(title: "第一章", content: String(repeating: sample, count: 280))
        var prefs = ReaderPreferences()
        let anchor = 173 * sample.utf16.count + 8
        for (width, mode, count) in [(1040, ReaderColumns.automatic, 2), (370, .two, 1), (780, .two, 2), (1200, .one, 1)] {
            prefs.columns = mode
            let size = CGSize(width: prefs.readingWidth(CGFloat(width)), height: 630)
            let layout = ReadingLayout(chapter: chapter, notes: [], preferences: prefs, size: size)
            XCTAssertEqual(layout.columns, count)
            let page = layout.page(at: anchor)
            XCTAssertTrue((layout.spread(at: anchor)..<(layout.spread(at: anchor) + count)).contains(page))
            XCTAssertTrue(NSLocationInRange(anchor + layout.prefix, layout.ranges[page]))
            XCTAssertEqual(layout.ranges.indices.map { layout.text($0).string }.joined(), chapter.title + "\n" + chapter.content)
            let right = layout.text(1).string as NSString
            let local = right.range(of: "天明听鸟声")
            XCTAssertNotEqual(local.location, NSNotFound)
            if local.location != NSNotFound {
                let global = NSRange(location: layout.selectionBase(1) + local.location, length: local.length)
                XCTAssertEqual((chapter.content as NSString).substring(with: global), "天明听鸟声")
            }
            for index in layout.ranges.indices {
                let view = UITextView(usingTextLayoutManager: false)
                view.frame = CGRect(x: 0, y: 0, width: layout.columnWidth, height: size.height)
                view.isScrollEnabled = false
                view.isEditable = false
                view.textContainerInset = .zero
                view.textContainer.lineFragmentPadding = 0
                view.attributedText = layout.text(index)
                let bound = view.sizeThatFits(CGSize(width: layout.columnWidth, height: .greatestFiniteMagnitude))
                XCTAssertLessThanOrEqual(bound.height, size.height + 1, "width=\(layout.columnWidth), page=\(index)")
            }
        }
        prefs.mode = .scroll
        XCTAssertEqual(prefs.readingWidth(1250), 760)
    }

    @MainActor func testOfflineIllustrationsAndExactOriginal() throws {
        let cover = UIGraphicsImageRenderer(size: CGSize(width: 24, height: 36)).pngData { _ in }
        let art = UIGraphicsImageRenderer(size: CGSize(width: 60, height: 45)).pngData { ctx in
            UIColor.red.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 25, height: 30))
        }
        let chapters = [Chapter(title: "同标题", content: "江水🌿\n\u{fffc}\n向东流", images: [ChapterImage(bytes: art)]),
                        Chapter(title: "同标题", content: "第二段\n\u{fffc}\n结束", images: [ChapterImage(bytes: art)])]
        let book = BookRecord(title: "原件与插图", author: "读者", fileType: .epub, coverData: cover, chapters: chapters)
        let exported = BookExport.data(book, format: .epub)
        let file = directory.appendingPathComponent("sample.epub")
        try exported.write(to: file)
        let imported = try BookImporter.importBook(from: file)
        XCTAssertEqual(imported.fileType, .epub)
        XCTAssertEqual(imported.chapters.count, 2)
        XCTAssertEqual(BookExport.data(imported, format: .original), exported)
        let rebuilt = BookExport.data(imported, format: .epub)
        let sample = XCTAttachment(data: rebuilt, uniformTypeIdentifier: "org.idpf.epub-container")
        sample.name = "roundtrip-illustrated.epub"
        sample.lifetime = .keepAlways
        add(sample)
        let zip = try ZIPArchive(data: rebuilt)
        XCTAssertEqual(zip.paths().filter { $0.hasPrefix("images/") }.count, 1)
        XCTAssertEqual(try zip.data(for: "cover.png"), cover)
        let opf = String(decoding: try XCTUnwrap(zip.data(for: "book.opf")), as: UTF8.self)
        XCTAssertTrue(opf.contains("<itemref idref=\"c0\"/><itemref idref=\"c1\"/>"))
        let second = try EPUBParser.parse(data: rebuilt, fallbackTitle: "测试")
        XCTAssertEqual(second.chapters.map(\.title), ["同标题","同标题"])
        let image = try XCTUnwrap(second.chapters.first?.images?.first)
        XCTAssertEqual(image.data(in: zip), art)
        XCTAssertFalse(String(decoding: BookExport.data(second, format: .txt), as: UTF8.self).contains("\u{fffc}"))
        let layout = ReadingLayout(chapter: try XCTUnwrap(second.chapters.first), notes: [], preferences: .init(),
                                   size: CGSize(width: 370, height: 600), original: rebuilt)
        let marker = (layout.attributed.string as NSString).range(of: "\u{fffc}")
        XCTAssertNotEqual(marker.location, NSNotFound)
        if marker.location != NSNotFound { XCTAssertNotNil(layout.attributed.attribute(.attachment, at: marker.location, effectiveRange: nil)) }
    }

    @MainActor func testIndependentShelvesRebindingAndBackup() throws {
        let library = LibraryStore(directoryOverride: directory)
        var novel = BookRecord(title: "同名", author: "甲", fileType: .txt, category: "春",
                               chapters: [Chapter(title: "第一章", content: "山青水秀")])
        novel.originalData = Data("山青水秀".utf8)
        novel.notes = [ReadingNote(chapterIndex: 0, chapterTitle: "第一章", selectedText: "山青", text: "批注")]
        var comic = BookRecord(title: "同名", author: "甲", fileType: .comic, category: "春",
                               chapters: [Chapter(title: "1", content: "image:1.png")])
        comic.originalData = Data([3, 4])
        try library.addDownloadedBook(novel)
        try library.addDownloadedBook(comic)
        library.editFolder("春", name: "画", comics: true)
        XCTAssertEqual(library.categories, ["春"])
        XCTAssertEqual(library.categories(comics: true), ["画"])
        library.dissolveFolder("画", comics: true)
        XCTAssertEqual(library.book(id: novel.id)?.category, "春")
        try library.commit()
        let bodies = directory.appendingPathComponent("BookBodies")
        let originals = try FileManager.default.contentsOfDirectory(at: bodies, includingPropertiesForKeys: nil).filter { $0.pathExtension == "original" }
        XCTAssertEqual(originals.count, 2)
        for file in originals where try Data(contentsOf: file) == novel.originalData { try FileManager.default.removeItem(at: file) }
        let newStore = LibraryStore(directoryOverride: directory)
        XCTAssertNil(newStore.book(id: novel.id)?.originalData)
        var local = novel
        local.chapters.insert(Chapter(title: "前言", content: "序"), at: 0)
        newStore.rebind(novel.id, to: local)
        XCTAssertEqual(newStore.book(id: novel.id)?.notes.first?.chapterIndex, 1)
        XCTAssertEqual(newStore.book(id: novel.id)?.notes.first?.selectedText, "山青")
        try newStore.commit()
        let backup = try newStore.backupData()
        let restored = LibraryStore(directoryOverride: directory.appendingPathComponent("restored"))
        try restored.restore(from: backup)
        XCTAssertEqual(restored.book(id: novel.id)?.originalData, novel.originalData)
        XCTAssertEqual(restored.book(id: novel.id)?.notes.first?.id, novel.notes.first?.id)
        XCTAssertThrowsError(try restored.restore(from: backup.dropLast(4)))
        XCTAssertEqual(restored.books.count, 2)
    }

    func testEncodingsAndLongParagraph() throws {
        let gb = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
        let big = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.big5.rawValue)))
        for (encoding, text) in [(String.Encoding.utf8, "第一章\n早晨🌙"), (gb, "第一章\n这是一段中文，我们读书。"), (big, "第一章\n這是一段中文，我們讀書。")] {
            let data = try XCTUnwrap(text.data(using: encoding))
            let book = try TXTParser.parse(data: data, fallbackTitle: "编码测试")
            XCTAssertEqual(book.chapters[0].content, String(text.dropFirst(4)))
        }
        let raw = String(repeating: "你我🌿。", count: 8123)
        let parsed = try TXTParser.parse(data: Data(raw.utf8), fallbackTitle: "未分章")
        XCTAssertGreaterThan(parsed.chapters.count, 1)
        XCTAssertEqual(parsed.chapters.map(\.content).joined(), raw)
    }

    func testOutOfSpaceDoesNotReplaceIndexOrRetireOriginal() throws {
        var book = BookRecord(title: "存储保护", author: "测试", fileType: .txt,
                              chapters: [Chapter(title: "原文", content: "不应丢失")])
        book.originalData = Data("不应丢失".utf8)
        let first = LibraryArchive(books: [book])
        try LibraryDisk(directory: directory).save(first)
        let index = directory.appendingPathComponent("Library.json")
        let bodies = directory.appendingPathComponent("BookBodies")
        let previous = try Data(contentsOf: index)
        let before = try FileManager.default.contentsOfDirectory(atPath: bodies.path).sorted()
        let store = LibraryDisk(directory: directory) { _, _ in throw CocoaError(.fileWriteOutOfSpace) }
        _ = try store.load()
        book.chapters[0].content = "修改"
        book.originalData = Data("新原件".utf8)
        XCTAssertThrowsError(try store.save(.init(books: [book]), restoring: true))
        XCTAssertEqual(previous, try Data(contentsOf: index))
        XCTAssertEqual(before, try FileManager.default.contentsOfDirectory(atPath: bodies.path).sorted())
        let copy = try LibraryDisk(directory: directory).load()
        XCTAssertEqual(copy.books.first?.originalData, first.books.first?.originalData)
        XCTAssertEqual(copy.books.first?.chapters, first.books.first?.chapters)
    }

    func testPageLimitsAndCorruption() throws {
        var total = ComicLimits.archive - ComicLimits.image
        try ComicLimits.add(ComicLimits.image, count: 5000, total: &total)
        XCTAssertEqual(total, ComicLimits.archive)
        XCTAssertThrowsError(try ComicLimits.add(1, count: 5000, total: &total))
        total = 0
        XCTAssertThrowsError(try ComicLimits.add(1, count: 5001, total: &total))
        XCTAssertThrowsError(try ComicLimits.add(ComicLimits.image + 1, count: 1, total: &total))
        XCTAssertThrowsError(try ZIPArchive(data: StoredZIP.create(entries: [("a", Data()),("a", Data())])))
        var damaged = StoredZIP.create(entries: [("a", Data([1]))])
        damaged[31] = 2
        XCTAssertThrowsError(try ZIPArchive(data: damaged).data(for: "a"))
    }
}

extension BookParityTests {
    @MainActor func testMixedInsertionLinesFitIndependentTextViews() throws {
        // A new paragraph after an empty line must not inherit the font or
        // indent of a previous probe. Test both standalone and attached sizing.
        let short = "湖上泛舟。🌙\n\n"
        let mixed = short + String(repeating:"远山横黛。草木有本心，何求美人折？👩🏽‍🌾",count:12) + "\n\n" + short + "次段。\n\n\n"
        let chapter = Chapter(title:"山月", content:String(repeating:mixed,count:12))
        for (width,height,font) in [(307.0,529.0,29.0),(365,525,22),(684,372,23),(977,638,24),(1130,742,18)] {
            let layout = ReadingLayout(chapter:chapter,notes:[],preferences:ReaderPreferences(textSize:font),
                                       size:CGSize(width:width,height:height))
            let source = chapter.title + "\n" + chapter.content
            var cursor = source.startIndex
            for index in layout.ranges.indices {
                let range = try XCTUnwrap(Range(layout.ranges[index],in:source))
                XCTAssertEqual(range.lowerBound,cursor)
                XCTAssertTrue(source.indices.contains(range.lowerBound))
                cursor = range.upperBound
                let page = layout.text(index)
                XCTAssertEqual(page.string,String(source[range]))
                for bounded in [false,true] {
                    let view = UITextView(usingTextLayoutManager:false)
                    if bounded {
                        view.frame = CGRect(x:0,y:0,width:layout.columnWidth,height:height)
                        view.isScrollEnabled = false
                        view.isEditable = false
                    }
                    view.textContainerInset = .zero
                    view.textContainer.lineFragmentPadding = 0
                    view.attributedText = page
                    let actual = view.sizeThatFits(CGSize(width:layout.columnWidth,height:10000)).height
                    XCTAssertLessThanOrEqual(actual,height+1,"第 \(index+1) 栏，宽 \(layout.columnWidth)，有边界 \(bounded)")
                }
            }
            XCTAssertEqual(cursor,source.endIndex)
        }
    }
}

extension BookParityTests {
    @MainActor func testReplacingEditedEditionPreservesUTF16OffsetsAndRepeatedTitles() throws {
        let library = LibraryStore(directoryOverride:directory)
        let text = "很早以前，行人穿过山间的小路。🌧️ 云散月明，江上帆影正缓缓移向桥下。"
        let mark = (text as NSString).range(of:"云散月明").location
        let prelude = "修订版卷首语🌙\n"
        let duplicate = Chapter(title:"尾声",content:"第二卷内容")
        var first = BookRecord(title:"旧标题",author:"甲",fileType:.txt,category:"选读",
                               chapters:[Chapter(title:"引言",content:"开头"),Chapter(title:"尾声",content:text),duplicate])
        first.currentChapterIndex = 1
        first.currentPageStartOffset = mark
        first.bookmarks = [.init(chapterIndex:1,pageIndex:9,pageStartOffset:mark,chapterTitle:"尾声",summary:"云散月明")]
        first.notes = [.init(chapterIndex:1,pageStartOffset:mark,chapterTitle:"尾声",selectedText:"云散月明",text:"批注"),
                       .init(chapterIndex:2,pageStartOffset:0,chapterTitle:"尾声",selectedText:"第二卷",text:"批注二")]
        first.originalData = Data(text.utf8)
        try library.addDownloadedBook(first)
        try library.commit()
        var next = BookRecord(title:"新标题",author:"甲",fileType:.txt,
            chapters:[Chapter(title:"卷首",content:"新序"),first.chapters[0],
                      Chapter(title:"尾声",content:prelude+text),Chapter(title:"尾声",content:duplicate.content)])
        next.originalData = Data((prelude+text).utf8)
        XCTAssertTrue(library.rebind(first.id,to:next))
        // Read directly from the on-disk library with no extra flush.
        let reopened = LibraryStore(directoryOverride:directory)
        let saved = try XCTUnwrap(reopened.book(id:first.id))
        XCTAssertEqual(saved.title,first.title)
        XCTAssertEqual(saved.category,first.category)
        XCTAssertEqual(saved.currentChapterIndex,2)
        XCTAssertEqual(saved.currentPageStartOffset,prelude.utf16.count + mark)
        XCTAssertEqual(saved.bookmarks[0].pageIndex,0)
        XCTAssertEqual(saved.bookmarks[0].pageStartOffset,saved.currentPageStartOffset)
        XCTAssertEqual(saved.notes[0].pageStartOffset,saved.currentPageStartOffset)
        XCTAssertEqual(saved.notes.map(\.chapterIndex),[2,3])
        XCTAssertEqual(saved.notes.map(\.id),first.notes.map(\.id))
        XCTAssertEqual(saved.originalData,next.originalData)
        var invalid = next
        invalid.chapters = []
        XCTAssertFalse(library.rebind(first.id,to:invalid))
        XCTAssertEqual(library.books.first?.chapters,next.chapters)
    }
}
