import SwiftUI

struct CloudSheet: View {
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            CloudShelfView(hub:library.cloud)
                .toolbar {
                    ToolbarItem(placement:.cancellationAction) { Button("完成") { dismiss() } }
                }
        }
        .presentationDetents([.large])
    }
}

struct CloudShelfView: View {
    enum Tab: String, CaseIterable { case remote = "云端", local = "本机", devices = "设备", manage = "管理" }
    @EnvironmentObject private var library: LibraryStore
    @ObservedObject var hub: CloudHub
    @State private var tab = Tab.remote
    @State private var enable = false
    @State private var deviceName = ""
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        VStack(spacing:0) {
            if library.archive.webDAV == nil {
                missing
            } else {
                summary
                Picker("云端书架分区",selection:$tab) {
                    ForEach(Tab.allCases,id:\.self) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented).padding(.horizontal).padding(.bottom,10)
                Group {
                    switch tab {
                    case .remote, .local:
                        CloudBookList(hub:hub,art:hub.comics,local:tab == .local).id(tab)
                    case .devices: CloudDeviceList(hub:hub)
                    case .manage: CloudManagement(hub:hub)
                    }
                }
                .frame(maxWidth:.infinity,maxHeight:.infinity)
                .animation(reduced ? nil : .easeInOut(duration:0.16),value:tab)
            }
        }
        .navigationTitle("云端书架").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if library.archive.webDAV != nil {
                ToolbarItem(placement:.primaryAction) {
                    Button("只读刷新",systemImage:"arrow.clockwise") { Task { await hub.execute(.preview) } }
                        .disabled(hub.busy || hub.blocked || library.syncing).accessibilityIdentifier("cloud.refresh")
                }
            }
        }
        .task(id:library.archive.webDAV?.accountID) {
            if library.archive.webDAV != nil { await hub.execute(.preview) }
        }
        .alert("启用按书同步",isPresented:$enable) {
            TextField("本机名称",text:$deviceName)
            Button("登记本机") { Task { await hub.execute(.enable(deviceName)) } }
                .disabled(deviceName.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
            Button("取消",role:.cancel) {}
        } message: {
            Text("登记后从空书单开始，停止写入旧版清单。已有书籍、旧版备份和其他设备不变。同账号设备能看到云端记录，书单只决定传输范围。")
        }
    }

    private var missing: some View {
        ContentUnavailableView {
            Label("连接你的云端书架",systemImage:"icloud")
        } description: {
            Text("使用自己的 WebDAV 账号，在手机、平板和电脑间分配书单。先预览，再选择要同步的书。")
        } actions: {
            NavigationLink("设置 WebDAV") { WebDAVSettingsView(fromShelf:true) }
                .buttonStyle(.borderedProminent).accessibilityIdentifier("cloud.connect")
        }
    }

    private var summary: some View {
        VStack(alignment:.leading,spacing:8) {
            ViewThatFits(in:.horizontal) {
                HStack { account; Spacer(); primary }
                VStack(alignment:.leading,spacing:6) { account; primary }
            }
            if !hub.status.isEmpty {
                Text(hub.status).font(.footnote).foregroundStyle(.secondary)
                    .accessibilityIdentifier("cloud.status")
            }
            if let state = hub.state, !state.jobs.isEmpty || !state.conflicts.isEmpty {
                Button("待传 \(state.jobs.count) 本 · 冲突 \(state.conflicts.count) 本",systemImage:"exclamationmark.circle") { tab = .manage }
                    .font(.footnote)
            }
        }.frame(maxWidth:.infinity,alignment:.leading).padding()
    }
    private var account: some View {
        Label(hub.enabled ? (hub.me?.name ?? ReaderIdentity.platform) : "只读预览",
              systemImage:hub.enabled ? "icloud.fill" : "icloud")
            .font(.headline).lineLimit(2)
    }
    @ViewBuilder private var primary: some View {
        if hub.busy {
            HStack { ProgressView().controlSize(.small); Button("停止") { hub.stop() } }
        } else if hub.blocked {
            Label("同步已暂停",systemImage:"exclamationmark.triangle").font(.caption)
        } else if !hub.enabled {
            Button("启用按书同步") { deviceName = ReaderIdentity.platform; enable = true }
                .buttonStyle(.borderedProminent).disabled(library.syncing || hub.ledger == nil)
                .accessibilityIdentifier("cloud.enable")
        } else if let me = hub.me, me.removed || me.paused {
            Button(me.removed ? "设备已移除" : "已暂停") { tab = .devices }.buttonStyle(.bordered)
        } else {
            Button("立即同步") { Task { await hub.execute(.sync) } }
                .buttonStyle(.borderedProminent).disabled(!hub.canWork).accessibilityIdentifier("cloud.sync")
        }
    }
}

struct CloudStatus: View {
    @ObservedObject var hub: CloudHub
    var body: some View {
        if hub.busy || !hub.status.isEmpty {
            HStack(spacing:10) {
                if hub.busy { ProgressView().controlSize(.small) }
                Text(hub.status).font(.footnote).foregroundStyle(.secondary)
                Spacer(minLength:0)
                if hub.busy { Button("停止") { hub.stop() } }
            }.padding(.horizontal).padding(.vertical,9).background(.bar)
        }
    }
}

