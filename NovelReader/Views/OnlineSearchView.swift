import Combine
import SwiftUI

private struct OnlineDetailRequest: Identifiable {
    var id = UUID()
    var result: OnlineBookResult?
    var directURL: String?
    var preview: RecentPreview?
}

struct OnlineSearchView: View {
    @EnvironmentObject private var downloads: OnlineDownloadManager
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var updates: UpdateCenter
    @StateObject private var model: OnlineSearchModel
    @ObservedObject private var catalog = SourceCatalog.novels
    @AppStorage("online.selectedSources") private var selectedSources = "default"
    @AppStorage("online.previews.v1") private var previewData = Data()
    @AppStorage("online.history") private var historyData = Data()
    @State private var keyword = ""
    @AppStorage("online.fanqieOnly") private var fanqieOnly = false
    @State private var showingSources = false
    @State private var showingDownloads = false
    @State private var selectedGroup: OnlineBookResultGroup?
    @State private var detailRequest: OnlineDetailRequest?
    @Environment(\.readerRequest) private var incoming
    @FocusState private var focused: Bool
    @Binding var searchRequest: PlazaSearch?
    var browse: (String) -> Void

    init(searchRequest: Binding<PlazaSearch?>, model: OnlineSearchModel? = nil, browse: @escaping (String) -> Void) {
        self._searchRequest = searchRequest
        self._model = StateObject(wrappedValue: model ?? OnlineSearchModel())
        self.browse = browse
    }

