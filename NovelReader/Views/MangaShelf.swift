import SwiftUI
import UserNotifications

struct MangaShelf: View {
    let query: String
    let list: Bool
    let columns: Int
    let gridLimit: CGFloat
    @ObservedObject private var library = MangaLibrary.shared
    @Environment(\.openManga) private var open
    @Environment(\.dynamicTypeSize) private var size
    @AppStorage("manga.shelf.kind") private var kind = "全部"
    @AppStorage("manga.shelf.group") private var category = "全部收藏"
    @AppStorage("manga.shelf.sort") private var sort = "最近阅读"
    @State private var selection = Set<String>()
    @State private var remove = false
    @State private var move = false
    @State private var group = ""
    private var shown: [MangaFavorite] {
        let value = library.books.filter { item in
            if !query.isEmpty && !(item.work.displayTitle + item.work.author).localizedCaseInsensitiveContains(query) { return false }
            if category != "全部收藏" && item.category != category { return false }
            switch kind {
            case "漫画": return item.work.status != "插画"
            case "插画": return item.work.status == "插画"
            case "有更新": return !item.unread.isEmpty
            case "未读": return item.lastRead == nil
            case "在读": return item.lastRead != nil && !item.complete
            case "读完": return item.complete
            default: return true
            }
        }
        return value.sorted { a, b in
            if a.pinned != b.pinned { return a.pinned }
            switch sort {
            case "作者": return a.work.author.localizedStandardCompare(b.work.author) == .orderedAscending
            case "来源": return a.work.source < b.work.source
            case "收藏时间": return a.added > b.added
            default: return a.lastRead ?? a.added > b.lastRead ?? b.added
            }
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                if selection.isEmpty {
                    Menu {
                        Picker("收藏夹", selection: $category) {
                            ForEach(["全部收藏","未分类"] + library.state.groups, id: \.self) { Text($0) }
                        }
                        Button("管理收藏夹") { open(.folders) }
                    } label: { Label(category, systemImage: "folder").font(.headline) }
                    Spacer()
                    Menu {
                        Picker("筛选", selection: $kind) { ForEach(["全部","漫画","插画","未读","在读","读完","有更新"], id: \.self) { Text($0) } }
                        Picker("排序", selection: $sort) { ForEach(["最近阅读","作者","来源","收藏时间"], id: \.self) { Text($0) } }
                    } label: { Label(kind, systemImage: "line.3.horizontal.decrease.circle").font(.subheadline) }
                    Button("关注", systemImage: "person.2") { open(.follow) }.font(.subheadline)
                } else {
                    Text("已选 \(selection.count) 项")
                    Spacer()
                    Menu("移动") {
                        ForEach(["未分类"] + library.state.groups, id: \.self) { name in Button(name) { assign(name) } }
                        Button("新建收藏夹") { move = true }
                    }
                    Button("移出", role: .destructive) { remove = true }
                    Button("完成") { selection = [] }
                }
            }.frame(minHeight: 44)
            let row = list || size.isAccessibilitySize
            let results = shown
            if results.isEmpty {
                ComicMessage(message: "没有符合条件的收藏")
            } else {
                LazyVGrid(columns: Array(repeating:GridItem(.flexible(),spacing:14,alignment:.top),count:row ? 1 : columns), spacing: 16) {
                    ForEach(results) { item in
                        let id = item.id
                        Button {
                            if selection.isEmpty { open(.work(item.work)) }
                            else if !selection.insert(id).inserted { selection.remove(id) }
                        } label: {
                            MangaCard(item: item.work, badge: badge(item), caption: caption(item), list: row)
                                .overlay(alignment: .topTrailing) {
                                    if selection.contains(id) {
                                        Image(systemName: "checkmark.circle.fill").font(.title2).symbolRenderingMode(.palette)
                                            .foregroundStyle(.white, Color.pine).padding(6)
                                    }
                                }
                        }.buttonStyle(PressBook()).contextMenu {
                            Button("继续阅读", systemImage: "book") { open(.read(id)) }
                            Button("多选", systemImage: "checkmark.circle") { selection.insert(id) }
                            Button(item.pinned ? "取消置顶" : "置顶", systemImage: "pin") { library.edit(id) { $0.pinned.toggle() } }
                            Button(item.manuallyFinished ? "标为在读" : "标为读完", systemImage: "checkmark") {
                                library.edit(id) { $0.manuallyFinished.toggle() }
                            }
                            Button("移出书架", role: .destructive) { selection = [id]; remove = true }
                        }
                    }
                }.readingSurface(gridLimit)
            }
        }
        .onChange(of: selection.isEmpty ? [] : library.books.map(\.id)) { _, ids in
            selection.formIntersection(ids)
        }
        .onChange(of: library.state.groups, initial: true) { _, values in
            if !values.contains(category) && !["全部收藏","未分类"].contains(category) { category = "全部收藏" }
        }
        .alert("移出 \(selection.count) 项收藏？", isPresented: $remove) {
            Button("移出", role: .destructive) { for id in selection { library.forget(id) }; selection.removeAll() }
            Button("取消", role: .cancel) { selection.removeAll() }
        } message: { Text("离线文件不会被移除。") }
        .alert("新建收藏夹", isPresented: $move) {
            TextField("名称", text: $group)
            Button("新建并移动") {
                let name = String(group.trimmingCharacters(in: .whitespacesAndNewlines).prefix(32))
                guard !name.isEmpty, !["全部收藏","未分类"].contains(name) else { return }
                if !library.state.groups.contains(name) { library.set(\.groups, library.state.groups + [name]) }
                assign(name)
            }
            Button("取消", role: .cancel) {}
        }
    }
    private func assign(_ name: String) {
        for id in selection { library.edit(id) { $0.category = name } }
        selection.removeAll()
        category = name
    }
    private func badge(_ item: MangaFavorite) -> String {
        if !item.unread.isEmpty { return "\(item.unread.count) 话更新" }
        if item.pinned { return "置顶" }
        if item.complete { return "读完" }
        return library.provider(item.work.source)?.name ?? "来源待恢复"
    }
    private func caption(_ item: MangaFavorite) -> String {
        guard let issue = item.issues.first(where: { $0.id == item.current }) else { return item.work.author }
        return "\(issue.label) · \(item.page + 1) 页"
    }
}

