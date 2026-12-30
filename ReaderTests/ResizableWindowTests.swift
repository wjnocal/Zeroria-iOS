import SwiftUI
import XCTest
import UIKit
@testable import NovelReader

@MainActor
private extension UIView {
    func descendants<T: UIView>(of type: T.Type) -> [T] {
        subviews.flatMap { view in
            (view as? T).map { [$0] } ?? view.descendants(of: type)
        }
    }
}

extension WindowTests {
    private func snapshot(_ window: UIWindow, _ title: String) throws {
        let view = try XCTUnwrap(window.rootViewController?.view)
        view.layoutIfNeeded()
        let frame = view.bounds
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let picture = UIGraphicsImageRenderer(bounds:frame,format:format).image { _ in
            view.drawHierarchy(in:frame,afterScreenUpdates:true)
        }
        let record = XCTAttachment(image:picture)
        record.lifetime = .keepAlways
        record.name = title
        add(record)
        print("PARITY_RESIZE",title,Int(frame.width),Int(frame.height))
    }

    private func scene() throws -> UIWindowScene {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return try XCTUnwrap(scenes.first { $0.activationState == .foregroundActive } ?? scenes.first)
    }

    func testChangingWidthDuringSearch() async throws {
        let window = UIWindow(windowScene:try scene())
        let previous = window.windowScene?.keyWindow
        let store = LibraryStore()
        let view = NavigationStack {
            OnlineSearchView(searchRequest:.constant(nil),browse:{ _ in })
        }
        .environmentObject(store)
        .environmentObject(OnlineDownloadManager.shared)
        .environmentObject(UpdateCenter())
        let host = UIHostingController(rootView:view)
        window.rootViewController = host
        window.windowLevel = .normal + 1
        window.makeKeyAndVisible()
        defer { window.endEditing(true); window.isHidden = true; previous?.makeKey() }
        try await Task.sleep(for:.milliseconds(480))
        let input = try XCTUnwrap(host.view.descendants(of:UITextField.self).first)
        XCTAssertTrue(input.becomeFirstResponder())
        input.insertText("春江 · 2")
        for (w,h) in [(960,600),(475,600),(635,800),(683,1032),(1032,683)] {
            window.frame = CGRect(x:0,y:0,width:w,height:h)
            try await Task.sleep(for:.milliseconds(340))
            let current = try XCTUnwrap(host.view.descendants(of:UITextField.self).first)
            XCTAssertTrue(current.isFirstResponder)
            XCTAssertEqual(current.text,"春江 · 2")
            XCTAssertEqual(host.view.bounds.width, CGFloat(w), accuracy:1)
            XCTAssertGreaterThan(current.bounds.width,80)
            try snapshot(window,"搜索输入-\(w)")
        }
        XCTAssertTrue(store.books.isEmpty)
    }

    func testChangingWidthDuringGuide() async throws {
        let window = UIWindow(windowScene:try scene())
        let state = ReadingGuide()
        state.replay([.comics,.cloud])
        let store = LibraryStore()
        let root = ReadingWorkspace(previewArea:.shelf,previewGuide:state).environmentObject(store)
            .environmentObject(OnlineDownloadManager.shared).environmentObject(UpdateCenter())
        let host = UIHostingController(rootView:root)
        window.rootViewController = host
        window.windowLevel = .normal + 1
        window.isHidden = false
        defer { window.isHidden = true }
        for width in [1070,683,635,475,960] {
            #if targetEnvironment(macCatalyst)
            if width < 660 { continue }
            #endif
            window.frame = CGRect(x:0,y:0,width:width,height:650)
            try await Task.sleep(for:.milliseconds(475))
            XCTAssertEqual(state.current,.comics)
            XCTAssertEqual(host.view.bounds.width,CGFloat(width),accuracy:1)
            try snapshot(window,"指引缩放-\(width)")
        }
        state.next()
        try await Task.sleep(for:.milliseconds(420))
        XCTAssertEqual(state.current,.cloud)
        try snapshot(window,"指引缩放-继续")
        XCTAssertTrue(store.books.isEmpty)
        XCTAssertTrue(store.archive.readingEvents.isEmpty)
    }

