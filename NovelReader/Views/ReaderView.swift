import SwiftUI
import UIKit

struct ReaderView: View {
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduced
    let bookID: UUID
    @State private var chapter = 0
    @State private var offset = 0
    @State private var request = 0
    @State private var scrollY = 0
    @State private var visible = false
    @State private var started: Date?
    @State private var layout: ReadingLayout?
    @State private var sheet: ReaderLibraryTab?
    @State private var settings = false
    @State private var selection: ReaderSelection?
    @State private var message: String?
    @State private var scrub: Double?
    @State private var initial = true
    @State private var beforeBrightness: CGFloat?
    @State private var lastLight: ReaderTheme = .light
    @AppStorage("reader.hintSeen") private var seen = false
    @State private var hint = false

    var onClose: (() -> Void)? = nil

    private func exitReader() {
        if let onClose { onClose() } else { dismiss() }
    }

    private var p: ReaderPreferences { library.archive.preferences }
    private var book: BookRecord? { library.book(id: bookID) }
    private var page: Int { layout?.page(at: offset) ?? 0 }
    private var dark: Bool { p.theme == .dark || p.theme == .deepGreen }
    private var marked: Bool { library.isBookmarked(bookID: bookID, chapterIndex: chapter, pageIndex: page, offset: offset) }

    var body: some View {
        Group {
            if book?.fileType == .comic {
                ComicReaderView(bookID: bookID, onClose: { exitReader() })
                    .environmentObject(library)
            } else {
                textReaderBody
            }
        }
    }

