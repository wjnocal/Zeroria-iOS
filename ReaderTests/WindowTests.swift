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
