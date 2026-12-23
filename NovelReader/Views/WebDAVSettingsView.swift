import SwiftUI

struct WebDAVSettingsView: View {
    @EnvironmentObject private var library: LibraryStore
    @State private var serverURL = ""
    @State private var username = ""
    @State private var password = ""
    @State private var testing = false
    @State private var disconnect = false
    @AppStorage("webdav.auto") private var automatic = false
    @AppStorage("webdav.last") private var last = 0.0

    private var configuration: WebDAVConfiguration {
        WebDAVConfiguration(serverURL: serverURL.trimmingCharacters(in: .whitespacesAndNewlines),
                            username: username.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    var body: some View {
        Form {
            Section {
                TextField("https://dav.example.com/dav/", text: $serverURL)
                    .keyboardType(.URL).textContentType(.URL)
                TextField("用户名", text: $username).textContentType(.username)
                SecureField("应用专用密码", text: $password).textContentType(.password)
                Button("测试连接", systemImage: "network") { test(save: false) }
                Button("验证并保存账号", systemImage: "key") { test(save: true) }
            } header: { Text("HTTPS 服务器") } footer: {
                Text("密码只存入本机钥匙串。测试连接不会改动已保存的账号。")
            }.textInputAutocapitalization(.never).autocorrectionDisabled()
            if let saved = library.archive.webDAV {
                Section("同步") {
                    LabeledContent("当前账号", value: saved.username)
                    if last > 0 { LabeledContent("上次同步") { Text(Date(timeIntervalSince1970: last), style: .relative) } }
                    Toggle("前台自动同步", isOn: $automatic)
                    Button("立即双向同步", systemImage: "arrow.triangle.2.circlepath.icloud") {
                        Task { await library.sync() }
                    }.disabled(saved != configuration || password != WebDAVPasswordStore.load())
                    Button("断开账号", role: .destructive) { disconnect = true }
                }
            }
            Section {
                if testing || library.syncing { ProgressView() }
                if !library.syncStatus.isEmpty { Text(library.syncStatus).font(.callout) }
                Text("与 Android 共用 NovelReaderSync。同步包括完整书籍、阅读进度、书签、批注、头像和统计。删除也会同步。自动同步在进入前台时及前台每 15 分钟运行。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .disabled(testing || library.syncing)
        .navigationTitle("WebDAV 同步").navigationBarTitleDisplayMode(.inline)
        .onAppear {
            if let saved = library.archive.webDAV {
                serverURL = saved.serverURL
                username = saved.username
                password = WebDAVPasswordStore.load()
            }
        }
        .alert("仅从本机移除账号和密码？", isPresented: $disconnect) {
            Button("断开", role: .destructive) {
                library.disconnect()
                password = ""
                username = ""
                serverURL = ""
                automatic = false
            }
            Button("取消", role: .cancel) {}
        } message: { Text("本机书架及服务器上的内容都会保留。") }
        .alert(item: $library.conflict) { issue in
            Alert(title: Text("《\(issue.title)》进度冲突"), message: Text("书签和笔记会合并。选择希望保留的阅读位置。"),
                  primaryButton: .default(Text("本机 · 第 \(issue.local + 1) 章")) { library.resolve(issue, keepRemote: false) },
                  secondaryButton: .default(Text("云端 · 第 \(issue.remote + 1) 章")) { library.resolve(issue, keepRemote: true) })
        }
    }

    private func test(save: Bool) {
        let config = configuration
        let secret = password
        testing = true
        library.syncStatus = "正在连接…"
        Task {
            defer { testing = false }
            do {
                let client = try WebDAVClient(configuration: config, password: secret)
                try await client.testConnection()
                if save {
                    WebDAVPasswordStore.save(secret)
                    guard WebDAVPasswordStore.load() == secret else { library.syncStatus = "钥匙串保存失败"; return }
                    if config != library.archive.webDAV { automatic = false; last = 0 }
                    library.archive.webDAV = config
                }
                library.syncStatus = save ? "账号已保存" : "连接成功"
            } catch { library.syncStatus = error.localizedDescription }
        }
    }
}
