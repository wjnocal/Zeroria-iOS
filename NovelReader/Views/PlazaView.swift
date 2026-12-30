import SwiftUI

struct PlazaView: View {
    @StateObject private var model = PlazaStore()
    @Environment(\.guideFocus) private var guide
    @AppStorage("plaza.fanqie") private var preferredFanqie = false
    private var fanqie: Bool { guide == nil && preferredFanqie }
    @AppStorage("plaza.channel") private var channel: PlazaChannel = .male
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var selected: PlazaBook?
    @State private var rotation = 0
    @State private var showAll = false
    @State private var showBoards = false
    @Environment(\.areaActive) private var areaActive
    @State private var appeared = false
    @State private var pendingSearch: String?
    let search: (String) -> Void

    private var monthly: PlazaSnapshot? { model.channel == channel ? model.charts[.monthly] : nil }
    private var fresh: [PlazaBook] { model.channel == channel ? model.charts[.newBooks]?.books ?? [] : [] }
    private var featured: [PlazaBook] {
        guard !fresh.isEmpty else { return [] }
        return (0..<min(3,fresh.count)).map { fresh[(rotation + $0) % fresh.count] }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("广场").readingTitle(31)
                Spacer()
                Picker("频道", selection: $channel) {
                    ForEach(PlazaChannel.allCases) { item in Text(item.rawValue).tag(item) }
                }.pickerStyle(.segmented).frame(width: 146)
            }
            .guideSpot(.plaza)
            .padding(.horizontal,20).padding(.top,14).padding(.bottom,12)
            Picker("平台",selection:Binding(get:{ fanqie },set:{ preferredFanqie = $0 })) {
                Text("起点中文网").tag(false)
                Text("番茄小说").tag(true)
            }.pickerStyle(.segmented).guideSpot(.channels).padding(.horizontal,20).padding(.bottom,10)
            if fanqie {
                FanqiePlaza(channel:channel,selected:$selected).id(channel)
            } else {
                qidian
            }
        }
        .readingSurface()
        .background(Color.paper)
        .sheet(item:$selected, onDismiss: {
            if let pendingSearch { self.pendingSearch = nil; search(pendingSearch) }
        }) { book in
            PlazaDetail(book:book,channel:channel) { value in
                pendingSearch = value
                selected = nil
            }
        }
    }

    private var qidian: some View {
        ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        Color.clear.frame(height: 1).id("top")
                        recommendations.padding(.bottom,24)
                        Button { showBoards = true } label: {
                            HStack {
                                Image(systemName:"list.number")
                                Text("全部榜单").font(.headline)
                                Spacer()
                                Text("畅销 · 推荐 · 新书").font(.caption)
                                Image(systemName:"chevron.right").font(.caption.bold())
                            }.padding(.horizontal,16).frame(minHeight:48)
                                .background(Color.pine.opacity(0.09),in:RoundedRectangle(cornerRadius:16))
                        }.accessibilityIdentifier("plaza-boards").guideSpot(.boards).padding(.bottom,20)
                        chartHeading
                        if let chart = monthly {
                            ForEach(chart.books) { item in
                                Button { selected = item } label: { PlazaRankRow(book:item) }
                                    .buttonStyle(PressBook())
                                    .accessibilityIdentifier("plaza-rank-\(item.rank)")
                                if item.rank < chart.books.count { Divider().padding(.leading, 104) }
                            }
                            if let message = model.errors[.monthly] { notice(message,.monthly) }
                            if model.loadingMore {
                                ProgressView("正在读取更多排名").frame(maxWidth:.infinity).padding()
                            } else {
                                Button("继续查看排名",systemImage:"chevron.down") { Task { await model.more() } }
                                    .buttonStyle(.bordered).buttonBorderShape(.capsule)
                                    .frame(maxWidth:.infinity).padding(.vertical,16).disabled(!model.loading.isEmpty)
                            }
                        } else {
                            unavailable(.monthly)
                        }
                    }
                    .padding(.horizontal,20).padding(.bottom,30)
                }
                .refreshable { await model.load(channel,force:true) }
                .accessibilityIdentifier("plaza.scroll")
                .onChange(of: guide?.step) { _,key in if key == .boards { proxy.scrollTo("top",anchor:.top) } }
                .onChange(of: channel) { _,_ in rotation = 0; proxy.scrollTo("top",anchor:.top) }
        }
        .onAppear { appeared = true }
        .onDisappear { appeared = false }
        .task(id: "\(channel.rawValue)-\(phase == .active)-\(appeared)-\(areaActive)-\(guide == nil)") {
            guard appeared, areaActive, guide == nil, phase == .active else { return }
            if ProcessInfo.processInfo.readerIsTesting && !ProcessInfo.processInfo.arguments.contains("-ReaderUITest") &&
                ProcessInfo.processInfo.environment["READER_LIVE_TEST"] != "1" { return }
            await model.load(channel)
            while !Task.isCancelled {
                try? await Task.sleep(for:.seconds(900))
                if !Task.isCancelled { await model.load(channel) }
            }
        }
        .sheet(isPresented:$showBoards, onDismiss:{
            if let pendingSearch { self.pendingSearch = nil; search(pendingSearch) }
        }) {
            BoardDirectory(channel:channel,close:{ showBoards = false }) { title in
                pendingSearch = title; showBoards = false
            }
        }
        .sheet(isPresented:$showAll, onDismiss: {
            if let pendingSearch { self.pendingSearch = nil; search(pendingSearch) }
        }) {
            NavigationStack {
                List(fresh) { book in
                    NavigationLink {
                        PlazaDetail(book:book,channel:channel) { value in
                            pendingSearch = value
                            showAll = false
                        }
                    }
                    label: { PlazaRankRow(book:book) }
                }
                .listStyle(.plain).navigationTitle(model.charts[.newBooks]?.boardName ?? "人气新书")
                .toolbar { Button("完成") { showAll = false } }
            }
        }
    }

    private var recommendations: some View {
        VStack(alignment:.leading,spacing:14) {
            HStack {
                Button { showAll = true } label: {
                    HStack(spacing:6) {
                        Text(model.charts[.newBooks]?.boardName ?? "人气新书").readingTitle(22)
                        Image(systemName:"chevron.right").font(.caption.weight(.bold)).foregroundStyle(.secondary)
                    }.foregroundStyle(.primary)
                }.disabled(fresh.isEmpty)
                Spacer()
                if fresh.count > 3 {
                    Button("换一批",systemImage:"arrow.triangle.2.circlepath") {
                        withAnimation(reduced ? nil : .snappy) { rotation = (rotation + 3) % fresh.count }
                    }.font(.subheadline.weight(.medium))
                }
            }
            if fresh.isEmpty {
                unavailable(.newBooks).frame(minHeight:145)
            } else {
                HStack(alignment:.top,spacing:17) {
                    ForEach(featured) { book in
                        Button { selected = book } label: {
                            VStack(alignment:.leading,spacing:5) {
                                PlazaCover(book:book).aspectRatio(0.72,contentMode:.fit).padding(.bottom,4)
                                Text(book.title).font(.subheadline.weight(.semibold)).lineLimit(2,reservesSpace:true)
                                Text(book.author).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }.frame(maxWidth:.infinity,alignment:.leading)
                        }.buttonStyle(PressBook()).accessibilityIdentifier("plaza-pick-\(book.id)").transition(.opacity.combined(with:.scale(scale:0.96)))
                    }
                }
                if let error = model.errors[.newBooks] { notice(error,.newBooks) }
            }
        }.padding(.top,8)
    }

    private var chartHeading: some View {
        VStack(alignment:.leading,spacing:6) {
            HStack {
                Text("月票总榜").readingTitle(24)
                if model.loading.contains(.monthly) { ProgressView().controlSize(.small) }
                Spacer()
                Link(destination:PlazaList.monthly.url(for:channel)) {
                    Label("起点原榜",systemImage:"arrow.up.right").font(.caption.weight(.medium))
                }
            }
            if let monthly {
                Text("当月 · \(channel.rawValue)全站  /  \(monthly.date.formatted(.dateTime.month().day().hour().minute().locale(Locale(identifier:"zh_CN")))) 更新")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }.padding(.bottom,6)
    }

    @ViewBuilder private func unavailable(_ kind: PlazaList) -> some View {
        if model.channel == channel, let error = model.errors[kind] {
            notice(error,kind)
        } else {
            ProgressView(kind == .monthly ? "正在读取月票总榜" : "正在挑选新书").font(.footnote)
                .frame(maxWidth:.infinity,minHeight:135)
        }
    }

    private func notice(_ error: String,_ kind: PlazaList) -> some View {
        VStack(spacing:10) {
            Text(error).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
            HStack(spacing:22) {
                Button("重新加载") { Task { await model.load(channel,force:true) } }
                Link("查看起点原榜",destination:kind.url(for:channel))
            }.font(.subheadline)
        }.frame(maxWidth:.infinity).padding(.vertical,18)
    }
}

