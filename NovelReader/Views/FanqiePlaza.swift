import SwiftUI
import Combine

@MainActor
final class FanqieFeed: ObservableObject {
    @Published var page: FanqiePage?
    @Published var loading = false
    @Published var message = ""
    private var ticket = UUID()
    private static var cache = [String:FanqiePage]()

    func load(_ query: FanqieQuery, picks: Bool = false, force: Bool = false) async {
        guard !Task.isCancelled else { return }
        let token = UUID()
        ticket = token
        let key = picks ? "home-" + query.channel.id : query.url.path
        let saved = Self.cache[key]
        page = saved
        loading = false
        message = ""
        if !force, let saved, Date().timeIntervalSince(saved.date) < 900 { return }
        loading = true
        defer { if ticket == token { loading = false } }
        do {
            let result = try await FanqieCharts.fetch(query,picks:picks)
            guard ticket == token, !Task.isCancelled else { return }
            if result.incomplete { message = "部分作品暂未加载" }
            else { Self.cache[key] = result }
            page = result
        } catch {
            guard ticket == token, !Task.isCancelled else { return }
            message = saved == nil ? "暂未获取作品，请重试" : "刷新失败，已保留上次结果"
        }
    }
}

struct FanqiePlaza: View {
    let channel: PlazaChannel
    @Binding var selected: PlazaBook?
    @StateObject private var home = FanqieFeed()
    @StateObject private var board = FanqieFeed()
    @State private var rotation = 0
    @State private var categories = [BoardOption]()
    @AppStorage("fq.male.category") private var male = "1140:东方仙侠"
    @AppStorage("fq.female.category") private var female = "749:青春甜宠"
    @AppStorage("fq.male.fresh") private var maleFresh = false
    @AppStorage("fq.female.fresh") private var femaleFresh = false
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.scenePhase) private var phase

    private var query: FanqieQuery {
        var q = FanqieQuery(channel)
        let pair = (channel == .male ? male : female).split(separator:":",maxSplits:1)
        if pair.count == 2, String(pair[0]).range(of:"^[0-9]{1,9}$",options:.regularExpression) != nil {
            q.category = BoardOption(name:String(pair[1]),value:String(pair[0]))
        }
        q.fresh = channel == .male ? maleFresh : femaleFresh
        return q
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment:.leading,spacing:0) {
                picks.padding(.top,8).padding(.bottom,22)
                filters
                HStack(spacing:12) {
                    if board.loading { ProgressView().controlSize(.small) }
                    Text(board.message.isEmpty ? (board.loading ? "正在更新…" : "按在读人数排名") : board.message)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("刷新") { Task { await board.load(query,force:true) } }.disabled(board.loading)
                    Link("原榜 ↗",destination:query.url)
                }.font(.caption).padding(.vertical,12)
                if let books = board.page?.books {
                    ForEach(books) { book in
                        Button { selected = book } label: { PlazaRankRow(book:book) }.buttonStyle(PressBook())
                            .accessibilityIdentifier("fq-rank-\(book.rank)")
                        Divider().padding(.leading,104)
                    }
                    if books.isEmpty { Text("该分类暂无上榜作品").font(.subheadline).foregroundStyle(.secondary) }
                    Link("到番茄查看完整榜单 ↗",destination:query.url)
                        .font(.subheadline.bold()).frame(maxWidth:.infinity).padding(.vertical,22)
                }
            }.padding(.horizontal,20).padding(.bottom,32)
        }
        .onReceive(board.$page) { page in
            if let page, !page.categories.isEmpty { categories = page.categories }
        }
        .task(id:phase) {
            if phase == .active { await home.load(FanqieQuery(channel),picks:true) }
        }
        .task(id:query.url.absoluteString + String(phase == .active)) {
            if phase == .active { await board.load(query) }
        }
        .refreshable {
            async let featured: Void = home.load(FanqieQuery(channel),picks:true,force:true)
            await board.load(query,force:true)
            await featured
        }
    }

    private var filters: some View {
        HStack(spacing:10) {
            Picker("榜单",selection:channel == .male ? $maleFresh : $femaleFresh) {
                Text("阅读榜").tag(false)
                Text("新书榜").tag(true)
            }.pickerStyle(.segmented).frame(maxWidth:180)
            Spacer(minLength:0)
            Menu {
                ForEach(categories) { choice in
                    Button {
                        let value = choice.value + ":" + choice.name
                        if channel == .male { male = value } else { female = value }
                    } label: {
                        if query.category == choice { Label(choice.name,systemImage:"checkmark") }
                        else { Text(choice.name) }
                    }
                }
            } label: {
                HStack(spacing:4) {
                    Text(query.category.name).lineLimit(1)
                    Image(systemName:"chevron.down").font(.caption2.bold())
                }.font(.subheadline.weight(.medium)).padding(.horizontal,12).padding(.vertical,9)
                    .background(Color.pine.opacity(0.1),in:Capsule())
            }.disabled(categories.isEmpty)
        }
    }

    private var picks: some View {
        let books = home.page?.books ?? []
        let featured = (0..<min(3,books.count)).map { books[($0 + rotation) % books.count] }
        return VStack(alignment:.leading,spacing:14) {
            HStack {
                Text(channel.rawValue+"精选").readingTitle(22)
                Spacer()
                if !home.message.isEmpty {
                    Button("重试") { Task { await home.load(query,picks:true,force:true) } }
                } else if books.count > 3 {
                    Button("换一批",systemImage:"arrow.triangle.2.circlepath") {
                        withAnimation(reduced ? nil : .snappy) { rotation = (rotation+3) % books.count }
                    }.font(.subheadline.weight(.medium))
                }
            }
            if !home.message.isEmpty { Text(home.message).font(.caption).foregroundStyle(.secondary) }
            if home.loading && books.isEmpty { ProgressView().frame(maxWidth:.infinity,minHeight:145) }
            HStack(alignment:.top,spacing:17) {
                ForEach(featured) { book in
                    Button { selected = book } label: {
                        VStack(alignment:.leading,spacing:5) {
                            PlazaCover(book:book).aspectRatio(0.72,contentMode:.fit).padding(.bottom,4)
                            Text(book.title).font(.subheadline.weight(.semibold)).lineLimit(2,reservesSpace:true)
                            Text(book.author).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }.frame(maxWidth:.infinity,alignment:.leading)
                    }.buttonStyle(PressBook()).transition(.opacity.combined(with:.scale(scale:0.96)))
                }
            }
        }
    }
}
