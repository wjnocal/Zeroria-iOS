import Combine
import Foundation

/// Every window shares the session of its local shelf. The account hash is
/// also the namespace for credentials, the event cache, jobs and merge bases.
@MainActor
final class CloudHub: ObservableObject {
    let root: URL
    private weak var library: LibraryStore?
    private var storage: CloudStorage?
    private var listening: AnyCancellable?
    private var worker: Task<CloudOutcome,Error>?
    private var scheduled: Task<Void,Never>?
    private var token = UUID()
    private var applying = false
    private var dirty = false

    @Published private(set) var busy = false
    @Published private(set) var blocked = false
    @Published private(set) var status = ""
    @Published private(set) var ledger: CloudLedger?
    @Published private(set) var state: CloudState?
    @Published private(set) var legacy: [String:CloudMap]?
    var foreground = false {
        didSet { if !foreground { scheduled?.cancel() } }
    }
    #if DEBUG
    var testRemote: CloudDAV?
    var testComics: MangaLibrary?
    var testWiFi: Bool?
    #endif

    init(root: URL) { self.root = root }
    var comics: MangaLibrary {
        #if DEBUG
        if let testComics { return testComics }
        #endif
        return .shared
    }
    var wifi: Bool {
        #if DEBUG
        if let testWiFi { return testWiFi }
        #endif
        return MangaOffline.shared.connected
    }
    var me: CloudDevice? { state.flatMap { ledger?.devices[$0.device] } }
    var enabled: Bool { state?.enabled == true }
    var automatic: Bool {
        guard !blocked, let account = library?.archive.webDAV else { return false }
        if account.protocolVersion == 2 || enabled { return enabled && state?.foregroundAllowed == true }
        return (account.protocolVersion ?? 1) == 1 && UserDefaults.standard.bool(forKey:"webdav.auto")
    }
    var canWork: Bool { enabled && me?.removed == false && me?.paused == false && !busy && !blocked }
    var snapshot: CloudReplica {
        CloudReplica(archive: library?.archive ?? LibraryArchive(), comics: comics.state.books,
                     removals: comics.state.scopedRemovals?[state?.account ?? ""] ?? [:])
    }

    func attach(_ store: LibraryStore) {
        stop()
        listening = nil
        if state != nil { comics.scope = nil }
        state = nil
        ledger = nil
        legacy = nil
        storage = nil
        blocked = false
        status = ""
        library = store
        guard let config = store.archive.webDAV else { return }
        let location = CloudStorage(config,root:root)
        do {
            let loaded = try location.load()
            storage = location
            state = loaded
            comics.scope = loaded.enabled ? loaded.account : nil
            listening = comics.$state.dropFirst().sink { [weak self] _ in self?.shelfChanged() }
        } catch {
            blocked = true
            update(CloudError.cache.localizedDescription)
        }
    }

    private func update(_ text: String) {
        status = text
        library?.syncStatus = text
    }

    func shelfChanged() {
        guard !applying, enabled, automatic, foreground, !ProcessInfo.processInfo.readerIsTesting else { return }
        dirty = true
        schedule()
    }
    private func schedule() {
        scheduled?.cancel()
        scheduled = Task { [weak self] in
            do { try await Task.sleep(for:.seconds(6)) } catch { return }
            guard let self, self.foreground, self.automatic, self.dirty, !self.busy else { return }
            await self.execute(.sync,automatic:true)
        }
    }

    /// The caller has verified *this exact* server + user + password. Existing
    /// v1 credentials are retired only after the new archive is durable.
    func connect(_ candidate: WebDAVConfiguration, password: String) throws {
        guard let library, !busy, !library.syncing, !password.isEmpty else { throw CloudError.stale }
        var config = candidate
        let previous = library.archive.webDAV
        let different = previous?.accountID != config.accountID
        let location = CloudStorage(config,root:root)
        var account = try location.load()
        if different {
            // Books added while using another account must never qualify for
            // automatic upload on this one.
            account.known.formUnion(snapshot.items.map(\.id))
            try location.save(account)
        }
        config.protocolVersion = account.enabled ? 2 : different ? 0 : previous?.protocolVersion
        config.scopedCredential = true
        let oldPassword = WebDAVPasswordStore.load(for:config)
        guard WebDAVPasswordStore.save(password,for:config) else { throw CloudError.local }
        var next = library.archive
        next.webDAV = config
        do { try library.persist(next) }
        catch {
            WebDAVPasswordStore.save(oldPassword,for:config)
            throw CloudError.local
        }
        if let previous, different || previous.scopedCredential != true {
            WebDAVPasswordStore.save("",for:previous)
        }
        if different {
            UserDefaults.standard.removeObject(forKey:"webdav.auto")
            UserDefaults.standard.removeObject(forKey:"webdav.last")
        }
        library.archive = next
        library.resetDAVContext()
        update("账号已保存")
    }

    func useLegacy() {
        guard let library, !busy, !blocked, !enabled, library.archive.webDAV?.protocolVersion == 0 else { return }
        var next = library.archive
        next.webDAV?.protocolVersion = 1
        do {
            try library.persist(next)
            library.archive = next
            update("已选择旧版全量同步，尚未传输任何书籍")
        } catch { update(CloudError.local.localizedDescription) }
    }