    private var history: [String] { (try? JSONDecoder().decode([String].self, from: historyData)) ?? [] }
    private var activeSourceIDs: Set<String> {
        let searchable = model.sources.filter(\.isSearchable)
        if fanqieOnly { return ["fanqie"] }
        if selectedSources == "default" { return Set(searchable.filter { $0.defaultSelected != false }.map(\.id)) }
        if selectedSources == "*" { return Set(searchable.map(\.id)) }
        return Set(selectedSources.split(separator: ",").map(String.init)).intersection(Set(searchable.map(\.id)))
    }
    private var activeDownloadCount: Int { downloads.jobs.filter { $0.state == .queued || $0.state == .running }.count }
    private func searchActions(vertical: Bool) -> some View {
        let layout = vertical ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                              : AnyLayout(HStackLayout(spacing: 8))
        return layout {
            Button("书源 \(activeSourceIDs.count)", systemImage: "slider.horizontal.3") {
                showingSources = true
            }.fixedSize(horizontal: !vertical, vertical: true).guideSpot(.sources)
            if !vertical { Spacer(minLength: 4) }
            if model.isSearching {
                Button("停止", role: .destructive) { model.cancelSearch() }
            } else {
                Button { fanqieOnly.toggle() } label: {
                    Label("只搜番茄", systemImage: fanqieOnly ? "checkmark.circle.fill" : "circle")
                }.fixedSize(horizontal: !vertical, vertical: true).accessibilityAddTraits(fanqieOnly ? .isSelected : [])
            }
            if !vertical { Spacer(minLength: 4) }
            Button(activeDownloadCount > 0 ? "下载中 \(activeDownloadCount)" : "下载管理", systemImage: "arrow.down.circle") {
                showingDownloads = true
            }.fixedSize(horizontal: !vertical, vertical: true).guideSpot(.tasks)
        }
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
    }

    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("书名、作者、作品链接或番茄 ID", text: $keyword)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .focused($focused)
                    .task(id:incoming.wrappedValue?.id) {
                        guard incoming.wrappedValue?.command == .novelSearch else { return }
                        incoming.wrappedValue = nil
                        focused = true
                    }
                    .accessibilityIdentifier("novel.query").submitLabel(.search).onSubmit(search)
                if !keyword.isEmpty {
                    Button { keyword = ""; model.reset() } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                }
                Button(action: search) {
                    Image(systemName: "arrow.right.circle.fill").font(.system(size: 32))
                }.disabled(keyword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty).accessibilityLabel("搜索")
            }.padding(.leading, 17).padding(.trailing, 8).frame(minHeight: 52).crystal(Capsule()).guideSpot(.keyword).padding(.horizontal, 20)
            ViewThatFits(in: .horizontal) {
                searchActions(vertical: false)
                searchActions(vertical: true)
            }
            .font(.subheadline.weight(.medium)).padding(.horizontal, 22)
            if model.isSearching || model.hasSearched {
                HStack {
                    if model.isSearching { ProgressView().controlSize(.small) }
                    Text(model.status).lineLimit(1)
                    Spacer()
                    Text("\(model.groupedResults.count) 本").contentTransition(.numericText())
                }.font(.caption).foregroundStyle(.secondary).padding(.horizontal, 22)
            }
            if !model.failedSources.isEmpty && !model.isSearching {
                Menu {
                    ForEach(model.failedSources.keys.sorted(), id: \.self) { id in
                        Button(model.failedSources[id] ?? id) {
                            model.search(keyword: model.lastQuery, sourceIDs: [id], library: library, updates: updates, retry: true)
                        }
                    }
                } label: {
                    Label("重试未响应的书源（\(model.failedSources.count)）", systemImage: "arrow.clockwise").font(.footnote)
                }
            }
            if let error = model.errorMessage {
                ContentUnavailableView("搜索未完成", systemImage: "exclamationmark.magnifyingglass", description: Text(error))
            } else if !model.hasSearched {
                ScrollView {
                    VStack(alignment: .leading, spacing: 22) {
                        if !previewData.isEmpty {
                            RecentPreviews(data: $previewData) { value in
                                detailRequest = OnlineDetailRequest(result: value.result, preview: value)
                            }
                        }
                        if !history.isEmpty {
                            HStack {
                                Text("最近搜索").readingTitle(20)
                                Spacer()
                                Button("清空") { historyData = Data() }.font(.caption)
                            }
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack {
                                    ForEach(history, id: \.self) { term in
                                        Button(term) { keyword = term; search() }
                                            .buttonStyle(.bordered).buttonBorderShape(.capsule)
                                    }
                                }
                            }
                        }
                        Text("从书源开始").readingTitle(22)
                        VStack(spacing: 0) {
                            ForEach(Array(model.sources.filter { $0.isEnabled && activeSourceIDs.contains($0.id) }.prefix(4))) { source in
                                Button { browse(source.baseURL) } label: {
                                    HStack(spacing: 14) {
                                        Text(String(source.name.prefix(1))).readingTitle(20).foregroundStyle(Color.pine)
                                            .frame(width: 40, height: 44).background(Color.pine.opacity(0.09), in: RoundedRectangle(cornerRadius: 7))
                                        VStack(alignment: .leading, spacing: 4) {
                                            Text(source.name).font(.subheadline.bold())
                                            Text(URL(string: source.baseURL)?.host ?? source.baseURL).font(.caption).foregroundStyle(.secondary)
                                        }
                                        Spacer()
                                        Image(systemName: "arrow.up.right").font(.footnote).foregroundStyle(.secondary)
                                    }.padding(.vertical, 10).contentShape(Rectangle())
                                }.buttonStyle(PressBook())
                            }
                        }
                        Text("直接粘贴详情页网址也能读取目录。请仅下载你有权使用的内容。")
                            .font(.caption).foregroundStyle(.secondary)
                    }.padding(22)
                }
            } else if model.groupedResults.isEmpty, !model.isSearching {
                ContentUnavailableView.search(text: keyword)
            } else {
                List(model.groupedResults) { group in
                    Button { selectedGroup = group } label: {
                        OnlineResultRow(group: group)
                        if let info = group.results.compactMap({ updates.status[$0.id] }).first {
                            Text(info).font(.caption).foregroundStyle(Color.pine)
                        }
                    }.buttonStyle(.plain).listRowBackground(Color.clear)
                }.listStyle(.plain).scrollContentBackground(.hidden)
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .onChange(of: searchRequest?.id, initial: true) { _, _ in
            guard let request = searchRequest else { return }
            keyword = request.title
            searchRequest = nil
            search()
        }
        .sheet(isPresented: $showingSources) {
            OnlineSourceSelectionView(sources: model.sources, encodedSelection: Binding(
                get: { selectedSources },
                set: { selectedSources = $0; fanqieOnly = false }
            ), browse: browse)
        }
        .sheet(isPresented: $showingDownloads) { OnlineDownloadsView() }
        .sheet(item: $selectedGroup) { group in
            OnlineBookSourcePickerView(group: group, model: model)
        }
        .sheet(item: $detailRequest) { request in
            OnlineBookDetailView(service: model.service, request: request)
        }
        .onChange(of: catalog.generation) { _, _ in model.reload() }
        .onDisappear { model.cancelSearch() }
    }

    private func search() {
        focused = false
        let value = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return }
        if FanqieNativeService.result(from: value) != nil || value.lowercased().hasPrefix("https://") || value.lowercased().hasPrefix("http://") {
            detailRequest = OnlineDetailRequest(directURL: value)
            return
        }
        guard !activeSourceIDs.isEmpty else { showingSources = true; return }
        historyData = (try? JSONEncoder().encode([value] + history.filter { $0 != value }.prefix(11))) ?? Data()
        model.search(keyword: value, sourceIDs: activeSourceIDs, library: library, updates: updates)
    }
}