    private var textReaderBody: some View {
        GeometryReader { geo in
            let size = CGSize(width: p.readingWidth(geo.size.width), height: max(90, geo.size.height - 82))
            ZStack {
                p.theme.background.ignoresSafeArea()
                if let book, book.chapters.indices.contains(chapter) {
                    let current = book.chapters[chapter]
                    let notes = book.notes.filter { $0.chapterIndex == chapter }
                    VStack(spacing: 0) {
                        HStack {
                            Text(book.title).lineLimit(1)
                            Spacer()
                            if marked { Image(systemName: "bookmark.fill").foregroundStyle(Color.seal) }
                            Text(Date(), style: .time)
                        }.frame(height: 36).opacity(visible ? 0 : 0.6)
                        if p.mode == .scroll {
                            ContinuousReader(book: book, chapter: chapter, offset: offset, scrollY: scrollY, request: request,
                                             preferences: p, size: size, toggle: { tap(0) }, changed: { index, location, pixels in
                                if chapter != index { chapter = index }
                                scrollY = pixels
                                relocate(location)
                            }, select: { selection = $0 })
                            .frame(width: size.width, height: size.height)
                        } else if let layout, !layout.scroll, layout.chapterID == current.id {
                            ReadingSurface(layout: layout, curl: p.simulatedTurn == true && !layout.scroll && !reduced,
                                           background: p.theme.background, offset: offset, request: request,
                                           action: tap, changed: relocate, select: { selection = $0 },
                                           savedScrollY: scrollY, scrolled: { scrollY = $0 })
                                .id("\(current.id)-\(layout.scroll)-\(p.simulatedTurn == true)-\(reduced)")
                                .frame(width: size.width, height: size.height)
                        } else {
                            ProgressView().frame(width: size.width, height: size.height)
                        }
                        HStack(spacing: 10) {
                            Button { jump(chapter - 1) } label: {
                                Image(systemName: "chevron.left").frame(width: 32, height: 44)
                            }.disabled(chapter == 0).accessibilityLabel("上一章")
                            Text("\(chapter + 1) / \(book.expectedChapters ?? book.chapters.count) 章").lineLimit(1)
                            Spacer()
                            if p.mode == .paged, let layout {
                                let start = layout.spread(at: offset) + 1
                                let end = min(start + layout.columns - 1, layout.ranges.count)
                                Text(start == end ? "\(start) / \(layout.ranges.count) 页" : "\(start)–\(end) / \(layout.ranges.count) 页")
                                    .monospacedDigit().accessibilityIdentifier("reader.page")
                            }
                            Button { tap(1) } label: {
                                Image(systemName: "chevron.right").frame(width: 32, height: 44)
                            }.accessibilityLabel("下一章")
                        }.frame(height: 46).opacity(visible ? 0 : 0.7)
                    }
                    .frame(width: size.width)
                    .font(.caption).foregroundStyle(p.theme.foreground)
                    .task(id: LayoutKey(id: current.id, size: size, settings: p, notes: notes)) {
                        guard !Task.isCancelled, p.mode == .paged else { layout = nil; return }
                        let updated = ReadingLayout(chapter: current, notes: notes, preferences: p, size: size, original: book.originalData)
                        if book.currentPageStartOffset == nil && initial && chapter == book.currentChapterIndex && p.mode == .paged && updated.ranges.indices.contains(book.currentPageIndex) {
                            offset = updated.offset(book.currentPageIndex)
                        }
                        if chapter == book.currentChapterIndex { initial = false }
                        layout = updated
                    }
                    if visible {
                        LinearGradient(stops: [
                            .init(color: p.theme.background, location: 0), .init(color: p.theme.background.opacity(0), location: 0.13),
                            .init(color: p.theme.background.opacity(0), location: 0.69), .init(color: p.theme.background, location: 0.96)
                        ], startPoint: .top, endPoint: .bottom).allowsHitTesting(false)
                        controls(book)
                    }
                    if hint || message != nil {
                        Text(message ?? "轻点中央打开菜单，长按文字做批注")
                            .font(.footnote.weight(.medium)).padding(.horizontal, 18).padding(.vertical, 12)
                            .crystal(Capsule()).allowsHitTesting(false)
                            .transition(.opacity).frame(maxHeight: .infinity, alignment: .bottom).padding(.bottom, visible ? 172 : 60)
                    }
                } else { Button("返回书架") { exitReader() } }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(p.theme.background.ignoresSafeArea())
        .preferredColorScheme(dark ? .dark : .light)
        .interactiveDismissDisabled(p.mode == .scroll)
        .statusBarHidden(true)
        .persistentSystemOverlays(visible ? .automatic : .hidden)
        .onAppear {
            guard let book else { return }
            chapter = max(0, min(book.currentChapterIndex, book.chapters.count - 1))
            offset = max(0, min(book.currentPageStartOffset ?? 0, book.chapters[safe: chapter]?.content.utf16.count ?? 0))
            scrollY = book.scrollY ?? 0
            if p.mode == .scroll { request += 1 }
            started = Date()
#if !targetEnvironment(macCatalyst)
            beforeBrightness = UIScreen.main.brightness
#endif
        }
        .task {
            if !seen {
                seen = true
                hint = true
                try? await Task.sleep(for: .seconds(3))
                withAnimation { hint = false }
            }
        }
        .task(id: message) {
            guard message != nil else { return }
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { withAnimation { message = nil } }
        }
        .task(id: [chapter, offset]) {
            try? await Task.sleep(for: .milliseconds(650))
            if !Task.isCancelled { save() }
        }
        .onChange(of: p) { old, new in
            if old.textSize != new.textSize || old.lineSpacing != new.lineSpacing ||
                old.font != new.font || old.paragraphSpacing != new.paragraphSpacing ||
                old.pageMargin != new.pageMargin || old.firstLineIndent != new.firstLineIndent {
                scrollY = 0
            }
        }
        .onChange(of: p.mode) { _, _ in scrollY = 0; request += 1 }
        .onChange(of: phase) { _, phase in
            if phase == .active { started = Date() } else { finishSession() }
        }
        .onDisappear {
            finishSession()
#if !targetEnvironment(macCatalyst)
            if let beforeBrightness { UIScreen.main.brightness = beforeBrightness }
#endif
        }
        .sheet(item: $sheet) { tab in
            ReaderLibrarySheet(bookID: bookID, initial: tab, chapter: chapter, onSelect: { index, start in
                jump(index, to: start)
            })
        }
        .sheet(isPresented: $settings) { ReaderSettingsSheet(preferences: $library.archive.preferences) }
        .sheet(item: $selection) { item in NoteEditorSheet(bookID: bookID, chapter: item.chapterIndex ?? chapter, page: page, selection: item) }
    }

    private struct LayoutKey: Equatable {
        let id: UUID
        let size: CGSize
        let settings: ReaderPreferences
        let notes: [ReadingNote]
    }

    private func controls(_ book: BookRecord) -> some View {
        VStack(spacing: 0) {
            HStack {
                RoundAction("返回书架", "chevron.left") { exitReader() }
                Spacer()
                Text(book.title).font(.subheadline.bold()).lineLimit(1).padding(.horizontal, 16).frame(height: 42).crystal(Capsule())
                Spacer()
                RoundAction(marked ? "删除书签" : "添加书签", marked ? "bookmark.fill" : "bookmark") {
                    let text = book.chapters[chapter].content as NSString
                    library.toggleBookmark(bookID: bookID, chapterIndex: chapter, pageIndex: page, offset: offset,
                                           summary: String(text.substring(from: min(offset, text.length)).prefix(90)))
                }.sensoryFeedback(.selection, trigger: marked)
            }.transition(.move(edge: .top).combined(with: .opacity))
            Spacer()
            VStack(spacing: 12) {
                HStack {
                    Text(book.chapters[Int(scrub ?? Double(chapter))].title).lineLimit(1)
                    Spacer()
                    Text("\(Int(scrub ?? Double(chapter)) + 1) / \(book.chapters.count)").monospacedDigit()
                }.font(.footnote.weight(.medium))
                if book.chapters.count > 1 {
                    HStack {
                        Button { jump(chapter - 1) } label: { Image(systemName: "backward.end.fill") }.disabled(chapter == 0)
                        Slider(value: Binding(get: { scrub ?? Double(chapter) }, set: { scrub = $0 }),
                               in: 0...Double(book.chapters.count - 1), step: 1) { editing in
                            if !editing, let scrub { self.scrub = nil; jump(Int(scrub)) }
                        }
                        Button { tap(1) } label: { Image(systemName: "forward.end.fill") }
                    }
                }
                HStack {
                    control("目录", "list.bullet") { sheet = .chapters }
                    control("书签", "bookmark") { sheet = .bookmarks }
                    control("批注", "highlighter") { sheet = .notes }
                    control(dark ? "日间" : "夜间", dark ? "sun.max" : "moon") {
                        if !dark { lastLight = p.theme }
                        library.archive.preferences.theme = dark ? lastLight : .dark
                    }
                    control("排版", "textformat.size") { settings = true }
                }
            }
            .padding(19).crystal(RoundedRectangle(cornerRadius: 28))
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
        .frame(maxWidth: 760).padding(.horizontal, 14).padding(.vertical, 5)
        .foregroundStyle(.primary)
    }

    private func control(_ title: String, _ icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: icon).font(.title3)
                Text(title).font(.caption)
            }.frame(maxWidth: .infinity, minHeight: 46)
        }.buttonStyle(PressBook())
    }