    #if targetEnvironment(macCatalyst)
    func testCatalystSceneSizes() async throws {
        try XCTSkipUnless(Bundle.main.bundleIdentifier?.hasSuffix(".appleparity") == true, "只改变专用预览窗口")
        let system = try scene()
        try await Task.sleep(for:.milliseconds(650))
        let original = system.effectiveGeometry.systemFrame
        let window = try XCTUnwrap(system.keyWindow ?? system.windows.first)
        func columns(in parent:UIViewController?) -> UISplitViewController? {
            guard let parent else { return nil }
            if let split = parent as? UISplitViewController { return split }
            return parent.children.compactMap { columns(in:$0) }.first
        }
        let scale = original.width / max(1, window.bounds.width)
        let minimum = system.sizeRestrictions?.minimumSize ?? CGSize(width:660,height:551)
        let sizes: [CGSize] = [CGSize(width:ceil(minimum.width * scale), height:ceil(minimum.height * scale)),
                               CGSize(width:850,height:595), original.size]
        print("PARITY_MULTI",UIApplication.shared.supportsMultipleScenes)
        print("PARITY_SCENE initial",original,system.sizeRestrictions?.minimumSize ?? .zero,system.isFullScreen)
        var widths = [Int]()
        defer {
            let restore = UIWindowScene.GeometryPreferences.Mac()
            restore.systemFrame = original
            system.requestGeometryUpdate(restore)
        }
        for (index,size) in sizes.enumerated() {
            let preferences = UIWindowScene.GeometryPreferences.Mac()
            let rect = CGRect(origin:original.origin,size:size)
            preferences.systemFrame = rect
            system.requestGeometryUpdate(preferences) { failure in
                XCTFail("Window resize failed: " + failure.localizedDescription)
            }
            try await Task.sleep(for:.seconds(1))
            let actual = system.effectiveGeometry.systemFrame.size
            print("PARITY_SCENE request",size,"observed",actual,"window",window.frame.size,
                  "minimum", system.sizeRestrictions?.minimumSize ?? .zero)
            widths.append(Int(window.frame.width))
            XCTAssertTrue(actual.width > 0 && actual.height > 0)
            if index == 0 { XCTAssertEqual(window.frame.width,minimum.width,accuracy:12) }
            try snapshot(window,"Mac 窗口-\(index + 1)")
            let split = try XCTUnwrap(columns(in:window.rootViewController))
            let sidebar = split.viewController(for:.primary)?.viewIfLoaded
            let occupied = sidebar.flatMap { view in
                view.window.map { view.convert(view.bounds,to:$0).intersection($0.bounds).width }
            } ?? 0
            print("PARITY_DISPLAY_MODE",split.displayMode.rawValue,split.isCollapsed,occupied)
            if window.frame.width > ReaderWidth.split + 40 {
                XCTAssertFalse(split.isCollapsed)
                XCTAssertGreaterThan(occupied,130,"放大窗口后应恢复可见的侧边栏")
            }
        }
        XCTAssertGreaterThan((widths.max() ?? 0) - (widths.min() ?? 0),150)
    }
    #endif
}

