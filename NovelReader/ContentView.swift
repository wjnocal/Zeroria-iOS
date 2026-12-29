import SwiftUI

struct PlazaSearch: Identifiable {
    let id = UUID()
    let title: String
}

struct ContentView: View {
    @EnvironmentObject private var library: LibraryStore
    @State private var plazaSearch: PlazaSearch?
    @State private var tab = 0
    @StateObject private var releases = AppUpdateChecker()
    @Environment(\.scenePhase) private var phase
    @Environment(\.openURL) private var openURL
    @AppStorage("appRelease.auto") private var autoCheck = true
    @AppStorage("appearance") private var appearance = 0
    @State private var activeBook: UUID?
    @State private var manga: MangaRoute?
    private var isReading: Bool { activeBook != nil || manga != nil }
    var body: some View {
        ZStack {
            tabs
                .accessibilityHidden(isReading)
                .disabled(isReading)
            #if targetEnvironment(macCatalyst)
            if let manga {
                MangaFlow(root: manga) { self.manga = nil }
                    .background(Color.paper.ignoresSafeArea()).zIndex(2)
            }
            #endif
            if let activeBook {
                ReaderView(bookID: activeBook, onClose: { self.activeBook = nil })
                    .id(activeBook)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.paper.ignoresSafeArea())
                    .zIndex(2)
            }
        }
        .environment(\.desktopBook, $activeBook)
        .environment(\.openManga, { manga = $0 })
        #if !targetEnvironment(macCatalyst)
        .fullScreenCover(item: $manga) { route in
            MangaFlow(root: route) { manga = nil }
        }
        #endif
        #if targetEnvironment(macCatalyst)
        .frame(minWidth: 660, minHeight: 510)
        #endif
        .preferredColorScheme(appearance == 0 ? nil : appearance == 1 ? .light : .dark)
        .tint(Color.pine)
        .environmentObject(releases)
        .task(id: phase) {
            guard phase == .active, !ProcessInfo.processInfo.readerIsTesting else { return }
            await SourceCatalog.novels.refresh(automatic: true)
            await SourceCatalog.comics.refresh(automatic: true)
            await ComicImports.shared.refreshSubscriptions()
        }
    }

    private var tabs: some View {
        TabView(selection: $tab) {
            LibraryView { tab = 1 }
                .tabItem { Label("书架", systemImage: "books.vertical.fill") }.tag(0)
            DiscoveryView(searchRequest: $plazaSearch)
                .tabItem { Label("发现", systemImage: "safari.fill") }.tag(1)
            PlazaView { title in
                plazaSearch = PlazaSearch(title: title)
                tab = 1
            }
            .tabItem { Label("广场", systemImage: "square.grid.2x2.fill") }.tag(4)
            ReadingStatsView()
                .tabItem { Label("足迹", systemImage: "chart.bar.fill") }.tag(2)
            SettingsView()
                .tabItem { Label("我的", systemImage: "person.crop.circle.fill") }.tag(3)
        }
        .task(id: phase) {
            guard phase == .active else { return }
            if ProcessInfo.processInfo.readerIsTesting {
                #if DEBUG
                if ProcessInfo.processInfo.arguments.contains("-ReleaseFixture") {
                    releases.offer = AppRelease(tag_name: "v99.0", body: "测试更新说明", draft: false, prerelease: false)
                }
                #endif
                return
            }
            if autoCheck { await releases.check() }
        }
        .alert("发现新版本 \(releases.offer?.id ?? "")", isPresented: Binding(
            get: { releases.offer != nil }, set: { if !$0 { releases.offer = nil } }
        ), presenting: releases.offer) { release in
            Button("查看发布页") { openURL(release.page) }
            Button("忽略此版本") { UserDefaults.standard.set(release.id, forKey: "appRelease.ignored") }
            Button("稍后再说", role: .cancel) {}
        } message: { release in
            Text(String((release.body ?? "").prefix(480)))
        }
        .onOpenURL { url in
            guard url.isFileURL else { return }
            tab = 0
            Task {
                let first = library.books.first?.id
                await library.importBooks(from: [url])
                if let book = library.books.first, book.id != first {
                    let comic = book.fileType == .comic
                    UserDefaults.standard.set(comic, forKey: "library.comics")
                    UserDefaults.standard.set("全部", forKey: comic ? "library.comic.filter" : "library.novel.filter")
                }
            }
        }
    }
}
