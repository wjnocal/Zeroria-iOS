import SwiftUI

extension CloudOption {
    static func title(_ key:String) -> String {
        switch key {
        case "content": "小说正文"
        case "comics": "在线漫画目录与漫画 EPUB"
        case "archives": "本地漫画原件"
        case "category": "分类"
        case "pin": "置顶"
        case "progress": "阅读进度"
        case "bookmarks": "书签"
        case "notes": "批注"
        case "finished": "读完状态"
        case "profile": "昵称与头像"
        case "font": "字体与字号"
        case "theme": "主题"
        case "layout": "阅读排版"
        case "statistics": "阅读时长"
        case "auto": "前台自动同步"
        case "wifi": "仅在无线局域网或有线网络传输正文"
        case "newBooks": "自动上传新加入的书"
        default: key
        }
    }
}

struct CloudDeviceList: View {
    @ObservedObject var hub: CloudHub
    var body: some View {
        let all = hub.ledger?.devices.values.sorted {
            if $0.id == $1.id { return false }
            if $0.id == hub.state?.device { return true }
            if $1.id == hub.state?.device { return false }
            return ($0.last ?? .distantPast) > ($1.last ?? .distantPast)
        } ?? []
        List {
            if all.isEmpty {
                ContentUnavailableView("还没有设备",systemImage:"laptopcomputer.and.iphone",description:Text("启用按书同步时，将在此登记本机。"))
                    .listRowBackground(Color.clear)
            } else {
                Section {
                    ForEach(all) { device in
                        NavigationLink { CloudDeviceView(hub:hub,id:device.id) } label: {
                            HStack(spacing:14) {
                                Image(systemName:device.removed ? "minus.circle" : device.paused ? "pause.circle" : "checkmark.icloud")
                                    .font(.title2).foregroundStyle(Color.accentColor)
                                VStack(alignment:.leading,spacing:5) {
                                    Text(device.name + (device.id == hub.state?.device ? " · 本机" : "")).font(.headline).lineLimit(2)
                                    Text(device.removed ? "已移除" : device.paused ? "已暂停" : "持续同步 \(device.selection.count) 本")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                            }.padding(.vertical,4)
                        }.accessibilityIdentifier(device.id == hub.state?.device ? "cloud.me" : "cloud.device")
                    }
                } footer: {
                    Text("可以为同一账号下的设备分配书单。对方下次同步时才会接收变更。同步权限并不限制同账号设备查看云端记录。")
                }
            }
        }
    }
}

struct CloudDeviceView: View {
    @ObservedObject var hub: CloudHub
    let id: String
    @State private var rename = false
    @State private var newName = ""
    @State private var remove = false
    @State private var confirmUpload = false
    private var mine: Bool { id == hub.state?.device }
    private var editable: Bool { hub.enabled && !hub.busy && (mine || hub.canWork) }

    var body: some View {
        Form {
            if let device = hub.ledger?.devices[id] {
                Section {
                    LabeledContent(mine ? "本机" : "设备",value:device.name)
                    if let date = device.last { LabeledContent("最近操作") { Text(date,style:.relative) } }
                    Button("重命名") { newName = device.name; rename = true }.disabled(!editable)
                    if device.removed {
                        Button("恢复此设备") { set(["removed":false,"paused":true]) }.disabled(!editable)
                        Text("恢复后先保持暂停，可检查书单和选项再继续。").font(.footnote).foregroundStyle(.secondary)
                    } else {
                        Button(device.paused ? "继续同步" : "暂停同步") { set(["paused":.bool(!device.paused)]) }.disabled(!editable)
                        NavigationLink {
                            CloudAssignment(hub:hub,device:id)
                        } label: { LabeledContent("分配书单",value:"\(device.selection.count) 本") }
                    }
                }
                if !device.removed {
                    Section("书籍默认选项") { options(device,CloudOption.perBook) }
                    Section("阅读偏好") { options(device,["font","theme","layout"]) }
                    Section {
                        options(device,["auto","wifi"])
                        if mine { options(device,["profile","statistics","newBooks"]) }
                    } header: { Text("同步方式") } footer: {
                        Text(mine ? "应用回到前台时及前台每 15 分钟自动同步。本机修改后会合并短时间内的变化。启用自动上传后，仅上传新加入且可同步的书。" : "昵称与头像、阅读时长及自动上传新书只能在设备本机开启。")
                    }
                    Section {
                        Button("移除此设备",role:.destructive) { remove = true }.disabled(!editable)
                    }
                }
            }
        }
        .navigationTitle("设备设置").navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge:.bottom) { CloudStatus(hub:hub) }
        .alert("重命名设备",isPresented:$rename) {
            TextField("名称",text:$newName)
            Button("保存") { set(["name":.string(String(newName.trimmingCharacters(in:.whitespacesAndNewlines).prefix(60)))]) }
                .disabled(newName.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
            Button("取消",role:.cancel) {}
        }
        .alert("移除此设备？",isPresented:$remove) {
            Button("移除",role:.destructive) { set(["removed":true]) }
            Button("取消",role:.cancel) {}
        } message: { Text("停止这台设备的同步，书籍副本保留。如需撤销账号访问权限，请在 WebDAV 服务中管理密码。") }
        .alert("自动上传以后加入的书？",isPresented:$confirmUpload) {
            Button("开启") { option("newBooks",true) }
            Button("取消",role:.cancel) {}
        } message: { Text("以后加入的书将按本机内容选项上传并持续同步。同账号的所有设备都能看到这些记录。现有书单不变。") }
    }

