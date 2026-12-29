import SwiftUI
import UniformTypeIdentifiers

enum MangaRoute: Hashable, Identifiable {
    case search(String, MangaQuery)
    case work(MangaWork)
    case read(String)
    case opds(String)
    case sources, install, offline, history, follow, updates, folders
    var id: Self { self }
    static var browse: Self { .search("", MangaQuery()) }
}

struct ComicOpening: Identifiable {
    let id = UUID()
    let item: MangaFavorite
    let issue: MangaIssue
    let provider: MangaProvider?
    var offline: MangaOfflineJob?
    var page: Int?
}

private struct MangaNavigationKey: EnvironmentKey {
    static let defaultValue: (MangaRoute) -> Void = { _ in }
}
private struct MangaReaderKey: EnvironmentKey {
    static let defaultValue: (ComicOpening) -> Void = { _ in }
}
extension EnvironmentValues {
    var openManga: (MangaRoute) -> Void {
        get { self[MangaNavigationKey.self] }
        set { self[MangaNavigationKey.self] = newValue }
    }
    var readManga: (ComicOpening) -> Void {
        get { self[MangaReaderKey.self] }
        set { self[MangaReaderKey.self] = newValue }
    }
}

struct MangaFlow: View {
    let root: MangaRoute
    let close: () -> Void
    @State private var path: [MangaRoute] = []
    @State private var reading: ComicOpening?
    @ObservedObject private var store = MangaLibrary.shared
    @Environment(\.accessibilityReduceMotion) private var reduced
    var body: some View {
        ZStack {
            NavigationStack(path: $path) {
                destination(root)
                    .navigationDestination(for: MangaRoute.self) { route in destination(route) }
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("关闭", systemImage: "xmark") { close() }.labelStyle(.iconOnly)
                                .accessibilityIdentifier("manga.close")
                        }
                    }
            }.disabled(reading != nil).accessibilityHidden(reading != nil)
            if let reading {
                OnlineMangaReader(opening: reading) { self.reading = nil }
                    .id(reading.id).frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.black.ignoresSafeArea())
                    .transition(reduced ? .opacity : .opacity.combined(with: .scale(scale: 0.98)))
                    .zIndex(1)
            }
        }
        .animation(reduced ? nil : .easeOut(duration: 0.2), value: reading?.id)
        .environment(\.openManga, { path.append($0) })
        .environment(\.readManga, { reading = $0 })
        .alert("漫画书架", isPresented: Binding(get: { store.error != nil }, set: { if !$0 { store.error = nil } })) {
            Button("知道了") { store.error = nil }
        } message: { Text(store.error ?? "") }
    }

    @ViewBuilder private func destination(_ route: MangaRoute) -> some View {
        Group {
            switch route {
            case .search(let source, let q): MangaSearchView(source: source, query: q).navigationTitle("搜漫画")
            case .work(let work): MangaDetailView(work: work)
            case .read(let id):
                if let book = store.item(id) { MangaDetailView(work: book.work, resume: true) }
                else { ContentUnavailableView("找不到收藏", systemImage: "books.vertical") }
            case .sources: MangaSourcesView()
            case .install: ComicInstallView()
            case .opds(let id): OPDSBrowser(id: id)
            case .offline: OfflineListView()
            case .history: ComicHistoryView()
            case .follow: PixivFollowing()
            case .updates: MangaUpdatesView()
            case .folders: ComicFolderView()
            }
        }.navigationBarTitleDisplayMode(.inline)
    }
}

struct MangaCover: View {
    let item: MangaWork
    var pixels = 480
    @State private var image: CGImage?
    @ObservedObject private var library = MangaLibrary.shared
    var body: some View {
        let source = library.provider(item.source)
        GeometryReader { geo in
            ZStack {
                LinearGradient(colors: [.pine.opacity(0.14), .pine.opacity(0.04)], startPoint: .topLeading, endPoint: .bottomTrailing)
                if let image {
                    Image(decorative: image, scale: 1).resizable().scaledToFill()
                        .frame(width: geo.size.width, height: geo.size.height)
                } else {
                    Image(systemName: item.status == "插画" ? "paintpalette" : "book.pages")
                        .font(.title2).foregroundStyle(Color.pine.opacity(0.55))
                }
            }.frame(width: geo.size.width, height: geo.size.height).clipped()
        }
        .clipShape(RoundedRectangle(cornerRadius: 11))
        .overlay(RoundedRectangle(cornerRadius: 11).stroke(.primary.opacity(0.08)))
        .accessibilityHidden(true)
        .task(id: "\(item.id):\(source?.imageNamespace ?? ""):\(source?.enabled ?? false)") {
            image = nil
            guard let source, source.enabled, let url = try? source.cover(item) else { return }
            do {
                let bytes = try await source.image(url)
                let value = await Task.detached(priority: .utility) { ComicParser.thumbnail(bytes, pixels: pixels) }.value
                if !Task.isCancelled { image = value }
            } catch { }
        }
        .onDisappear { image = nil }
    }
}

struct MangaCard: View {
    let item: MangaWork
    var badge = ""
    var caption = ""
    var list = false
    @Environment(\.dynamicTypeSize) private var size
    var body: some View {
        let row = list || size.isAccessibilitySize
        let layout = row ? AnyLayout(HStackLayout(alignment: .center, spacing: 14)) : AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
        layout {
            MangaCover(item: item)
                .aspectRatio(item.status == "插画" ? 1 : 0.73, contentMode: .fit)
                .frame(width: row ? 76 : nil)
                .overlay(alignment: .bottomLeading) {
                    if !badge.isEmpty {
                        Text(badge).font(.caption2.weight(.semibold)).lineLimit(1).padding(.horizontal, 8).padding(.vertical, 4)
                            .background(.black.opacity(0.68), in: Capsule()).foregroundStyle(.white).padding(6)
                    }
                }
            VStack(alignment: .leading, spacing: 4) {
                Text(item.displayTitle).font(.subheadline.weight(.semibold)).lineLimit(row ? 3 : 2, reservesSpace: !row)
                Text(caption.isEmpty ? item.author : caption).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                if row, !item.displaySummary.isEmpty { Text(item.displaySummary).lineLimit(2).font(.caption).foregroundStyle(.secondary) }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
        .foregroundStyle(.primary).contentShape(Rectangle()).accessibilityElement(children: .combine)
    }
}

struct ComicMessage: View {
    let message: String
    var action: (() -> Void)?
    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "book.closed").font(.title2).foregroundStyle(Color.pine)
            Text(message).font(.subheadline).multilineTextAlignment(.center).foregroundStyle(.secondary)
            if let action { Button("重试", action: action).buttonStyle(.bordered) }
        }.frame(maxWidth: .infinity).padding(.vertical, 32)
    }
}

extension View {
    func comicChip(_ active: Bool) -> some View {
        font(.subheadline.weight(.medium)).foregroundStyle(active ? Color.white : Color.primary)
            .padding(.horizontal, 13).padding(.vertical, 9)
            .background(active ? Color(red: 0.065, green: 0.345, blue: 0.303) : Color.secondary.opacity(0.10), in: Capsule())
            .frame(minHeight: 44)
    }
}