    func stop() {
        token = UUID()
        worker?.cancel()
        worker = nil
        scheduled?.cancel()
        scheduled = nil
        dirty = false
        if busy { update("已停止，已完成的云端事件会在下次刷新时读回") }
        busy = false
    }

    private func edit(_ change: (inout CloudState) -> Void) -> Bool {
        guard var next = state, let storage, enabled, !blocked, !busy else { return false }
        change(&next)
        do {
            try storage.save(next)
            state = next
            return true
        } catch {
            update(CloudError.local.localizedDescription)
            return false
        }
    }

    func enqueue(_ ids: Set<String>, _ direction: CloudJob.Direction, continuous: Bool) async {
        guard !ids.isEmpty, ids.allSatisfy({ CloudEvent.valid($0) }) else { return }
        guard edit({ state in
            for id in ids {
                state.jobs[id] = CloudJob(id:id,direction:direction,continuous:continuous)
                state.excluded.remove(id)
            }
        }) else { return }
        await execute(.retry)
    }
    func cancel(_ id: String) {
        if busy { stop() }
        if edit({ state in
            state.jobs[id] = nil
            state.notifications[id] = nil
            state.known.insert(id)
            state.excluded.insert(id)
        }) { update("已取消待传任务，已存在的副本保持不变") }
    }

    private func remote(_ config: WebDAVConfiguration) throws -> CloudDAV {
        #if DEBUG
        if let testRemote { return testRemote }
        #endif
        let client = try WebDAVClient(configuration:config,password:WebDAVPasswordStore.load(for:config))
        return CloudDAV(client:client)
    }

    func execute(_ action: CloudAction, automatic: Bool = false) async {
        guard let library, !library.syncing, !busy, !blocked, let state, let storage,
              let config = library.archive.webDAV, state.account == config.accountID else { return }
        if automatic && !self.automatic { return }
        if case .sync = action { dirty = false }
        let current = UUID()
        token = current
        let books = library.revision, art = comics.revision
        busy = true
        update("正在核对云端记录…")
        defer {
            if token == current {
                worker = nil
                busy = false
                if dirty && automaticEnabled { schedule() }
            }
        }
        do {
            // Require a writable local queue before any operation that might
            // write remotely. A preview does not register or switch devices.
            switch action {
            case .preview, .migration: break
            default: try storage.save(state)
            }
            let journal = CloudJournal(try remote(config),directory:storage.root)
            let transfer = try CloudSession(journal:journal,state:state,replica:snapshot,wifi:wifi,automatic:automatic)
            let task = Task { try await transfer.run(action) }
            worker = task
            let result = try await withTaskCancellationHandler {
                try await task.value
            } onCancel: { task.cancel() }
            try Task.checkCancellation()
            guard token == current, library.archive.webDAV?.accountID == state.account else { return }
            if result.state.enabled && !state.enabled {
                // Registration is durable independently of concurrent reading.
                // Only the mode flag is changed on the *current* archive.
                var registered = result
                registered.state.known.formUnion(snapshot.items.map(\.id))
                registered.replica = snapshot
                try install(registered,library:library,storage:storage)
            } else {
                guard books == library.revision, art == comics.revision else { throw CloudError.stale }
                try install(result,library:library,storage:storage)
            }
            update(result.status)
        } catch {
            guard token == current else { return }
            if error is CancellationError { update("已停止本次同步") }
            else if error is WebDAVError || error is CloudError { update(error.localizedDescription) }
            else if error is URLError { update("暂时无法连接服务器，待传任务已保留") }
            else { update(CloudError.local.localizedDescription) }
        }
    }

    private var automaticEnabled: Bool { foreground && automatic }

    private func install(_ result: CloudOutcome, library: LibraryStore, storage: CloudStorage) throws {
        applying = true
        defer { applying = false }
        let previous = library.archive
        let priorArt = comics.state
        let replica = result.replica
        var next = replica.archive
        let switching = result.state.enabled && next.webDAV?.protocolVersion != 2
        if switching { next.webDAV?.protocolVersion = 2 }
        var savedBooks = false
        var savedComics = false
        do {
            if switching || replica.changedBooks {
                try library.persist(next)
                savedBooks = true
            }
            if replica.changedComics {
                try comics.change { art in
                    art.books = replica.comics
                    art.history = art.history.compactMap { item in
                        if replica.removedArtwork.contains(item.id) { return nil }
                        return art.books[item.id] ?? item
                    }
                }
                savedComics = true
            }
            if result.state.enabled { try storage.save(result.state) }
        } catch {
            do {
                if savedBooks { try library.persist(previous) }
                if savedComics { try comics.change { $0 = priorArt } }
            } catch { blocked = true }
            if switching { blocked = true }
            throw CloudError.local
        }
        if savedBooks { library.archive = next }
        if switching { UserDefaults.standard.removeObject(forKey:"webdav.auto") }
        comics.scope = result.state.enabled ? storage.scope : nil
        state = result.state
        ledger = result.ledger
        legacy = result.legacy
    }
}
