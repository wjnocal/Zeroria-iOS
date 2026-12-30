import SwiftUI
import Combine

struct PlazaSearch: Identifiable {
    let id = UUID()
    let title: String
}

/// A new window starts from the last shelf. An existing window keeps its own
/// mode and filters, even when another one imports a book of a different type.
@MainActor final class ShelfSelection: ObservableObject {
    private let defaults: UserDefaults?
    @Published var comics: Bool {
        didSet { defaults?.set(comics,forKey:"library.comics") }
    }
    @Published var novelsFilter: String {
        didSet { defaults?.set(novelsFilter,forKey:"library.novel.filter") }
    }
    @Published var comicsFilter: String {
        didSet { defaults?.set(comicsFilter,forKey:"library.comic.filter") }
    }

    init(_ defaults: UserDefaults? = nil) {
        self.defaults = defaults
        comics = defaults?.bool(forKey:"library.comics") ?? false
        novelsFilter = defaults?.string(forKey:"library.novel.filter") ?? "全部"
        comicsFilter = defaults?.string(forKey:"library.comic.filter") ?? "全部"
    }

    func reveal(_ type: BookFileType) {
        comics = type == .comic
        if comics { comicsFilter = "全部" } else { novelsFilter = "全部" }
    }
}

/// A separate navigation context for each scene. All scenes may read the same
/// shelf, but a menu command or incoming document belongs to just one window.
@MainActor final class ReaderWindowState: ObservableObject {
    @Published var tab: Int
    @Published var request: ReaderRequest?
    @Published var panel: ReaderRequest?
    let shelf: ShelfSelection

    init(_ area: AppleArea = .shelf, defaults:UserDefaults? = nil) {
        tab = area.id
        shelf = ShelfSelection(defaults)
    }

    func open(_ action: LibraryCommand) {
        guard panel == nil else { return }
        let next = ReaderRequest(command:action)
        if let area = action.area {
            tab = area.id
            if case .show = action { request = nil } else { request = next }
        } else { panel = next }
    }

    func receive(_ url:URL, into library:LibraryStore) async -> BookFileType? {
        guard url.isFileURL, let inserted = await library.importBooks(from:[url]) else { return nil }
        shelf.reveal(inserted.fileType)
        tab = AppleArea.shelf.id
        request = nil
        return inserted.fileType
    }
}

struct ContentView: View {
    @StateObject private var window = ReaderWindowState(defaults:NovelReaderApp.visualPreferences)
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var updates: UpdateCenter
    @Environment(\.scenePhase) private var phase
    @State private var windowID = UUID()
    @State private var offer: BookUpdate?

    private var availableOffer: UUID? {
        guard phase == .active, window.panel == nil, updates.presentingWindow == nil else { return nil }
        return updates.offers.first?.id
    }

    var body: some View {
        // Register external file handling exactly once, on the SwiftUI scene.
        ReadingWorkspace(window:window)
            .onOpenURL { url in
                Task { _ = await window.receive(url,into:library) }
            }
            .onChange(of:availableOffer,initial:true) { _, next in
                if next != nil, offer == nil { offer = updates.beginOffer(in:windowID) }
            }
            .sheet(item:$offer,onDismiss:{ updates.endOffer(in:windowID,viewed:true) }) { book in
                UpdatePrompt(offer:book,library:library,updates:updates)
            }
            .onDisappear { updates.endOffer(in:windowID,viewed:false) }
    }
}

struct ReadingWorkspace: View {
    @EnvironmentObject private var library: LibraryStore
    @State private var plazaSearch: PlazaSearch?
    @ObservedObject private var window: ReaderWindowState
    @StateObject private var guide = ReadingGuide()
    private var displayedTab: Binding<Int> {
        Binding(get:{ guide.current?.area.id ?? window.tab },set:{ if guide.current == nil { window.tab = $0 } })
    }
    @StateObject private var releases = AppUpdateChecker()
    @Environment(\.scenePhase) private var phase
    @Environment(\.openURL) private var openURL
    @AppStorage("appRelease.auto") private var autoCheck = true
    @AppStorage("appearance") private var appearance = 0
    @State private var activeBook: UUID?
    @State private var manga: MangaRoute?
    private var isReading: Bool { activeBook != nil || manga != nil }

    init(window:ReaderWindowState) { self.window = window }
    #if DEBUG
    init(previewArea:AppleArea, previewGuide:ReadingGuide? = nil) {
        window = ReaderWindowState(previewArea)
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
        .environment(\.readerRequest, $window.request)
        .environment(\.desktopBook, $activeBook)
        .sheet(item:$window.panel) { item in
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
        .focusedSceneValue(\.libraryAction, SceneLibraryAction(enabled:!isReading && window.panel == nil && guide.current == nil, run:open))
        #endif
        .preferredColorScheme(appearance == 0 ? nil : appearance == 1 ? .light : .dark)
        .tint(Color.pine)
        .environmentObject(releases)
    }

    private func open(_ action: LibraryCommand) {
        guard !isReading, guide.current == nil else { return }
        window.open(action)
    }

    @ViewBuilder private func page(_ area: AppleArea) -> some View {
        switch area {
        case .shelf: LibraryView(selection:window.shelf) { window.tab = AppleArea.find.id }
        case .find: DiscoveryView(searchRequest:$plazaSearch)
        case .plaza:
            PlazaView { title in
                plazaSearch = PlazaSearch(title:title)
                window.tab = AppleArea.find.id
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
    }
}