    private func tap(_ step: Int) {
        hint = false
        if step == 0 {
            withAnimation(reduced ? .linear(duration: 0.12) : .spring(duration: 0.37, bounce: 0.16)) { visible.toggle() }
        } else if let book, chapter + step >= book.chapters.count {
            if book.pendingDownloadID != nil { message = "下一章还在下载中" }
            else if book.finishedAt == nil {
                library.updateBook(id: bookID) { $0.finishedAt = Date() }
                message = "全书读完"
            } else { message = "已是最后一页" }
        } else if step < 0 && chapter == 0 { message = "已是第一页" }
        else { jump(chapter + step, to: step < 0 ? Int.max : 0) }
    }

    private func relocate(_ value: Int) {
        offset = value
        if visible { withAnimation { visible = false } }
    }

    private func jump(_ index: Int, to location: Int = 0) {
        guard let content = book?.chapters[safe: index]?.content else { return }
        chapter = index
        scrollY = 0
        offset = min(max(0, location), max(0, content.utf16.count - 1))
        request += 1
        withAnimation { visible = false }
        save()
    }

    private func save() {
        guard let book, book.chapters.indices.contains(chapter) else { return }
        let index = layout?.chapterID == book.chapters[chapter].id ? page : 0
        library.updateProgress(bookID: bookID, chapterIndex: chapter, pageIndex: index, offset: offset, scrollY: p.mode == .scroll ? scrollY : 0)
    }

