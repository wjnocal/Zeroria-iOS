import SwiftUI
import UniformTypeIdentifiers

private struct PageDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.png] }
    var data: Data
    init(_ bytes: Data) { data = bytes }
    init(configuration: ReadConfiguration) throws { data = configuration.file.regularFileContents ?? Data() }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}

struct OnlineMangaReader: View {
    let opening: ComicOpening
    let close: () -> Void
    @ObservedObject private var store = MangaLibrary.shared
    @ObservedObject private var offline = MangaOffline.shared
    @Environment(\.openManga) private var open
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.scenePhase) private var phase
    @State private var item: MangaFavorite
    @State private var chapter: MangaIssue
    @State private var page = 0
    @State private var options = ComicPreferences()
    @State private var set: MangaPages?
    @State private var job: MangaOfflineJob?
    @State private var message: String?
    @State private var warning: String?
    @State private var catalog = false
    @State private var retry = 0
    @State private var requested: Int?
    @State private var loadToken = UUID()
    @State private var started: Date?
    @State private var confirmSave = false
    @State private var export = false
    @State private var document: PageDocument?
    @State private var serverTarget: Int?

    init(opening: ComicOpening, close: @escaping () -> Void) {
        self.opening = opening
        self.close = close
        _item = State(initialValue: opening.item)
        _chapter = State(initialValue: opening.issue)
        _requested = State(initialValue: opening.page)
        _options = State(initialValue: opening.item.options ?? ComicPreferences())
    }

    private var count: Int { job?.total ?? set?.pictures.count ?? 0 }
    private var mark: MangaBookmark { MangaBookmark(issueID: chapter.id, page: page) }
    private var available: [MangaIssue] {
        guard item.work.isDex, item.language != "all" else { return item.readable }
        let list = MangaIssue.prefer(item.readable, language: item.language, group: item.group)
        return list.isEmpty ? item.readable : list
    }
    private var buttons: [ComicAction] {
        if item.work.isPixiv {
            return [ComicAction(title: "保存当前页", symbol: "square.and.arrow.down") { confirmSave = true }]
        }
        if opening.provider?.library?.type == .komga {
            return [
                ComicAction(title: "读取书库进度", symbol: "arrow.down.circle") { Task { await progress(send: false) } },
                ComicAction(title: "发送当前页", symbol: "arrow.up.circle") { Task { await progress(send: true) } }
            ]
        }
        return []
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if count > 0 {
                ComicCanvas(title: item.work.isPixiv ? item.work.displayTitle : chapter.label, count: count,
                            page: Binding(get: { page }, set: { save($0) }), options: $options,
                            load: { try await leaf($0) }, close: close, backLabel: "返回漫画详情",
                            marked: item.marks.contains(mark), bookmark: {
                                if !item.marks.insert(mark).inserted { item.marks.remove(mark) }
                                persist()
                            }, chapters: { catalog = true },
                            previous: adjacent(-1), next: adjacent(1),
                            online: item.work.isDex && job == nil, originalQuality: item.work.isPixiv && job == nil,
                            extraActions: buttons)
                    .id(chapter.id)
            } else {
                VStack {
                    HStack {
                        RoundAction("返回详情", "chevron.left", action: close)
                        Text(chapter.label).lineLimit(1)
                        Spacer()
                        RoundAction("漫画目录", "list.bullet") { catalog = true }
                    }
                    Spacer()
                    if let message { ComicMessage(message: message) { retry += 1 } }
                    else { ProgressView("正在读取章节…").tint(.white) }
                    Spacer()
                }.padding().foregroundStyle(.white).environment(\.colorScheme, .dark)
            }
        }
        .task(id: "\(chapter.id)|\(retry)") { await loadIssue() }
        .onChange(of: options) { _, _ in if count > 0 { persist() } }
        .onChange(of: phase) { _, state in
            if state == .active { started = Date() } else { finish() }
        }
        .onDisappear { finish() }
        .sheet(isPresented: $catalog) { directory }
        .alert("阅读提示", isPresented: Binding(get: { warning != nil }, set: { if !$0 { warning = nil } })) {
            Button("知道了") { warning = nil }
        } message: { Text(warning ?? "") }
        .alert("使用书库记录的第 \((serverTarget ?? 0) + 1) 页？",
               isPresented: Binding(get: { serverTarget != nil }, set: { if !$0 { serverTarget = nil } }),
               presenting: serverTarget) { target in
            Button("跳转") { save(target) }
            Button("取消", role: .cancel) {}
        }
        .confirmationDialog("仅在您拥有作品或已获授权、且站点允许的情况下保存", isPresented: $confirmSave, titleVisibility: .visible) {
            Button("确认已获得授权，导出 PNG") { Task { await saveImage() } }
            Button("取消", role: .cancel) {}
        }
        .fileExporter(isPresented: $export, document: document, contentType: .png,
                      defaultFilename: "Pixiv-\(item.work.key)-\(page + 1)") { result in
            if case .failure(let error) = result { warning = error.localizedDescription }
            document = nil
        }
    }

    private var directory: some View {
        NavigationStack {
            List {
                if !item.marks.isEmpty {
                    Section("书签") {
                        ForEach(item.marks.sorted { $0.id < $1.id }) { mark in
                            if let target = item.issues.first(where: { $0.id == mark.issueID }) {
                                Button("\(target.label) · 第 \(mark.page + 1) 页") { go(target, mark.page) }
                            }
                        }
                    }
                }
                Section("目录") {
                    ForEach(item.issues) { issue in
                        Button { go(issue, nil) } label: {
                            HStack {
                                Text(issue.label); Spacer()
                                if issue.id == chapter.id { Image(systemName: "checkmark") }
                                else if let at = item.lastPages[issue.id] { Text("第 \(at + 1) 页").font(.caption) }
                            }
                        }.disabled(issue.unavailable)
                    }
                }
            }.navigationTitle(item.work.displayTitle).navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("完成") { catalog = false } }
        }
    }

    private func go(_ issue: MangaIssue, _ target: Int?) {
        catalog = false
        if chapter.id == issue.id && count > 0 {
            if let target { save(target) }
        } else {
            set = nil; job = nil; requested = target; chapter = issue; retry += 1
        }
    }
    private func adjacent(_ delta: Int) -> (() -> Void)? {
        let list = available
        if let index = list.firstIndex(where: { $0.id == chapter.id || $0.logicalID == chapter.logicalID }),
           let target = list[safe: index + delta] { return { go(target, delta > 0 ? 0 : nil) } }
        let sibling = delta > 0 ? item.work.next : item.work.previous
        guard item.work.isPixiv, Pixiv.validID(sibling) else { return nil }
        return {
            close()
            open(.work(MangaWork(source: "pixiv", key: sibling, title: item.work.seriesTitle)))
        }
    }

    private func loadIssue() async {
        let token = UUID()
        loadToken = token
        message = nil; set = nil; job = nil
        let snapshot = chapter
        do {
            let cached = offline.job(item.work, issue: snapshot)
            let number: Int
            var local: MangaOfflineJob?
            var pages: MangaPages?
            if let cached, cached.status == .completed {
                if item.work.personal && store.provider(item.work.source)?.library == nil { throw MangaError.missing }
                local = cached; number = cached.total
            } else {
                guard let source = opening.provider, source.id == item.work.source else { throw MangaError.missing }
                guard store.provider(source.id)?.enabled == true else { throw MangaError.disabled }
                let batch = try await source.pages(snapshot)
                number = batch.pictures.count; pages = batch
            }
            guard number > 0 else { throw MangaError.empty }
            try Task.checkCancellation()
            guard token == loadToken, chapter.id == snapshot.id else { return }
            if item.options == nil, pages?.strip == true { options.mode = .strip }
            let target = requested ?? item.lastPages[snapshot.id] ?? (item.current == snapshot.id ? item.page : 0)
            let index = min(max(0, target), number - 1)
            requested = nil
            page = index
            self.job = local; self.set = pages
            if started == nil { started = .now }
            save(index)
        } catch { if !Task.isCancelled && token == loadToken { message = error.localizedDescription } }
    }

    private func leaf(_ index: Int) async throws -> ComicLeaf {
        let live = store.provider(item.work.source)
        if item.work.personal && live?.library == nil { throw MangaError.missing }
        if let job { return .picture(try await offline.image(job, page: index)) }
        guard live?.enabled == true else { throw MangaError.disabled }
        guard let picture = set?.pictures[safe: index], let provider = opening.provider else { throw MangaError.damaged }
        let url = picture.url(saver: options.dataSaver, high: options.highQuality == true)
        return try await .picture(provider.image(url))
    }

    private func save(_ index: Int) {
        guard (0..<count).contains(index) else { return }
        page = index
        item.read(chapter, page: page, count: count)
        persist()
    }
    private func persist() {
        item.options = options
        if var latest = store.state.books[item.id] {
            guard latest.issues.contains(where: { $0.id == chapter.id }) else {
                warning = "书架目录已变更，保留书架上的阅读记录"
                return
            }
            latest.read(chapter, page: page, count: count)
            latest.options = options
            latest.marks = item.marks
            store.put(latest)
        } else { store.put(item) }
    }
    private func progress(send: Bool) async {
        guard let source = opening.provider, let connection = source.library, connection.type == .komga,
              store.provider(source.id)?.enabled == true else { warning = MangaError.missing.localizedDescription; return }
        let server = Komga(library: connection, http: source.http)
        let id = chapter.id
        do {
            if send { try await server.send(id, page: page); warning = "已发送当前页" }
            else if let value = try await server.progress(id), chapter.id == id, (0..<count).contains(value) { serverTarget = value }
            else { warning = "书库没有可用的阅读进度" }
        } catch { warning = error.localizedDescription }
    }

    private func saveImage() async {
        do {
            guard item.work.isPixiv, case .picture(let data) = try await leaf(page),
                  let cg = ComicParser.thumbnail(data, pixels: 8192), let png = UIImage(cgImage: cg).pngData() else {
                throw MangaError.damaged
            }
            document = PageDocument(png)
            export = true
        } catch { warning = error.localizedDescription }
    }

    private func finish() {
        guard let started else { return }
        library.recordReadingSession(bookID: nil, startedAt: started)
        self.started = nil
    }
}
