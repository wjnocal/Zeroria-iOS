import SwiftUI
import Combine

@MainActor final class MangaSearchModel: ObservableObject {
    @Published var results = [MangaWork]()
    @Published var failures = [String: String]()
    @Published var cursors = [String: String]()
    @Published var loading = false
    @Published var suggestions = [String]()
    @Published var attempted = false
    private var pages = [String: Int]()
    private var attempt = UUID()
    private var running: Task<Void, Never>?
    private var lastQuery: MangaQuery?

    func load(_ query: MangaQuery, providers: [MangaProvider], more: Bool = false, retry: String? = nil) {
        running?.cancel()
        let token = UUID()
        attempt = token
        if !more && retry == nil {
            results = []; failures = [:]; cursors = [:]; pages = [:]; suggestions = []
            lastQuery = query
        }
        let current = lastQuery ?? query
        let sources = providers.filter { source in
            source.enabled && (retry == nil || source.id == retry) && (!more || cursors[source.id] != nil)
        }
        attempted = true
        loading = !sources.isEmpty
        guard loading else { return }
        running = Task { [weak self] in
            await withTaskGroup(of: (String, Int, Result<MangaResults, Error>).self) { group in
                for source in sources {
                    var request = current
                    request.page = self?.pages[source.id] ?? 0
                    request.cursor = self?.cursors[source.id] ?? ""
                    let value = request
                    group.addTask {
                        do { return try await (source.id, value.page, .success(source.find(value))) }
                        catch { return (source.id, value.page, .failure(error)) }
                    }
                }
                for await (id, page, result) in group {
                    guard !Task.isCancelled, let self, self.attempt == token else { group.cancelAll(); return }
                    switch result {
                    case .success(let batch):
                        var known = Set(self.results.map(\.id))
                        let extra = batch.works.filter { known.insert($0.id).inserted }
                        self.results.append(contentsOf: extra)
                        self.suggestions = Array((self.suggestions + batch.suggestions).prefix(24))
                        self.failures[id] = nil
                        self.cursors[id] = page > 0 && extra.isEmpty ? nil : batch.next
                        self.pages[id] = page + 1
                    case .failure(let error): self.failures[id] = error.localizedDescription
                    }
                }
            }
            if let self, self.attempt == token { self.loading = false }
        }
    }

    func cancel(clear: Bool = false) {
        running?.cancel()
        attempt = UUID()
        loading = false
        if clear { results = []; cursors = [:]; failures = [:]; attempted = false; suggestions = [] }
    }
}

