import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

struct SettingsView: View {
    @EnvironmentObject private var library: LibraryStore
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
    @State private var macAvatarImporter = false
    @State private var macBackgroundImporter = false
    @State private var fanqieLogin = false
    @State private var fanqieWebEnabled = FanqieWebSession.shared.enabled
    @State private var pendingBackup: Data?
    @State private var guide = false
    @State private var tasks = false
    @State private var typography = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: 14) {
#if targetEnvironment(macCatalyst)
                        Button { macAvatarImporter = true } label: { avatarContent }
                            .buttonStyle(.plain).accessibilityLabel("更换头像")
#else
                        PhotosPicker(selection: $avatar, matching: .images) {
                            avatarContent
                        }.buttonStyle(.plain).accessibilityLabel("更换头像")
#endif
                        VStack(alignment: .leading, spacing: 5) {
                            TextField("昵称", text: $library.archive.userName)
                                .font(.title3.bold())
                            Text("藏书 \(library.books.count) 本   ·   阅读 \(library.totalReadingMinutes) 分钟").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    if library.archive.avatar != nil {
                        Button("移除头像", role: .destructive) { library.setAvatar(nil) }
                    }
                    Stepper("每日阅读目标：\(library.archive.dailyGoalMinutes) 分钟", value: $library.archive.dailyGoalMinutes, in: 5...240, step: 5)
                }

                Section("外观") {
                    Picker("应用外观", selection: $appearance) {
                        Text("跟随系统").tag(0)
                        Text("浅色").tag(1)
                        Text("深色").tag(2)
                    }
#if targetEnvironment(macCatalyst)
                    Button { macBackgroundImporter = true } label: {
                        Label("书架背景", systemImage: "photo.on.rectangle")
                    }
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
                }
                Section("数据") {
                    Button("下载管理", systemImage: "arrow.down.circle") { tasks = true }
                    NavigationLink { AllMarksView() } label: { Label("我的摘录", systemImage: "highlighter") }

                    Button("导出 JSON 备份", systemImage: "square.and.arrow.up") {
                        do {
                            backupDocument = LibraryBackupDocument(data: try library.backupData())
                            showingExporter = true
                        } catch {
                            library.errorMessage = error.localizedDescription
                        }
                    }
                    Button("从备份恢复", systemImage: "arrow.clockwise.icloud") { showingImporter = true }
                    NavigationLink {
                        WebDAVSettingsView()
                    } label: {
                        Label("WebDAV 同步", systemImage: "externaldrive.connected.to.line.below")
                    }
                }

                Section("账号") {
                    Button {
                        fanqieLogin = true
                    } label: {
                        Label(fanqieWebEnabled ? "管理番茄账号" : "登录番茄 SVIP", systemImage: "person.crop.circle.badge.checkmark")
                    }
                    Text(fanqieWebEnabled ? "已启用番茄网页登录，目录和章节下载会使用网页授权。" : "登录番茄官网后，可下载账号有权限阅读的章节。")
                        .font(.caption).foregroundStyle(.secondary)
                    if fanqieWebEnabled {
                        Button("切回公开章节", role: .destructive) {
                            FanqieWebSession.shared.setEnabled(false)
                            fanqieWebEnabled = false
                        }
                    }
                }

                Section("关于") {
                    Button("阅读指南", systemImage: "questionmark.circle") { guide = true }
                    Toggle("显示书架入门清单", isOn: Binding(get: { !hidden }, set: { hidden = !$0 }))
                    LabeledContent("Zeroria", value: "iOS " + (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""))
                    Link("Android 项目", destination: URL(string: "https://github.com/wjnocal/NovelReader")!)
                }
            }
            .scrollContentBackground(.hidden).background(Color.paper)
            .navigationTitle("我的")
            .onChange(of: avatar) { _, selection in
                Task { if let data = await selection?.thumbnail(maximum: 480, png: true) { library.setAvatar(data) } }
            }
            .onChange(of: background) { _, selection in
                Task { if let data = await selection?.thumbnail(maximum: 1400) { wallpaper = data } }
            }
#if targetEnvironment(macCatalyst)
            .fileImporter(isPresented: $macAvatarImporter, allowedContentTypes: [.image]) { result in
                importImage(result) { library.setAvatar($0) }
            }
            .fileImporter(isPresented: $macBackgroundImporter, allowedContentTypes: [.image]) { result in
                importImage(result) { wallpaper = $0 }
            }
#endif
            .sheet(isPresented: $tasks) { OnlineDownloadsView() }
            .sheet(isPresented: $fanqieLogin) {
                FanqieLoginView()
                    .onDisappear { fanqieWebEnabled = FanqieWebSession.shared.enabled }
            }
            .sheet(isPresented: $guide) { GuideView() }
            .sheet(isPresented: $typography) { ReaderSettingsSheet(preferences: $library.archive.preferences) }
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

#if targetEnvironment(macCatalyst)
    private func importImage(_ result: Result<URL, Error>, set: @escaping (Data) -> Void) {
        do {
            let url = try result.get()
            let accessed = url.startAccessingSecurityScopedResource()
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }
            guard let data = try? Data(contentsOf: url), UIImage(data: data) != nil else {
                library.errorMessage = "无法读取图片文件"
                return
            }
            set(data)
        } catch {
            library.errorMessage = error.localizedDescription
        }
    }
#endif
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

    private func openReader(_ route: ReaderRoute) {
        reading = route
#if targetEnvironment(macCatalyst)
        library.activeReaderBookID = route.book
#endif
    }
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
                                openReader(ReaderRoute(id: "marks", book: book.id))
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
#if !targetEnvironment(macCatalyst)
        .fullScreenCover(item: $reading) {
            ReaderView(bookID: $0.book).environmentObject(library)
        }
#endif
        .sheet(item: $export) { ShareSheet(url: $0.url) }
    }
}