extension WindowTests {
    func testSearchResultsKeepVisibleBookOnResize() async throws {
        let session = Fixture.session()
        defer { session.invalidateAndCancel(); Fixture.respond = nil }
        let html = "<div id='checkform'><table>" + (1...80).map { i in
            "<tr><td class='even'><a href='/work/\(i)'>溪山行旅图 · 第 \(i) 卷（插图增订纪念版，附校注与原文）</a></td><td></td><td>佚名</td></tr>"
        }.joined() + "</table></div>"
        Fixture.respond = { _ in (200,Data(html.utf8),0.05) }
        let store = LibraryStore()
        let updates = UpdateCenter()
        let model = OnlineSearchModel(service: try OnlineBookService(session: session))
        let window = UIWindow(windowScene:try scene())
        let view = NavigationStack {
            OnlineSearchView(searchRequest:.constant(nil),model:model,browse:{ _ in })
        }.environmentObject(store).environmentObject(OnlineDownloadManager.shared).environmentObject(updates)
        let host = UIHostingController(rootView:view)
        window.rootViewController = host
        window.windowLevel = .normal + 1
        window.isHidden = false
        defer { window.isHidden = true; window.rootViewController = nil; model.reset() }
        window.frame = CGRect(x:0,y:0,width:960,height:815)
        model.search(keyword:"溪山",sourceIDs:["xbiqugu"],library:store,updates:updates)
        for _ in 0..<100 where model.isSearching { try await Task.sleep(for:.milliseconds(100)) }
        XCTAssertEqual(model.groupedResults.count,80)
        try await Task.sleep(for:.milliseconds(600))
        let results = try XCTUnwrap(host.view.descendants(of:UICollectionView.self).first {
            (0..<$0.numberOfSections).map($0.numberOfItems(inSection:)).max() == 80
        })
        let section = try XCTUnwrap((0..<results.numberOfSections).first { results.numberOfItems(inSection:$0) == 80 })
        let target = IndexPath(item:46,section:section)
        results.scrollToItem(at:target,at:.centeredVertically,animated:false)
        try await Task.sleep(for:.milliseconds(410))
        for width in [960,475,683,1032,635] {
            window.frame = CGRect(x:0,y:0,width:width,height:815)
            try await Task.sleep(for:.milliseconds(460))
            let visible = results.indexPathsForVisibleItems.filter { $0.section == section }.map(\.item).sorted()
            print("PARITY_VISIBLE",width,visible)
            XCTAssertTrue(visible.contains(target.item),"缩放宽度 \(width) 时当前作品离开视区")
            try snapshot(window,"搜索定位-\(width)")
        }
        XCTAssertTrue(store.books.isEmpty)
        XCTAssertEqual(model.groupedResults[46].results.first?.author,"佚名")
    }
}

#if targetEnvironment(macCatalyst)
extension WindowTests {
    func testDesktopSidebarTracksWideAndCompactChoicesSeparately() {
        var sidebar = DesktopSidebar()
        XCTAssertEqual(sidebar[true], .all)
        XCTAssertEqual(sidebar[false], .detailOnly)
        sidebar[true] = .detailOnly
        sidebar[false] = .all
        XCTAssertEqual(sidebar[true], .detailOnly)
        sidebar[true] = .all
        sidebar[false] = .detailOnly
        XCTAssertEqual(sidebar[true], .all)
    }

    func testDesktopCommandsOpenActiveFields() async throws {
        let window = UIWindow(windowScene:try scene())
        let previous = window.windowScene?.keyWindow
        let navigation = ReaderWindowState()
        let store = LibraryStore()
        let root = ReadingWorkspace(window:navigation)
            .environmentObject(store)
            .environmentObject(OnlineDownloadManager.shared)
            .environmentObject(UpdateCenter())
        let host = UIHostingController(rootView:root)
        window.rootViewController = host
        window.windowLevel = .normal + 1
        window.makeKeyAndVisible()
        defer { window.endEditing(true); window.isHidden = true; window.rootViewController = nil; previous?.makeKey() }
        try await Task.sleep(for:.milliseconds(500))
        for (key,name) in [(LibraryCommand.searchShelf,"书架查找"),(.novelSearch,"在线搜书"),(.mangaSearch,"搜漫画")] {
            navigation.open(key)
            for _ in 0..<45 {
                try await Task.sleep(for:.milliseconds(100))
                if navigation.request == nil && host.view.descendants(of:UITextField.self).contains(where:\.isFirstResponder) { break }
            }
            try await Task.sleep(for:.milliseconds(420))
            XCTAssertNil(navigation.request)
            let field = try XCTUnwrap(host.view.descendants(of:UITextField.self).first(where:\.isFirstResponder),name)
            XCTAssertTrue(field.isEnabled)
            field.insertText("春江")
            XCTAssertEqual(field.text,"春江")
            try snapshot(window,"Mac 菜单-" + name)
            window.endEditing(true)
        }
        XCTAssertTrue(store.books.isEmpty)
    }
}
#endif