    private func options(_ device:CloudDevice,_ keys:[String]) -> some View {
        ForEach(keys,id:\.self) { key in
            Toggle(CloudOption.title(key),isOn:Binding(get:{ device.on(key) },set:{ value in
                if key == "newBooks" && value { confirmUpload = true }
                else { option(key,value) }
            })).disabled(!editable).accessibilityIdentifier("cloud.option." + key)
        }
    }
    private func option(_ key:String, _ value:Bool) {
        set(["options":.object([key:.bool(value)])])
    }
    private func set(_ patch:CloudMap) {
        Task { await hub.execute(.device(id,patch)) }
    }
}

struct CloudAssignment: View {
    @ObservedObject var hub: CloudHub
    let device: String
    @State private var search = ""
    @State private var selected = Set<String>()
    @State private var removing = false
    @State private var onlyComics = false

    var body: some View {
        let choice = hub.ledger?.devices[device]?.selection ?? []
        let all = hub.ledger?.books.filter { id,row in
            hub.ledger?.trash[id] == nil && choice.contains(id) == removing &&
            (!onlyComics || row.on("comic")) && (search.isEmpty || row.text("title").localizedCaseInsensitiveContains(search))
        }.sorted { $0.value.text("title") < $1.value.text("title") } ?? []
        List {
            Section {
                Picker("操作",selection:$removing) {
                    Text("添加").tag(false)
                    Text("已同步 \(choice.count)").tag(true)
                }.pickerStyle(.segmented).onChange(of:removing) { selected = [] }
                Toggle("只看漫画",isOn:$onlyComics)
                Button("选择当前结果") { selected.formUnion(all.map(\.key)) }.disabled(all.isEmpty)
            } footer: { Text("分配会在目标设备下一次同步时生效。取消分配会保留本机及云端副本。") }
            Section {
                ForEach(all,id:\.key) { id,row in
                    Button {
                        if !selected.insert(id).inserted { selected.remove(id) }
                    } label: {
                        HStack { Image(systemName:selected.contains(id) ? "checkmark.circle.fill" : "circle"); CloudTitle(row:row) }
                    }
                }
            }
        }
        .navigationTitle("分配书单").searchable(text:$search,prompt:"书名")
        .safeAreaInset(edge:.bottom) {
            VStack(spacing:0) {
                HStack {
                    Button("清空") { selected = [] }
                    Spacer()
                    Button((removing ? "停止同步" : "分配") + " \(selected.count) 本") {
                        let ids = selected, on = !removing
                        Task {
                            await hub.execute(.assign(device,ids,on))
                            if let updated = hub.ledger?.devices[device]?.selection {
                                selected = selected.filter { updated.contains($0) != on }
                            }
                        }
                    }.buttonStyle(.borderedProminent).disabled(!hub.canWork || selected.isEmpty)
                }.padding().background(.bar)
                CloudStatus(hub:hub)
            }
        }
    }
}
