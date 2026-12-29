import Foundation

struct CloudJob: Codable, Sendable, Identifiable {
    enum Direction: String, Codable, Sendable { case upload, download }
    let id: String
    var direction: Direction
    var continuous: Bool
    var message = ""
    var requested = Date()
}

struct CloudState: Codable, Sendable {
    var account: String
    var device = UUID().uuidString.lowercased()
    var enabled = false
    var known = Set<String>()
    var excluded = Set<String>()
    var bases = [String: CloudBaseline]()
    var conflicts = [String:CloudConflict]()
    var jobs = [String:CloudJob]()
    var extras = [String:CloudPair]()
    var lastSync: Date?
    var removedAt = [String:Date]()
    var appliedTrash = Set<String>()
    var notifications = [String:String]()
    var foregroundAllowed: Bool?
}

struct CloudStorage: Sendable {
    let root: URL
    let scope: String
    init(_ config: WebDAVConfiguration, root: URL = ReaderIdentity.storageRoot) {
        scope = config.accountID
        self.root = root.appendingPathComponent("CloudShelf",isDirectory:true).appendingPathComponent(scope,isDirectory:true)
    }
    private var file: URL { root.appendingPathComponent("state.json") }
    func load() throws -> CloudState {
        if !FileManager.default.fileExists(atPath:file.path) { return CloudState(account:scope) }
        let value = try JSONDecoder().decode(CloudState.self,from:Data(contentsOf:file))
        guard value.account == scope, CloudEvent.uuid(value.device), value.jobs.allSatisfy({ $0.value.id == $0.key && CloudEvent.valid($0.key) }) else { throw CloudError.cache }
        return value
    }
    func save(_ state: CloudState) throws {
        guard state.account == scope else { throw CloudError.stale }
        var folder = root
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        var options = URLResourceValues()
        options.isExcludedFromBackup = true
        try folder.setResourceValues(options)
        try JSONEncoder().encode(state).write(to:file,options:.atomic)
    }
}

/// A read-only snapshot is taken on the main actor. All transfer and decoding
/// work runs off that actor. Publish the result only if both shelves still
/// have the revisions at which the snapshot was taken.
struct CloudReplica: Sendable {
    var archive: LibraryArchive
    var comics: [String:MangaFavorite] = [:]
    var removals: [String:Date] = [:]
    var removedArtwork: Set<String> = []
    var changedBooks = false
    var changedComics = false
    var items: [CloudBook] {
        (archive.books.map(CloudBook.novel) + comics.values.map(CloudBook.online)).filter(\.selectable)
    }
    func local(_ id: String) throws -> CloudBook? {
        let books = archive.books.filter { $0.syncID == id }
        let art = comics.values.filter { $0.cloudID == id }
        guard books.count + art.count <= 1 else { throw CloudError.conflict }
        let value = books.first.map(CloudBook.novel) ?? art.first.map(CloudBook.online)
        guard value?.selectable != false else { throw CloudError.unsafe }
        return value
    }
    mutating func replace(_ book: CloudBook) throws {
        switch book {
        case .novel(let value):
            if let index = archive.books.firstIndex(where: { $0.syncID == book.id }) {
                if archive.books[index] == value { return }
                archive.books[index] = value
            } else { archive.books.insert(value,at:0) }
            changedBooks = true
        case .online(let item):
            if let old = comics[item.id] {
                guard old.cloudID == item.cloudID else { throw CloudError.conflict }
                if old == item { return }
            }
            comics[item.id] = item
            changedComics = true
        }
    }
    mutating func remove(_ book: CloudBook) {
        switch book {
        case .novel(let b):
            archive.books.removeAll { $0.id == b.id }
            for n in archive.readingEvents.indices where archive.readingEvents[n].bookID == b.id { archive.readingEvents[n].bookID = nil }
            changedBooks = true
        case .online(let m):
            comics[m.id] = nil
            removedArtwork.insert(m.id)
            changedComics = true
        }
    }
    func deletions(for scope: String, after consumed: [String:Date]) -> [String:Date] {
        var all = removals
        for mark in archive.syncMetadata?.tombstones ?? [] where mark.cloudAccount == scope {
            let key = mark.type + ":" + mark.syncID
            all[key] = max(mark.deletedAt,all[key] ?? .distantPast)
        }
        return all.filter { $0.value > (consumed[$0.key] ?? .distantPast) }
    }
}

