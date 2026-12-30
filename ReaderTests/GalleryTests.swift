import XCTest
import SwiftUI
@testable import NovelReader

extension WindowTests {
    // Each view is hosted in a real scene. Only generated books are added to
    // the temporary test archive. Explicit sizes exercise a child content area
    // independently of the hardware used for the test.
    private func gallery<V: View>(_ view: V, _ title: String, _ store: LibraryStore,
                                  size: CGSize? = nil, dark: Bool = false,
                                  type: DynamicTypeSize = .large) async throws {
        let key = "gallery-" + UUID().uuidString
        let settings = try XCTUnwrap(UserDefaults(suiteName:key))
        defer { settings.removePersistentDomain(forName:key) }
        settings.set(false, forKey:"library.comics")
        let sample = view.defaultAppStorage(settings).environmentObject(store)
            .environmentObject(OnlineDownloadManager.shared).environmentObject(UpdateCenter())
            .environmentObject(AppUpdateChecker())
            .environment(\.replayGuide, { _ in })
            .preferredColorScheme(dark ? .dark : .light)
            .dynamicTypeSize(type)
            .tint(Color.pine)
        try await render(sample, name: title, size: size)
    }

    func testManagementGallery() async throws {
        let store = LibraryStore()
        try await gallery(FolderManager(), "分类管理", store)
        try await gallery(OnlineDownloadsView(), "小说下载", store)
        try await gallery(WebDAVSettingsView(), "同步设置", store)
        try await gallery(GuideView(), "帮助与教程", store)
        try await gallery(ReaderSettingsSheet(preferences: .constant(ReaderPreferences())), "小说排版", store)
        try await gallery(NavigationStack { DownloadPreferencesView() }, "下载正文", store)
        try await gallery(NavigationStack { AllMarksView() }, "全部笔记", store)
        try await gallery(NavigationStack { ImportHistory() }, "导入历史", store)
        try await gallery(NavigationStack { NovelSourcesView() }, "小说书源", store)
        try await gallery(NavigationStack {
            OnlineSearchView(searchRequest: .constant(nil), browse: { _ in })
        }, "搜索小说", store)
        XCTAssertNil(store.archive.webDAV)
        XCTAssertTrue(store.books.isEmpty)
    }

    func testComicGallery() async throws {
        let store = LibraryStore()
        let samples: [(MangaRoute,String)] = [
            (.browse,"搜索漫画"),(.sources,"漫画来源"),(.install,"漫画源导入"),
            (.offline,"漫画离线"),(.history,"漫画历史"),(.follow,"作者关注"),
            (.updates,"追更中心"),(.folders,"漫画分组")
        ]
        for (route, title) in samples {
            try await gallery(MangaFlow(root: route, close: {}), title, store)
        }
        XCTAssertTrue(store.archive.readingEvents.isEmpty)
    }

    func testNarrowViewsAndDynamicType() async throws {
        let store = LibraryStore()
        let message = String(repeating: "落霞与孤鹜齐飞，秋水共长天一色。\n", count: 85)
        store.archive.books = (0..<15).map { index in
            BookRecord(title: "溪山行旅图 · 第\(index + 1)辑" + (index % 2 == 0 ? "（插图增订纪念版，附校注与原文）" : ""),
                       author: "示例作者", fileType: .txt, chapters: [Chapter(title: "序言", content: message)])
        }
        let before = store.books.map(\.id)
        for (width,height) in [(475,600), (635,800), (683,1032), (960,600), (1180,770)] {
            let size = CGSize(width: width, height: height)
            #if targetEnvironment(macCatalyst)
            // Smaller split panes are validated on iPad. Catalyst has a
            // minimum window width enforced by its scene.
            if width < 660 { continue }
            #endif
            let key = "\(width)×\(height)"
            try await gallery(ReadingWorkspace(previewArea: .shelf), "缩放书架-" + key, store, size: size)
            try await gallery(MangaFlow(root: .sources, close: {}), "来源布局-" + key, store, size: size, dark: true)
        }
        for area in [AppleArea.shelf,.find,.stats,.profile] {
            try await gallery(ReadingWorkspace(previewArea: area), "大字-" + area.title, store, dark: true, type: .accessibility2)
        }
        try await gallery(GuideView(), "大字-帮助", store, dark: true, type: .accessibility2)
        let demo = ReadingGuide()
        demo.replay([.comics])
        try await gallery(ReadingWorkspace(previewArea: .shelf, previewGuide: demo), "大字-浮层", store,
                          dark: true, type: .accessibility2)
        XCTAssertEqual(store.books.map(\.id), before)
        XCTAssertTrue(store.archive.readingEvents.isEmpty)
    }
}
