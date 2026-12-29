import SwiftUI

struct PreviewRoute: Identifiable, Hashable {
    let index: Int
    var offset = 0
    var id: Int { index }
}

struct NovelChapterList: View {
    let detail: OnlineBookDetail
    let open: (Int) -> Void
    @State private var query = ""
    @State private var reversed = false

    private var matches: [Int] {
        var indices = detail.chapters.indices.filter {
            query.isEmpty || detail.chapters[$0].title.localizedStandardContains(query)
        }
        if reversed { indices.reverse() }
        return indices
    }
    var body: some View {
        List(matches, id: \.self) { index in
            Button { open(index) } label: {
                HStack(spacing: 12) {
                    Text(String(index + 1)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    Text(detail.chapters[index].title).foregroundStyle(.primary).lineLimit(2)
                    Spacer()
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                }.contentShape(Rectangle())
            }.accessibilityIdentifier("chapter.\(index)")
        }
        .listStyle(.plain)
        .navigationTitle("可读目录 · \(detail.chapters.count) 章")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, prompt: "搜索章节")
        .toolbar { Button(reversed ? "正序" : "倒序") { reversed.toggle() } }
    }
}

/// Previews deliberately do not create a BookRecord, a job or a sync event.
struct NovelPreview: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduced
    @EnvironmentObject private var library: LibraryStore
    @AppStorage("online.previews.v1") private var recent = Data()
    let service: OnlineBookService
    let detail: OnlineBookDetail
    @State private var index: Int
    @State private var anchor: Int
    @State private var content: Chapter?
    @State private var error: String?
    @State private var retry = 0
    @State private var catalog = false
    @State private var settings = false
    @State private var visible = true

    init(_ service: OnlineBookService, detail: OnlineBookDetail, route: PreviewRoute) {
        self.service = service
        self.detail = detail
        _index = State(initialValue: route.index)
        _anchor = State(initialValue: route.offset)
    }

    private var preferences: ReaderPreferences { library.archive.preferences }

    var body: some View {
        ZStack {
            preferences.theme.background.ignoresSafeArea()
            if let content {
                PreviewPages(chapter: content, preferences: preferences, anchor: $anchor) { step in
                    if step == 0 {
                        withAnimation(reduced ? nil : .snappy) { visible.toggle() }
                    } else { navigate(index + step) }
                }
                .id(content.id)
                .padding(.vertical, 56)
            } else if let error {
                ContentUnavailableView {
                    Label("暂时无法试读", systemImage: "wifi.exclamationmark")
                } description: { Text(error) } actions: { Button("重试") { retry += 1 } }
            } else { ProgressView("正在读取章节…") }
            if visible || content == nil {
                VStack(spacing: 0) {
                    HStack {
                        RoundAction("退出试读", "chevron.left") { save(); dismiss() }
                        Spacer()
                        Text(detail.chapters[safe: index]?.title ?? detail.title)
                            .font(.headline).lineLimit(1)
                        Spacer()
                        RoundAction("排版", "textformat.size") { settings = true }
                    }
                    Spacer()
                    HStack {
                        Button("上一章") { navigate(index - 1) }.disabled(index == 0)
                        Spacer()
                        Button { catalog = true } label: {
                            Label("\(index + 1) / \(detail.chapters.count)", systemImage: "list.bullet")
                        }.accessibilityLabel("试读目录")
                        Spacer()
                        Button("下一章") { navigate(index + 1) }.disabled(index + 1 >= detail.chapters.count)
                    }
                    .padding(.horizontal, 20).frame(minHeight: 46)
                    .crystal(Capsule())
                }.frame(maxWidth: 760).padding(.horizontal, 12).padding(.vertical, 5)
            }
        }
        .preferredColorScheme([ReaderTheme.deepGreen, .dark].contains(preferences.theme) ? .dark : .light)
        .task(id: [index, retry]) {
            content = nil
            error = nil
            do {
                let chapter = try await service.preview(detail, at: index)
                try Task.checkCancellation()
                anchor = min(max(0, anchor), max(0, chapter.content.utf16.count - 1))
                content = chapter
                save()
            } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
        .task(id: anchor) {
            try? await Task.sleep(for: .milliseconds(450))
            if !Task.isCancelled { save() }
        }
        .onDisappear { save() }
        .sheet(isPresented: $catalog) {
            NavigationStack {
                NovelChapterList(detail: detail) { next in catalog = false; navigate(next) }
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { catalog = false } } }
            }
        }
        .sheet(isPresented: $settings) { ReaderSettingsSheet(preferences: $library.archive.preferences) }
    }

    private func save() {
        guard content != nil, let ref = detail.chapters[safe: index] else { return }
        recent = RecentPreview(result: detail.result, chapter: ref, offset: anchor).saving(in: recent)
    }

    private func navigate(_ next: Int) {
        guard detail.chapters.indices.contains(next), next != index else { visible = true; return }
        save()
        content = nil
        index = next
        anchor = 0
        visible = true
    }
}

private struct PreviewPages: View {
    let chapter: Chapter
    let preferences: ReaderPreferences
    @Binding var anchor: Int
    var turn: (Int) -> Void
    @State private var layout: ReadingLayout?
    @Environment(\.accessibilityReduceMotion) private var reduced

    private struct Key: Hashable {
        let size: CGSize
        let preferences: ReaderPreferences
    }

    var body: some View {
        GeometryReader { geometry in
            let size = CGSize(width: preferences.readingWidth(geometry.size.width), height: max(90, geometry.size.height))
            Group {
                if let layout {
                    ReadingSurface(layout: layout, curl: !layout.scroll && !reduced && preferences.simulatedTurn == true,
                                   background: preferences.theme.background, offset: anchor, request: 0,
                                   action: turn, changed: { anchor = $0 }, select: { _ in }, annotations: false)
                        .id("\(layout.scroll)-\(preferences.simulatedTurn == true)-\(reduced)")
                        .frame(width: size.width, height: size.height)
                } else { ProgressView() }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .task(id: Key(size: size, preferences: preferences)) {
                layout = ReadingLayout(chapter: chapter, notes: [], preferences: preferences, size: size)
            }
        }
    }
}

struct RecentPreviews: View {
    @Binding var data: Data
    let open: (RecentPreview) -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("最近在线阅读").readingTitle(20)
                Spacer()
                Button("清空") { data = Data() }.font(.caption)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(RecentPreview.decode(data)) { value in
                        Button { open(value) } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(value.result.bookName).font(.subheadline.bold())
                                Text(value.chapter.title).font(.caption).foregroundStyle(.secondary)
                                Text(value.result.sourceName).font(.caption2).foregroundStyle(Color.pine)
                            }.lineLimit(1).frame(width: 150, alignment: .leading)
                                .padding(14).background(.background, in: RoundedRectangle(cornerRadius: 15))
                        }.buttonStyle(PressBook())
                    }
                }
            }
        }
    }
}