struct MangaSearchView: View {
    @Environment(\.guideFocus) private var guide
    @ObservedObject private var store = MangaLibrary.shared
    @StateObject private var model = MangaSearchModel()
    @Environment(\.openManga) private var open
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.dynamicTypeSize) private var typeSize
    @AppStorage("manga.source") private var recent = "mangadex"
    @AppStorage("manga.columns") private var columns = 2
    @State private var source: String
    @State private var query: MangaQuery
    @State private var sort = "默认"
    @State private var localFilter = "全部文字"
    @State private var selection: MangaWork?
    @State private var active = false
    @Environment(\.readerRequest) private var incoming
    @FocusState private var editing: Bool
    let embedded: Bool

    init(source: String = "", query: MangaQuery = MangaQuery(), embedded: Bool = false) {
        _source = State(initialValue: source)
        _query = State(initialValue: query)
        self.embedded = embedded
    }

    private var pixiv: Bool { source == "pixiv" }
    private var fixed: Bool { !query.artist.isEmpty || !query.series.isEmpty || !query.related.isEmpty }
    private var eligible: [MangaProvider] { store.providers.filter { $0.enabled && $0.library?.type != .kavita } }
    private var providers: [MangaProvider] {
        source == "combined" ? eligible.filter { $0.canAggregate && $0.aggregate } : eligible.filter { $0.id == source }
    }
    private var needsText: Bool { source == "combined" || providers.first?.mapped != nil }
    private var display: [MangaWork] {
        let matches = model.results.filter { work in
            guard store.visible(work) else { return false }
            if localFilter == "含中文" { return !work.displayTitle.mangaChinese.isEmpty }
            if localFilter == "仅插画" { return work.status == "插画" }
            if localFilter == "有中文章" { return work.languages.contains { $0.hasPrefix("zh") } }
            return true
        }
        if sort == "最新投稿" { return matches.sorted { (Int($0.key) ?? 0) > (Int($1.key) ?? 0) } }
        if sort == "浏览量" { return matches.sorted { $0.views > $1.views } }
        if source == "combined" { return matches.sorted { $0.signature < $1.signature } }
        return matches
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if !fixed {
                        searchBar.id("top").guideSpot(.preview)
                        sources.guideSpot(.pixiv)
                        if !needsText { filters }
                        if editing || !model.attempted { suggestions }
                    } else { Text(!query.series.isEmpty ? "系列目录" : !query.artist.isEmpty ? "画师作品" : "相似作品").readingTitle(23) }
                    results
                }.padding(.horizontal, 18).padding(.top, 8).padding(.bottom, 30).frame(maxWidth: 1220)
                    .frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: source) { _, _ in proxy.scrollTo("top", anchor: .top) }
            .background(Color.paper.ignoresSafeArea())
        }
        .onAppear {
            guard !active, guide == nil else { return }
            active = true
            if source.isEmpty { source = eligible.contains(where: { $0.id == recent }) ? recent : eligible.first?.id ?? "" }
            if !ProcessInfo.processInfo.readerIsTesting || ProcessInfo.processInfo.arguments.contains("-MangaFixture") {
                if !needsText || !query.text.isEmpty { search() }
            }
        }
        .onChange(of:guide?.step) { _, step in
            if step == nil && !active && !ProcessInfo.processInfo.readerIsTesting {
                active = true
                if !needsText || !query.text.isEmpty { search() }
            }
        }
        .onDisappear { model.cancel(); if model.results.isEmpty { active = false } }
        .onChange(of: store.providers.map { "\($0.id):\($0.enabled):\($0.aggregate):\($0.revision)" }) { _, _ in
            if source != "combined" && !eligible.contains(where: { $0.id == source }) {
                switchSource(eligible.first?.id ?? "")
            } else if active && model.attempted { search() }
        }
        .sheet(item: $selection) { item in
            NavigationStack {
                ScrollView {
                    VStack(spacing: 12) {
                        MangaCover(item: item, pixels: 680).aspectRatio(0.72, contentMode: .fit).frame(maxHeight: 300)
                        Text(item.displayTitle).font(.headline)
                        Text(item.displaySummary).font(.callout).lineLimit(10)
                        Button("前往详情") { selection = nil; open(.work(item)) }.buttonStyle(.borderedProminent)
                    }.padding()
                }.navigationTitle("作品预览").navigationBarTitleDisplayMode(.inline)
                    .toolbar { Button("完成") { selection = nil } }
            }.presentationDetents([.medium, .large])
        }
    }

    private var searchBar: some View {
        HStack(spacing: 8) {
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField(pixiv ? "标签、作品 ID 或链接" : "搜索漫画作品", text: $query.text)
                    .focused($editing)
                    .task(id:incoming.wrappedValue?.id) {
                        guard incoming.wrappedValue?.command == .mangaSearch else { return }
                        incoming.wrappedValue = nil
                        editing = true
                    }
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .submitLabel(.search).onSubmit { search() }.accessibilityIdentifier("comic.query")
                if !query.text.isEmpty {
                    Button("清空输入", systemImage: "xmark.circle.fill") { query.text = "" }.labelStyle(.iconOnly).foregroundStyle(.secondary)
                }
            }.padding(.horizontal, 13).frame(minHeight: 46).crystal(Capsule())
            Button("搜索") { search() }.font(.subheadline.bold()).frame(minHeight: 44).accessibilityIdentifier("comic.submit")
            Menu {
                Button("漫画源管理", systemImage: "slider.horizontal.3") { open(.sources) }
                Button("更新与导入", systemImage: "arrow.down.doc") { open(.install) }
                Picker("每行显示", selection: $columns) { Text("两列").tag(2); Text("三列").tag(3) }
                Picker("筛选", selection: $localFilter) {
                    Text("全部文字").tag("全部文字"); Text("含中文").tag("含中文")
                    if pixiv { Text("仅插画").tag("仅插画") }
                    else { Text("有中文章").tag("有中文章") }
                }
                if pixiv {
                    Toggle("搜标题和简介", isOn: $query.byTitle)
                    Picker("已加载作品排序", selection: $sort) {
                        ForEach(["默认","最新投稿","浏览量"], id: \.self) { Text($0) }
                    }
                    Button("按画师 ID 查找", systemImage: "person.crop.circle") {
                        if let id = Pixiv.workID(query.text, type: "users") { open(.search("pixiv", MangaQuery(artist: id))) }
                        else { store.error = "请先在搜索框输入画师 ID 或主页链接" }
                    }
                    Button("关注与动态", systemImage: "person.2") { open(.follow) }
                    Link("Pixiv 原站", destination: URL(string: Pixiv.root)!)
                }
                Button("收藏与浏览", systemImage: "clock") { open(.history) }
                Button("清空搜索记录", systemImage: "trash", role: .destructive) {
                    var terms = store.state.searches; terms[source] = []; store.set(\.searches, terms)
                }
            } label: { Image(systemName: "ellipsis").font(.title3).frame(width: 40, height: 44) }
                .accessibilityLabel("漫画搜索更多")
        }
    }

    private var sources: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 7) {
                ForEach(eligible) { item in
                    Button { switchSource(item.id) } label: { Text(item.name).comicChip(source == item.id) }
                        .accessibilityIdentifier("comic.source." + item.id)
                }
                Button { switchSource("combined") } label: { Text("聚合").comicChip(source == "combined") }
                Button("管理来源", systemImage: "plus") { open(.sources) }.comicChip(false)
            }
        }
    }

    @ViewBuilder private var filters: some View {
        if pixiv {
            Picker("作品类型", selection: $query.illustration) {
                Text("漫画").tag(false); Text("插画").tag(true)
            }.pickerStyle(.segmented).onChange(of: query.illustration) { _, _ in search() }
        }
        HStack {
            if pixiv || source == "mangadex" {
                let names = pixiv ? ["推荐","日榜","周榜","月榜","新作"] : ["推荐","排行","更新"]
                let feeds = pixiv ? ["recommended","daily","weekly","monthly","latest"] : ["recommended","rank","latest"]
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 18) {
                        ForEach(names.indices, id: \.self) { i in
                            Button {
                                query.feed = feeds[i]; query.text = ""; search()
                            } label: {
                                Text(names[i]).font(.subheadline.weight(.semibold))
                                    .foregroundStyle(query.feed == feeds[i] && query.text.isEmpty ? Color.pine : .secondary)
                                    .frame(minHeight: 40)
                                    .overlay(alignment: .bottom) {
                                        if query.feed == feeds[i] && query.text.isEmpty { Capsule().fill(Color.pine).frame(height: 3) }
                                    }
                            }
                        }
                    }
                }
            }
            if source == "mangadex" {
                Picker("章节语言", selection: $query.language) {
                    ForEach(MangaLanguages.options, id: \.self) { lang in Text(MangaLanguages.label(lang)).tag(lang) }
                }.pickerStyle(.menu).onChange(of: query.language) { _, _ in search() }
            }
        }
    }

    @ViewBuilder private var suggestions: some View {
        let local = store.state.searches[source] ?? []
        let terms = local + model.suggestions + (pixiv ? ["猫","风景","風景","漫画","オリジナル","水彩","日常","星空"] : [])
        if !terms.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack {
                    ForEach(Array(terms.prefix(32).enumerated()), id: \.offset) { _, term in
                        Button { query.text = term; search() } label: { Text(term).font(.caption).comicChip(false) }
                    }
                }
            }
        }
    }

    @ViewBuilder private var results: some View {
        if providers.isEmpty {
            ComicMessage(message: source == "combined" ? "请在漫画源管理中为需要的来源单独开启聚合搜索" : "请先启用漫画源")
            Button("管理漫画源") { open(.sources) }.buttonStyle(.bordered)
        } else if needsText && !model.attempted {
            ComicMessage(message: "输入作品名，开始搜索")
        }
        ForEach(model.failures.keys.sorted(), id: \.self) { id in
            HStack {
                Text((store.provider(id)?.name ?? "来源") + " · " + (model.failures[id] ?? "")).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("重试") { model.load(query, providers: providers, retry: id) }.disabled(model.loading)
            }.padding(12).background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12))
        }
        let items = display
        if !items.isEmpty {
            let width: CGFloat = columns == 3 ? 104 : 150
            LazyVGrid(columns: [GridItem(.adaptive(minimum: typeSize.isAccessibilitySize ? 280 : width, maximum: typeSize.isAccessibilitySize ? 550 : 218), spacing: 12, alignment: .top)], spacing: 20) {
                ForEach(items) { work in
                    Button { open(.work(work)) } label: {
                        MangaCard(item: work, badge: source == "combined" ? store.provider(work.source)?.name ?? "" :
                                    work.pageCount > 1 ? "\(work.pageCount) 页" : work.languages.contains(where: { $0.hasPrefix("zh") }) ? "有中文" : "")
                    }.buttonStyle(PressBook()).accessibilityIdentifier("comic.work." + work.id)
                        .contextMenu {
                            Button("预览", systemImage: "eye") { selection = work }
                            Button("详情与收藏", systemImage: "star") { open(.work(work)) }
                            if work.isPixiv {
                                Button("屏蔽作品", role: .destructive) { store.set(\.ignored, store.state.ignored.union([work.id])) }
                                if !work.creator.isEmpty {
                                    Button("屏蔽画师", role: .destructive) { store.set(\.hiddenCreators, store.state.hiddenCreators.union([work.creator])) }
                                }
                            }
                        }
                }
            }
        } else if model.attempted && !model.loading && model.failures.isEmpty && !providers.isEmpty {
            ComicMessage(message: "没有符合筛选条件的作品，可更换语言或关键词")
        }
        if model.loading {
            HStack { Spacer(); ProgressView(); Button("停止") { model.cancel() }; Spacer() }.padding(.vertical, 22)
        } else if !model.cursors.isEmpty {
            Button("加载更多") { model.load(query, providers: providers, more: true) }
                .frame(maxWidth: .infinity).buttonStyle(.bordered)
        }
    }

    private func switchSource(_ id: String) {
        guard id != source else { return }
        withAnimation(reduced ? nil : .snappy) { source = id; localFilter = "全部文字"; sort = "默认" }
        query.feed = "recommended"
        query.illustration = false
        query.byTitle = false
        // Changing providers must not send the previous search to a new service.
        query.text = ""
        model.cancel(clear: true)
        if id != "combined" { recent = id }
        if !needsText, !ProcessInfo.processInfo.readerIsTesting { search() }
    }
    private func search() {
        editing = false
        query.text = query.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if needsText && query.text.isEmpty { model.cancel(clear: true); return }
        store.searchTerm(query.text, source: source)
        model.load(query, providers: providers)
    }
}

enum MangaLanguages {
    static let options = ["zh","zh-hk","en","ja","all"]
    static func label(_ code: String) -> String {
        ["zh":"简体优先","zh-hk":"繁体优先","en":"英文","ja":"日文","all":"全部版本"][code] ?? code
    }
}
