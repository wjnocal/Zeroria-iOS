import SwiftUI
import UserNotifications

struct MangaSourcesView: View {
    @ObservedObject private var store = MangaLibrary.shared
    @Environment(\.openManga) private var open
    @AppStorage("manga.script") private var script = "原文"
    @State private var busy = Set<String>()
    @State private var results = [String: String]()
    @State private var connection: PrivateLibrary.Kind?
    @State private var removal: String?
    @State private var address = ""
    @State private var cache = 0
    @State private var info = ""
    @State private var error: String?

    @State private var selection: String?
    @Environment(\.dynamicTypeSize) private var size
    @Environment(\.accessibilityReduceMotion) private var reduced
    private var chosen: MangaProvider? {
        selection.flatMap(store.provider) ?? store.providers.first
    }
    private var links: some View {
        Section {
            NavigationLink { ComicInstallView() } label: {
                Label("漫画源更新与导入", systemImage: "arrow.down.doc")
            }
            Button("离线管理", systemImage: "arrow.down.circle") { open(.offline) }
            Button("追更中心", systemImage: "bell") { open(.updates) }
        }
    }

    @ViewBuilder private var settings: some View {
        Section {
            Button("连接 Komga", systemImage: "server.rack") { connection = .komga }
            Button("连接 Kavita OPDS", systemImage: "books.vertical") { connection = .kavita }
            ForEach(store.state.connections.keys.sorted().filter { store.provider($0) == nil }, id: \.self) { id in
                Button("移除无法读取的连接", role: .destructive) { removal = id }
            }
        } header: { Text("个人书库") } footer: {
            Text("只连接自己有权访问的 HTTPS 服务。地址与凭据仅在本机加密保存，个人书库的收藏、进度和图片不通过 WebDAV 上传。")
        }
        Section {
            Toggle("Bangumi 资料补全", isOn: Binding(get: { store.state.bangumi }, set: { store.set(\.bangumi, $0) }))
            Picker("文字显示", selection: $script) {
                ForEach(["原文","简体","繁体"], id: \.self) { Text($0) }
            }
            TextField("LibreTranslate HTTPS 根地址", text: $address).textInputAutocapitalization(.never)
                .autocorrectionDisabled().keyboardType(.URL)
            Button("保存翻译设置") {
                do {
                    let vault = LocalVault("comic-translation")
                    if address.isEmpty { try vault.remove("endpoint"); store.set(\.translations, [:]) }
                    else {
                        let url = try MangaEnrichment.endpoint(address)
                        try vault.save(url.absoluteString, key: "endpoint")
                    }
                    info = "已保存，翻译前会确认发送范围"
                } catch { self.error = error.localizedDescription }
            }
            if !info.isEmpty { Text(info).font(.footnote) }
        } header: { Text("作品资料与语言") } footer: {
            Text("开启补全后会用 MangaDex 的公开书名查询 Bangumi，不确定的匹配不替换原文。机译只处理你主动选择的公开资料，不翻译图中文字。")
        }
        Section {
            Button("清除临时图片 · " + ByteCountFormatter.string(fromByteCount: Int64(cache), countStyle: .file),
                   role: .destructive) { clear(nil) }
        } footer: { Text("缓存上限 256 MiB，清理不影响收藏、阅读记录和离线图片。") }
    }

    private func caption(_ source:MangaProvider) -> some View {
        HStack {
            VStack(alignment:.leading,spacing:5) {
                Text(source.name).font(.body.weight(.medium))
                Text(capability(source)).font(.caption).foregroundStyle(.secondary)
            }.frame(maxWidth:.infinity,alignment:.leading)
            Image(systemName:source.enabled ? "checkmark.circle.fill" : "minus.circle")
                .foregroundStyle(source.enabled ? Color.pine : .secondary).accessibilityLabel(source.enabled ? "已启用" : "已关闭")
        }.padding(.vertical,6).contentShape(Rectangle())
    }