struct ComicFolderView: View {
    @ObservedObject private var store = MangaLibrary.shared
    @State private var name = ""
    @State private var old: String?
    @State private var prompt = false
    var body: some View {
        List {
            Button("新建收藏夹", systemImage: "folder.badge.plus") { name = ""; old = nil; prompt = true }
            ForEach(store.state.groups, id: \.self) { group in
                HStack {
                    Text(group); Spacer()
                    Text("\(store.books.filter { $0.category == group }.count) 部").foregroundStyle(.secondary)
                    Menu {
                        Button("改名") { name = group; old = group; prompt = true }
                        Button("解散收藏夹", role: .destructive) { edit(group, to: nil) }
                    } label: { Image(systemName: "ellipsis.circle") }
                }
            }
        }.navigationTitle("收藏夹")
            .alert("收藏夹名称", isPresented: $prompt) {
                TextField("名称", text: $name)
                Button("保存") {
                    let new = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(32))
                    if !new.isEmpty && !["全部收藏","未分类"].contains(new) && !store.state.groups.contains(new) { edit(old, to: new) }
                }
                Button("取消", role: .cancel) {}
            }
    }
    private func edit(_ old: String?, to value: String?) {
        do {
            try store.change { state in
                if let old {
                    state.groups.removeAll { $0 == old }
                    for key in Array(state.books.keys) where state.books[key]?.category == old { state.books[key]?.category = value ?? "未分类" }
                }
                if let value { state.groups.append(value) }
            }
        } catch { store.error = error.localizedDescription }
    }
}

