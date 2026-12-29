import SwiftUI

struct CloudManagement: View {
    @ObservedObject var hub: CloudHub
    var body: some View {
        let jobs = hub.state?.jobs.values.sorted { $0.requested < $1.requested } ?? []
        let issues = hub.state?.conflicts.values.sorted { $0.title < $1.title } ?? []
        let notices = hub.state?.notifications.filter { hub.state?.jobs[$0.key] == nil } ?? [:]
        List {
            Section {
                NavigationLink { WebDAVSettingsView(fromShelf:true) } label: { Label("WebDAV 账号",systemImage:"key") }
                NavigationLink { MigrationView(hub:hub) } label: { Label("旧版书架迁移",systemImage:"square.and.arrow.up.on.square") }
                    .accessibilityIdentifier("cloud.migrate")
                NavigationLink { TrashView(hub:hub) } label: { Label("云端回收站",systemImage:"trash") }
            } footer: {
                Text("只在这台设备上管理账号和同步记录。切换账号后，待传任务和进度基线随账号分开保存。")
            }
            if !issues.isEmpty {
                Section("待解决的冲突") {
                    ForEach(issues) { item in
                        NavigationLink { CloudBookDetail(hub:hub,id:item.id) } label: {
                            Label(item.title,systemImage:"arrow.triangle.branch")
                        }
                    }
                }
            }
            if !jobs.isEmpty {
                Section("待传任务") {
                    ForEach(jobs) { job in
                        HStack {
                            VStack(alignment:.leading,spacing:5) {
                                Text(title(job.id)).font(.headline).lineLimit(2)
                                Text([job.direction == .upload ? "上传" : "下载",job.continuous ? "持续同步" : "仅一次",job.message]
                                    .filter { !$0.isEmpty }.joined(separator:" · ")).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("取消") { hub.cancel(job.id) }.buttonStyle(.borderless)
                        }
                    }
                    Button("重试待传任务",systemImage:"arrow.clockwise") { Task { await hub.execute(.retry) } }.disabled(!hub.canWork)
                }
            }
            if !notices.isEmpty {
                Section("需要关注") {
                    ForEach(notices.keys.sorted(),id:\.self) { id in
                        NavigationLink {
                            CloudBookDetail(hub:hub,id:id)
                        } label: {
                            VStack(alignment:.leading,spacing:6) {
                                Text(title(id)).font(.headline)
                                Text(notices[id] ?? "").font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        }
    }
    private func title(_ id: String) -> String {
        hub.ledger?.books[id]?.text("title") ?? (try? hub.snapshot.local(id))?.title ?? "书籍"
    }
}

private struct TrashView: View {
    @ObservedObject var hub: CloudHub
    @State private var restoring: CloudEvent?
    var body: some View {
        let trash = hub.ledger?.trash.values.filter { $0.canRestore() }.sorted { $0.date > $1.date } ?? []
        List {
            Section {
                if trash.isEmpty {
                    ContentUnavailableView("没有可恢复的书籍",systemImage:"trash")
                }
                ForEach(trash) { event in
                    if let row = hub.ledger?.books[event.target] {
                        CloudTitle(row:row,subtitle:event.date.formatted(date:.abbreviated,time:.omitted))
                        Button("恢复到云端") { restoring = event }.disabled(!hub.canWork)
                    }
                }
            } footer: {
                Text("这里显示最近 30 天移除的书。恢复后需重新分配设备。超过期限仅隐藏记录，不会物理删除服务器文件。")
            }
        }.navigationTitle("云端回收站")
        .safeAreaInset(edge:.bottom) { CloudStatus(hub:hub) }
        .alert(item:$restoring) { event in
            Alert(title:Text("恢复到云端？"),message:Text("原设备书单不会自动恢复。"),
                  primaryButton:.default(Text("恢复")) { Task { await hub.execute(.restore(event.target,event.id)) } },
                  secondaryButton:.cancel(Text("取消")))
        }
    }
}

private struct MigrationView: View {
    @ObservedObject var hub: CloudHub
    @State private var picked = Set<String>()
    @State private var confirm = false
    @State private var selected = [String:String]()
    var body: some View {
        let candidates = hub.legacy?.sorted { $0.value.text("title") < $1.value.text("title") } ?? []
        List {
            Section {
                Button("只读预览旧版书架",systemImage:"doc.text.magnifyingglass") {
                    picked = []
                    Task { await hub.execute(.migration) }
                }.disabled(hub.busy)
            } footer: {
                Text("读取旧版书架，排除已删除或已迁移的条目。迁移只添加云端记录，不改动旧版清单、正文对象或本机书单。")
            }
            if hub.legacy != nil {
                Section("可迁移 \(candidates.count) 本") {
                    ForEach(candidates,id:\.key) { id,row in
                        Button {
                            if !picked.insert(id).inserted { picked.remove(id) }
                        } label: {
                            HStack {
                                Image(systemName:picked.contains(id) ? "checkmark.circle.fill" : "circle")
                                CloudTitle(row:row)
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("旧版书架迁移")
        .safeAreaInset(edge:.bottom) {
            VStack(spacing:0) {
                if !candidates.isEmpty {
                    HStack {
                        Button("全选") { picked = Set(candidates.map(\.key)) }
                        Spacer()
                        Button("迁移 \(picked.count) 本") {
                            selected = (hub.legacy ?? [:]).filter { picked.contains($0.key) }.mapValues(\.digest)
                            confirm = true
                        }.buttonStyle(.borderedProminent).disabled(!hub.canWork || picked.isEmpty)
                    }.padding().background(.bar)
                }
                CloudStatus(hub:hub)
            }
        }
        .alert("迁移选中的 \(selected.count) 本？",isPresented:$confirm) {
            Button("迁移") {
                let versions = selected
                Task { await hub.execute(.migrate(versions)); picked = [] }
            }
            Button("取消",role:.cancel) {}
        } message: { Text("将重新核对清单和正文内容。迁移后可以在云端书架逐本分配。") }
    }
}
