import XCTest
import SwiftUI
import UIKit
@testable import NovelReader

@MainActor final class WindowTests: XCTestCase {
    func render<V: View>(_ view: V, name: String, size: CGSize? = nil, settle: Double = 0.45) async throws {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = try XCTUnwrap(scenes.first { $0.activationState == .foregroundActive } ?? scenes.first)
        let controller = UIHostingController(rootView: view)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = controller
        window.windowLevel = .normal + 1
        window.isHidden = false
        defer { window.isHidden = true; window.rootViewController = nil }
        if let size { window.frame = CGRect(origin: .zero, size: size) }
        try await Task.sleep(for: .seconds(settle))
        controller.view.layoutIfNeeded()
        let frame = controller.view.bounds
        XCTAssertGreaterThan(frame.width, 200)
        XCTAssertGreaterThan(frame.height, 300)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(bounds: frame, format: format).image { _ in
            controller.view.drawHierarchy(in: frame, afterScreenUpdates: true)
        }
        let attachment = XCTAttachment(image: image)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        print("PARITY_WINDOW", name, Int(frame.width), Int(frame.height))
    }

    func testPresentationEnvironment() throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let screen = scene.traitCollection
        print("PARITY_DISPLAY", screen.userInterfaceStyle.rawValue, screen.preferredContentSizeCategory.rawValue,
              UIAccessibility.isReduceMotionEnabled, Int(scene.coordinateSpace.bounds.width), Int(scene.coordinateSpace.bounds.height))
        let docs = try XCTUnwrap(Bundle.main.object(forInfoDictionaryKey: "CFBundleDocumentTypes") as? [[String:Any]])
        let types = Set(docs.flatMap { $0["LSItemContentTypes"] as? [String] ?? [] })
        XCTAssertTrue(types.isSuperset(of: ["public.plain-text", "org.idpf.epub-container", "com.wjnocal.cbz", "public.zip-archive"]))
        XCTAssertTrue(docs.allSatisfy { ($0["CFBundleTypeRole"] as? String) == "Viewer" })
    }

    func testComicWindow() async throws {
        let picture = try Data(contentsOf: XCTUnwrap(Bundle.main.url(forResource: "River", withExtension: "png")))
        let zip = StoredZIP.create(entries: (1...3).map { ("\($0).png", picture) })
        var comic = try ComicParser.parse(data: zip, fallbackTitle: "江畔画册")
        comic.comicPreferences = ComicPreferences(mode: .spread)
        let library = LibraryStore()
        library.archive.books = [comic]
        try await render(ReaderView(bookID: comic.id).environmentObject(library), name: "画册双页")
        library.updateProgress(bookID: comic.id, chapterIndex: 1)
        library.updateBook(id: comic.id) { $0.comicPreferences?.mode = .strip }
        try await render(ReaderView(bookID: comic.id).environmentObject(library), name: "画册条漫")
        XCTAssertEqual(library.book(id: comic.id)?.currentChapterIndex, 1)
    }
}

extension WindowTests {
    func testShelfReplacesVisibleCoverWithSameBookID() async throws {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = try XCTUnwrap(scenes.first { $0.activationState == .foregroundActive } ?? scenes.first)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let size = CGSize(width: 960, height: 1280)
        func cover(_ color: UIColor) -> Data {
            UIGraphicsImageRenderer(size: size, format: format).jpegData(withCompressionQuality: 0.9) { context in
                color.setFill()
                context.fill(CGRect(origin: .zero, size: size))
            }
        }

        var book = BookRecord(title: "换封面", author: "样例", fileType: .txt, chapters: [])
        book.coverData = cover(.red)
        let host = UIHostingController(rootView: BookCoverView(book: book).frame(width: 144, height: 202))
        let window = UIWindow(windowScene: scene)
        window.rootViewController = host
        window.windowLevel = .normal + 1
        window.isHidden = false
        defer { window.isHidden = true; window.rootViewController = nil }

        // Check the rendered tile. A successful decode alone doesn't guarantee
        // that SwiftUI discarded the old request in a reused grid cell.
        func centerMatches(channel: Int) async throws -> Bool {
            let view = try XCTUnwrap(host.view)
            for _ in 0..<20 {
                try await Task.sleep(for: .milliseconds(80))
                view.layoutIfNeeded()
                let sample = UIGraphicsImageRenderer(size: CGSize(width: 1, height: 1), format: format).image { _ in
                    view.drawHierarchy(in: view.bounds.offsetBy(dx: -view.bounds.midX, dy: -view.bounds.midY),
                                       afterScreenUpdates: true)
                }
                let rgb = try XCTUnwrap(sample.cgImage)
                var components = [UInt8](repeating: 0, count: 4)
                components.withUnsafeMutableBytes { buffer in
                    let context = CGContext(data: buffer.baseAddress, width: 1, height: 1, bitsPerComponent: 8,
                                            bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
                    context?.draw(rgb, in: CGRect(x: 0, y: 0, width: 1, height: 1))
                }
                if components[channel] > 200, components[2 - channel] < 60 { return true }
            }
            return false
        }

        let first = try await centerMatches(channel: 0)
        XCTAssertTrue(first, "Original cover should be red")
        book.coverData = cover(.blue)
        host.rootView = BookCoverView(book: book).frame(width: 144, height: 202)
        let second = try await centerMatches(channel: 2)
        XCTAssertTrue(second, "A change of cover with the same ID should paint blue")
    }
}