@MainActor
final class OnlineSearchModel: ObservableObject {
    @Published private(set) var batches = OnlineBookResultGroup.Batches()
    var groupedResults: [OnlineBookResultGroup] { batches.rows }
    @Published var status = ""
    @Published var isSearching = false
    @Published var hasSearched = false
    @Published var errorMessage: String?
    @Published var failedSources: [String: String] = [:]
    private(set) var lastQuery = ""
    @Published private(set) var service: OnlineBookService?
    var sources: [OnlineBookSource] { service?.sources ?? [] }
    private var task: Task<Void, Never>?
    private var searchID = UUID()
    private var updateTask: Task<Void, Never>?
    private var queue = [OnlineBookResult]()
    private var results = [OnlineBookResult]()
    init(service supplied: OnlineBookService? = nil) {
        if let supplied { service = supplied; return }
        do { service = try OnlineBookService() }
        catch { service = nil; errorMessage = error.localizedDescription }
    }

    func reload() {
        do {
            let replacement = try OnlineBookService()
            // The current request and open details keep their snapshot.
            service = replacement
        } catch { errorMessage = error.localizedDescription }
    }

    func search(keyword: String, sourceIDs: Set<String>, library: LibraryStore, updates: UpdateCenter, retry: Bool = false) {
        guard let service else { return }
        if retry {
            cancelSearch()
            errorMessage = nil
            for id in sourceIDs { failedSources.removeValue(forKey: id) }
        } else {
            reset()
            updates.status = [:]
        }
        lastQuery = keyword
        let request = searchID
        // Compare each candidate with a set, then revalidate the live book
        // immediately before checking for chapters. A shelf can change mid-search.
        let known = Set(library.books.lazy.filter {
            $0.pendingDownloadID == nil && $0.fileType != .comic
        }.map { OnlineBookResultGroup.normalizedTitle($0.title) })
        isSearching = true
        hasSearched = true
        status = "正在搜索 \(sourceIDs.count) 个书源"
        task = Task { [self] in
            var failures = 0
            do {
                _ = try await service.search(keyword: keyword, sourceIDs: sourceIDs) { [self] update in
                    guard !Task.isCancelled, searchID == request else { return }
                    if let failure = update.failure { failedSources[update.sourceID] = update.message + " · " + failure }
                    failures += update.failed ? 1 : 0
                    status = "\(update.completed) / \(update.total) 个书源 · \(failures) 个未响应"
                    results += update.matches
                    if !update.matches.isEmpty { batches.append(update.matches) }
                    if !known.isEmpty {
                        queue += update.matches.filter { known.contains(OnlineBookResultGroup.normalizedTitle($0.bookName)) }
                        drain(library, updates, service:service, request:request)
                    }
                }
                if !Task.isCancelled && results.isEmpty && failures == sourceIDs.count { errorMessage = "所选书源均未响应，请检查网络或更换书源。" }
            } catch { if !Task.isCancelled { errorMessage = error.localizedDescription } }
            if !Task.isCancelled { isSearching = false }
        }
    }

