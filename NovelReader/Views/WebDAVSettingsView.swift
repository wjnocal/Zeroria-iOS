import SwiftUI

struct WebDAVSettingsView: View {
    @EnvironmentObject private var library: LibraryStore
    var fromShelf = false
    var body: some View { WebDAVForm(cloud:library.cloud, fromShelf:fromShelf) }
}

private struct WebDAVForm: View {
    @EnvironmentObject private var library: LibraryStore
    @ObservedObject var cloud: CloudHub
    let fromShelf: Bool
    @State private var serverURL = ""
    @State private var username = ""
    @State private var password = ""
    @State private var initialized = false
    @State private var testing = false
    @State private var disconnect = false
    @State private var legacy = false
    @AppStorage("webdav.auto") private var automatic = false
    @AppStorage("webdav.last") private var last = 0.0

    private var configuration: WebDAVConfiguration {
        WebDAVConfiguration(serverURL:serverURL.trimmingCharacters(in:.whitespacesAndNewlines),
                            username:username.trimmingCharacters(in:.whitespacesAndNewlines))
    }
    private var matches: Bool {
        guard let saved = library.archive.webDAV else { return false }
        return saved.serverURL == configuration.serverURL && saved.username == configuration.username
    }
    private var disabled: Bool { testing || library.syncing || cloud.busy }

    var body: some View {
        Form {
            Section {
                TextField("https://dav.example.com/dav/", text: $serverURL)
                    .keyboardType(.URL).textContentType(.URL)
                TextField("用户名", text: $username).textContentType(.username)
                SecureField(matches ? "保留已保存的密码" : "应用专用密码", text: $password).textContentType(.password)
                Button("测试连接", systemImage: "network") { test(save:false) }
                Button("验证并保存账号", systemImage: "key") { test(save:true) }
            } header: { Text("HTTPS 服务器") } footer: {
                Text("密码仅在本机加密保存。测试连接只读取目录。更换服务器或用户名后，需重新输入密码。")
            }
            .textInputAutocapitalization(.never).autocorrectionDisabled()
            .onChange(of: serverURL) { password = "" }
            .onChange(of: username) { password = "" }
            .disabled(disabled)
            if let saved = library.archive.webDAV {
                Section {
                    LabeledContent("当前账号",value:saved.username)
                    if !fromShelf {
                        NavigationLink { CloudShelfView(hub:cloud) } label: { Label("云端书架",systemImage:"icloud") }
                            .disabled(!matches || !password.isEmpty || testing || library.syncing)
                    }
                    if saved.protocolVersion == 2 || cloud.enabled {
                        if let date = cloud.state?.lastSync { LabeledContent("上次同步") { Text(date, style:.relative) } }
                        if !fromShelf {
                            Button("同步已选书籍", systemImage:"arrow.triangle.2.circlepath.icloud") {
                                Task { await library.sync() }
                            }.disabled(!matches || !password.isEmpty || disabled || !cloud.enabled)
                        }
                    } else if saved.protocolVersion == 0 {
                        Button("使用旧版全量同步") { legacy = true }.disabled(disabled || !matches || !password.isEmpty)
                    } else {
                        if last > 0 { LabeledContent("上次同步") { Text(Date(timeIntervalSince1970:last),style:.relative) } }
                        Toggle("前台自动同步", isOn:$automatic).disabled(disabled || cloud.blocked)
                        Button("立即双向同步", systemImage:"arrow.triangle.2.circlepath.icloud") {
                            Task { await library.sync() }
                        }.disabled(disabled || !matches || !password.isEmpty || cloud.blocked)
                    }
                    Button("断开账号",role:.destructive) { disconnect = true }.disabled(disabled)
                } header: { Text("同步") } footer: {
                    if cloud.enabled || saved.protocolVersion == 2 {
                        Text("在云端书架管理各设备的书单和同步内容。只同步选中的书籍，旧版文件保留。")
                    } else if saved.protocolVersion == 0 {
                        Text(fromShelf ? "返回云端书架可启用按书选择的同步方式。" : "推荐从云端书架开始，逐本选择同步内容。")
                    } else {
                        Text("当前使用旧版全量同步，书籍、删除、进度、批注、头像和统计都会同步。开启自动同步后，回到前台时及前台每 15 分钟运行。")
                    }
                }
            }
            if disabled || !library.syncStatus.isEmpty {
                Section {
                    if disabled { ProgressView() }
                    if !library.syncStatus.isEmpty { Text(library.syncStatus).font(.callout) }
                }
            }
        }
        .navigationTitle("WebDAV 同步").navigationBarTitleDisplayMode(.inline)
        .onAppear {
            guard !initialized else { return }
            initialized = true
            if let saved = library.archive.webDAV {
                serverURL = saved.serverURL
                username = saved.username
            }
        }
        .alert("仅从本机移除账号和密码？",isPresented:$disconnect) {
            Button("断开",role:.destructive) {
                library.disconnect()
                if library.archive.webDAV == nil { password = ""; username = ""; serverURL = "" }
            }
            Button("取消",role:.cancel) {}
        } message: { Text("本机书架及服务器上的内容都会保留。") }
        .alert("启用旧版全量同步？",isPresented:$legacy) {
            Button("使用全量同步") { cloud.useLegacy() }
            Button("取消",role:.cancel) {}
        } message: { Text("旧版无法逐本选择，手动同步后会合并全部书架和删除记录。") }
        .alert(item:$library.conflict) { issue in
            Alert(title:Text("《\(issue.title)》进度冲突"),message:Text("书签和笔记会合并。选择希望保留的阅读位置。"),
                  primaryButton:.default(Text("本机 · 第 \(issue.local + 1) 章")) { library.resolve(issue,keepRemote:false) },
                  secondaryButton:.default(Text("云端 · 第 \(issue.remote + 1) 章")) { library.resolve(issue,keepRemote:true) })
        }
    }

    private func test(save: Bool) {
        guard !disabled else { return }
        let config = configuration, original = library.archive.webDAV
        let secret = password.isEmpty && matches ? WebDAVPasswordStore.load(for:original) : password
        testing = true
        library.syncStatus = "正在连接…"
        Task {
            defer { testing = false }
            do {
                let client = try WebDAVClient(configuration:config,password:secret)
                try await client.testConnection()
                guard library.archive.webDAV == original else { throw CloudError.stale }
                if save {
                    try cloud.connect(config,password:secret)
                    password = ""
                    serverURL = config.serverURL
                    username = config.username
                } else { library.syncStatus = "连接成功" }
            } catch {
                library.syncStatus = error is CloudError || error is WebDAVError ? error.localizedDescription : "连接失败，请检查网络、地址及账号"
            }
        }
    }
}