    private func sourceList(_ wide: Bool) -> some View {
        Section {
            ForEach(store.providers) { source in
                let active = wide ? source.id == chosen?.id : selection == source.id
                // Keep the row and its settings as separate form elements.
                // DisclosureGroup propagates its identifier to child controls
                // when the system collapses a two-column layout on rotation.
                Button {
                    withAnimation(reduced ? nil : .easeInOut(duration:0.18)) {
                        selection = !wide && active ? nil : source.id
                    }
                } label: {
                    HStack {
                        caption(source)
                        if !wide {
                            Image(systemName:"chevron.forward")
                                .font(.caption.bold()).foregroundStyle(.secondary)
                                .rotationEffect(.degrees(active ? 90 : 0))
                                .accessibilityHidden(true)
                        }
                    }.contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("sources.row." + source.id)
                .accessibilityAddTraits(active ? .isSelected : [])
                .accessibilityValue(wide ? "" : active ? "已展开" : "已折叠")
                .listRowBackground(active ? Color.pine.opacity(0.12) : Color(uiColor:.secondarySystemGroupedBackground))
                .id(source.id)
                if !wide && active { options(source) }
            }
        } header: { Text("漫画来源") } footer: {
            Text("聚合搜索仅向你明确选择的来源发送关键词。Pixiv 和 Kavita 单独浏览。")
        }
    }

    var body: some View {
        GeometryReader { geometry in
            let wide = geometry.size.width >= ReaderWidth.split && !size.isAccessibilitySize
            HStack(alignment:.top,spacing:0) {
                ScrollViewReader { list in
                    Form {
                        links
                        sourceList(wide)
                        if !wide { settings }
                    }
                    .scrollDismissesKeyboard(.interactively)
                    .task(id:wide) {
                        guard let selection, store.provider(selection) != nil else { return }
                        await Task.yield()
                        if !Task.isCancelled { list.scrollTo(selection,anchor:.center) }
                    }
                }
                .frame(maxWidth:wide ? min(420,geometry.size.width * 0.4) : ReaderWidth.form)
                if wide {
                    Form {
                        if let chosen {
                            Section {
                                caption(chosen)
                                options(chosen)
                            } header: { Text("来源设置") }
                                .id(chosen.id).transition(.opacity)
                        }
                        settings
                    }
                    .scrollDismissesKeyboard(.interactively)
                    .animation(reduced ? nil : .easeInOut(duration:0.18),value:chosen?.id)
                    .frame(maxWidth:ReaderWidth.form)
                }
            }.frame(maxWidth:.infinity,maxHeight:.infinity)
        }.background(Color(uiColor:.systemGroupedBackground))
        .navigationTitle("漫画源管理")
        .task {
            cache = await MangaCache.shared.size()
            if !ProcessInfo.processInfo.readerIsTesting {
                address = (try? LocalVault("comic-translation").load(String.self, key: "endpoint")) ?? ""
            }
        }
        .sheet(item: $connection) { type in PrivateConnectionSheet(type: type) }
        .alert("断开书库连接？", isPresented: Binding(get: { removal != nil }, set: { if !$0 { removal = nil } }), presenting: removal) { id in
            Button("断开", role: .destructive) {
                do { try store.disconnect(id) } catch { self.error = error.localizedDescription }
            }
            Button("取消", role: .cancel) {}
        } message: { _ in Text("会删除本机连接凭据。保留收藏与离线文件，再次阅读前需重新连接。") }
        .alert("来源提示", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("知道了") { error = nil }
        } message: { Text(error ?? "") }
    }

    @ViewBuilder private func options(_ source: MangaProvider) -> some View {
        Toggle("启用来源", isOn: Binding(get: { source.enabled }, set: { value in
            do { try store.set(source, enabled: value) } catch { self.error = error.localizedDescription }
        }))
        .accessibilityIdentifier("sources.enabled." + source.id)
        if source.canAggregate {
            Toggle("允许聚合搜索", isOn: Binding(get: { source.aggregate }, set: { value in
                do { try store.set(source, aggregate: value) } catch { self.error = error.localizedDescription }
            })).disabled(!source.enabled)
        }
        if let mapped = source.mapped {
            Text("v\(mapped.rule.version) · " + mapped.rule.host).font(.footnote).textSelection(.enabled)
            Text("图片域名 · " + mapped.rule.hosts.sorted().joined(separator: "、")).font(.caption).foregroundStyle(.secondary)
        }
        HStack {
            Button(source.library?.type == .kavita ? "浏览书库" : "前往搜索") {
                open(source.library?.type == .kavita ? .opds(source.id) : .search(source.id, MangaQuery()))
            }.disabled(!source.enabled)
            Spacer()
            if busy.contains(source.id) { ProgressView() }
            else { Button("检测连接") { probe(source) }.disabled(!source.enabled) }
        }.buttonStyle(.borderless)
        if let result = results[source.id] { Text(result).font(.footnote).foregroundStyle(.secondary) }
        Button("清除此源临时图片") { clear(source.id) }
        if source.library != nil {
            Button("断开个人书库", role: .destructive) { removal = source.id }
        }
    }

    private func capability(_ item: MangaProvider) -> String {
        if item.id == "pixiv" { return "公开全年龄 · 漫画和静态插画 · 授权后离线" }
        if item.id == "mangadex" { return "多语言目录 · 在线阅读" }
        if item.library?.type == .komga { return "私人书库 · 主动同步页码 · 授权后离线" }
        if item.library != nil { return "私人书库 · OPDS 分层浏览" }
        return (item.id.hasPrefix("catalog-") ? "官方目录" : item.id.hasPrefix("sub-") ? "订阅" : "本地规则") + " · 在线阅读"
    }
    private func probe(_ source: MangaProvider) {
        guard busy.insert(source.id).inserted else { return }
        Task {
            defer { busy.remove(source.id) }
            do {
                let since = Date()
                try await source.probe()
                let size = await MangaCache.shared.size(source.id)
                results[source.id] = "可连接 · \(Int(Date().timeIntervalSince(since) * 1000)) ms · 临时图片 " +
                    ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)
            } catch { results[source.id] = error.localizedDescription }
        }
    }
    private func clear(_ id: String?) {
        Task {
            do {
                try await MangaCache.shared.clear(id); cache = await MangaCache.shared.size()
                if let id { results[id] = "临时图片已清除" } else { results.removeAll() }
            } catch { self.error = error.localizedDescription }
        }
    }
}