enum CloudAction: Sendable {
    case preview, enable(String), sync, retry, migration, migrate([String:String])
    case device(String, CloudMap)
    case assign(String, Set<String>, Bool)
    case options(String, String, [String:Bool])
    case trash(String, Bool, String), restore(String,String), revert(String,String,String)
    case removeCopy(String)
    case resolve(String, CloudResolution)
    case keepBoth(String)
}

struct CloudOutcome: Sendable {
    var state: CloudState
    var replica: CloudReplica
    var ledger: CloudLedger
    var legacy: [String:CloudMap]?
    var status: String
}

actor CloudSession {
    let journal: CloudJournal
    let wifi: Bool
    var state: CloudState
    var local: CloudReplica
    var ledger: CloudLedger
    var legacy: [String:CloudMap]?
    var status = ""
    var uploaded = 0
    var received = 0
    var objects = [String: Data]()
    var cachedSize = 0
    var deletions = [String: Date]()
    var automatic: Bool
    var me: CloudDevice { ledger.devices[state.device] ?? CloudDevice(id:state.device) }

    init(journal: CloudJournal, state: CloudState, replica: CloudReplica, wifi: Bool, automatic: Bool = false) throws {
        self.journal = journal
        self.state = state
        self.local = replica
        self.wifi = wifi
        self.automatic = automatic
        self.ledger = try CloudLedger()
    }
    func publish(_ kind: String, _ target: String, _ payload: CloudMap) async throws {
        try Task.checkCancellation()
        let event = try ledger.event(device:state.device,kind:kind,target:target,data:payload)
        ledger = try await journal.append(event,to:ledger)
    }

    func run(_ action: CloudAction) async throws -> CloudOutcome {
        try Task.checkCancellation()
        if case .enable = action { try await journal.remote.prepare() }
        ledger = try await journal.read(absentOK: !state.enabled)
        if state.enabled, ledger.devices[state.device] == nil { throw CloudError.lost }
        if automatic && (!me.on("auto") || me.paused || me.removed) {
            state.foregroundAllowed = false
            return CloudOutcome(state:state,replica:local,ledger:ledger,legacy:nil,status:"自动同步已暂停")
        }
        switch action {
        case .preview: status = state.enabled ? "已刷新云端书架" : "只读预览 · 尚未启用选择同步"
        case .migration:
            legacy = try await CloudMigration.preview(journal.remote,existing:Set(ledger.books.keys))
            status = "可以从旧版迁移 \(legacy?.count ?? 0) 本书"
        case .enable(let name):
            guard !state.enabled else { throw CloudError.stale }
            guard !name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else { throw CloudError.invalid }
            if ledger.devices[state.device] != nil { state.device = UUID().uuidString.lowercased() }
            try await publish("device",state.device,["name":.string(String(name.prefix(60)))])
            state.enabled = true
            state.known = Set(local.items.map(\.id))
            status = "已登记本机，持续同步书单为空"
        default:
            guard state.enabled else { throw CloudError.unavailable }
            try await command(action)
        }
        try Task.checkCancellation()
        if state.enabled { state.foregroundAllowed = me.on("auto") && !me.paused && !me.removed }
        return CloudOutcome(state:state,replica:local,ledger:ledger,legacy:legacy,status:status)
    }

    private func command(_ action: CloudAction) async throws {
        if case .device(let id,let changes) = action {
            guard ledger.devices[id] != nil else { throw CloudError.stale }
            if id != state.device && !CloudOption.personal.isDisjoint(with:changes.dict("options").keys) { throw CloudError.unsafe }
            if id != state.device && (me.removed || me.paused) { throw CloudError.paused }
            if id == state.device && changes.dict("options").on("newBooks") && !me.on("newBooks") {
                state.known = Set(local.items.map(\.id))
            }
            try await publish("device",id,changes)
            if id == state.device && changes.on("removed") { state.jobs = [:] }
            status = "设备设置已保存"
            return
        }
        guard !me.paused, !me.removed else { throw CloudError.paused }
        deletions = local.deletions(for:state.account,after:state.removedAt)
        switch action {
        case .assign(let id,let ids,let on):
            try await select(ids,device:id,on:on)
            status = on ? "已分配 \(ids.count) 本，下次同步时生效" : "已取消持续同步，本地和云端副本都保留"
        case .options(let device,let id,let values):
            guard ledger.devices[device]?.removed == false, ledger.books[id] != nil,
                  Set(values.keys).isSubset(of:CloudOption.perBook) else { throw CloudError.invalid }
            try await publish("options",device,["id":.string(id),"options":.object(values.mapValues(CloudValue.bool))])
            status = "已保存单书设置"
        case .sync: try await sync()
        case .retry: try await runJobs(); status = summary
        case .migrate(let selected):
            let choices = try await CloudMigration.preview(journal.remote,existing:Set(ledger.books.keys))
            for id in selected.keys.sorted() {
                guard let item = choices[id], item.digest == selected[id] else { throw CloudError.stale }
                _ = try await checkedObject(item)
                try await publish("import",id,item)
            }
            legacy = choices.filter { selected[$0.key] == nil }
            status = "已迁移 \(selected.count) 本，未改变旧版文件或本机书单"
        case .trash(let id,let all, let revision):
            guard let book = ledger.books[id], book.digest == revision, ledger.trash[id] == nil else { throw CloudError.stale }
            _ = try await checkedObject(book)
            try await publish("trash",id,["all":.bool(all)])
            try await applyTrash(id)
            status = all ? "已移入回收站，并请求移除未修改的同步副本" : "已移入云端回收站，本机副本保留"
        case .restore(let id,let event):
            guard let tomb = ledger.trash[id], tomb.id == event, tomb.canRestore(), let item = ledger.books[id] else { throw CloudError.expired }
            _ = try await checkedObject(item)
            try await publish("restore",id,["trashId":.string(event)])
            status = "已恢复到云端，请重新选择设备"
        case .revert(let id,let event, let revision):
            try await revert(id,event:event,revision:revision)
        case .removeCopy(let id):
            guard let book = try local.local(id), let remote = ledger.books[id], ledger.trash[id] == nil,
                  try await safeRemoval(book,remote) else { throw CloudError.unsafe }
            try await select([id],device:state.device,on:false)
            local.remove(book)
            state.bases[id] = nil
            status = "已移除本机同步副本"
        case .resolve(let id,let choice): try await resolve(id,choice)
        case .keepBoth(let id): try await keepBoth(id)
        case .device,.enable,.preview,.migration: throw CloudError.invalid
        }
    }
    var summary: String {
        var result = "上传 \(uploaded) 本 · 接收 \(received) 本"
        if !state.jobs.isEmpty { result += " · 等待 \(state.jobs.count) 本" }
        if !state.conflicts.isEmpty { result += " · 冲突 \(state.conflicts.count) 本" }
        if !state.notifications.isEmpty { result += " · 需处理 \(state.notifications.count) 项" }
        return result
    }
    func select(_ ids:Set<String>,device:String,on:Bool) async throws {
        guard !ids.isEmpty, ledger.devices[device]?.removed == false else { throw CloudError.stale }
        if on && ids.contains(where: { ledger.books[$0] == nil || ledger.trash[$0] != nil }) { throw CloudError.stale }
        try await publish("select",device,["ids":.strings(ids.sorted()),"on":.bool(on)])
        if device == state.device && !on {
            for id in ids {
                state.jobs[id] = nil
                state.excluded.insert(id)
                state.conflicts[id] = nil
            }
        }
    }
}