    private func finishSession() {
        guard let started else { return }
        save()
        library.recordReadingSession(bookID: bookID, startedAt: started)
        self.started = nil
    }
}

private struct ComicReaderView: View {
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.scenePhase) private var phase
    let bookID: UUID
    let onClose: () -> Void
    @State private var page = 0
    @State private var visible = true
    @State private var catalog = false
    @State private var started: Date?

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let book = library.book(id: bookID), let chapter = book.chapters[safe: page] {
                ComicPage(chapter: chapter, archive: book.originalData, jump: { jump(page + $0, book) })
                    .id(chapter.id)
                    .contentShape(Rectangle())
                    .onTapGesture { withAnimation { visible.toggle() } }
                if visible {
                    VStack(spacing: 0) {
                        HStack {
                            RoundAction("返回书架", "chevron.left") { onClose() }
                            Spacer()
                            Text(book.title).font(.headline).lineLimit(1)
                            Spacer()
                            let marked = library.isBookmarked(bookID: bookID, chapterIndex: page, pageIndex: 0)
                            RoundAction(marked ? "删除书签" : "添加书签", marked ? "bookmark.fill" : "bookmark") {
                                library.toggleBookmark(bookID: bookID, chapterIndex: page, pageIndex: 0, summary: book.title)
                            }
                            RoundAction("漫画目录", "list.bullet") { catalog = true }
                        }
                        .padding(.horizontal).padding(.vertical, 7).background(.black.opacity(0.82))
                        Spacer()
                        HStack(spacing: 12) {
                            Button { jump(page - 1, book) } label: {
                                Image(systemName: "chevron.left").frame(width: 40, height: 44)
                            }.disabled(page == 0).accessibilityLabel("上一页")
                            if book.chapters.count > 1 {
                                Slider(value: Binding(get: { Double(page) }, set: { jump(Int($0.rounded()), book) }),
                                       in: 0...Double(book.chapters.count - 1), step: 1)
                            }
                            Text("\(page + 1) / \(book.chapters.count)").font(.footnote.monospacedDigit())
                            Button { jump(page + 1, book) } label: {
                                Image(systemName: "chevron.right").frame(width: 40, height: 44)
                            }.disabled(page == book.chapters.count - 1).accessibilityLabel("下一页")
                        }
                        .padding(.horizontal).padding(.vertical, 7).background(.black.opacity(0.82))
                    }
                    .foregroundStyle(.white).tint(.white)
                }
            } else {
                Button("返回书架", action: onClose)
            }
        }
        .statusBarHidden(true)
        .sheet(isPresented: $catalog) {
            ReaderLibrarySheet(bookID: bookID, initial: .chapters, chapter: page) { index, _ in
                if let book = library.book(id: bookID) { jump(index, book) }
            }
        }
        .onAppear {
            if let book = library.book(id: bookID) { jump(book.currentChapterIndex, book) }
            started = Date()
        }
        .onChange(of: phase) { _, value in
            if value == .active { started = Date() } else { finish() }
        }
        .onDisappear { finish() }
    }

    private func jump(_ index: Int, _ book: BookRecord) {
        guard book.chapters.indices.contains(index) else { return }
        page = index
        library.updateProgress(bookID: bookID, chapterIndex: page)
    }

    private func finish() {
        guard let started else { return }
        library.recordReadingSession(bookID: bookID, startedAt: started)
        self.started = nil
    }
}

private struct ComicPage: View {
    let chapter: Chapter
    let archive: Data?
    let jump: (Int) -> Void
    @State private var image: CGImage?
    @State private var loading = true
    @State private var zoom: CGFloat = 1
    @GestureState private var pinch: CGFloat = 1