    private func drain(_ library: LibraryStore, _ updates: UpdateCenter, service: OnlineBookService, request: UUID) {
        guard updateTask == nil, !queue.isEmpty else { return }
        updateTask = Task {
            while !queue.isEmpty && !Task.isCancelled {
                var result = queue.removeFirst()
                if result.author.isEmpty, let full = try? await service.metadata(for: result) { result = full.0 }
                guard !Task.isCancelled, searchID == request else { return }
                if let book = library.books.first(where: {
                    $0.fileType != .comic && $0.pendingDownloadID == nil && ChapterMatcher.sameBook($0, result)
                }) {
                    await updates.check(book, result: result, manual: true, library: library, searchID: searchID)
                }
            }
            if !Task.isCancelled { updateTask = nil }
        }
    }

    func enrich(_ result: OnlineBookResult) async {
        let request = searchID
        guard result.author.isEmpty || result.latestChapter.isEmpty,
              let full = try? await service?.metadata(for: result), !Task.isCancelled, request == searchID,
              let index = results.firstIndex(where: { $0.id == result.id }) else { return }
        results[index].author = full.0.author
        results[index].latestChapter = full.0.latestChapter
        var refreshed = OnlineBookResultGroup.Batches()
        refreshed.append(results)
        batches = refreshed
    }

    func cancelSearch() {
        task?.cancel()
        updateTask?.cancel()
        OnlineDownloadManager.shared.cancelSearchUpdates(searchID)
        searchID = UUID()
        updateTask = nil
        queue = []
        if isSearching { status = "已停止搜索" }
        isSearching = false
    }

    func reset() {
        cancelSearch()
        results = []
        batches = OnlineBookResultGroup.Batches()
        errorMessage = nil
        hasSearched = false
        failedSources = [:]
    }
}

private struct OnlineResultRow: View {
    var group: OnlineBookResultGroup

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .firstTextBaseline) {
                Text(group.title).font(.headline).foregroundStyle(.primary)
                Spacer()
                Text("\(group.results.count) 个书源")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(Color.pine)
                    .padding(.horizontal, 7).padding(.vertical, 3)
                    .background(Color.pine.opacity(0.1), in: Capsule())
            }
            Text(group.author).font(.subheadline).foregroundStyle(.secondary)
            if !group.latestChapter.isEmpty {
                Text(group.latestChapter).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .padding(.vertical, 4)
    }
}

private struct OnlineBookSourcePickerView: View {
    @Environment(\.dismiss) private var dismiss
    let group: OnlineBookResultGroup
    @ObservedObject var model: OnlineSearchModel
    private var service: OnlineBookService? { model.service }
    @State private var detailRequest: OnlineDetailRequest?

    var body: some View {
        NavigationStack {
            List(model.groupedResults.first(where: { $0.id == group.id })?.results ?? group.results) { result in
                Button { detailRequest = OnlineDetailRequest(result: result) } label: {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(result.sourceName).font(.headline).foregroundStyle(.primary)
                            if let source = service?.sources.first(where: { $0.id == result.sourceID }), source.requiresProxy {
                                Text("需代理").font(.caption2).foregroundStyle(Color.pine)
                            }
                            Spacer()
                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                        }
                        Text(result.displayAuthor).font(.subheadline).foregroundStyle(.secondary)
                        HStack {
                            Text(result.displayLatestChapter).lineLimit(1)
                            Spacer()
                            if !result.status.isEmpty { Text(result.status) }
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 3)
                }
                .buttonStyle(.plain).task(id: result.id) { await model.enrich(result) }
            }
            .navigationTitle("选择《\(group.title)》书源")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } } }
            .sheet(item: $detailRequest) { request in
                OnlineBookDetailView(service: service, request: request)
            }
        }
    }
}

private struct OnlineSourceSelectionView: View {
    @ObservedObject private var health = SourceAvailability.shared
    @Environment(\.dismiss) private var dismiss
    var sources: [OnlineBookSource]
    @Binding var encodedSelection: String

    let browse: (String) -> Void
    private var searchable: [OnlineBookSource] { sources.filter(\.isSearchable) }
    private var selection: Set<String> {
        if encodedSelection == "default" { return Set(searchable.filter { $0.defaultSelected != false }.map(\.id)) }
        return encodedSelection == "*" ? Set(searchable.map(\.id)) : Set(encodedSelection.split(separator: ",").map(String.init))
    }