extension PrivateLibrary.Kind: Identifiable { var id: String { rawValue } }

private struct PrivateConnectionSheet: View {
    let type: PrivateLibrary.Kind
    @Environment(\.dismiss) private var dismiss
    @State private var raw = ""
    @State private var username = ""
    @State private var password = ""
    @State private var error = ""
    @State private var running = false
    @State private var task: Task<Void,Never>?
    var body: some View {
        NavigationStack {
            Form {
                if type == .komga {
                    TextField("HTTPS 服务器地址（可含子路径）", text: $raw).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    TextField("邮箱，使用 API Key 时留空", text: $username).keyboardType(.emailAddress).textInputAutocapitalization(.never).autocorrectionDisabled()
                    SecureField(username.isEmpty ? "API Key" : "密码", text: $password)
                } else {
                    SecureField("完整 HTTPS OPDS 地址", text: $raw).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    Text("在 Kavita 个人设置复制 OPDS 地址。地址可能包含访问密钥，请勿分享。").font(.footnote)
                }
                Button("验证并保存") { connect() }.disabled(running || raw.isEmpty || (type == .komga && password.isEmpty))
                if running { ProgressView("正在检查书库…") }
                if !error.isEmpty { Text(error).font(.footnote).foregroundStyle(.red) }
            }.navigationTitle("连接 " + type.rawValue).navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("取消") { task?.cancel(); dismiss() } }
                .onDisappear { task?.cancel(); raw = ""; password = "" }
        }
    }
    private func connect() {
        running = true
        task = Task {
            defer { running = false }
            do {
                let entry = try PrivateLibrary(type, address: raw, username: username, secret: password)
                try await MangaProvider(id: entry.id, name: type.rawValue, library: entry).probe()
                try Task.checkCancellation()
                try MangaLibrary.shared.connect(entry)
                dismiss()
            } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
    }
}

struct OPDSBrowser: View {
    let id: String
    @ObservedObject private var store = MangaLibrary.shared
    @Environment(\.openManga) private var open
    @State private var trail = [OPDSItem]()
    @State private var rows = [OPDSItem]()
    @State private var message = ""
    @State private var retry = 0
    @State private var loading = true
    var body: some View {
        List {
            if !trail.isEmpty { Button("上一级", systemImage: "chevron.backward") { trail.removeLast() } }
            if loading { ProgressView("读取书库…") }
            if !message.isEmpty { ComicMessage(message: message) { retry += 1 } }
            ForEach(rows) { row in
                Button {
                    if row.count > 0 {
                        do { open(.work(try store.remember(row, source: id))) }
                        catch { message = error.localizedDescription }
                    } else if trail.contains(where: { $0.id == row.id }) || trail.count >= 64 { message = "目录循环或嵌套过深" }
                    else { trail.append(row) }
                } label: {
                    LabeledContent(row.title, value: row.count > 0 ? "\(row.count) 页" : "目录")
                }
            }
        }.navigationTitle(trail.last?.title ?? "Kavita")
            .task(id: (trail.last?.id ?? "root") + String(retry)) {
                rows = []; message = ""; loading = true
                defer { if !Task.isCancelled { loading = false } }
                do {
                    guard let provider = store.provider(id), provider.enabled, let config = provider.library else { throw MangaError.missing }
                    let result = try await Kavita(library: config, http: provider.http).list(trail.last)
                    try Task.checkCancellation()
                    rows = result
                    if rows.isEmpty { message = "此目录没有 OPDS-PS 分页条目" }
                } catch { if !Task.isCancelled { message = error.localizedDescription } }
            }
    }
}
