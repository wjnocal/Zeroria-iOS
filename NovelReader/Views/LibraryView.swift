import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

private let importableBookTypes: [UTType] = [
    .plainText, UTType(filenameExtension: "epub") ?? .data,
    UTType(filenameExtension: "cbz") ?? .zip, .zip, .folder
]

struct LibraryView: View {
    var discover: () -> Void

    var body: some View {
        // Use the container's proposed width on the very first pass. Starting
        // with a phone grid and recalculating every visible cover after layout
        // makes wide windows redraw twice and shifts the scroll position.
        GeometryReader { size in
            LibraryShelf(shelfWidth:min(ReaderWidth.shelf,size.size.width),discover:discover)
        }
    }
}

private struct LibraryShelf: View {
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.accessibilityReduceMotion) private var reduced
    @ObservedObject private var mangaStore = MangaLibrary.shared
    @Environment(\.openManga) private var openManga
    @AppStorage("library.comics") private var savedComics = false
    @Environment(\.guideFocus) private var guide
    @AppStorage("library.tablet.comicColumns") private var tabletColumns = 0
    @AppStorage("library.phone.comicColumns") private var phoneColumns = 0
    @AppStorage("library.tablet.comicList") private var tabletList = false
    private var comics: Bool {
        get { guide?.step.comicShelf ?? savedComics }
        nonmutating set { savedComics = newValue }
    }
    private var comicList: Bool {
        get { ReaderWidth.largeDevice ? tabletList : phoneList }
        nonmutating set { if ReaderWidth.largeDevice { tabletList = newValue } else { phoneList = newValue } }
    }
    private var preferredColumns: Int {
        get { ReaderWidth.largeDevice ? tabletColumns : phoneColumns }
        nonmutating set { if ReaderWidth.largeDevice { tabletColumns = newValue } else { phoneColumns = newValue } }
    }
    private var wideHeader: Bool { shelfWidth >= 610 && !typeSize.isAccessibilitySize }
    @AppStorage("library.listMode") private var novelList = false
    @AppStorage("library.comicList") private var phoneList = false
    @AppStorage("library.sort") private var novelSort = LibrarySort.recent.rawValue
    @AppStorage("library.comicSort") private var comicSort = LibrarySort.recent.rawValue
    @AppStorage("library.novel.filter") private var novelFilter = "全部"
    @AppStorage("library.comic.filter") private var comicFilter = "全部"
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.readerRequest) private var request
    let shelfWidth: CGFloat
    private var listMode: Bool { comics ? comicList : novelList }
    private var sortRaw: String { comics ? comicSort : novelSort }
    // Capture the current shelf once. Accessing SwiftUI preferences in the
    // comparator would perform thousands of observable reads on a large shelf.
    private var shelfBooks: [BookRecord] {
        let isComic = comics
        return library.books.filter { ($0.fileType == .comic) == isComic }
    }
    private var shelfIsEmpty: Bool {
        let isComic = comics
        return !library.books.contains { ($0.fileType == .comic) == isComic }
    }
    private var filter: String {
        get { comics ? comicFilter : novelFilter }
        nonmutating set { if comics { comicFilter = newValue } else { novelFilter = newValue } }
    }
    private var gridCount: Int {
        if listMode || typeSize.isAccessibilitySize { return 1 }
        return ReaderWidth.columns(width:shelfWidth,preferred:comics ? preferredColumns : 0)
    }
    @AppStorage("guide.done") private var hideGuide = false
    @AppStorage("shelf.wallpaper") private var wallpaper = Data()
    @AppStorage("shelf.opacity") private var opacity = 0.2
    @Namespace private var zoom
    @State private var query = ""
    @State private var searching = false
    @State private var importing = false
    @State private var managing = false
    @State private var showGuide = false
    @State private var cloud = false
    @State private var selected = Set<UUID>()
    @State private var deleting = Set<UUID>()
    @State private var editingCategory = false
    @State private var category = ""
    @State private var folders = false
    @State private var imports = false
    @State private var detail: BookRecord?
    @State private var reading: ReaderRoute?

    // Keep the presentation identity stable when the reader changes mode in its settings sheet.
    private func readerRoute(id: String, book: UUID) -> ReaderRoute {
        ReaderRoute(openedInScrollMode: library.archive.preferences.mode == .scroll, id: id, book: book)
    }

    @FocusState private var focused: Bool
    var discover: () -> Void
    private var categories: [String] {
        let base = ["全部", "在读", "已读完"]
        return base + library.categories(comics: comics)
    }
    private var visible: [BookRecord] {
        let query = self.query
        let filter = self.filter
        let sort = LibrarySort(rawValue: sortRaw) ?? .recent
        return shelfBooks.filter { book in
            (query.isEmpty || book.title.localizedCaseInsensitiveContains(query) || book.author.localizedCaseInsensitiveContains(query))
            && (filter == "全部" || filter == "在读" && book.finishedAt == nil || filter == "已读完" && book.finishedAt != nil || book.category == filter)
        }.sorted { a, b in
            if a.isPinned != b.isPinned { return a.isPinned }
            switch sort {
            case .recent: return (a.lastReadAt ?? a.updatedAt) > (b.lastReadAt ?? b.updatedAt)
            case .created: return a.createdAt > b.createdAt
            case .title: return a.title.localizedStandardCompare(b.title) == .orderedAscending
            }
        }
    }
    private var featured: BookRecord? {
        let isComic = comics
        let options = library.books.lazy.filter { ($0.fileType == .comic) == isComic && $0.finishedAt == nil }
        return options.max { ($0.lastReadAt ?? .distantPast) < ($1.lastReadAt ?? .distantPast) }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                header
                if !managing && !wideHeader { shelfPicker }
                if searching {
                    HStack {
                        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                        TextField("书名或作者", text: $query).focused($focused)
                            .accessibilityIdentifier("shelf.query")
                        Button("取消") { withAnimation { searching = false; query = "" } }
                    }
                    .padding(.horizontal, 16).frame(height: 48).crystal(Capsule())
                    .transition(.move(edge: .top).combined(with: .opacity))
                }
                if !managing && !searching { banner }
                if comics && !managing && !mangaStore.books.isEmpty {
                    MangaShelf(query:query,list:listMode,columns:gridCount)
                }
                if shelfIsEmpty && (!comics || mangaStore.books.isEmpty) {
                    if comics {
                        comicEntryPoints
                    } else { classics }
                } else if !shelfIsEmpty {
                    collection
                }
                if !comics && !hideGuide && !managing && !searching { checklist }
            }
            .padding(.horizontal, 20).readingSurface(ReaderWidth.shelf).padding(.top, 12).padding(.bottom, 32)
        }
        .task(id:request.wrappedValue?.id) {
            guard let next = request.wrappedValue, next.command.area == .shelf else { return }
            request.wrappedValue = nil
            switch next.command {
            case .searchShelf: searching = true; focused = true
            case .importFile: importing = true
            default: break
            }
        }
        .onAppear {
            if !categories.contains(filter) { filter = "全部" }
        }
        .onChange(of: managing ? shelfBooks.map(\.id) : []) { _, ids in
            guard managing else { return }
            selected.formIntersection(ids)
            if ids.isEmpty { endSelection() }
        }
        .scrollDismissesKeyboard(.interactively)
        .background {
            Color.paper.ignoresSafeArea()
            if let ui = UIImage(data: wallpaper) {
                GeometryReader { geo in
                    Image(uiImage: ui).resizable().scaledToFill()
                        .frame(width: geo.size.width, height: geo.size.height).clipped().opacity(opacity)
                }.ignoresSafeArea()
            }
        }
        .safeAreaInset(edge: .bottom) { if managing { selectionBar } }
        .fileImporter(isPresented: $importing, allowedContentTypes: importableBookTypes, allowsMultipleSelection: true) { result in
            do {
                let urls = try result.get()
                filter = "全部"
                Task {
                    let first = library.books.first?.id
                    await library.importBooks(from: urls)
                    if let inserted = library.books.first, inserted.id != first {
                        comics = inserted.fileType == .comic
                        filter = "全部"
                    }
                }
            } catch { library.errorMessage = error.localizedDescription }
        }
        .sheet(item: $detail) { BookDetailSheet(bookID: $0.id) }
        .sheet(isPresented: $folders, onDismiss: { if !categories.contains(filter) { filter = "全部" } }) { FolderManager(comics: comics) }
        .sheet(isPresented: $imports) { ImportHistory() }
        .sheet(isPresented: $cloud) { CloudSheet() }
        .sheet(isPresented: $showGuide) { GuideView() }
        .readerPresentation($reading, closeParent: false) { route in
            ReaderView(bookID: route.book)
                .bookZoom(route.id, zoom, reduced || route.openedInScrollMode)
                .environmentObject(library)
        }
        .alert("移除 \(deleting.count) 本书？", isPresented: Binding(get: { !deleting.isEmpty }, set: { if !$0 { deleting = [] } }), presenting: deleting) { ids in
            Button("删除", role: .destructive) {
                library.deleteBooks(ids)
                endSelection()
                filter = "全部"
            }
            Button("取消", role: .cancel) {}
        } message: { _ in Text(library.archive.webDAV?.v2Scope != nil ? "本机书签和笔记也会移除。下次同步时将停止跟进，云端和其他设备仍保留副本。" : library.archive.webDAV == nil ? "本机书签和笔记也会移除。" : "书签和笔记也会删除。旧版全量同步会将删除记录同步到其他设备。") }
        .alert("移动到分类", isPresented: $editingCategory) {
            TextField("分类名称", text: $category)
            Button("确定") { move(category) }
            Button("取消", role: .cancel) {}
        }
        .alert("提示", isPresented: Binding(get: { library.errorMessage != nil }, set: { if !$0 { library.errorMessage = nil } })) {
            Button("好", role: .cancel) {}
        } message: { Text(library.errorMessage ?? "") }
        .overlay {
            if library.isImporting { ProgressView("正在整理章节…").padding(24).crystal(RoundedRectangle(cornerRadius: 20)) }
        }
        .onChange(of: library.books.count) { _, count in
            if !categories.contains(filter) { filter = "全部" }
            if count == 0 { endSelection() }
        }
    }

    private var shelfPicker: some View {
        HStack(spacing: 4) {
            ForEach([false, true], id: \.self) { value in
                Button {
                    guard value != comics else { return }
                    withAnimation(reduced ? nil : .snappy(duration: 0.28)) {
                        comics = value
                        query = ""
                        searching = false
                        if !categories.contains(filter) { filter = "全部" }
                    }
                } label: {
                    Label(value ? "漫画" : "小说", systemImage: value ? "rectangle.stack" : "book")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(value == comics ? Color.pine : .secondary)
                        .frame(minWidth: 90, minHeight: 40)
                        .background {
                            if value == comics {
                                Capsule().fill(.background).shadow(color: .black.opacity(0.06), radius: 3, y: 1)
                                    .matchedGeometryEffect(id: "shelf-indicator", in: zoom)
                            }
                        }
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier(value ? "shelf.comic" : "shelf.novel")
                .guideSpot(value ? .comics : .books)
                .accessibilityAddTraits(value == comics ? .isSelected : [])
            }
            Spacer(minLength: 0)
        }
        .padding(3).fixedSize(horizontal: true, vertical: false)
        .background(Color.secondary.opacity(0.10), in: Capsule())
    }

    private var header: some View {
        HStack(spacing: shelfWidth < 380 ? 5 : 9) {
            Text(managing ? "已选 \(selected.count) 本" : "我的书架").readingTitle(shelfWidth < 380 ? 26 : 31)
                .lineLimit(1).minimumScaleFactor(0.68)
                .contentTransition(.numericText())
            Spacer(minLength:0)
            if wideHeader && !managing {
                shelfPicker
                Spacer(minLength:0)
            }
            if managing {
                Button("全选") { selected = Set(visible.map(\.id)) }
                Button("完成") { endSelection() }
            } else {
                if comics {
                    Menu {
                        Button("在线找漫画",systemImage:"magnifyingglass") { openManga(.browse) }
                        Button("导入本地文件",systemImage:"folder") { importing = true }
                        Button("个人书库",systemImage:"externaldrive") { openManga(.sources) }
                    } label: {
                        Image(systemName:"plus").font(.title3).frame(width:44,height:44).crystal(Circle(),active:true)
                    }.foregroundStyle(.primary).accessibilityLabel("添加漫画").accessibilityIdentifier("comic.add")
                        .guideSpot(.comicAdd)
                    RoundAction("搜漫画", "magnifyingglass") { openManga(.browse) }
                        .accessibilityIdentifier("comic.search").guideSpot(.comicFind,.favorite)
                } else {
                    RoundAction("导入书籍","plus") { importing = true }
                        .accessibilityIdentifier("shelf.add").guideSpot(.add)

                    RoundAction("搜索书架", "magnifyingglass") {
                        withAnimation(reduced ? nil : .snappy) { searching.toggle(); query = "" }
                        focused = searching
                    }.accessibilityIdentifier("shelf.find")
                }
                Menu {
                    Button("云端书架", systemImage: "icloud") { cloud = true }.accessibilityIdentifier("shelf.cloud")
                    Button("从文件导入", systemImage: "folder") { importing = true }
                    if comics {
                        Button("漫画源管理", systemImage: "rectangle.stack") { openManga(.sources) }
                            .accessibilityIdentifier("shelf.sources")
                        Button("追更中心", systemImage: "bell") { openManga(.updates) }
                        Button("离线管理", systemImage: "arrow.down.circle") { openManga(.offline) }
                        Button("最近阅读", systemImage: "book.pages") { openManga(.history) }
                        comicDisplayMenu
                        if !mangaStore.books.isEmpty || !shelfIsEmpty {
                            Button("搜索书架", systemImage: "magnifyingglass") { searching = true; focused = true }
                        }
                        Divider()
                    } else {
                        Button("在线搜书", systemImage: "globe.asia.australia") { discover() }
                    }
                    Button("管理分类", systemImage: "folder.badge.gearshape") { folders = true }
                    Button("导入记录", systemImage: "clock") { imports = true }
                    Button("阅读指南", systemImage: "questionmark.circle") { showGuide = true }
                } label: {
                    Image(systemName: "ellipsis").font(.title3.weight(.semibold)).frame(width: 44, height: 44)
                        .crystal(Circle(), active: true)
                }.foregroundStyle(.primary).accessibilityLabel("书架更多").accessibilityIdentifier("shelf.more")
                    .guideSpot(.more,.cloud,.offline)
            }
        }
    }

    @ViewBuilder private var banner: some View {
        if comics, let online = onlineFeatured {
            Button { openManga(.read(online.id)) } label: {
                RiverBanner {
                    VStack(alignment: .leading, spacing: 9) {
                        Text(online.lastRead == nil ? "新入书架" : "上次读到").font(.caption.weight(.medium))
                        Text(online.work.displayTitle).readingTitle(25).lineLimit(1).minimumScaleFactor(0.72)
                        if let issue = online.issues.first(where: { $0.id == online.current }) {
                            Text("\(issue.title) · 第 \(online.page + 1) 页").font(.caption).lineLimit(1)
                        }
                        bannerAction(online.lastRead == nil ? "开始阅读" : "继续阅读")
                    }.containerRelativeFrame(.horizontal, alignment: .leading) { w, _ in
                        let content = min(w, ReaderWidth.shelf)
                        return typeSize.isAccessibilitySize ? min(content * 0.72, content - 80) : max(150, content * 0.45)
                    }
                }
            }.buttonStyle(PressBook()).accessibilityIdentifier("comic.resume")
        } else if let book = featured {
            Button { reading = readerRoute(id: "resume", book: book.id) } label: {
                RiverBanner {
                    VStack(alignment: .leading, spacing: 9) {
                        Text(book.lastReadAt == nil ? "新入书架" : "上次读到").font(.caption.weight(.medium))
                        Text(book.title).readingTitle(25).lineLimit(1).minimumScaleFactor(0.72)
                        Text("\(book.currentChapterTitle) · \(Int(book.progress * 100))%")
                            .font(.caption).lineLimit(1)
                        bannerAction(book.lastReadAt == nil ? "开始阅读" : "继续阅读")
                    }.containerRelativeFrame(.horizontal, alignment: .leading) { w, _ in
                        let content = min(w, ReaderWidth.shelf)
                        return typeSize.isAccessibilitySize ? min(content * 0.72, content - 80) : max(150, content * 0.45)
                    }
                }
            }.buttonStyle(PressBook()).bookSource("resume", zoom, reduced)
        } else if comics {
            HStack {
                VStack(alignment:.leading,spacing:6) {
                    Text("漫画与插画").readingTitle(24)
                    Text("搜索作品，在线阅读或收藏").font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName:"rectangle.stack.fill").font(.system(size:37,weight:.medium))
                    .symbolRenderingMode(.hierarchical).foregroundStyle(Color.pine).rotationEffect(.degrees(-10))
            }.padding(21).background(Color.pine.opacity(0.08),in:RoundedRectangle(cornerRadius:22))
        } else {
            Button {
                if comics { openManga(.browse) } else { importing = true }
            } label: {
                RiverBanner {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(comics ? "翻开新故事" : shelfIsEmpty ? "开卷，入山海" : "再读一本").readingTitle(25)
                        Text(comics ? "搜索在线作品，或从右上角导入漫画" : "从文件添加 TXT 或 EPUB").font(.caption)
                        bannerAction(comics ? "搜漫画" : "导入书籍")
                    }
                }
            }.buttonStyle(PressBook())
        }
    }

    private var comicDisplayMenu: some View {
        Menu("书架布局",systemImage:"square.grid.2x2") {
            Picker("排列",selection:Binding(get:{ comicList ? 1 : preferredColumns },set:{ value in
                comicList = value == 1
                if value != 1 { preferredColumns = value }
            })) {
                Text("自动排列").tag(0)
                Text("列表").tag(1)
                ForEach(2...4,id:\.self) { Text("\($0) 列").tag($0) }
            }
        }
    }

    private var comicEntryPoints: some View {
        VStack(spacing:0) {
            comicEntry("寻找第一部漫画","在线搜索，查看目录或收藏","magnifyingglass") { openManga(.browse) }
            Divider().padding(.leading,62)
            comicEntry("添加已有漫画","导入本地文件","folder") { importing = true }
            Divider().padding(.leading,62)
            comicEntry("连接个人书库","管理 Komga、Kavita 与漫画来源","externaldrive") { openManga(.sources) }
        }.background(.background.opacity(0.76),in:RoundedRectangle(cornerRadius:20))
    }

    private func comicEntry(_ title:String,_ caption:String,_ symbol:String,action:@escaping () -> Void) -> some View {
        Button(action:action) {
            HStack(spacing:14) {
                Image(systemName:symbol).foregroundStyle(Color.pine).frame(width:36,height:36)
                    .background(Color.pine.opacity(0.09),in:RoundedRectangle(cornerRadius:12))
                VStack(alignment:.leading,spacing:5) {
                    Text(title).font(.headline)
                    Text(caption).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName:"chevron.right").font(.footnote).foregroundStyle(.tertiary)
            }.padding(14).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    private var onlineFeatured: MangaFavorite? {
        guard let book = mangaStore.books.filter({ !$0.complete }).max(by: {
            ($0.lastRead ?? $0.added) < ($1.lastRead ?? $1.added)
        }) else { return nil }
        if let local = featured, (local.lastReadAt ?? local.createdAt) > (book.lastRead ?? book.added) { return nil }
        return book
    }

    private func bannerAction(_ title: String) -> some View {
        HStack(spacing: 7) {
            Text(title).fixedSize(horizontal: false, vertical: true)
            if !typeSize.isAccessibilitySize { Image(systemName: "arrow.right").font(.caption) }
        }
            .font(.subheadline.bold()).foregroundStyle(.white)
            .padding(.horizontal, 17).padding(.vertical, 7).frame(minHeight: 38)
            .background(Color(red: 0.07, green: 0.30, blue: 0.25), in: Capsule()).padding(.top, 5)
    }

    private var classics: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("随手读").readingTitle(23)
                Spacer()
                Button { discover() } label: { Label("在线搜书", systemImage: "magnifyingglass").font(.subheadline) }
            }
            HStack(alignment: .top, spacing: 17) {
                ForEach(Classics.collection) { book in
                    Button {
                        library.archive.books.append(book)
                        reading = readerRoute(id: book.id.uuidString, book: book.id)
                    } label: { gridItem(book,classic:true) }.buttonStyle(PressBook())
                        .bookSource(book.id.uuidString, zoom, reduced)
                        .accessibilityIdentifier("classic." + book.title)
                }
            }
        }
    }

    private var collection: some View {
        VStack(spacing: 15) {
            HStack(spacing: 6) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 20) {
                        ForEach(categories, id: \.self) { name in
                            Button {
                                withAnimation(reduced ? nil : .snappy) { filter = name }
                            } label: {
                                VStack(spacing: 6) {
                                    Text(name).font(.system(size: 16, weight: name == filter ? .bold : .regular))
                                        .foregroundStyle(name == filter ? Color.primary : .secondary)
                                    ZStack {
                                        Color.clear.frame(width: 17, height: 3)
                                        if name == filter {
                                            Capsule().fill(Color.seal).frame(width: 17, height: 3).matchedGeometryEffect(id: "underline", in: zoom)
                                        }
                                    }
                                }
                            }.buttonStyle(.plain)
                        }
                    }
                }
                Menu {
                    Picker("排序", selection: comics ? $comicSort : $novelSort) {
                        ForEach(LibrarySort.allCases) { Text($0.rawValue).tag($0.rawValue) }
                    }
                    Button(listMode ? "切换网格" : "切换列表", systemImage: listMode ? "square.grid.2x2" : "list.bullet") {
                        withAnimation(reduced ? nil : .snappy) { if comics { comicList.toggle() } else { novelList.toggle() } }
                    }
                    Button("管理分类", systemImage: "folder") { folders = true }
                    Button("批量管理", systemImage: "checkmark.circle") { managing = true }
                } label: {
                    Image(systemName: "line.3.horizontal.decrease").frame(width: 40, height: 40)
                }.accessibilityLabel("排序与管理")
            }
            let books = visible
            if books.isEmpty {
                ContentUnavailableView("没有匹配的书", systemImage: "books.vertical")
            } else {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 17), count: gridCount),
                          alignment: .leading, spacing: 22) {
                    ForEach(books) { book in
                        Button {
                            if managing {
                                if !selected.insert(book.id).inserted { selected.remove(book.id) }
                            } else { reading = readerRoute(id: book.id.uuidString, book: book.id) }
                        } label: {
                            Group {
                                if listMode || typeSize.isAccessibilitySize { BookListRow(book: book) } else { gridItem(book) }
                            }
                            .overlay(alignment: .topTrailing) {
                                if managing {
                                    Image(systemName: selected.contains(book.id) ? "checkmark.circle.fill" : "circle")
                                        .font(.title2).foregroundStyle(Color.pine).background(.background, in: Circle()).padding(4)
                                }
                            }
                        }
                        .buttonStyle(PressBook()).bookSource(book.id.uuidString, zoom, reduced)
                        .contextMenu {
                            Button("书籍详情与导出", systemImage: "info.circle") { detail = book }
                            Button(book.isPinned ? "取消置顶" : "置顶", systemImage: "pin") { library.togglePin(id: book.id) }
                            Button(book.finishedAt == nil ? "标记读完" : "标为在读", systemImage: "checkmark.circle") { library.toggleFinished(id: book.id) }
                            Button("多选", systemImage: "checkmark.circle") { managing = true; selected = [book.id] }
                            Button("删除", systemImage: "trash", role: .destructive) { deleting = [book.id] }
                        }
                        .transition(.scale(scale: reduced ? 1 : 0.93).combined(with: .opacity))
                    }
                }
            }
        }
    }

    private func gridItem(_ book: BookRecord,classic:Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            BookCoverView(book:book).aspectRatio(classic && shelfWidth >= 650 ? 1.10 : 0.695,contentMode:.fit).padding(.bottom, 6)
            Text(book.title).font(.subheadline.weight(.semibold)).lineLimit(1)
            Text(book.pendingDownloadID != nil ? "已下载 \(book.chapters.count) 章" : book.finishedAt != nil ? "已读完" :
                    book.lastReadAt == nil ? book.author : "已读 \(Int(book.progress * 100))%")
                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
    }

    private var selectionBar: some View {
        HStack {
            Menu("分类") {
                Button("新建分类") { category = ""; editingCategory = true }
                ForEach(["未分类"] + library.categories(comics: comics).filter { $0 != "未分类" }, id: \.self) { name in
                    Button(name) { move(name) }
                }
            }
            Spacer()
            Button("置顶") {
                for id in selected { library.updateBook(id: id) { $0.isPinned = true; $0.pinnedAt = Date() } }
                endSelection()
            }
            Spacer()
            Menu("标记") {
                Button("标记读完") { mark(true) }
                Button("标为在读") { mark(false) }
                Button("取消置顶") {
                    for id in selected { library.updateBook(id: id) { $0.isPinned = false; $0.pinnedAt = nil } }
                    endSelection()
                }
            }
            Spacer()
            Button("删除", role: .destructive) { deleting = selected }
        }
        .disabled(selected.isEmpty).padding(.horizontal, 24).frame(height: 54).crystal(Capsule()).padding(.horizontal)
    }

    private func mark(_ finished: Bool) {
        for id in selected { library.updateBook(id: id) { $0.finishedAt = finished ? Date() : nil } }
        endSelection()
    }

    private func move(_ value: String) {
        let name = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !["全部","在读","已读完"].contains(name) else { library.errorMessage = "此名称已用于书架筛选"; return }
        for id in selected { library.updateBook(id: id) { $0.category = name.isEmpty ? "未分类" : name } }
        filter = "全部"
        endSelection()
    }

    private func endSelection() { selected = []; managing = false }

    private var checklist: some View {
        VStack(spacing: 12) {
            HStack {
                Text("初次见面").readingTitle(21)
                Spacer()
                Button { withAnimation { hideGuide = true } } label: {
                    Image(systemName: "xmark").font(.caption).foregroundStyle(.secondary).frame(width: 32, height: 32)
                }.accessibilityLabel("收起入门清单")
            }
            taskRow("添加第一本书", !library.books.isEmpty) { importing = true }
            taskRow("了解翻页与批注", UserDefaults.standard.bool(forKey: "guide.seen")) { showGuide = true }
            taskRow("留下第一条笔记", library.books.contains { !$0.notes.isEmpty }) {
                if let book = featured { reading = readerRoute(id: "resume", book: book.id) } else { showGuide = true }
            }
        }.padding(18).background(.background.opacity(0.7), in: RoundedRectangle(cornerRadius: 20))
    }

    private func taskRow(_ title: String, _ done: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: done ? "checkmark.circle.fill" : "circle").foregroundStyle(done ? Color.pine : .secondary)
                Text(title).font(.subheadline)
                Spacer()
                Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary)
            }.frame(minHeight: 28)
        }.buttonStyle(.plain)
    }
}

