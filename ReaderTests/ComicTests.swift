import XCTest
import UIKit
@testable import NovelReader

final class ComicTests: XCTestCase {
    @MainActor static func page(_ width: Int = 20) -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: width, height: 24), format: format).pngData { ctx in
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: 24))
        }
    }

    @MainActor func testFolderByContentAndPrivateCopy() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let folder = root.appendingPathComponent("作品")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        for (file, width) in [("10.png", 20), ("2", 12), ("1.bin", 11), (".7.png", 17)] {
            try Self.page(width).write(to: folder.appendingPathComponent(file))
        }
        let original = folder.appendingPathComponent("2")
        let hash = AndroidBookArchive.sha256(try Data(contentsOf: original))
        try Data("no".utf8).write(to: folder.appendingPathComponent("bad.png"))
        try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("5.png"), withDestinationURL: original)
        let comic = try BookImporter.importBook(from: folder)
        XCTAssertEqual(comic.chapters.count, 3)
        XCTAssertEqual(comic.title, "作品")
        XCTAssertEqual(comic.exportExtension, "cbz")
        let copy = try XCTUnwrap(comic.originalData)
        XCTAssertEqual(comic.chapters.compactMap { ComicParser.pageImage(from: copy, reference: $0.content)?.width }, [11, 12, 20])
        let library = LibraryStore(directoryOverride: root.appendingPathComponent("test"))
        library.archive.books = [comic]
        library.deleteBooks([comic.id])
        XCTAssertEqual(AndroidBookArchive.sha256(try Data(contentsOf: original)), hash)
        let archive = StoredZIP.create(entries: [("10.xyz", Self.page(100)), ("page", Self.page(60))])
        XCTAssertEqual(try ComicParser.parse(data: archive, fallbackTitle: "图").chapters.count, 2)
    }

    @MainActor func testFiveThousandPagesAndLimits() throws {
        let pixel = Self.page()
        let entries = (1...5000).map { ("\($0).png", pixel) }
        let book = try ComicParser.parse(data: StoredZIP.create(entries: entries), fallbackTitle: "长篇")
        XCTAssertEqual(book.chapters.count, 5000)
        XCTAssertEqual(book.chapters.last?.content, "image:5000.png")
        XCTAssertThrowsError(try ComicParser.parse(data: StoredZIP.create(entries: entries + [("5001.jpg", pixel)]), fallbackTitle: "超限"))
        var total = ComicLimits.archive - ComicLimits.image
        XCTAssertNoThrow(try ComicLimits.add(40 * 1024 * 1024, count: 5000, total: &total))
        XCTAssertEqual(total, 2_147_483_648)
        XCTAssertThrowsError(try ComicLimits.add(1, count: 5000, total: &total))
        total = 0
        XCTAssertThrowsError(try ComicLimits.add(40 * 1024 * 1024 + 1, count: 1, total: &total))
    }

    func testSpreadPreservesAnchor() throws {
        var options = ComicPreferences(mode: .spread)
        let narrow = CGSize(width: 400, height: 820)
        let full = CGSize(width: 1180, height: 800)
        XCTAssertEqual(options.pages(start: 7, count: 10, size: full), [7, 8])
        XCTAssertEqual(options.pages(start: 7, count: 10, size: narrow), [7])
        options.rightToLeft = true
        XCTAssertEqual(options.pages(start: 7, count: 10, size: full), [8, 7])
        XCTAssertEqual(options.pages(start: 9, count: 10, size: full), [9])
        XCTAssertEqual(try JSONDecoder().decode(ComicPreferences.self, from: JSONEncoder().encode(options)), options)
    }
}
