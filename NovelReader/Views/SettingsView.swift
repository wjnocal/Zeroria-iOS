import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

struct SettingsView: View {
    @Environment(\.openManga) private var openManga
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var releases: AppUpdateChecker
    @AppStorage("appRelease.auto") private var autoCheck = true
    @State private var showingExporter = false
    @State private var showingImporter = false
    @State private var backupDocument: LibraryBackupDocument?

    @EnvironmentObject private var downloads: OnlineDownloadManager
    @AppStorage("appearance") private var appearance = 0
    @AppStorage("shelf.wallpaper") private var wallpaper = Data()
    @AppStorage("shelf.opacity") private var opacity = 0.2
    @AppStorage("guide.done") private var hidden = false
    @State private var avatar: PhotosPickerItem?
    @State private var background: PhotosPickerItem?
    @State private var crop: AvatarSelection?
    @State private var fanqieLogin = false
    @AppStorage("fanqie.web.enabled") private var fanqieWebEnabled = false
    @State private var pendingBackup: Data?
    @State private var guide = false
    @State private var choosingPicture = false
    @State private var forAvatar = false
    @State private var tasks = false
    @State private var typography = false

    @Environment(\.guideFocus) private var pointer
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.runLibraryCommand) private var navigate
    @State private var clearing = false
    @State private var cacheStatus = ""
    @FocusState private var nickname: Bool
    private func settingsColumn<Items:View>(_ role:String,wide:Bool,@ViewBuilder items:()->Items) -> some View {
        let children = items()
        return ScrollViewReader { proxy in
            Form { children }
                .scrollContentBackground(.hidden)
                .scrollDismissesKeyboard(.interactively)
                .task(id:"\(pointer?.step.rawValue ?? "")-\(wide)") {
                    guard let step = pointer?.step, step.area == .profile else { return }
                    let dest = step == .install ? GuideStep.comicSources : step
                    let left = dest == .columns || dest == .account
                    guard !wide || (role == "left") == left else { return }
                    try? await Task.sleep(for:.milliseconds(110))
                    if !Task.isCancelled { proxy.scrollTo(dest,anchor:.center) }
                }
        }
    }

    private var common: some View {
        Section("常用功能") {
            NavigationLink { WebDAVSettingsView() } label: { Label("WebDAV 同步",systemImage:"externaldrive.connected.to.line.below") }
                .id(GuideStep.sync).guideSpot(.sync)
            Button("下载管理",systemImage:"arrow.down.circle") { tasks = true }
                .id(GuideStep.downloads).guideSpot(.downloads)
            Button("清除临时缓存",systemImage:"internaldrive") { clearing = true }
                .id(GuideStep.cache).guideSpot(.cache)
            if !cacheStatus.isEmpty { Text(cacheStatus).font(.footnote).foregroundStyle(.secondary) }
            if let navigate {
                Button("本机导入",systemImage:"folder") { navigate(.importFile) }
                Button("在线搜书",systemImage:"magnifyingglass") { navigate(.novelSearch) }
            }
        }
    }

    private var personal: some View {
        Section {
            HStack(spacing: 14) {
                #if targetEnvironment(macCatalyst)
                Button { forAvatar = true; choosingPicture = true } label: { avatarContent }
                    .buttonStyle(.plain).accessibilityLabel("更换头像")
                #else
                PhotosPicker(selection: $avatar, matching: .images) {
                    avatarContent
                }.buttonStyle(.plain).accessibilityLabel("更换头像")
                #endif
                VStack(alignment: .leading, spacing: 5) {
                    TextField("昵称", text: $library.archive.userName).focused($nickname)
                        .font(.title3.bold())
                    Text("藏书 \(library.books.count) 本   ·   阅读 \(library.totalReadingMinutes) 分钟").font(.caption).foregroundStyle(.secondary)
                }
            }
            if library.archive.avatar != nil {
                Button("移除头像", role: .destructive) { library.setAvatar(nil) }
            }
            Stepper("每日阅读目标：\(library.archive.dailyGoalMinutes) 分钟", value: $library.archive.dailyGoalMinutes, in: 5...240, step: 5)
        }
    }

    private var style: some View {
        Section("外观") {
            Picker("应用外观", selection: $appearance) {
                Text("跟随系统").tag(0)
                Text("浅色").tag(1)
                Text("深色").tag(2)
            }
            #if targetEnvironment(macCatalyst)
            Button("书架背景", systemImage: "photo.on.rectangle") { forAvatar = false; choosingPicture = true }
            #else
            PhotosPicker(selection: $background, matching: .images) {
                Label("书架背景", systemImage: "photo.on.rectangle")
            }
            #endif
            if !wallpaper.isEmpty {
                LabeledContent("不透明度") { Slider(value: $opacity, in: 0.05...0.65) }
                Button("恢复默认背景") { wallpaper = Data(); background = nil }
            }
            Button("阅读主题与排版", systemImage: "textformat.size") { typography = true }
                .id(GuideStep.columns).guideSpot(.columns)
        }
    }

    private var general: some View {
        Section("通用设置") {
            Button { openManga(.sources) } label: { Label("漫画源管理", systemImage: "rectangle.stack") }
                .id(GuideStep.comicSources).guideSpot(.comicSources,.install)
            NavigationLink { NovelSourcesView() } label: { Label("书源更新与检测", systemImage: "books.vertical") }
                .id(GuideStep.ruleUpdate).guideSpot(.ruleUpdate)
            NavigationLink { DownloadPreferencesView() } label: { Label("下载正文", systemImage: "doc.text") }
        }
    }

    private var data: some View {
        Section("数据") {
            NavigationLink { AllMarksView() } label: { Label("我的摘录", systemImage: "highlighter") }

            Button("导出 JSON 备份", systemImage: "square.and.arrow.up") {
                do {
                    backupDocument = LibraryBackupDocument(data: try library.backupData())
                    showingExporter = true
                } catch {
                    library.errorMessage = error.localizedDescription
                }
            }
            Text("JSON 包含本地书架、已保存的原件、阅读进度、书签批注、足迹和排版。站点登录、WebDAV 连接、下载任务和离线图缓存不在备份中。重要原件请另存一份。")
                .font(.caption).foregroundStyle(.secondary)
            Button("从备份恢复", systemImage: "arrow.clockwise.icloud") { showingImporter = true }
        }
    }

    private var account: some View {
        Section("账号") {
            Button {
                fanqieLogin = true
            } label: {
                Label(fanqieWebEnabled ? "管理番茄账号" : "登录番茄 SVIP", systemImage: "person.crop.circle.badge.checkmark")
            }
            .id(GuideStep.account).guideSpot(.account)
            Text(fanqieWebEnabled ? "已启用番茄网页登录，目录和章节下载会使用网页授权。" : "登录番茄官网后，可下载账号有权限阅读的章节。")
                .font(.caption).foregroundStyle(.secondary)
            if fanqieWebEnabled {
                Button("切回公开章节", role: .destructive) {
                    fanqieWebEnabled = false
                }
            }
        }
    }

    private var about: some View {
        Section("关于") {
            Button("阅读指南", systemImage: "questionmark.circle") { guide = true }.accessibilityIdentifier("profile.help")
            Toggle("显示书架入门清单", isOn: Binding(get: { !hidden }, set: { hidden = !$0 }))
            LabeledContent("Zeroria", value: ReaderIdentity.platform + " " + (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""))
            Toggle("每天自动检查 GitHub 更新", isOn: $autoCheck)
            Button(releases.checking ? "正在检查…" : "检查更新", systemImage: "arrow.triangle.2.circlepath") {
                Task { await releases.check(manual: true) }
            }.disabled(releases.checking)
            if let status = releases.status { Text(status).font(.caption).foregroundStyle(.secondary) }
            Link("Android 项目", destination: URL(string: "https://github.com/wjnocal/Zeroria-Android")!)
        }
    }

    var body: some View {
        NavigationStack {
            GeometryReader { geo in
                let wide = geo.size.width >= 754 && !typeSize.isAccessibilitySize
                HStack(alignment:.top,spacing:0) {
                    settingsColumn("left",wide:wide) {
                        personal
                        if !wide { common }
                        style
                        account
                        if !wide { general; data; about }
                    }
                    if wide {
                        settingsColumn("right",wide:wide) {
                            common
                            general
                            data
                            about
                        }
                    }
                }.readingSurface(wide ? ReaderWidth.shelf : ReaderWidth.form)
                .onChange(of:wide) { _,_ in
                    if nickname { Task { @MainActor in await Task.yield(); nickname = true } }
                }
            }
            .background(Color.paper)
            .alert("清理临时缓存？",isPresented:$clearing) {
                Button("清理",role:.destructive) {
                    Task {
                        do {
                            try await MangaCache.shared.clear(nil)
                            await QidianCoverStore.shared.clear()
                            cacheStatus = "已清理临时图片和榜单封面"
                        } catch { cacheStatus = "部分临时缓存未能清理，请稍后重试。" }
                    }
                }
                Button("取消",role:.cancel) {}
            } message: { Text("清理漫画临时图片和榜单封面。不会移除离线漫画、书籍文件、进度或下载断点。") }
            .navigationTitle("我的")
            .onChange(of: avatar) { _, selection in
                guard let selection else { return }
                Task {
                    let bytes = try? await selection.loadTransferable(type: Data.self)
                    guard avatar == selection else { return }
                    avatar = nil
                    prepareAvatar(bytes)
                }
            }
            .onChange(of: background) { _, selection in
                Task { if let data = await selection?.thumbnail(maximum: 1400) { wallpaper = data } }
            }
            #if targetEnvironment(macCatalyst)
            .fileImporter(isPresented: $choosingPicture, allowedContentTypes: [.image]) { result in
                guard case .success(let url) = result else { return }
                let avatarMode = forAvatar
                Task {
                    do {
                        let data = try await Task.detached(priority: .userInitiated) {
                            let scoped = url.startAccessingSecurityScopedResource()
                            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                            return try Data(contentsOf: url)
                        }.value
                        if avatarMode {
                            prepareAvatar(data)
                        } else if let preview = await UIImage(data: data)?.byPreparingThumbnail(ofSize: CGSize(width: 1400, height: 1400)),
                                  let bytes = preview.jpegData(compressionQuality: 0.85) {
                            wallpaper = bytes
                        } else { library.errorMessage = "无法读取背景图片" }
                    } catch { library.errorMessage = error.localizedDescription }
                }
            }
            #endif
            .sheet(isPresented: $tasks) { OnlineDownloadsView() }
            .sheet(isPresented: $fanqieLogin) {
                FanqieLoginView()
            }
            .sheet(isPresented: $guide) { GuideView() }
            .sheet(isPresented: $typography) { ReaderSettingsSheet(preferences: $library.archive.preferences) }
            .sheet(item: $crop) { selection in
                AvatarCropView(image: selection.image) { library.setAvatar($0) }
            }
            .alert("用备份替换本机书架？", isPresented: Binding(get: { pendingBackup != nil }, set: { _ in pendingBackup = nil }), presenting: pendingBackup) { data in
                Button("恢复", role: .destructive) {
                    do { try library.restore(from: data) } catch { library.errorMessage = error.localizedDescription }
                }
                Button("取消", role: .cancel) {}
            } message: { _ in Text("现有书籍、笔记和进度将被替换。WebDAV 账号保持不变。") }
            .fileExporter(
                isPresented: $showingExporter,
                document: backupDocument,
                contentType: .json,
                defaultFilename: "Zeroria-Backup"
            ) { result in
                if case .failure(let error) = result { library.errorMessage = error.localizedDescription }
            }
            .fileImporter(isPresented: $showingImporter, allowedContentTypes: [.json]) { result in
                do {
                    let url = try result.get()
                    let accessed = url.startAccessingSecurityScopedResource()
                    defer { if accessed { url.stopAccessingSecurityScopedResource() } }
                    guard !downloads.jobs.contains(where: { $0.state != .completed }) && !library.syncing else {
                        library.errorMessage = "请先完成下载和同步，避免覆盖恢复的数据。"
                        return
                    }
                    pendingBackup = try Data(contentsOf: url)
                } catch {
                    library.errorMessage = error.localizedDescription
                }
            }
            .alert("提示", isPresented: Binding(
                get: { library.errorMessage != nil },
                set: { if !$0 { library.errorMessage = nil } }
            )) {
                Button("知道了", role: .cancel) { library.errorMessage = nil }
            } message: {
                Text(library.errorMessage ?? "")
            }
        }
    }

    private func prepareAvatar(_ data: Data?) {
        guard let data, let image = UIImage(data: data) else {
            library.errorMessage = "无法读取图片文件"
            return
        }
        Task {
            let preview = await image.byPreparingThumbnail(ofSize: CGSize(width: 2048, height: 2048)) ?? image
            crop = AvatarSelection(image: preview)
        }
    }

    private var avatarContent: some View {
        Group {
            if let data = library.archive.avatar, let image = UIImage(data: data) {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Image(uiImage: UIImage(named: "River.png") ?? UIImage()).resizable().scaledToFill()
                    .frame(width: 145, height: 66).offset(x: -29)
            }
        }
        .frame(width: 66, height: 66).clipShape(Circle())
        .overlay(alignment: .bottomTrailing) {
            Image(systemName: "camera.circle.fill").font(.title3).foregroundStyle(.white, Color.pine)
        }
    }

}

