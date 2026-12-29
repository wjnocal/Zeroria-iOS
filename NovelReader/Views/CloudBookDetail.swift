import SwiftUI

struct CloudBookDetail: View {
    @ObservedObject var hub: CloudHub
    let id: String
    @State private var confirm: Pending?
    private struct Pending: Identifiable {
        let id = UUID()
        let title: String
        let message: String
        let action: CloudAction
    }

    var body: some View {
        let local = try? hub.snapshot.local(id)
        let remote = hub.ledger?.books[id]
        let trash = hub.ledger?.trash[id]
        Form {
            if let info = remote ?? local?.header {
                Section {
                    CloudTitle(row:info,subtitle:CloudPosition.format(info))
                    if let remote {
                        if remote.num("size") > 0 {
                            LabeledContent("正文大小",value:ByteCountFormatter.string(fromByteCount:Int64(remote.num("size")),countStyle:.file))
                        }
                        LabeledContent("书签与批注",value:"\(remote.records("bookmarks").count) / \(remote.records("notes").count)")
                        if !remote.dict("progress").isEmpty { LabeledContent("云端进度",value:CloudPosition.describe(remote.dict("progress"))) }
                    }
                    if let failure = hub.state?.notifications[id] { Text(failure).foregroundStyle(.secondary).font(.footnote) }
                }
                if let conflict = hub.state?.conflicts[id] { CloudConflictSection(hub:hub,issue:conflict) }
                if let trash {
                    Section {
                        if trash.canRestore() {
                            Button("恢复到云端") { Task { await hub.execute(.restore(id,trash.id)) } }
                                .disabled(!hub.canWork)
                        } else { Text("已超过 30 天恢复期限") }
                    }
                } else if hub.enabled {
                    if let job = hub.state?.jobs[id] {
                        Section("等待传输") {
                            if !job.message.isEmpty { Text(job.message).font(.callout) }
                            Button("取消待传任务") { hub.cancel(id) }
                        }
                    } else if let me = hub.me {
                        if let remote {
                            if local == nil { transfer(.download) }
                            Section {
                                let continuous = me.selection.contains(id)
                                if continuous || local != nil {
                                    Button(continuous ? "停止持续同步" : "加入持续同步") {
                                        Task { await hub.execute(.assign(me.id,[id],!continuous)) }
                                    }.disabled(!hub.canWork)
                                }
                                NavigationLink("各设备的同步选项") { CloudBookOptions(hub:hub,id:id) }
                            } header: { Text("同步范围") } footer: {
                                Text("停止持续同步会保留已有副本。需要向其他设备分配更多书籍时，可在「设备」中选择书单。")
                            }
                            history(remote)
                            removal(remote,local:local != nil)
                        } else if local != nil { transfer(.upload) }
                    }
                } else { Text("当前仅预览，启用按书同步后可传输书籍。") }
            } else {
                ContentUnavailableView("书籍不可用",systemImage:"book.closed")
            }
        }
        .navigationTitle("书籍同步").navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge:.bottom) { CloudStatus(hub:hub) }
        .alert(item:$confirm) { pending in
            Alert(title:Text(pending.title),message:Text(pending.message),
                  primaryButton:.destructive(Text("确认")) { Task { await hub.execute(pending.action) } },
                  secondaryButton:.cancel(Text("取消")))
        }
    }

    private func transfer(_ direction: CloudJob.Direction) -> some View {
        let up = direction == .upload
        return Section {
            Button(up ? "仅上传一次" : "仅下载一次",systemImage:up ? "icloud.and.arrow.up" : "icloud.and.arrow.down") {
                Task { await hub.enqueue([id],direction,continuous:false) }
            }.accessibilityIdentifier("cloud.once")
            Button(up ? "上传并持续同步" : "下载并持续同步",systemImage:"arrow.triangle.2.circlepath") {
                Task { await hub.enqueue([id],direction,continuous:true) }
            }.accessibilityIdentifier("cloud.continuous")
        } header: { Text(up ? "上传到云端" : "添加到本机") } footer: {
            Text("单次传输包含正文和已开启的同步项。持续同步后按所选设备设置更新，不传输离线图或站点账号。")
        }.disabled(!hub.canWork)
    }

    @ViewBuilder private func history(_ remote: CloudMap) -> some View {
        let events = hub.ledger?.history.reversed().filter { $0.target == id && ["book","import","revert"].contains($0.kind) } ?? []
        if events.count > 1 {
            Section("云端历史") {
                DisclosureGroup("查看历史版本") {
                    ForEach(events.dropFirst().prefix(200)) { event in
                        Button {
                            confirm = Pending(title:"恢复历史版本？",message:"将这个版本作为新的云端版本保存。同步设备随后也会收到这项变更。",action:.revert(id,event.id,remote.digest))
                        } label: {
                            VStack(alignment:.leading) {
                                Text(event.date.formatted(date:.abbreviated,time:.standard))
                                Text((hub.ledger?.devices[event.device]?.name ?? "未知设备") + " · #\(event.seq)").font(.caption).foregroundStyle(.secondary)
                            }
                        }.disabled(!hub.canWork)
                    }
                }
            }
        }
    }
    private func removal(_ remote: CloudMap, local:Bool) -> some View {
        Section {
            if local {
                Button("仅移除本机同步副本",role:.destructive) {
                    confirm = Pending(title:"移除本机副本？",message:"保留云端版本并停止本机同步。本机有未同步修改时会停止移除。",action:.removeCopy(id))
                }
            }
            Button("仅移入云端回收站",role:.destructive) {
                confirm = Pending(title:"从云端移除？",message:"所有设备保留现有副本，停止持续同步。30 天内可从云端回收站恢复。",action:.trash(id,false,remote.digest))
            }
            Button("从云端和所有设备移除",role:.destructive) {
                confirm = Pending(title:"请求所有设备移除？",message:"云端移入回收站。其他设备下次同步时移除确认可恢复的副本，新修改将保留在本机。",action:.trash(id,true,remote.digest))
            }
        }.disabled(!hub.canWork)
    }
}