    var body: some View {
        NavigationStack {
            List {
                NavigationLink { NovelSourcesView() } label: {
                    Label("书源更新与检测", systemImage: "arrow.triangle.2.circlepath").foregroundStyle(Color.pine)
                }
                ForEach(sources.filter(\.isEnabled)) { source in
                HStack {
                Button { toggle(source.id) } label: {
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(source.name).foregroundStyle(.primary)
                                if !source.isSearchable { Text("仅直链").font(.caption2).foregroundStyle(.secondary) }
                                if source.mayRequireVerification == true { Text("可能需验证").font(.caption2).foregroundStyle(Color.seal) }
                                if source.requiresProxy { Text("需代理").font(.caption2).foregroundStyle(Color.pine) }
                            }
                            if health.records[source.id]?.unavailable() == true {
                                Label("站点暂时不可用，可稍后复测", systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(Color.seal)
                            }
                            if !source.comment.orEmpty.isEmpty {
                                Text(source.comment.orEmpty).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        Image(systemName: selection.contains(source.id) ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(selection.contains(source.id) ? .orange : .secondary)
                    }
                }.buttonStyle(.borderless).disabled(!source.isSearchable)
                Button("官网") { dismiss(); browse(source.baseURL) }.buttonStyle(.borderless).font(.caption)
                }
                }
            }
            .navigationTitle("选择搜索书源")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(selection.count == searchable.count ? "全部取消" : "全部选择") {
                        encodedSelection = selection.count == searchable.count ? "" : "*"
                    }
                }
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
            }
        }
    }

    private func toggle(_ id: String) {
        var updated = selection
        if updated.contains(id) { updated.remove(id) } else { updated.insert(id) }
        encodedSelection = updated.count == searchable.count ? "*" : updated.sorted().joined(separator: ",")
    }
}

struct OnlineDownloadsView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var downloads: OnlineDownloadManager

    @EnvironmentObject private var library: LibraryStore
    @State private var reading: ReaderRoute?
    @State private var removing: OnlineDownloadJob?

    var body: some View {
        NavigationStack {
            Group {
                if downloads.jobs.isEmpty {
                    ContentUnavailableView("没有下载任务", systemImage: "arrow.down.circle")
                } else {
                    List(downloads.jobs) { job in
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(job.detail.title).font(.headline)
                                    Text(job.detail.source.name).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text(job.state.label)
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(job.state == .failed ? .red : job.state == .completed ? .green : .orange)
                            }
                            ProgressView(value: job.progress)
                            Text("\(job.completedCount)/\(job.totalCount)\(job.currentChapter.isEmpty ? "" : " · \(job.currentChapter)")")
                                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            if let repair = downloads.repairs[job.id] {
                                HStack {
                                    ProgressView().controlSize(.small)
                                    Text(repair).font(.caption)
                                    if job.state != .running {
                                        Button("取消修复") { downloads.stopRepair(job.id) }.buttonStyle(.bordered)
                                    }
                                }
                            } else if job.needsTextRepair, job.state != .running, job.state != .queued,
                                      library.book(id: job.appendingTo ?? job.id) != nil {
                                HStack {
                                    Button("修复正文") { downloads.repairText(job.id) }.buttonStyle(.borderedProminent)
                                    Text("旧版番茄文字可能有误。重新获取已下载章节，保留进度和笔记。")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            if let error = job.errorMessage { Text(error).font(.caption).foregroundStyle(.red) }
                            HStack {
                                if library.book(id: job.appendingTo ?? job.id) != nil {
                                    Button("立即阅读") { reading = ReaderRoute(id: "download", book: job.appendingTo ?? job.id) }.buttonStyle(.bordered)
                                }
                                if job.state == .failed || job.state == .paused {
                                    Button("重试") { downloads.retry(job.id) }.buttonStyle(.bordered)
                                }
                                Spacer()
                                Button(job.state == .completed ? "清除记录" : (job.state == .paused || job.state == .failed) ? "移除" : "暂停", role: .destructive) {
                                    switch job.state {
                                    case .completed: downloads.cancel(job.id)
                                    case .paused, .failed: removing = job
                                    default: downloads.pause(job.id)
                                    }
                                }.buttonStyle(.bordered)
                            }
                            .disabled(downloads.repairs[job.id] != nil && job.state != .running)
                        }
                        .padding(.vertical, 5)
                    }
                }
            }
            .readerPresentation($reading, closeParent: true) {
                ReaderView(bookID: $0.book).environmentObject(library)
            }
            .alert("移除下载任务？", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing) { job in
                Button("取消", role: .cancel) {}
                Button("移除", role: .destructive) {
                    if library.book(id: job.id)?.pendingDownloadID == job.id { library.deleteBook(id: job.id) }
                    downloads.cancel(job.id)
                }
            } message: { job in
                Text(job.appendingTo == nil ? "将删除这次下载的章节和断点。若想稍后继续，请保持暂停。" : "只移除本次更新任务，保留已经追加的章节。")
            }
            .navigationTitle("下载任务")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
        }
    }
}