private struct AvatarSelection: Identifiable {
    let id = UUID()
    let image: UIImage
}

// Preview and export share the same unit square, including after a window resize.
struct AvatarCrop {
    var zoom: CGFloat = 1
    var offset: CGSize = .zero

    func frame(for size: CGSize, side: CGFloat) -> CGRect {
        let scale = zoom / max(1, min(size.width, size.height))
        func origin(_ length: CGFloat, _ shift: CGFloat) -> CGFloat {
            let limit = max(0, (length * scale - 1) / 2)
            return (min(limit, max(-limit, shift)) - limit) * side
        }
        return CGRect(x: origin(size.width, offset.width), y: origin(size.height, offset.height),
                      width: size.width * scale * side, height: size.height * scale * side)
    }

    func render(_ image: UIImage) -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 480, height: 480), format: format)
        return renderer.pngData { _ in image.draw(in: frame(for: image.size, side: 480)) }
    }
}

private struct AvatarCropView: View {
    @Environment(\.dismiss) private var dismiss
    let image: UIImage
    let onComplete: (Data) -> Void
    @State private var crop = AvatarCrop()
    @GestureState private var drag = CGSize.zero
    @GestureState private var pinch: CGFloat = 1

    private func adjusted(_ translation: CGSize, _ scale: CGFloat, side: CGFloat) -> AvatarCrop {
        var next = crop
        next.zoom = min(5, max(1, crop.zoom * scale))
        next.offset.width += translation.width / side
        next.offset.height += translation.height / side
        let bounds = next.frame(for: image.size, side: 1)
        next.offset = CGSize(width: bounds.midX - 0.5, height: bounds.midY - 0.5)
        return next
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 18) {
                GeometryReader { geo in
                    let side = max(1, min(geo.size.width, geo.size.height, 440))
                    let rect = adjusted(drag, pinch, side: side).frame(for: image.size, side: side)
                    Image(uiImage: image).resizable()
                        .frame(width: rect.width, height: rect.height)
                        .position(x: rect.midX, y: rect.midY)
                        .frame(width: side, height: side)
                        .clipShape(Circle()).overlay(Circle().stroke(.secondary))
                        .contentShape(Rectangle())
                        .gesture(DragGesture().updating($drag) { value, state, _ in state = value.translation }
                            .onEnded { crop = adjusted($0.translation, 1, side: side) })
                        .simultaneousGesture(MagnificationGesture().updating($pinch) { value, state, _ in state = value }
                            .onEnded { crop = adjusted(.zero, $0, side: side) })
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                Text("拖动调整位置，双指或滑块缩放").font(.caption).foregroundStyle(.secondary)
                HStack {
                    Slider(value: Binding(get: { crop.zoom }, set: { crop = adjusted(.zero, $0 / crop.zoom, side: 1) }),
                           in: 1...5).accessibilityLabel("缩放")
                    Button("重置") { crop = AvatarCrop() }
                }.frame(maxWidth: 440)
            }
            .padding()
            .navigationTitle("头像裁剪").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { onComplete(crop.render(image)); dismiss() }
                }
            }
        }
    }
}

