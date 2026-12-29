import SwiftUI
import UniformTypeIdentifiers

struct ComicInstallView: View {
    @ObservedObject private var catalog = SourceCatalog.comics
    @ObservedObject private var custom = ComicImports.shared
    @State private var chosen: Set<String> = []
    @State private var preview: ComicImportPreview?
    @State private var editingID: String?
    @State private var showFile = false
    @State private var showText = false
    @State private var text = ""
    @State private var address = ""
    @State private var confirmation = false
    @State private var alert: String?
    @State private var official: CatalogBatch?

    var body: some View {
        Form {
            SourceUpdateSettings(catalog: catalog)
            Section("官方漫画源") {
                if catalog.pending == nil && catalog.remote == nil {
                    Text("点「检查更新」获取签名目录。确认站点和图片域名后，再选择要安装的漫画源。").font(.footnote).foregroundStyle(.secondary)
                }
                if let batch = catalog.pending, !batch.rules.isEmpty {
                    ForEach(batch.index.entries.filter { batch.rules[$0.id] != nil }) { entry in
                        if let candidate = batch.rules[entry.id], let rule = try? ComicRule.parse(candidate.bytes, entry: entry) {
                            toggle(rule, selected: $chosen, approval: batch.needsApproval.contains(rule.id))
                        }
                    }
                    HStack {
                        Button("全选") { chosen = Set(batch.rules.keys) }
                        Spacer()
                        Button("安装所选（\(chosen.count)）") { official = batch; confirmation = true }
                            .disabled(chosen.isEmpty)
                    }.buttonStyle(.borderless)
                }
                ForEach(catalog.currentComics()) { item in
                    DisclosureGroup {
                        PermissionSummary(rule: item)
                        if catalog.state.previous[item.id] != nil {
                            Button("回退到上一版") { restore(item.id, remove: false) }
                        }
                        Button("移除此规则", role: .destructive) { restore(item.id, remove: true) }
                        Text("移除仅停用本站，保留已有收藏和阅读记录。").font(.footnote)
                    } label: {
                        LabeledContent(item.name, value: "已装 v\(item.version)")
                    }
                }
                ForEach(catalog.remote?.entries.filter { !$0.compatible } ?? []) { item in
                    Text("\(item.id) · 暂不支持 API \(item.api)，继续使用原规则").font(.footnote)
                }
            }
            Section {
                Button("从文件导入", systemImage: "doc.badge.plus") { editingID = nil; showFile = true }
                Button("粘贴 JSON", systemImage: "doc.on.clipboard") { editingID = nil; text = ""; showText = true }
                TextField("公开 HTTPS 订阅地址", text: $address)
                    .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                Button("预览订阅", systemImage: "link") { subscribe(address) }.disabled(address.isEmpty || custom.busy)
                if custom.busy { ProgressView() }
                if !custom.message.isEmpty { Text(custom.message).font(.footnote).foregroundStyle(.secondary) }
            } header: { Text("其他漫画源") } footer: {
                Text("支持单个规则、多源包和签名包。导入后默认不参与聚合搜索。仅使用自己信任的公共订阅，请勿填入账号或令牌。")
            }
            ForEach(custom.channels) { channel in
                Section(channel.origin) {
                    if let key = channel.publisher {
                        Text("发布者 SHA-256").font(.caption)
                        Text(key).font(.caption.monospaced()).textSelection(.enabled)
                    } else { Text("未经签名 · 仅手动安装").foregroundStyle(.orange) }
                    if let url = channel.subscription {
                        Button("检查此订阅") { subscribe(url.absoluteString) }.disabled(custom.busy)
                    } else {
                        Button("用文件更新此源") { editingID = channel.id; showFile = true }
                    }
                    ForEach(channel.installed.keys.sorted(), id: \.self) { id in
                        if let rule = custom.rule(channel, id) {
                            DisclosureGroup(rule.name + " · v\(rule.version)") {
                                PermissionSummary(rule: rule)
                                if channel.subscription == nil {
                                    Label("VPN 虚拟地址兼容未开启", systemImage: "shield")
                                    Text("当前平台无法确认虚拟地址由可信 VPN 接管，遇到非公网地址时将保持拦截。")
                                        .font(.footnote).foregroundStyle(.secondary)
                                }
                                Button(channel.backup[id] == nil ? "停用并移除本地规则" : "回退上一版", role: .destructive) {
                                    do { try custom.update(channel.id, rule: id, restore: true) }
                                    catch { alert = error.localizedDescription }
                                }
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("漫画源更新与导入")
        .onChange(of: catalog.generation) { _, _ in chosen = [] }
        .onChange(of: catalog.remote?.digest) { _, _ in chosen = [] }
        .fileImporter(isPresented: $showFile, allowedContentTypes: [.json,.plainText,.data]) { result in
            do {
                let url = try result.get()
                let active = url.startAccessingSecurityScopedResource()
                defer { if active { url.stopAccessingSecurityScopedResource() } }
                let reader = try FileHandle(forReadingFrom: url)
                defer { try? reader.close() }
                let bytes = try reader.read(upToCount: 2 * 1024 * 1024 + 1) ?? Data()
                preview = try custom.preview(bytes, update: editingID)
            } catch { if (error as? CocoaError)?.code != .userCancelled { alert = error.localizedDescription } }
        }
        .sheet(isPresented: $showText, onDismiss: {
            if !text.isEmpty {
                defer { text = "" }
                do { preview = try custom.preview(Data(text.utf8)) } catch { alert = error.localizedDescription }
            }
        }) {
            NavigationStack {
                TextEditor(text: $text).font(.caption.monospaced()).textInputAutocapitalization(.never).autocorrectionDisabled()
                    .padding().navigationTitle("粘贴规则").navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) { Button("取消") { text = ""; showText = false } }
                        ToolbarItem(placement: .confirmationAction) { Button("预览") { showText = false }.disabled(text.isEmpty) }
                    }
            }.interactiveDismissDisabled(!text.isEmpty)
        }
        .sheet(item: $preview) { value in ComicImportSheet(pending: value) }
        .alert("确认安装已选漫画源？", isPresented: $confirmation) {
            Button("确认安装") {
                guard let official else { return }
                do { try catalog.install(official, selected: chosen, confirmed: true); chosen = [] }
                catch { alert = error.localizedDescription }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("搜索词会发送到已选站点，阅读会访问列出的图片域名。签名仅证明规则来自官方目录，不能保证站点一直可用。")
        }
        .alert("漫画源", isPresented: Binding(get: { alert != nil }, set: { if !$0 { alert = nil } })) {
            Button("好") { alert = nil }
        } message: { Text(alert ?? "") }
    }
    private func restore(_ id: String, remove: Bool) {
        do { try catalog.restore(id, builtin: remove) } catch { alert = error.localizedDescription }
    }
    private func subscribe(_ url: String) {
        Task {
            do { preview = try await custom.subscription(url); address = "" }
            catch { alert = error.localizedDescription }
        }
    }
    fileprivate func toggle(_ rule: ComicRule, selected: Binding<Set<String>>, approval: Bool) -> some View {
        RuleChoice(rule: rule, selected: selected, approval: approval)
    }
}

private struct PermissionSummary: View {
    let rule: ComicRule
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(rule.origin).font(.footnote.monospaced()).textSelection(.enabled)
            if let hosts = rule.imageHosts, !hosts.isEmpty {
                Text("图片域名 · " + hosts.joined(separator: "、")).font(.caption).textSelection(.enabled)
            }
            Text("搜索、详情、目录、在线阅读 · 不执行脚本").font(.caption)
        }.foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct RuleChoice: View {
    let rule: ComicRule
    @Binding var selected: Set<String>
    let approval: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle(rule.name + " · v\(rule.version)", isOn: Binding(get: { selected.contains(rule.id) }, set: { flag in
                if flag { selected.insert(rule.id) } else { selected.remove(rule.id) }
            }))
            PermissionSummary(rule: rule)
            if approval { Text("新来源或权限有变更，需手动确认").font(.caption).foregroundStyle(.orange) }
        }
    }
}

private struct ComicImportSheet: View {
    let pending: ComicImportPreview
    @Environment(\.dismiss) private var dismiss
    @State private var selected = Set<String>()
    @State private var confirmed = false
    @State private var alert = ""
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if let fingerprint = pending.bundle.fingerprint {
                        Label("签名验证通过，请核对发布者", systemImage: "checkmark.seal")
                        Text(fingerprint).font(.caption.monospaced()).textSelection(.enabled)
                    } else {
                        Label("此规则未经签名", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        Text("无法核实作者。来源可获知你的搜索词、访问时间和网络地址。不要导入来历不明的规则。")
                    }
                }
                Section("第 \(pending.bundle.index.revision) 批") {
                    if pending.rules.isEmpty { Text("没有可安装的更新") }
                    ForEach(pending.rules) { rule in
                        RuleChoice(rule: rule, selected: $selected, approval: pending.confirm.contains(rule.id))
                    }
                }
                if !pending.confirm.isDisjoint(with: selected) {
                    Toggle("我已核对来源、域名和访问权限", isOn: $confirmed)
                }
                if !alert.isEmpty { Text(alert).foregroundStyle(.red) }
            }
            .navigationTitle("导入预览").navigationBarTitleDisplayMode(.inline)
            .onChange(of: selected) { _, _ in confirmed = false }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("安装") {
                        do { try ComicImports.shared.accept(pending, selected: selected, confirmed: confirmed); dismiss() }
                        catch { alert = error.localizedDescription }
                    }.disabled(selected.isEmpty || (!confirmed && !pending.confirm.isDisjoint(with: selected)))
                }
            }
        }
    }
}