struct ReaderRoute: Identifiable {
    var openedInScrollMode = false
    let id: String
    let book: UUID
}

struct BookListRow: View {
    let book: BookRecord
    var body: some View {
        HStack(spacing: 14) {
            BookCoverView(book: book).frame(width: 59, height: 84)
            VStack(alignment: .leading, spacing: 6) {
                Text(book.title).font(.headline).lineLimit(1)
                Text(book.author + " · " + book.fileType.label).font(.caption).foregroundStyle(.secondary)
                Text(book.currentChapterTitle).font(.caption).lineLimit(1)
                ProgressView(value: book.progress).tint(Color.pine)
            }
        }
    }
}

private struct BookDetailSheet: View {
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.dismiss) private var dismiss
    let bookID: UUID
    @State private var title = ""
    @State private var category = "未分类"

    @State private var author = ""
    @State private var cover: PhotosPickerItem?
    @State private var newCover: Data?
    @State private var export: ShareFile?
    @State private var exporting = false
    @State private var failure: String?
    @State private var deleting = false
    @State private var replacing = false
    @State private var replacement: BookRecord?
    @State private var loadingFile = false
    @State private var splitPreview: BookRecord?

    private func previewSplit(_ book: BookRecord, _ mode: ChapterSplit) {
        loadingFile = true
        Task {
            defer { loadingFile = false }
            do { splitPreview = try await Task.detached { try TXTParser.resplit(book, using: mode) }.value }
            catch { failure = error.localizedDescription }
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                if let book = library.book(id: bookID) {
                    Section {
                        HStack(spacing: 18) {
                            PhotosPicker(selection: $cover, matching: .images) {
                                BookCoverView(book: book)
                                    .overlay { if let newCover, let image = UIImage(data: newCover) { Image(uiImage: image).resizable().scaledToFill() } }
                                .frame(width: 90, height: 126)
                                .clipShape(RoundedRectangle(cornerRadius: 10))
                                .overlay(alignment: .bottomTrailing) { Image(systemName: "camera.circle.fill").font(.title2).foregroundStyle(.white, Color.pine) }
                            }
                            VStack(alignment: .leading, spacing: 8) {
                                Text(book.author).foregroundStyle(.secondary)
                                Label("\(book.chapters.count) " + (book.fileType == .comic ? "页" : "章"), systemImage: "list.number")
                                Label(book.fileType.label, systemImage: "doc")
                                Label("\(Int(book.progress * 100))%", systemImage: "chart.line.uptrend.xyaxis")
                            }
                        }
                    }
                    Section("书籍信息") {
                        TextField("书名", text: $title)
                        TextField("作者", text: $author)
                        TextField("分类", text: $category)
                    }
                    if book.fileType == .txt, book.originalData != nil, book.origin == nil,
                       book.remoteFileType?.hasPrefix("online-") != true, book.pendingDownloadID == nil {
                        Section("TXT 目录") {
                            Menu {
                                ForEach(ChapterSplit.allCases, id: \.rawValue) { mode in
                                    Button(mode.label) { previewSplit(book, mode) }
                                }
                            } label: {
                                LabeledContent("分章关键词", value: (ChapterSplit(rawValue: book.chapterSplitMode ?? 0) ?? .automatic).label)
                            }.disabled(loadingFile)
                        }
                    }
                    if let origin = book.origin {
                        Section("在线连载") {
                            Text(origin.sourceName)
                            Toggle("从原书源自动更新", isOn: Binding(
                                get: { UserDefaults.standard.bool(forKey: "auto.\(bookID)") },
                                set: { UserDefaults.standard.set($0, forKey: "auto.\(bookID)") }
                            ))
                        }
                    }
                    Section("导出") {
                        ForEach(BookExport.formats(for: book)) { format in
                            Button(format.label, systemImage: "square.and.arrow.up") {
                                exporting = true
                                Task {
                                    defer { exporting = false }
                                    do {
                                        let url = try await Task.detached { try BookExport.file(book, format: format) }.value
                                        export = ShareFile(url: url)
                                    } catch { failure = error.localizedDescription }
                                }
                            }.disabled(exporting || (format == .md && book.notes.isEmpty))
                        }
                        if exporting { ProgressView() }
                    }
                    if !book.bookDescription.isEmpty {
                        Section("简介") { Text(book.bookDescription) }
                    }
                    Section {
                        Button(book.isPinned ? "取消置顶" : "置顶书籍") { library.togglePin(id: bookID) }
                        Button(book.finishedAt == nil ? "标记为已读完" : "恢复为正在阅读") { library.toggleFinished(id: bookID) }
                        Button("重新关联本地文件", systemImage: "doc.badge.arrow.up") { replacing = true }
                            .disabled(loadingFile || book.pendingDownloadID != nil)
                        if loadingFile { ProgressView("解析新文件…") }
                        Button("删除书籍", role: .destructive) {
                            deleting = true
                        }
                    }
                }
            }
            .navigationTitle("书籍详情")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        library.updateBook(id: bookID) {
                            if let newCover { $0.coverData = newCover; $0.syncContentHash = nil }
                            if !author.isEmpty { $0.author = author }
                            $0.title = title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? $0.title : title
                            $0.category = category.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "未分类" : category
                        }
                        dismiss()
                    }
                }
            }
            .sheet(item: $export) { ShareSheet(url: $0.url) }
            .alert("删除书籍和全部标记？", isPresented: $deleting) {
                Button("删除", role: .destructive) { library.deleteBooks([bookID]); dismiss() }
                Button("取消", role: .cancel) {}
            }
            .fileImporter(isPresented: $replacing, allowedContentTypes: importableBookTypes) { result in
                guard case .success(let file) = result else { return }
                loadingFile = true
                Task {
                    defer { loadingFile = false }
                    do { replacement = try await Task.detached { try BookImporter.importBook(from: file) }.value }
                    catch { failure = error.localizedDescription }
                }
            }
            .alert("应用新目录？", isPresented: Binding(get: { splitPreview != nil }, set: { if !$0 { splitPreview = nil } }), presenting: splitPreview) { preview in
                Button("取消", role: .cancel) {}
                Button("应用") {
                    guard library.book(id: bookID)?.updatedAt == preview.updatedAt else {
                        failure = "书籍已变更，请重新分章"
                        return
                    }
                    library.updateBook(id: bookID) { $0 = preview }
                }
            } message: { preview in
                Text("共 \(preview.chapters.count) 章。将按原文位置调整进度、书签和笔记。")
            }
            .alert("替换本书正文？", isPresented: Binding(get: { replacement != nil }, set: { if !$0 { replacement = nil } }), presenting: replacement) { new in
                Button("取消", role: .cancel) {}
                Button("确认替换", role: .destructive) {
                    if library.rebind(bookID,to:new) { dismiss() }
                    else { failure = "未能替换，原书仍然保留。请检查剩余空间、文件及下载任务。" }
                }
            } message: { new in
                Text("新文件《\(new.title)》共 \(new.chapters.count) 章。将保留原书名、分类和批注，并解除在线书源绑定。若两版目录不同，定位可能有偏差。")
            }
            .alert("操作失败", isPresented: Binding(get: { failure != nil }, set: { _ in failure = nil })) {
                Button("好") {}
            } message: { Text(failure ?? "") }
            .onChange(of: cover) { _, value in
                Task { newCover = await value?.thumbnail(maximum: 1000) }
            }
            .onAppear {
                if let book = library.book(id: bookID) {
                    author = book.author
                    title = book.title
                    category = book.category
                }
            }
        }
    }
}

struct ShareFile: Identifiable {
    let url: URL
    var id: URL { url }
}

struct ShareSheet: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> UIActivityViewController {
        let activity = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        activity.completionWithItemsHandler = { _, _, _, _ in try? FileManager.default.removeItem(at: url) }
        return activity
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

extension PhotosPickerItem {
    func thumbnail(maximum: CGFloat, png: Bool = false) async -> Data? {
        guard let bytes = try? await loadTransferable(type: Data.self),
              let image = UIImage(data: bytes),
              let scaled = await image.byPreparingThumbnail(ofSize: CGSize(width: maximum, height: maximum)) else { return nil }
        return png ? scaled.pngData() : scaled.jpegData(compressionQuality: 0.86)
    }
}