struct LibraryBackupDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    var data: Data

    init(data: Data = Data()) {
        self.data = data
    }

    init(configuration: ReadConfiguration) throws {
        data = configuration.file.regularFileContents ?? Data()
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

struct AllMarksView: View {
    @EnvironmentObject var library: LibraryStore
    @State private var query = ""
    @State private var reading: ReaderRoute?

    @State private var export: ShareFile?
    var body: some View {
        List {
            ForEach(library.books) { book in
                let notes = book.notes.filter { query.isEmpty || $0.selectedText.localizedCaseInsensitiveContains(query) || $0.displayText.localizedCaseInsensitiveContains(query) || book.title.localizedCaseInsensitiveContains(query) }
                if !notes.isEmpty {
                    Section {
                        ForEach(notes) { note in
                            Button {
                                library.updateProgress(bookID: book.id, chapterIndex: note.chapterIndex, pageIndex: note.pageIndex ?? 0, offset: note.pageStartOffset ?? 0)
                                reading = ReaderRoute(id: "marks", book: book.id)
                            } label: {
                                VStack(alignment: .leading, spacing: 7) {
                                    Text(note.selectedText).lineLimit(4).foregroundStyle(.secondary)
                                    if !note.displayText.isEmpty { Text(note.displayText) }
                                    Text(note.chapterTitle).font(.caption).foregroundStyle(Color.pine)
                                }
                            }.buttonStyle(.plain)
                        }
                    } header: {
                        HStack {
                            Text(book.title)
                            Spacer()
                            Button("导出 Markdown") {
                                do { export = ShareFile(url: try BookExport.file(book, format: .md)) }
                                catch { library.errorMessage = error.localizedDescription }
                            }
                        }
                    }
                }
            }
        }
        .overlay {
            if library.books.allSatisfy({ $0.notes.isEmpty }) {
                ContentUnavailableView("还没有摘录", systemImage: "highlighter", description: Text("长按阅读页上的文字，加一条批注。"))
            }
        }
        .navigationTitle("我的摘录")
        .searchable(text: $query, prompt: "搜索书名、原文或批注")
        .readerPresentation($reading, closeParent: false) {
            ReaderView(bookID: $0.book).environmentObject(library)
        }
        .sheet(item: $export) { ShareSheet(url: $0.url) }
    }
}

struct DownloadPreferencesView: View {
    @AppStorage("download.filterAds") private var filter = true
    @AppStorage("download.script") private var script: DownloadTextOptions.Script = .original

    var body: some View {
        Form {
            Section {
                Toggle("过滤第三方书源推广文案", isOn: $filter)
            } footer: {
                Text("仅过滤同时带推广提示和网址的短句。番茄原生正文不执行去广告。")
            }
            Section {
                Picker("简繁转换", selection: $script) {
                    ForEach(DownloadTextOptions.Script.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
            } footer: {
                Text("离线转换新下载和新追加的正文。目录标题和旧章保持原样，续传沿用任务开始时的选择。")
            }
        }.navigationTitle("下载正文")
    }
}
