import SwiftUI

struct SourceUpdateSettings: View {
    @ObservedObject var catalog: SourceCatalog
    var body: some View {
        Section {
            Toggle("自动检查更新", isOn: Binding(get: { catalog.autoCheck }, set: { catalog.settings(check: $0) }))
            Toggle("自动安装已信任来源的更新", isOn: Binding(get: { catalog.autoInstall }, set: { catalog.settings(install: $0) }))
                .disabled(!catalog.autoCheck)
            Button {
                Task { await catalog.refresh() }
            } label: {
                HStack {
                    Label("检查更新", systemImage: "arrow.triangle.2.circlepath")
                    Spacer()
                    if catalog.working { ProgressView() }
                    else if let revision = catalog.remote?.revision { Text("第 \(revision) 批").foregroundStyle(.secondary) }
                }
            }.disabled(catalog.working)
            if !catalog.message.isEmpty { Text(catalog.message).font(.footnote).foregroundStyle(.secondary) }
        } footer: {
            Text("每 24 小时检查一次签名目录。新来源需手动确认，回退后自动安装会关闭。")
        }
    }
}

struct NovelSourcesView: View {
    @ObservedObject private var catalog = SourceCatalog.novels
    @ObservedObject private var health = SourceAvailability.shared
    @State private var selected = Set<String>()
    @State private var candidates = Set<String>()
    @State private var query = ""
    @State private var builtins: [OnlineBookSource] = []
    @State private var checks: Task<Void, Never>?

    private var sources: [OnlineBookSource] { catalog.currentNovels(from: builtins) }
    private var names: [String: String] {
        var values = Dictionary(uniqueKeysWithValues: sources.map { ($0.id, $0.name) })
        for item in catalog.remote?.entries ?? [] where values[item.id] == nil { values[item.id] = item.name }
        return values
    }

    var body: some View {
        List {
            SourceUpdateSettings(catalog: catalog)
            Section {
                if let batch = catalog.pending, !batch.rules.isEmpty {
                    Button(selected.isEmpty ? "选择全部更新" : "安装所选 \(selected.count) 项") {
                        if selected.isEmpty { selected = Set(batch.rules.keys) } else { candidates = selected }
                    }.disabled(catalog.working)
                    if !selected.isEmpty { Button("取消选择") { selected = [] } }
                }
                Button {
                    if health.checking { checks?.cancel() }
                    else { let list = sources; checks = Task { await health.checkAll(list) } }
                } label: {
                    Label(health.checking ? "停止检测" : "检测全部书源", systemImage: health.checking ? "stop.circle" : "network")
                }
            } footer: {
                Text("仅访问首页，不发送账号和搜索词。连续 3 次连接失败才会暂时提示，30 分钟后过期。检测不会改变启用状态。")
            }
            Section("书源 · \(names.count)") {
                let labels = names
                ForEach(labels.keys.filter { query.isEmpty || (labels[$0] ?? "").localizedStandardContains(query) || $0.contains(query) }
                    .sorted { (labels[$0] ?? "").localizedStandardCompare(labels[$1] ?? "") == .orderedAscending }, id: \.self) { id in
                    row(id, name: labels[id] ?? id)
                }
            }
        }
        .searchable(text: $query, prompt: "查找书源")
        .navigationTitle("书源更新与检测")
        .onAppear { UserDefaults.standard.set(true,forKey:"reader.novelRulesVisited") }
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            if let url = Bundle.main.url(forResource: "online_sources", withExtension: "json"),
               let data = try? Data(contentsOf: url) { builtins = (try? JSONDecoder().decode([OnlineBookSource].self, from: data)) ?? [] }
        }
        .onDisappear { checks?.cancel() }
        .onChange(of: catalog.generation) { _,_ in selected = [] }
        .alert("安装 \(candidates.count) 条规则？", isPresented: Binding(get: { !candidates.isEmpty }, set: { if !$0 { candidates = [] } }),
               presenting: candidates) { ids in
            Button("安装") {
                do {
                    guard let batch = catalog.pending else { throw RuleError.changed }
                    try catalog.install(batch, selected: ids, confirmed: true)
                } catch { catalog.message = error.localizedDescription }
            }
            Button("取消", role: .cancel) {}
        } message: { ids in
            Text(ids.sorted().compactMap { names[$0] }.joined(separator: "、") + "\n使用已校验签名的官方规则。进行中的下载沿用原规则。")
        }
    }

    private func row(_ id: String, name: String) -> some View {
        let builtin = catalog.baseline?.byID[id]
        let active = catalog.state.current[id]?.entry
        let remote = catalog.remote?.byID[id]
        let source = sources.first { $0.id == id }
        let canUpdate = catalog.pending?.rules[id] != nil
        return HStack(spacing: 12) {
            if canUpdate {
                Button {
                    if !selected.insert(id).inserted { selected.remove(id) }
                } label: { Image(systemName: selected.contains(id) ? "checkmark.circle.fill" : "circle") }
                    .accessibilityLabel("选择" + name).buttonStyle(.borderless)
            }
            VStack(alignment: .leading, spacing: 5) {
                Text(name).font(.headline)
                if id == "fanqie" { Text("内置专用适配器").font(.caption).foregroundStyle(.secondary) }
                else {
                    Text("内置 \(version(builtin))  ·  使用 \(version(active ?? builtin))  ·  远端 \(version(remote))")
                        .font(.caption).foregroundStyle(.secondary)
                    if let remote, !remote.compatible { Text("需要更新客户端").font(.caption).foregroundStyle(Color.seal) }
                    if source?.isEnabled == false { Text("来源已暂停维护").font(.caption) }
                }
                if let record = health.records[id], let last = record.last {
                    Text(record.unavailable() ? "站点暂时不可用" : last.rawValue)
                        .font(.caption).foregroundStyle(record.unavailable() ? Color.seal : .secondary)
                }
            }
            Spacer()
            if health.probing.contains(id) { ProgressView() }
            Menu {
                if let source { Button("重新检测") { Task { await health.check(source) } } }
                if canUpdate { Button("安装更新") { candidates = [id] } }
                if let active {
                    if catalog.state.previous[id] != nil { Button("回退上一版") { restore(active.id, builtin: false) } }
                    Button(builtin == nil ? "移除已装规则" : "恢复内置") { restore(active.id, builtin: true) }
                }
            } label: { Image(systemName: "ellipsis.circle").frame(width: 42, height: 42) }
            .accessibilityLabel(name + "管理")
        }
    }
    private func version(_ entry: RuleEntry?) -> String { entry.map { "v\($0.version)" } ?? "—" }
    private func restore(_ id: String, builtin: Bool) {
        do { try catalog.restore(id, builtin: builtin) }
        catch { catalog.message = error.localizedDescription }
    }
}