    var body: some View {
        GeometryReader { geo in
            ScrollView([.horizontal, .vertical], showsIndicators: false) {
                Group {
                    if chapter.content.hasPrefix("text:") {
                        Text(String(chapter.content.dropFirst(5))).font(.title3).lineSpacing(7)
                            .padding(.horizontal, 24).padding(.vertical, 70).frame(width: geo.size.width)
                    } else if let image {
                        Image(decorative: image, scale: 1)
                            .resizable().scaledToFit()
                            .frame(width: geo.size.width * min(5, max(1, zoom * pinch)))
                    } else if loading {
                        ProgressView().tint(.white)
                    } else {
                        Text("无法读取漫画页面，请重新关联原文件")
                    }
                }
                .frame(minWidth: geo.size.width, minHeight: geo.size.height)
            }
            .foregroundStyle(.white)
            .simultaneousGesture(MagnificationGesture()
                .updating($pinch) { value, state, _ in state = value }
                .onEnded { zoom = min(5, max(1, zoom * $0)) })
            .simultaneousGesture(DragGesture(minimumDistance: 30).onEnded { drag in
                let delta = drag.translation
                if zoom == 1, abs(delta.width) > max(55, abs(delta.height) * 1.5) {
                    jump(delta.width < 0 ? 1 : -1)
                }
            })
        }
        .task {
            guard let archive, chapter.content.hasPrefix("image:") else { loading = false; return }
            let decoded = await Task.detached(priority: .userInitiated) {
                ComicParser.pageImage(from: archive, reference: chapter.content)
            }.value
            guard !Task.isCancelled else { return }
            image = decoded
            loading = false
        }
    }
}

extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}

struct ReaderSettingsSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Binding var preferences: ReaderPreferences
#if !targetEnvironment(macCatalyst)
    @State private var brightness = Double(UIScreen.main.brightness)
#endif

    var body: some View {
        NavigationStack {
            Form {
                Section("阅读方式") {
                    Picker("模式", selection: $preferences.mode) {
                        ForEach(ReaderMode.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    if preferences.mode == .paged {
                        Picker("宽屏排版", selection: Binding(get: { preferences.columns ?? .automatic }, set: { preferences.columns = $0 })) {
                            ForEach(ReaderColumns.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                        }
                        Text("空间不足时暂用单栏，展开窗口后恢复原来的选择。").font(.caption).foregroundStyle(.secondary)
                        Picker("翻页效果", selection: Binding(get: { preferences.simulatedTurn ?? false }, set: { preferences.simulatedTurn = $0 })) {
                            Text("平移").tag(false)
                            Text("仿真卷页").tag(true)
                        }
                    }
#if !targetEnvironment(macCatalyst)
                    LabeledContent("亮度") {
                        Slider(value: $brightness, in: 0.05...1)
                            .frame(maxWidth: 220)
                            .onChange(of: brightness) { _, value in UIScreen.main.brightness = value }
                    }
#endif
                }
                Section("排版") {
                    slider("字号", value: $preferences.textSize, range: 14...30, suffix: "\(Int(preferences.textSize))")
                    slider("行距", value: $preferences.lineSpacing, range: 2...20, suffix: "\(Int(preferences.lineSpacing))")
                    slider("段距", value: $preferences.paragraphSpacing, range: 0...16, suffix: "\(Int(preferences.paragraphSpacing))")
                    Stepper("首行缩进：\(preferences.firstLineIndent) 字", value: $preferences.firstLineIndent, in: 0...4)
                    slider("页边距", value: $preferences.pageMargin, range: 12...40, suffix: "\(Int(preferences.pageMargin))")
                    Picker("字体", selection: $preferences.font) {
                        ForEach(ReaderFont.allCases) { Text($0.rawValue).tag($0) }
                    }
                }
                Section("主题") {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 90))], spacing: 12) {
                        ForEach(ReaderTheme.allCases) { theme in
                            Button { preferences.theme = theme } label: {
                                VStack(spacing: 7) {
                                    RoundedRectangle(cornerRadius: 9)
                                        .fill(theme.background)
                                        .frame(height: 52)
                                        .overlay {
                                            Text("Aa").font(.headline).foregroundStyle(theme.foreground)
                                            if preferences.theme == theme {
                                                Image(systemName: "checkmark.circle.fill")
                                                    .foregroundStyle(Color.pine)
                                                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                                                    .padding(5)
                                            }
                                        }
                                    Text(theme.rawValue).font(.caption).foregroundStyle(.primary)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
            .navigationTitle("阅读设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
    }

    private func slider(_ title: String, value: Binding<Double>, range: ClosedRange<Double>, suffix: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack { Text(title); Spacer(); Text(suffix).foregroundStyle(.secondary) }
            Slider(value: value, in: range, step: 1)
        }
    }
}