private struct OnlineBookDetailView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var downloads: OnlineDownloadManager
    let service: OnlineBookService?
    let request: OnlineDetailRequest
    @State private var detail: OnlineBookDetail?
    @State private var isLoading = true
    @State private var jobID: UUID?
    @State private var reading: ReaderRoute?
    @AppStorage("download.format") private var format = BookFileType.txt
    @State private var message: String?
    @State private var fanqieLogin = false
    @State private var detailRevision = 0
    @State private var preview: PreviewRoute?
    @State private var resumed = false
    @AppStorage("online.previews.v1") private var recent = Data()
    private var resume: RecentPreview? {
        RecentPreview.decode(recent).first { $0.id == detail?.id }
    }

    private func onShelf(_ book: BookRecord, _ detail: OnlineBookDetail) -> Bool {
        book.fileType != .comic && (book.origin?.id == detail.result.id || (book.origin == nil && ChapterMatcher.sameBook(book, detail.result)))
    }


    private var job: OnlineDownloadJob? {
        guard let jobID else { return nil }
        return downloads.jobs.first { $0.id == jobID }
    }

    var body: some View {
        NavigationStack {
            Group {
                if isLoading {
                    ProgressView("正在读取书籍详情与目录…")
                } else if let detail {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 18) {
                            VStack(alignment: .leading, spacing: 7) {
                                Text(detail.title).font(.title2.bold())
                                Text("\(detail.author) · \(detail.source.name)").foregroundStyle(.secondary)
                                if detail.source.requiresProxy {
                                    Label("此书源需要可用的全局代理", systemImage: "network.badge.shield.half.filled")
                                        .font(.footnote).foregroundStyle(Color.pine)
                                }
                            }
                            if !detail.introduction.isEmpty {
                                Text(detail.introduction).font(.body).foregroundStyle(.secondary)
                            }
                            if detail.source.id == "fanqie" {
                                Label("可下载 \(detail.chapters.count) 章", systemImage: "list.bullet.rectangle")
                                    .font(.headline)
                                Text("锁定或试读 \(detail.lockedChapterCount) 章 · 已跳过封面及版权页 \(detail.skippedChapterCount) 页")
                                    .font(.footnote).foregroundStyle(.secondary)
                                if FanqieWebSession.shared.enabled {
                                    Label("已启用番茄 SVIP 网页登录", systemImage: "checkmark.shield.fill")
                                        .font(.footnote).foregroundStyle(.green)
                                } else {
                                    Button("登录番茄 SVIP 以读取授权章节", systemImage: "person.crop.circle.badge.checkmark") {
                                        fanqieLogin = true
                                    }
                                    .buttonStyle(.bordered)
                                    Text("未登录时仅下载公开章节，登录后会自动刷新目录。")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                            } else {
                                Label("共 \(detail.chapters.count) 章 · 最多 \(detail.source.crawl?.parallelism ?? 3) 章并行", systemImage: "list.bullet.rectangle")
                                    .font(.headline)
                            }
                            VStack(alignment: .leading, spacing: 9) {
                                if let resume, let index = resume.index(in: detail) {
                                    Button("继续试读 · \(resume.chapter.title)", systemImage: "book") {
                                        preview = PreviewRoute(index: index, offset: resume.offset)
                                    }.buttonStyle(.bordered)
                                }
                                ForEach(detail.chapters.indices.prefix(6), id: \.self) { index in
                                    Button {
                                        preview = PreviewRoute(index: index)
                                    } label: {
                                        HStack {
                                            Text("\(index + 1). \(detail.chapters[index].title)").lineLimit(1)
                                            Spacer()
                                            Image(systemName: "chevron.right").font(.caption)
                                        }.frame(minHeight: 36).contentShape(Rectangle())
                                    }.accessibilityIdentifier("preview.\(index)")
                                }
                                if !detail.chapters.isEmpty {
                                    NavigationLink {
                                        NovelChapterList(detail: detail) { preview = PreviewRoute(index: $0) }
                                    } label: { Label("全部可读目录", systemImage: "list.bullet") }
                                }
                            }
                            .font(.subheadline)
                            if detail.chapters.isEmpty {
                                Text("当前没有可下载的章节").foregroundStyle(.secondary)
                            } else {
                                downloadControls(detail)
                            }
                            if let message {
                                Text(message).font(.footnote)
                                    .foregroundStyle(message.hasPrefix("已") ? .green : .red)
                            }
                        }
                        .padding()
                    }
                } else {
                    ContentUnavailableView {
                        Label("无法读取", systemImage: "exclamationmark.triangle")
                    } description: { Text(message ?? "未知错误") } actions: {
                        Button("重试") { detailRevision += 1 }
                    }
                }
            }
            .readerPresentation($reading, closeParent: true) {
                ReaderView(bookID: $0.book).environmentObject(library)
            }
            .navigationTitle("书籍详情")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } } }
            .task(id: "\(request.id)-\(detailRevision)") { await loadDetail() }
            .fullScreenCover(item: $preview) { route in
                if let service, let detail { NovelPreview(service, detail: detail, route: route) }
            }
            .sheet(isPresented: $fanqieLogin) {
                FanqieLoginView()
                    .onDisappear {
                        if FanqieWebSession.shared.enabled { detailRevision += 1 }
                    }
            }
        }
    }

    @ViewBuilder
    private func downloadControls(_ detail: OnlineBookDetail) -> some View {
        if let current = library.books.first(where: { onShelf($0, detail) }) {
            Button("立即阅读", systemImage: "book.fill") { reading = ReaderRoute(id: "download", book: current.id) }.buttonStyle(.borderedProminent)
        }
        if let job, job.state == .queued || job.state == .running {
            ProgressView(value: job.progress)
            Text("后台下载 \(job.completedCount)/\(job.totalCount)：\(job.currentChapter)")
                .font(.caption).foregroundStyle(.secondary).lineLimit(2)
            Button("暂停并保留进度") { downloads.pause(job.id); message = nil }
                .buttonStyle(.bordered)
        } else if let job, job.state == .failed || job.state == .paused {
            Text(job.errorMessage ?? job.state.label).font(.caption).foregroundStyle(.red)
            Button("从断点重试", systemImage: "arrow.clockwise") { downloads.retry(job.id) }
                .buttonStyle(.borderedProminent)
        } else if library.books.contains(where: { onShelf($0, detail) }) {
            Label("已加入书架", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
        } else {
            Picker("下载格式", selection: $format) {
                Text("TXT").tag(BookFileType.txt)
                Text("EPUB").tag(BookFileType.epub)
            }.pickerStyle(.segmented)
            Button(detail.source.id == "fanqie" ? "下载可读章节" : "后台下载全书", systemImage: "arrow.down.circle.fill", action: download)
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
            Text("关闭页面或切到后台不会取消，已完成章节会作为断点保存。")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func loadDetail() async {
        isLoading = true
        message = nil
        detail = nil
        guard let service else {
            message = OnlineBookError.missingSourceFile.localizedDescription
            isLoading = false
            return
        }
        do {
            if let result = request.result { detail = try await service.detail(for: result) }
            else if let url = request.directURL { detail = try await service.detail(forBookURL: url) }
            if let detail {
                if !resumed, let position = request.preview {
                    resumed = true
                    if let index = position.index(in: detail) {
                        preview = PreviewRoute(index: index, offset: position.offset)
                    } else { message = "目录已变化，请重新选择章节。原试读位置仍保留。" }
                }
                jobID = downloads.jobs.first(where: {
                    $0.detail.id == detail.id && $0.state != .completed
                })?.id
            }
        } catch { message = error.localizedDescription }
        isLoading = false
    }

    private func download() {
        guard let detail else { return }
        jobID = downloads.enqueue(detail, format: format)
        message = "已加入后台下载；可以安全关闭此页面"
    }
}