struct PlazaCover: View {
    let book: PlazaBook
    @State private var loaded: (id: String, image: UIImage)?
    @Environment(\.scenePhase) private var scenePhase
    var body: some View {
        GeometryReader { geo in
            ZStack {
                if let loaded, loaded.id == book.id {
                    Image(uiImage: loaded.image).resizable().scaledToFill()
                } else {
                    ZStack {
                        Color.pine.opacity(0.12)
                        Text(String(book.title.prefix(1))).readingTitle(geo.size.width * 0.40).foregroundStyle(Color.pine)
                    }
                }
            }.frame(width:geo.size.width,height:geo.size.height).clipped()
                .clipShape(RoundedRectangle(cornerRadius:geo.size.width * 0.065))
                .shadow(color:.black.opacity(0.13),radius:5,y:3)
        }.accessibilityHidden(true)
        .task(id: "\(book.id)-\(book.fanqieCover?.absoluteString ?? "")-\(scenePhase == .active)") {
            guard scenePhase == .active, loaded?.id != book.id else { return }
            for delay in [0, 15, 60] {
                if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
                guard !Task.isCancelled else { return }
                if let data = await QidianCoverStore.shared.data(for: book.id,fanqieCover:book.fanqieCover),
                   let image = UIImage(data: data), !Task.isCancelled {
                    withAnimation(.easeOut(duration: 0.2)) { loaded = (book.id, image) }
                    return
                }
            }
        }
    }
}