struct CloudTitle: View {
    let row: CloudMap
    var subtitle = ""
    var body: some View {
        HStack(spacing:12) {
            Image(systemName:row.on("comic") ? "rectangle.stack" : "book.closed")
                .font(.title3).foregroundStyle(Color.accentColor).frame(width:38,height:48)
                .background(Color.accentColor.opacity(0.09),in:RoundedRectangle(cornerRadius:8))
            VStack(alignment:.leading,spacing:5) {
                Text(row.text("title","未命名")).font(.headline).lineLimit(2)
                let detail = [row.text("author"),subtitle].filter { !$0.isEmpty }.joined(separator:" · ")
                if !detail.isEmpty { Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(2) }
            }
        }.padding(.vertical,3)
    }
}

private struct CloudBookList: View {
    @EnvironmentObject private var library: LibraryStore
    @ObservedObject var hub: CloudHub
    @ObservedObject var art: MangaLibrary
    let local: Bool
    private struct Row: Identifiable {
        let value: CloudMap
        var id: String { value.text("id") }
    }
    @State private var filter = ""
    @State private var query = ""
    @State private var selecting = false
    @State private var picked = Set<String>()

    var body: some View {
        let here = CloudReplica(archive:library.archive,comics:art.state.books).items
        let localIDs = Set(here.map(\.id))
        let cloud = hub.ledger?.books ?? [:]
        let selected = hub.me?.selection ?? []
        let source = local ? here.map(\.header) : cloud.values.filter { hub.ledger?.trash[$0.text("id")] == nil }
        var unique = Set<String>()
        let rows = source.filter { row in
            let id = row.text("id")
            let matches = filter == "" || (filter == "同步中" && selected.contains(id)) ||
                (filter == "小说" && !row.on("comic")) || (filter == "漫画" && row.on("comic"))
            return matches && unique.insert(id).inserted && (query.isEmpty || (row.text("title") + row.text("author")).localizedCaseInsensitiveContains(query))
        }.sorted { $0.text("title").localizedStandardCompare($1.text("title")) == .orderedAscending }.map(Row.init)
        List {
            Section {
                HStack {
                    Image(systemName:"magnifyingglass").foregroundStyle(.secondary)
                    TextField("书名或作者",text:$query).autocorrectionDisabled()
                    if !query.isEmpty { Button("清空",systemImage:"xmark.circle.fill") { query = "" }.labelStyle(.iconOnly).buttonStyle(.plain) }
                    Menu {
                        Picker("筛选",selection:$filter) {
                            Text("全部").tag("")
                            ForEach(["小说","漫画","同步中"],id:\.self) { Text($0).tag($0) }
                        }
                    } label: { Image(systemName:filter.isEmpty ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill") }
                        .buttonStyle(.borderless).accessibilityLabel("筛选")
                }
                if !rows.isEmpty {
                    HStack {
                        Text("\(filter.isEmpty ? "全部" : filter) · \(rows.count) 本").foregroundStyle(.secondary)
                        Spacer()
                        if hub.enabled {
                            Button(selecting ? "取消" : "多选") { selecting.toggle(); picked = [] }.buttonStyle(.borderless)
                        }
                    }
                }
            } footer: {
                if local { Text("仅列出可同步的完整书籍。在线漫画传输公开目录和进度，离线图、登录态和私库保留在本机。") }
                else if !hub.enabled { Text("启用后可从「管理」迁移旧版书架。选择书单不会限制同账号设备读取云端记录。") }
            }
            if rows.isEmpty {
                if !hub.busy {
                    ContentUnavailableView(query.isEmpty && filter.isEmpty ? (local ? "没有可上传的书籍" : "云端书架暂无书籍") : "没有符合条件的书",
                        systemImage:local ? "books.vertical" : "icloud",description:Text(local ? "导入书籍或收藏支持同步的漫画后再试。" : "可以从本机上传，或从旧版书架迁移。"))
                        .listRowBackground(Color.clear)
                }
            } else {
                Section {
                    ForEach(rows) { entry in
                        let row = entry.value, id = entry.id
                        let exists = local ? cloud[id] != nil : localIDs.contains(id)
                        let title = CloudTitle(row:row,subtitle:selected.contains(id) ? "持续同步" : exists ? "已有副本" : local ? "仅本机" : "仅云端")
                        if selecting {
                            Button {
                                if !picked.insert(id).inserted { picked.remove(id) }
                            } label: {
                                HStack { Image(systemName:picked.contains(id) ? "checkmark.circle.fill" : "circle"); title }
                            }.disabled(exists || hub.ledger?.trash[id] != nil)
                        } else {
                            NavigationLink { CloudBookDetail(hub:hub,id:id) } label: { title }.accessibilityIdentifier("cloud.item." + id)
                        }
                    }
                }
            }
        }.scrollDismissesKeyboard(.interactively)
        .safeAreaInset(edge:.bottom) {
            if selecting {
                HStack {
                    Text("已选 \(picked.count) 本").font(.footnote)
                    Spacer()
                    Button(local ? "仅上传" : "仅下载") { run(false) }.buttonStyle(.bordered)
                    Button("持续同步") { run(true) }.buttonStyle(.borderedProminent)
                }.disabled(picked.isEmpty || !hub.canWork).padding().background(.bar)
            }
        }
    }

    private func run(_ continuous: Bool) {
        let ids = picked
        picked = []
        selecting = false
        Task { await hub.enqueue(ids,local ? .upload : .download,continuous:continuous) }
    }
}
