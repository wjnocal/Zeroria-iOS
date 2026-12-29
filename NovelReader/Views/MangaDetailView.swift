import SwiftUI

struct MangaDetailView: View {
    let work: MangaWork
    var resume = false
    @ObservedObject private var store = MangaLibrary.shared
    @ObservedObject private var offline = MangaOffline.shared
    @Environment(\.openManga) private var open
    @Environment(\.readManga) private var read
    @Environment(\.dynamicTypeSize) private var type
    @AppStorage("manga.script") private var script = "原文"
    @AppStorage("manga.grid") private var grid = false
    @State private var loaded: MangaFavorite?
    @State private var snapshot: MangaProvider?
    @State private var pending: MangaDetails?
    @State private var language = "zh"
    @State private var group = ""
    @State private var reverse = false
    @State private var original = false
    @State private var fullIntro = false
    @State private var refreshing = false
    @State private var started = false
    @State private var retry = 0
    @State private var didResume = false
    @State private var failure = ""
    @State private var feedback = ""
    @State private var error: String?
    @State private var saving = false
    @State private var translate = false
    @State private var validating = false
    @State private var unstar = false
    @State private var metadataBusy = false

    private var current: MangaFavorite? { store.item(work.id) ?? loaded }
    private var favorite: Bool { store.state.books[work.id] != nil }
    private var item: MangaWork { loaded?.work ?? current?.work ?? work }
    private var provider: MangaProvider? { store.provider(work.source) }
    private var issues: [MangaIssue] {
        let list = loaded?.issues ?? current?.issues ?? []
        return item.isDex ? MangaIssue.prefer(list, language: language, group: group) : list
    }
    private var title: String {
        if original { return item.title }
        if !item.zhTitle.isEmpty { return convert(item.zhTitle) }
        if let text = metadata?.title, !text.isEmpty { return convert(text) }
        if let text = translation?.title, !text.isEmpty { return convert(text) + " · 机译" }
        return convert(item.title)
    }
    private var translation: MangaMetadata? { store.state.translations[work.id] }
    private var metadata: MangaMetadata? {
        guard store.state.bangumi, !store.state.excluded.contains(work.id) else { return nil }
        return store.state.metadata[work.id]
    }
    private var summary: String {
        if original { return item.summary }
        if !item.zhSummary.isEmpty { return convert(item.zhSummary) }
        if let description = metadata?.summary, !description.isEmpty { return convert(description) }
        if let text = translation?.summary, !text.isEmpty { return "机译 · " + convert(text) }
        return convert(item.summary)
    }
    private func convert(_ text: String) -> String {
        guard !text.isEmpty, script != "原文" else { return text }
        return text.applyingTransform(StringTransform(rawValue: script == "简体" ? "Traditional-Simplified" : "Simplified-Traditional"), reverse: false) ?? text
    }
    private var resumeIssue: MangaIssue? {
        guard let entry = current else { return nil }
        return entry.issues.first(where: { $0.id == entry.current && !$0.unavailable }) ?? issues.first(where: { !$0.unavailable })
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                hero
                if !summary.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(summary).font(.callout).lineSpacing(5).lineLimit(fullIntro ? nil : 4).textSelection(.enabled)
                        HStack {
                            if summary.utf16.count > 90 { Button(fullIntro ? "收起" : "展开简介") { fullIntro.toggle() } }
                            Spacer()
                            if !item.zhTitle.isEmpty || !item.zhSummary.isEmpty || metadata != nil || translation != nil {
                                Button(original ? "看中文" : "看原文") { original.toggle() }
                            }
                        }.font(.caption)
                    }
                }
                if !item.tags.isEmpty { tags }
                if work.isPixiv { pixiv }
                if !failure.isEmpty {
                    HStack {
                        Text(failure).font(.footnote).foregroundStyle(.secondary)
                        Spacer()
                        Button("重试") { retry += 1 }.disabled(refreshing)
                    }.padding().background(.thinMaterial, in: RoundedRectangle(cornerRadius: 16))
                }
                if pending != nil { Button("核对目录变化") { validating = true }.buttonStyle(.bordered) }
                if !feedback.isEmpty { Text(feedback).font(.footnote).foregroundStyle(.secondary) }
                if refreshing { ProgressView("正在读取详情和目录…").frame(maxWidth: .infinity) }
                if loaded != nil || current != nil { directory }
            }.padding(20).frame(maxWidth: 1024).frame(maxWidth: .infinity)
        }.background(Color.paper.ignoresSafeArea())
        .navigationTitle(provider?.name ?? "作品详情")
        .toolbar { ToolbarItem(placement: .primaryAction) { more } }
        .task(id: retry) { await refresh() }
        .onChange(of: group) { _, value in store.edit(work.id) { $0.group = value } }
        .alert("目录发生变化", isPresented: $validating) {
            Button("保留原目录", role: .cancel) {
                pending = nil
                language = current?.language ?? language
                group = current?.group ?? ""
            }
            Button("使用新目录") { if let pending { apply(pending, allowRemoval: true) } }
        } message: { Text("有旧章节已不可读或所选语言不同。采用新目录后按章节编号保留进度，不按页序覆盖历史记录。") }
        .alert("移出漫画书架？", isPresented: $unstar) {
            Button("移出", role: .destructive) { store.forget(work.id) }
            Button("取消", role: .cancel) {}
        } message: { Text("本机离线内容可在离线管理中单独清理。") }
        .alert("作品提示", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("知道了") { error = nil }
        } message: { Text(error ?? "") }
        .confirmationDialog("确认把本作品的公开\(item.isDex ? "简介" : "标题、简介和标签")发给你配置的翻译服务？",
                            isPresented: $translate, titleVisibility: .visible) {
            Button("翻译资料") { Task { await translateNow() } }
            Button("取消", role: .cancel) {}
        }
        .sheet(isPresented: $saving) {
            if let current, let provider { OfflinePicker(book: current, source: provider) }
        }
    }

    private var hero: some View {
        let layout = type.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 14)) : AnyLayout(HStackLayout(alignment: .top, spacing: 17))
        return layout {
            MangaCover(item: item, pixels: 720).aspectRatio(0.72, contentMode: .fit)
                .frame(minWidth: 94, maxWidth: type.isAccessibilitySize ? 128 : 162)
                .shadow(color: .black.opacity(0.13), radius: 8, y: 5)
            VStack(alignment: .leading, spacing: 9) {
                Text(title).readingTitle(23).lineLimit(4).minimumScaleFactor(0.77)
                if item.isPixiv && !item.creator.isEmpty {
                    Button(item.author, systemImage: "person.crop.circle") { open(.search("pixiv", MangaQuery(artist: item.creator))) }
                } else if !item.author.isEmpty { Text(item.author).font(.subheadline).foregroundStyle(.secondary) }
                HStack(spacing: 6) {
                    Text([item.status,item.year].filter { !$0.isEmpty }.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
                    if let meta = metadata, let url = meta.web { Link("Bangumi " + meta.score, destination: url).font(.caption) }
                }
                if let resumeIssue {
                    Button {
                        start(resumeIssue)
                    } label: {
                        Text(current?.current.isEmpty != false ? "开始阅读" : "继续阅读").fontWeight(.semibold).frame(maxWidth: .infinity)
                    }.buttonStyle(.borderedProminent).accessibilityIdentifier("comic.start")
                }
                Button {
                    if favorite { unstar = true }
                    else if let entry = current, !entry.readable.isEmpty { store.put(entry, collect: true) }
                } label: {
                    Label(favorite ? "已收藏" : "收藏到书架", systemImage: favorite ? "star.fill" : "star").frame(maxWidth: .infinity)
                }.disabled(!favorite && current?.readable.isEmpty != false).buttonStyle(.bordered).accessibilityIdentifier("comic.collect")
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var tags: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack {
                ForEach(Array(item.tags.enumerated()), id: \.offset) { index, tag in
                    let name = original ? tag : item.tagNames[tag] ?? translation?.tags[safe: index] ?? tag
                    Button { open(.search(item.source, MangaQuery(text: tag, language: language, illustration: item.status == "插画"))) }
                        label: { Text("#" + convert(name)).comicChip(false) }
                }
            }
        }
    }
    private var pixiv: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack {
                if !item.creator.isEmpty {
                    let following = store.state.following.contains { $0.id == item.creator }
                    Button(following ? "已关注画师" : "关注画师") {
                        var updated = store.state.following.filter { $0.id != item.creator }
                        if !following { updated.insert(MangaCreator(id: item.creator, name: item.author), at: 0) }
                        store.set(\.following, updated)
                    }
                }
                if !item.series.isEmpty {
                    Button("系列目录") { open(.search("pixiv", MangaQuery(series: item.series))) }
                }
                if !item.previous.isEmpty { Button("上一篇") { sibling(item.previous) } }
                if !item.next.isEmpty { Button("下一篇") { sibling(item.next) } }
                Button("相似作品") { open(.search("pixiv", MangaQuery(related: item.key))) }
            }.buttonStyle(.bordered)
        }
    }
    private func sibling(_ id: String) { open(.work(MangaWork(source: "pixiv", key: id, title: item.seriesTitle))) }

    private var more: some View {
        Menu {
            if let url = item.web, permittedWeb(url) { Link("查看原站", destination: url) }
            Button("重新读取目录", systemImage: "arrow.clockwise") { retry += 1 }
            if let episode = resumeIssue {
                Button("验证首图", systemImage: "photo") { Task { await verify(episode) } }
            }
            if favorite, item.canSaveOffline, provider?.enabled == true {
                Button("管理离线阅读", systemImage: "arrow.down.circle") { saving = true }
            }
            if favorite {
                Button(current?.following == true ? "关闭追更" : "开启追更") { store.edit(work.id) { $0.following.toggle() } }
                Menu("移动到收藏夹") {
                    ForEach(["未分类"] + store.state.groups, id: \.self) { name in Button(name) { store.edit(work.id) { $0.category = name } } }
                    Button("管理收藏夹") { open(.folders) }
                }
            }
            if item.isDex && store.state.bangumi {
                let off = store.state.excluded.contains(item.id)
                Button(off ? "启用条目补全" : "对此书关闭补全") {
                    var set = store.state.excluded
                    if off { set.remove(item.id) } else { set.insert(item.id) }
                    store.set(\.excluded, set)
                    if off { retry += 1 }
                }
            }
            if item.isPixiv || (item.isDex && item.zhSummary.isEmpty && !item.summary.isEmpty) {
                Button("翻译资料", systemImage: "character.book.closed") { translate = true }.disabled(metadataBusy)
            }
        } label: { Image(systemName: "ellipsis.circle") }.accessibilityLabel("作品更多")
    }
    private func permittedWeb(_ url: URL) -> Bool {
        guard let host = try? RuleDomain.origin(url) else { return false }
        if item.isDex { return host == "mangadex.org" }
        if item.isPixiv { return host == "www.pixiv.net" }
        return host == provider?.mapped?.rule.host
    }

    private var directory: some View {
        let contents = issues
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("目录").readingTitle(21)
                Text("\(contents.filter { !$0.unavailable }.count) 话可读").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button(reverse ? "正序" : "倒序", systemImage: "arrow.up.arrow.down") { reverse.toggle() }
                Button(grid ? "列表" : "网格", systemImage: grid ? "list.bullet" : "square.grid.2x2") { grid.toggle() }.labelStyle(.iconOnly)
            }
            if item.isDex {
                HStack {
                    Picker("语言", selection: Binding(get: { language }, set: { value in
                        guard language != value else { return }
                        language = value
                        group = ""
                        retry += 1
                    })) {
                        ForEach(MangaLanguages.options, id: \.self) { Text(MangaLanguages.label($0)).tag($0) }
                    }.pickerStyle(.menu)
                    let groups = Set((loaded?.issues ?? []).map(\.group).filter { !$0.isEmpty })
                    if !groups.isEmpty {
                        Picker("汉化组", selection: $group) {
                            Text("不限汉化组").tag("")
                            ForEach(groups.sorted(), id: \.self) { Text($0).tag($0) }
                        }.pickerStyle(.menu)
                    }
                }
            }
            if contents.isEmpty && !refreshing { ComicMessage(message: MangaError.empty.localizedDescription) }
            LazyVGrid(columns: grid && !type.isAccessibilitySize ? [.init(.adaptive(minimum: 138))] : [.init(.flexible())], spacing: 9) {
                ForEach(reverse ? Array(contents.reversed()) : contents) { issue in
                    Button { start(issue) } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                if current?.current == issue.id { Image(systemName: "bookmark.fill").foregroundStyle(Color.seal) }
                                Text(convert(issue.label)).font(.subheadline.weight(.medium)).lineLimit(2)
                                Spacer(minLength: 2)
                                if issue.unavailable { Image(systemName: "lock") }
                                else if offline.job(item, issue: issue)?.status == .completed { Image(systemName: "checkmark.circle.fill") }
                            }
                            let hint = [issue.language, issue.group, issue.pages > 0 ? "\(issue.pages) 页" : "",
                                        issue.unavailable ? "原站限定" : ""].filter { !$0.isEmpty }.joined(separator: " · ")
                            if !hint.isEmpty { Text(hint).font(.caption).foregroundStyle(.secondary).lineLimit(2) }
                        }.padding(12).frame(maxWidth: .infinity, minHeight: 50, alignment: .leading)
                            .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 13))
                    }.buttonStyle(PressBook()).disabled(issue.unavailable)
                }
            }
        }
    }


    private func start(_ issue: MangaIssue) {
        guard var book = current, !issue.unavailable else { return }
        let local = offline.job(item, issue: issue)
        if local?.status != .completed && provider?.enabled != true {
            error = provider == nil ? MangaError.missing.localizedDescription : MangaError.disabled.localizedDescription
            return
        }
        if pending == nil && !refreshing {
            book.group = group
            book.language = loaded?.language ?? book.language
        }
        let source = snapshot ?? provider
        read(ComicOpening(item: book, issue: issue, provider: source, offline: local))
    }

    private func refresh() async {
        if !started {
            language = current?.language ?? (work.isDex && !work.languages.isEmpty && !work.languages.contains(where: { $0.hasPrefix("zh") }) ? "en" : "zh")
            group = current?.group ?? ""
            started = true
        }
        if resume && !didResume, let issue = resumeIssue {
            didResume = true
            start(issue)
            return
        }
        guard let provider else { failure = MangaError.missing.localizedDescription; return }
        guard provider.enabled else { failure = MangaError.disabled.localizedDescription; return }
        let requested = language
        refreshing = true; failure = ""; pending = nil; feedback = ""
        defer { if !Task.isCancelled { refreshing = false } }
        do {
            let details = try await provider.details(work.key, language: requested)
            guard !Task.isCancelled, requested == language, self.provider?.enabled == true else { return }
            guard self.provider?.revision == provider.revision else { throw MangaError.changed }
            snapshot = provider
            apply(details, allowRemoval: false)
            if store.state.bangumi, item.isDex, !store.state.excluded.contains(item.id), metadata == nil {
                if let info = try? await MangaEnrichment(http: .live).bangumi(details.work),
                   !Task.isCancelled, store.state.bangumi, !store.state.excluded.contains(item.id) {
                    var cache = store.state.metadata; cache[work.id] = info; store.set(\.metadata, cache)
                }
            }
        } catch { if !Task.isCancelled { failure = error.localizedDescription } }
    }
    private func apply(_ detail: MangaDetails, allowRemoval: Bool) {
        var next = current ?? MangaFavorite(work: detail.work, issues: [])
        if detail.issues.isEmpty || !detail.issues.contains(where: { !$0.unavailable }) {
            if current == nil { loaded = MangaFavorite(work: detail.work, issues: detail.issues, language: language) }
            failure = MangaError.empty.localizedDescription
            return
        }
        do {
            try next.accept(detail, allowRemoval: allowRemoval)
            next.language = language; next.group = group
            loaded = next
            if favorite {
                if store.state.missing.contains(work.id) { store.set(\.missing, store.state.missing.subtracting([work.id])) }
                store.put(next)
            } else if store.item(work.id) != nil { store.put(next) }
            pending = nil; failure = ""
            if resume && !didResume, let issue = resumeIssue { didResume = true; start(issue) }
        } catch MangaError.changed {
            pending = detail
            failure = "目录发生变化，仍保留已存版本"
        } catch { failure = error.localizedDescription }
    }
    private func verify(_ episode: MangaIssue) async {
        guard let source = provider else { return }
        feedback = "正在验证首图…"
        do {
            guard let first = try await source.pages(episode).pictures.first else { throw MangaError.empty }
            _ = try await source.image(first.standard, cached: false)
            feedback = "首图可读 · 未写入阅读进度"
        } catch { feedback = error.localizedDescription }
    }
    private func translateNow() async {
        metadataBusy = true; defer { metadataBusy = false }
        do {
            guard let url = try LocalVault("comic-translation").load(String.self, key: "endpoint") else {
                error = "请先在漫画源管理里配置 LibreTranslate 地址"
                return
            }
            let result = try await MangaEnrichment(http: .live).translate(item, address: url, confirmed: true)
            var cache = store.state.translations
            cache[work.id] = result
            store.set(\.translations, cache)
            original = false
        } catch { self.error = error.localizedDescription }
    }
}