struct PlazaRankRow: View {
    let book: PlazaBook
    var body: some View {
        HStack(spacing:12) {
            Text(String(format:"%02d",book.rank)).font(.system(size:18,weight:.semibold,design:.rounded))
                .foregroundStyle(book.rank <= 3 ? Color.seal : Color.secondary).frame(width:35)
            PlazaCover(book:book).frame(width:50,height:70)
            VStack(alignment:.leading,spacing:5) {
                Text(book.title).font(.headline).lineLimit(2)
                Text([book.author,book.category].filter { !$0.isEmpty }.joined(separator:" · "))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                Text(book.votes.isEmpty ? book.words : book.votes)
                    .font(.caption.weight(.semibold)).foregroundStyle(Color.pine).monospacedDigit()
            }
            Spacer(minLength:0)
        }.padding(.vertical,12).contentShape(Rectangle()).accessibilityElement(children:.combine)
    }
}

private struct PlazaDetail: View {
    @Environment(\.dismiss) var dismiss
    let book: PlazaBook
    let channel: PlazaChannel
    let search: (String) -> Void
    var body: some View {
        ScrollView {
            VStack(alignment:.leading,spacing:20) {
                HStack(alignment:.center,spacing:18) {
                    PlazaCover(book:book).frame(width:108,height:150)
                    VStack(alignment:.leading,spacing:10) {
                        Text(book.title).readingTitle(23)
                        Text(book.author).font(.subheadline)
                        Text([book.category,book.words].filter { !$0.isEmpty }.joined(separator:" · ")).font(.caption).foregroundStyle(.secondary)
                        if !book.votes.isEmpty { Text(book.votes).font(.subheadline.bold()).foregroundStyle(Color.pine) }
                    }
                }
                Button { search(book.isFanqie ? book.url(channel).absoluteString : book.title) } label: {
                    Label(book.isFanqie ? "番茄下载" : "在线搜这本书",
                          systemImage: book.isFanqie ? "arrow.down.circle.fill" : "magnifyingglass")
                        .frame(maxWidth:.infinity,minHeight:32)
                }.buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
                if book.isFanqie {
                    Button("在线搜这本书", systemImage: "magnifyingglass") { search(book.title) }
                        .buttonStyle(.bordered).buttonBorderShape(.capsule)
                    Text("将读取番茄目录。登录番茄账号后可下载账号有权限的章节。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if !book.intro.isEmpty {
                    Text("作品简介").readingTitle(20)
                    Text(book.intro).font(.body).lineSpacing(7).textSelection(.enabled)
                }
                Link(book.isFanqie ? "到番茄查看作品 ↗" : "到起点查看作品 ↗",destination:book.url(channel)).font(.subheadline.bold())
            }.padding(22).padding(.top,32)
        }
        .background(Color.paper)
        .overlay(alignment:.topTrailing) {
            Button { dismiss() } label: {
                Image(systemName:"xmark").font(.system(size:18,weight:.medium))
                    .frame(width:44,height:44).crystal(Circle(),active:true)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain).accessibilityLabel("关闭").accessibilityIdentifier("plaza-close")
            .padding(10)
        }
        .presentationDragIndicator(.visible)
        .presentationDetents([.large])
    }
}

private struct BoardDirectory: View {
    @State var channel: PlazaChannel
    let close: () -> Void
    let search: (String) -> Void

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment:.leading, spacing:20) {
                    Picker("频道", selection:$channel) {
                        ForEach(PlazaChannel.allCases) { Text($0.rawValue).tag($0) }
                    }.pickerStyle(.segmented)
                    let boards = PublicBoard.available(channel)
                    ForEach(["热门作品","新书排行"], id:\.self) { group in
                        Text(group).readingTitle(21)
                        LazyVGrid(columns:[GridItem(.adaptive(minimum:145), spacing:10)],spacing:10) {
                            ForEach(boards.filter { $0.group == group }) { board in
                                NavigationLink {
                                    BoardResults(query:BoardQuery(board:board,channel:channel),search:search)
                                } label: {
                                    HStack(spacing:5) {
                                        Text(board.name).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                                        Spacer(minLength:0)
                                        Image(systemName:"chevron.right").font(.caption.bold()).foregroundStyle(Color.pine)
                                    }.padding(.horizontal,13).frame(maxWidth:.infinity,minHeight:54)
                                        .background(.background,in:RoundedRectangle(cornerRadius:16))
                                }.buttonStyle(PressBook())
                            }
                        }
                    }
                    Link("起点排行榜 ↗",destination:URL(string:"https://www." + (channel == .male ? "qidian.com" : "qdmm.com") + "/rank/")!)
                }.padding(20)
            }
            .background(Color.paper)
            .navigationTitle("全部榜单").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("完成",action:close) }
        }
    }
}

