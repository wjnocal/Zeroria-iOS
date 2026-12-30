import SwiftUI

struct PlazaSearch: Identifiable {
    let id = UUID()
    let title: String
}

struct ContentView: View {
    @EnvironmentObject private var library: LibraryStore
    @State private var plazaSearch: PlazaSearch?
    @State private var tab = 0
    @StateObject private var guide = ReadingGuide()
    private var displayedTab: Binding<Int> {
        Binding(get:{ guide.current?.area.id ?? tab },set:{ if guide.current == nil { tab = $0 } })
    }
    @State private var request: ReaderRequest?
    @State private var panel: ReaderRequest?
    @StateObject private var releases = AppUpdateChecker()
    @Environment(\.scenePhase) private var phase
    @Environment(\.openURL) private var openURL
    @AppStorage("appRelease.auto") private var autoCheck = true
    @AppStorage("appearance") private var appearance = 0
    @State private var activeBook: UUID?
    @State private var manga: MangaRoute?
    private var isReading: Bool { activeBook != nil || manga != nil }

    init() {}
    #if DEBUG
    init(previewArea:AppleArea, previewGuide:ReadingGuide? = nil) {
        _tab = State(initialValue:previewArea.id)
        if let previewGuide { _guide = StateObject(wrappedValue:previewGuide) }
    }
    #endif
    var body: some View {
        ZStack {
            tabs
                .accessibilityHidden(isReading || guide.current != nil)
                .disabled(isReading || guide.current != nil)
                .overlay {
                    if guide.replaying, let step = guide.current, GuideStep.reader.contains(step) || GuideStep.pictures.contains(step) {
                        GuideReaderSample(pictures:GuideStep.pictures.contains(step))
                    }
                }
                .guided(by:guide)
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
        .task { guide.launch(library) }
        .environment(\.replayGuide,{ slides in
            Task { @MainActor in
                try? await Task.sleep(for:.milliseconds(380))
                if !isReading { guide.replay(slides) }
            }
        })
        .environment(\.runLibraryCommand,open)
        .environment(\.readerRequest, $request)
        .environment(\.desktopBook, $activeBook)
        .sheet(item:$panel) { item in
            switch item.command {
            case .cloud: CloudSheet()
            case .downloads: OnlineDownloadsView()
            case .help: GuideView()
            default: EmptyView()
            }
        }
        .environment(\.openManga, { manga = $0 })
        #if !targetEnvironment(macCatalyst)
        .fullScreenCover(item: $manga) { route in
            MangaFlow(root: route) { manga = nil }
        }
        #endif
        #if targetEnvironment(macCatalyst)
        .frame(minWidth: 660, minHeight: 510)
        .focusedSceneValue(\.libraryAction, SceneLibraryAction(enabled:!isReading && panel == nil && guide.current == nil, run:open))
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

    private func open(_ action: LibraryCommand) {
        guard !isReading, panel == nil, guide.current == nil else { return }
        let next = ReaderRequest(command:action)
        if let area = action.area {
            tab = area.id
            if case .show = action { request = nil } else { request = next }
        } else { panel = next }
    }

    @ViewBuilder private func page(_ area: AppleArea) -> some View {
        switch area {
        case .shelf: LibraryView { tab = 1 }
        case .find: DiscoveryView(searchRequest:$plazaSearch)
        case .plaza:
            PlazaView { title in
                plazaSearch = PlazaSearch(title:title)
                tab = 1
            }
        case .stats: ReadingStatsView()
        case .profile: SettingsView()
        }
    }

    @ViewBuilder private var shell: some View {
        #if targetEnvironment(macCatalyst)
        DesktopLibrary(tab:displayedTab,open:open) { area in page(area) }
        #else
        if #available(iOS 18, *), ReaderWidth.largeDevice {
            TabView(selection:displayedTab) {
                ForEach(AppleArea.allCases) { area in
                    Tab(area.title,systemImage:area.symbol,value:area.id) {
                        page(area).environment(\.areaActive,displayedTab.wrappedValue == area.id)
                    }
                }
            }.tabViewStyle(.sidebarAdaptable)
        } else {
            TabView(selection:displayedTab) {
                ForEach(AppleArea.allCases) { area in
                    page(area).environment(\.areaActive,displayedTab.wrappedValue == area.id)
                        .tabItem { Label(area.title,systemImage:area.symbol + ".fill") }.tag(area.id)
                }
            }
        }
        #endif
    }

    private var tabs: some View {
        shell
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
            if autoCheck, guide.current == nil { await releases.check() }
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