struct CloudBookOptions: View {
    @ObservedObject var hub: CloudHub
    let id: String
    @State private var device = ""

    var body: some View {
        let key = device.isEmpty ? (hub.state?.device ?? "") : device
        let available = hub.ledger?.devices.values.filter { !$0.removed }.sorted { $0.name < $1.name } ?? []
        Form {
            Section {
                Picker("设备",selection:$device) {
                    ForEach(available) { d in Text(d.name).tag(d.id == hub.state?.device ? "" : d.id) }
                }
            }
            if let target = hub.ledger?.devices[key], let row = hub.ledger?.books[id] {
                let overrides = target.overrides[id] ?? [:]
                Section {
                    Toggle("持续同步",isOn:Binding(get:{ target.selection.contains(id) },set:{ on in
                        Task { await hub.execute(.assign(key,[id],on)) }
                    }))
                } footer: { Text("设置只应用于选中的设备与这本书。要在新设备上阅读，需先传输一次正文或目录。") }
                Section("单书选项") {
                    ForEach(CloudOption.fields,id:\.self) { field in
                        let option = field == "content" ? CloudOption.contentKey(row) : field
                        Toggle(CloudOption.title(option),isOn:Binding(get:{ overrides[option] ?? target.on(option) },set:{ value in
                            var next = overrides
                            next[option] = value
                            Task { await hub.execute(.options(key,id,next)) }
                        }))
                    }
                    if !overrides.isEmpty {
                        Button("恢复设备默认选项") { Task { await hub.execute(.options(key,id,[:])) } }
                    }
                }
            }
        }
        .disabled(!hub.canWork).navigationTitle("单书设置")
        .safeAreaInset(edge:.bottom) { CloudStatus(hub:hub) }
    }
}

enum CloudPosition {
    static func format(_ row: CloudMap) -> String {
        switch row.text("fileType") {
        case "remote-manga": row.on("archive") ? "本地漫画" : "在线漫画"
        case "epub-comic": "EPUB 漫画"
        case "online-txt": "在线小说 · TXT"
        case "online-epub": "在线小说 · EPUB"
        default: row.text("fileType").uppercased()
        }
    }
    static func describe(_ row: CloudMap) -> String {
        if row.isEmpty { return "尚无记录" }
        let chapter = max(0,min(row.num("currentChapterIndex"),Int(Int32.max)))
        let page = max(0,min(row.num("currentPageIndex"),Int(Int32.max)))
        let offset = row.num("currentPageStartOffset")
        let at = offset > 0 ? "位置 \(offset)" : "第 \(page + 1) 页"
        return "第 \(chapter + 1) 章 · " + at
    }
}

struct CloudConflictSection: View {
    @ObservedObject var hub: CloudHub
    let issue: CloudConflict
    var body: some View {
        Section("版本冲突") {
            if issue.fields.contains("content") {
                Text("正文或目录存在差异，已暂停覆盖。可以保留独立的本机副本，再接收云端版本。")
                Button("两份都保留") { Task { await hub.execute(.keepBoth(issue.id)) } }
            } else {
                Text("请选择要保留的阅读位置。已经合并的书签和批注不变。")
                Button("本机 · " + CloudPosition.describe(issue.local)) { choose(.local) }
                Button("云端 · " + CloudPosition.describe(issue.remote)) { choose(.latest) }
                ForEach(issue.branches.keys.sorted(),id:\.self) { key in
                    if let value = issue.branches[key], value != issue.remote {
                        Button("其他设备 · " + CloudPosition.describe(value)) { choose(.branch(key)) }
                    }
                }
            }
        }.disabled(!hub.canWork)
    }
    private func choose(_ choice: CloudResolution) {
        Task { await hub.execute(.resolve(issue.id,choice)) }
    }
}