private struct BoardResults: View {
    @State var query: BoardQuery
    let search: (String) -> Void
    @StateObject private var model = BoardStore()
    @State private var selected: PlazaBook?
    @State private var pending: String?
    @State private var categories = [BoardOption]()
    @State private var periods = [BoardOption]()

    var body: some View {
        VStack(spacing:0) {
            HStack(spacing:12) {
                if !categories.isEmpty { filter("全部分类",categories,$query.category) }
                if query.board.slug == "yuepiao" { filter("当月",BoardQuery.months(),$query.period) }
                else if !periods.isEmpty { filter(periods.first?.name ?? "周期",Array(periods.dropFirst()),$query.period) }
                Spacer(minLength:0)
                Link("原榜 ↗",destination:query.url)
            }.font(.subheadline.weight(.medium)).padding(.horizontal,18).padding(.vertical,10)
            ScrollView {
                LazyVStack(alignment:.leading,spacing:0) {
                    HStack {
                        Text(query.channel.rawValue)
                        if let date = model.date { Text(date,format:.dateTime.month().day().hour().minute()) + Text(" 更新") }
                        Spacer()
                        Button("刷新",systemImage:"arrow.clockwise") { Task { await model.load(query,refresh:true) } }
                            .disabled(model.loading)
                    }.font(.caption).foregroundStyle(.secondary).padding(.vertical,8)
                    if let message = model.message {
                        Text(message).font(.footnote).foregroundStyle(.secondary).padding(.vertical,10)
                    }
                    if let page = model.page {
                        ForEach(page.books) { book in
                            Button { selected = book } label: { PlazaRankRow(book:book) }.buttonStyle(PressBook())
                            Divider().padding(.leading,102)
                        }
                        if !model.loading, query.next(page.nextPath,count:page.books.count) != nil {
                            Button("继续查看排名",systemImage:"chevron.down") {
                                Task { await model.load(query,more:true) }
                            }.buttonStyle(.bordered).buttonBorderShape(.capsule).frame(maxWidth:.infinity).padding()
                        }
                    } else if !model.loading {
                        Button("重新加载") { Task { await model.load(query,refresh:true) } }
                            .frame(maxWidth:.infinity).padding()
                    }
                    if model.loading { ProgressView("正在读取排名").frame(maxWidth:.infinity).padding() }
                }.padding(.horizontal,20)
            }.id(query).refreshable { await model.load(query,refresh:true) }
        }
        .background(Color.paper)
        .navigationTitle(query.board.name).navigationBarTitleDisplayMode(.inline)
        .task(id:query) { await model.load(query) }
        .onReceive(model.$page) { page in
            if let page {
                if !page.categories.isEmpty { categories = page.categories }
                if !page.periods.isEmpty { periods = page.periods }
            }
        }
        .sheet(item:$selected,onDismiss:{
            if let pending { self.pending = nil; search(pending) }
        }) { book in
            PlazaDetail(book:book,channel:query.channel) { value in pending = value; selected = nil }
        }
    }

    private func filter(_ title: String, _ options: [BoardOption], _ binding: Binding<String>) -> some View {
        Menu {
            Picker(title,selection:binding) {
                Text(title).tag("")
                ForEach(options) { Text($0.name).tag($0.value) }
            }
        } label: {
            HStack(spacing:4) {
                Text(options.first { $0.value == binding.wrappedValue }?.name ?? title)
                Image(systemName:"chevron.down").font(.caption2.bold())
            }.padding(.horizontal,10).padding(.vertical,9).background(Color.pine.opacity(0.1),in:Capsule())
        }
    }
}