struct ComicHistoryView: View {
    @Environment(\.openManga) private var open
    @ObservedObject private var store = MangaLibrary.shared
    @State private var onlyPixiv = false
    var body: some View {
        List {
            Section("最近浏览 · 仅本机") {
                Toggle("仅 Pixiv", isOn: $onlyPixiv)
                ForEach(store.state.history.filter { !onlyPixiv || $0.work.isPixiv }) { book in
                    Button { open(.work(book.work)) } label: { MangaCard(item: book.work, list: true) }.buttonStyle(.plain)
                }
                Button("清空浏览记录", role: .destructive) {
                    store.set(\.history, onlyPixiv ? store.state.history.filter { !$0.work.isPixiv } : [])
                }
            }
            Section("疑似重复 · 同名同作者") {
                if store.duplicates.isEmpty { Text("没有疑似重复作品").foregroundStyle(.secondary) }
                ForEach(store.duplicates, id: \.first?.id) { group in
                    ForEach(group) { row in
                        Button { open(.work(row.work)) } label: {
                            LabeledContent(row.work.displayTitle, value: store.provider(row.work.source)?.name ?? "已停用")
                        }
                    }
                }
            }
            Section("屏蔽") {
                Button("解除作品屏蔽（\(store.state.ignored.count)）") { store.set(\.ignored, []) }
                Button("解除画师屏蔽（\(store.state.hiddenCreators.count)）") { store.set(\.hiddenCreators, []) }
            }
        }.navigationTitle("收藏与浏览")
    }
}

struct PixivFollowing: View {
    @ObservedObject private var store = MangaLibrary.shared
    @Environment(\.openManga) private var open
    @State private var items = [MangaWork]()
    @State private var cursor = 0
    @State private var loading = false
    @State private var error = ""
    var body: some View {
        List {
            Section("关注的画师 · 仅本机") {
                ForEach(store.state.following) { creator in
                    Button(creator.name) { open(.search("pixiv", MangaQuery(artist: creator.id))) }
                        .swipeActions {
                            Button("取消关注", role: .destructive) { store.set(\.following, store.state.following.filter { $0.id != creator.id }) }
                        }
                }
                if store.state.following.isEmpty { Text("在 Pixiv 作品详情中关注画师").foregroundStyle(.secondary) }
            }
            Section("最近投稿") {
                ForEach(items) { item in
                    Button { open(.work(item)) } label: { MangaCard(item: item, list: true) }.buttonStyle(.plain)
                }
                if !error.isEmpty { Text(error).font(.footnote) }
                if loading { ProgressView() }
                else if cursor < store.state.following.count { Button("加载画师动态") { Task { await more() } } }
            }
        }.navigationTitle("关注与动态")
            .task { if items.isEmpty { await more() } }
    }
    private func more() async {
        guard let provider = store.provider("pixiv"), provider.enabled, !loading else { return }
        loading = true; defer { loading = false }
        let batch = store.state.following.dropFirst(cursor).prefix(5)
        var known = Set(items.map(\.id))
        for person in batch {
            if Task.isCancelled { return }
            do {
                let found = try await provider.find(MangaQuery(artist: person.id))
                items += found.works.prefix(6).filter { store.visible($0) && known.insert($0.id).inserted }
            } catch { self.error = error.localizedDescription }
            cursor += 1
        }
        items.sort { (Int($0.key) ?? 0) > (Int($1.key) ?? 0) }
    }
}

struct MangaUpdatesView: View {
    @ObservedObject private var store = MangaLibrary.shared
    @Environment(\.openManga) private var open
    @State private var permission = ""
    var body: some View {
        List {
            Section {
                Button { Task { await store.check() } } label: {
                    HStack { Text("检查收藏更新"); Spacer(); if store.checking { ProgressView() } }
                }.disabled(store.checking)
                if !store.checkResult.isEmpty { Text(store.checkResult).font(.footnote) }
                Toggle("定时检查追更", isOn: Binding(get: { store.state.scheduled }, set: {
                    store.set(\.scheduled, $0); MangaSchedule.schedule()
                }))
                Toggle("通知我有新章节", isOn: Binding(get: { store.state.notify }, set: { value in
                    if !value { store.set(\.notify, false); return }
                    Task {
                        let allowed = (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert,.sound])) == true
                        store.set(\.notify, allowed)
                        if !allowed { permission = "通知未获许可，可在系统设置中开启" }
                    }
                })).disabled(!store.state.scheduled)
                if !permission.isEmpty { Text(permission).font(.footnote) }
            } footer: { Text("默认关闭。开启后约每 6 小时检查一次，实际时间取决于系统调度或下次打开应用。每次最多检查 10 位画师。") }
            ForEach(store.books.filter { $0.following && !$0.work.personal || !$0.unread.isEmpty }) { book in
                Button { open(.work(book.work)) } label: {
                    LabeledContent(book.work.displayTitle, value: store.state.missing.contains(book.id) ? "需核对目录" : "\(book.unread.count) 话更新")
                }
            }
        }.navigationTitle("追更中心")
    }
}
