import Foundation
import Combine
import UserNotifications

struct MangaBookmark: Codable, Hashable, Identifiable {
    let issueID: String
    let page: Int
    var id: String { issueID + "|" + String(page) }
}

struct MangaFavorite: Codable, Hashable, Identifiable {
    var work: MangaWork
    var wireID: String?
    var wireMarks: [String:String]?
    var cloudPin: Int?
    var cloudFinished: Int?
    var cloudID: String { wireID ?? id }
    var issues: [MangaIssue]
    var id: String { work.id }
    var current = ""
    var page = 0
    var lastPages = [String: Int]()
    var marks = Set<MangaBookmark>()
    var language = "zh"
    var group = ""
    var category = "未分类"
    var pinned = false
    var following = true
    var options: ComicPreferences?
    var added = Date()
    var updated = Date()
    var lastRead: Date?
    var unread = Set<String>()
    var manuallyFinished = false
    var complete: Bool {
        if manuallyFinished { return true }
        guard let last = issues.last(where: { !$0.unavailable }) else { return false }
        return current == last.id && last.pages > 0 && page + 1 >= last.pages
    }
    var readable: [MangaIssue] { issues.filter { !$0.unavailable } }

    mutating func accept(_ detail: MangaDetails, allowRemoval: Bool = false) throws {
        guard detail.work.id == id, Set(detail.issues.map(\.id)).count == detail.issues.count else { throw MangaError.changed }
        let available = detail.issues.filter { !$0.unavailable }
        guard !available.isEmpty else { throw MangaError.empty }
        let before = Set(readable.map(\.id)), now = Set(available.map(\.id))
        guard allowRemoval || before.isSubset(of: now) else { throw MangaError.changed }
        let newLogical = Set(available.map(\.logicalID)).subtracting(readable.map(\.logicalID))
        if !before.isEmpty { unread.formUnion(newLogical) }
        unread.formIntersection(available.map(\.logicalID))
        work = detail.work
        issues = detail.issues
        // Retain historical positions even if a user explicitly accepts a new edition.
        if !current.isEmpty && !now.contains(current) { lastPages[current] = page; current = ""; page = 0 }
        updated = .now
    }

    mutating func read(_ issue: MangaIssue, page: Int, count: Int) {
        guard page >= 0, page < count, let index = issues.firstIndex(where: { $0.id == issue.id }) else { return }
        current = issue.id
        self.page = page
        issues[index].pages = count
        lastPages[issue.id] = page
        unread.remove(issue.logicalID)
        lastRead = .now
        updated = .now
    }
}

struct MangaCreator: Codable, Identifiable, Hashable {
    var id: String
    var name: String
    var lastWork = ""
}

struct MangaMetadata: Codable, Hashable {
    var title = ""
    var summary = ""
    var score = ""
    var web: URL?
    var machine = false
    var tags = [String]()
}

@MainActor
final class MangaLibrary: ObservableObject {
    static let shared = MangaLibrary()
    struct State: Codable {
        var books = [String: MangaFavorite]()
        var history = [MangaFavorite]()
        var groups = [String]()
        var connections = [String: PrivateLibrary.Kind]()
        var ignored = Set<String>()
        var hiddenCreators = Set<String>()
        var following = [MangaCreator]()
        var lastCheck: Date?
        var creatorCursor = 0
        var scheduled = false
        var notify = false
        var bangumi = false
        var excluded = Set<String>()
        var metadata = [String: MangaMetadata]()
        var translations = [String: MangaMetadata]()
        var searches = [String: [String]]()
        var missing = Set<String>()
        var removed = [String: Date]()
        var scopedRemovals: [String: [String: Date]]?
    }
    var scope: String?
    private(set) var revision = 0
    @Published private(set) var state = State()
    @Published private(set) var providers = [MangaProvider]()
    @Published private(set) var checking = false
    @Published var error: String?
    @Published var checkResult = ""
    @Published private(set) var activity = [MangaWork]()
    private let store: URL
    private var locked = false
    private let catalog: SourceCatalog
    private let custom: ComicImports
    private var observations = Set<AnyCancellable>()
    private var connections = [String: PrivateLibrary]()
    private let vault: LocalVault
    private var writer: (Data, URL) throws -> Void

    init(directory: URL? = nil, catalog: SourceCatalog? = nil, custom: ComicImports? = nil,
         vault: LocalVault = PrivateLibrary.vault,
         writer: @escaping (Data, URL) throws -> Void = { try $0.write(to: $1, options: .atomic) }) {
        let fm = FileManager.default
        let base = directory ?? (ProcessInfo.processInfo.readerIsTesting ? fm.temporaryDirectory.appendingPathComponent(UUID().uuidString) : ReaderIdentity.storageRoot)
        store = base.appendingPathComponent("Manga/Library.json")
        self.catalog = catalog ?? .comics
        self.custom = custom ?? .shared
        self.writer = writer
        self.vault = vault
        if fm.fileExists(atPath: store.path) {
            do {
                let previous = try JSONDecoder().decode(State.self, from: Data(contentsOf: store))
                guard previous.books.allSatisfy({ $0.key == $0.value.id && $0.value.page >= 0 }) else { throw RuleError.store }
                state = previous
            } catch {
                self.error = "漫画书架暂时无法读取，为保护原文件已暂停写入"
                locked = true
            }
        }
        for id in state.connections.keys {
            if let source = try? vault.load(PrivateLibrary.self, key: id), source.id == id { connections[id] = source }
        }
        rebuild()
        self.catalog.$state.dropFirst().sink { [weak self] _ in Task { @MainActor in self?.rebuild() } }.store(in: &observations)
        self.custom.$generation.dropFirst().sink { [weak self] _ in Task { @MainActor in self?.rebuild() } }.store(in: &observations)
    }

    var books: [MangaFavorite] { Array(state.books.values) }
    var duplicates: [[MangaFavorite]] {
        Dictionary(grouping: books, by: \.work.signature).values.filter { $0.count > 1 }.sorted { $0[0].work.displayTitle < $1[0].work.displayTitle }
    }
    func provider(_ id: String) -> MangaProvider? { providers.first { $0.id == id } }
    func item(_ id: String) -> MangaFavorite? { state.books[id] ?? state.history.first { $0.id == id } }

    func rebuild() {
        var sources = [MangaProvider]()
        let rules = catalog.state
        func add(_ id: String, _ name: String, flag: String? = nil, rule: ComicRule? = nil, library: PrivateLibrary? = nil) {
            let key = flag ?? id
            sources.append(MangaProvider(id: id, name: name, enabled: !rules.disabled.contains(key),
                aggregate: rules.aggregate.contains(key), mapped: rule.map { MappedManga(source: id, rule: $0) },
                library: library, revision: rule?.version ?? 0))
        }
        add("mangadex", "MangaDex")
        add("pixiv", "Pixiv")
        for (index, id) in state.connections.keys.sorted().enumerated() {
            if let link = connections[id] { add(id, "\(link.type.rawValue) · 书库 \(index + 1)", library: link) }
        }
        for rule in catalog.currentComics() { add("catalog-" + rule.id, rule.name, flag: rule.id, rule: rule) }
        for channel in custom.channels {
            for key in channel.installed.keys.sorted() {
                guard let rule = custom.rule(channel, key) else { continue }
                let id = channel.sourceID(key)
                sources.append(MangaProvider(id: id, name: rule.name, enabled: !channel.disabled.contains(key),
                    aggregate: channel.aggregate.contains(key), mapped: MappedManga(source: id, rule: rule), revision: rule.version))
            }
        }
        #if DEBUG
        if ProcessInfo.processInfo.readerIsTesting && ProcessInfo.processInfo.arguments.contains("-MangaFixture") {
            for index in sources.indices { sources[index].http = MangaPreview.transport }
        }
        #endif
        providers = sources
    }

    func set(_ provider: MangaProvider, enabled: Bool? = nil, aggregate: Bool? = nil) throws {
        guard provider.canAggregate || aggregate != true else { throw MangaError.denied }
        if enabled == false { MangaOffline.shared.stopSource(provider.id) }
        if let rule = provider.mapped?.rule, let channel = custom.channels.first(where: { $0.sourceID(rule.id) == provider.id }) {
            try custom.update(channel.id, rule: rule.id, enabled: enabled, aggregate: aggregate)
        } else {
            let id = provider.mapped?.rule.id ?? provider.id
            if let enabled { try catalog.setEnabled(id, enabled: enabled) }
            if let aggregate { try catalog.setAggregate(id, allowed: aggregate) }
        }
        rebuild()
    }

    func connect(_ link: PrivateLibrary) throws {
        var updated = link
        if let existing = connections[link.id] { updated.streams = existing.streams }
        try vault.save(updated, key: link.id)
        do { try change { $0.connections[link.id] = link.type } }
        catch {
            if let old = connections[link.id] { try? vault.save(old, key: old.id) }
            else { try? vault.remove(link.id) }
            throw error
        }
        connections[link.id] = updated
        rebuild()
    }

    func remember(_ item: OPDSItem, source: String) throws -> MangaWork {
        guard var library = connections[source], library.type == .kavita, item.count > 0,
              library.allows(item.location) else { throw MangaError.address }
        library.streams[item.id] = item
        try vault.save(library, key: source)
        connections[source] = library
        rebuild()
        return try Kavita(library: library, http: .live).detail(item.id).work
    }
    func disconnect(_ id: String) throws {
        guard state.connections[id] != nil else { return }
        MangaOffline.shared.stopSource(id)
        try vault.remove(id)
        connections[id] = nil
        rebuild()
        try change { $0.connections[id] = nil }
        try catalog.setAggregate(id, allowed: false)
        Task { try? await MangaCache.shared.clear(id) }
    }

    func change(_ update: (inout State) throws -> Void) throws {
        guard !locked else { throw MangaError.noSpace }
        var next = state
        try update(&next)
        try FileManager.default.createDirectory(at: store.deletingLastPathComponent(), withIntermediateDirectories: true)
        try writer(JSONEncoder().encode(next), store)
        state = next
        revision &+= 1
    }
    func set<T>(_ path: WritableKeyPath<State, T>, _ value: T) {
        do { try change { $0[keyPath: path] = value } } catch { self.error = error.localizedDescription }
    }

    func put(_ book: MangaFavorite, collect: Bool = false) {
        do {
            try change { next in
                if collect || next.books[book.id] != nil {
                    if let scope, let previous = next.books[book.id] {
                        var changes = next.scopedRemovals ?? [:]
                        for mark in previous.marks.subtracting(book.marks) {
                            let key = previous.wireMarks?[mark.id] ?? "page-" + CloudValue.hash(Data((book.cloudID + "|" + mark.id).utf8))
                            changes[scope,default:[:]]["bookmark:" + key] = .now
                        }
                        next.scopedRemovals = changes
                    }
                    next.books[book.id] = book
                    next.removed[book.id] = nil
                }
                next.history.removeAll { $0.id == book.id }
                next.history.insert(book, at: 0)
                if next.history.count > 60 { next.history.removeLast(next.history.count - 60) }
            }
        } catch { self.error = error.localizedDescription }
    }

    func edit(_ id: String, _ body: (inout MangaFavorite) -> Void) {
        guard var value = item(id) else { return }
        body(&value)
        value.updated = .now
        put(value)
    }

    func forget(_ id: String) {
        let key = state.books[id]?.cloudID ?? id
        do { try change {
            $0.books.removeValue(forKey: id)
            $0.removed[id] = .now
            if let scope {
                var changes = $0.scopedRemovals ?? [:]
                changes[scope,default:[:]]["book:" + key] = .now
                $0.scopedRemovals = changes
            }
        } }
        catch { self.error = error.localizedDescription }
    }

    func searchTerm(_ term: String, source: String) {
        guard !term.isEmpty, !source.hasPrefix("komga-"), !source.hasPrefix("kavita-") else { return }
        var terms = state.searches
        terms[source] = Array(([term] + (terms[source] ?? []).filter { $0 != term }).prefix(18))
        set(\.searches, terms)
    }
    func visible(_ item: MangaWork) -> Bool {
        !state.ignored.contains(item.id) && (!item.isPixiv || !state.hiddenCreators.contains(item.creator))
    }

    func scheduledCheck(at date: Date = .now) async {
        guard state.scheduled, date.timeIntervalSince(state.lastCheck ?? .distantPast) >= 21600 else { return }
        await check(automatic: true)
    }

    func check(automatic: Bool = false) async {
        guard !checking, !locked else { return }
        checking = true; defer { checking = false }
        var failed = 0, changes = 0, pending = Set<String>()
        for book in books where book.following && !book.work.isPixiv && !book.work.source.hasPrefix("kavita-") {
            if Task.isCancelled || automatic && !state.scheduled { return }
            guard let source = provider(book.work.source), source.enabled else { continue }
            do {
                let details = try await source.details(book.work.key, language: book.language)
                guard var original = state.books[book.id], original.following,
                      provider(book.work.source)?.revision == source.revision else { continue }
                let old = original.unread
                try original.accept(details)
                changes += original.unread.subtracting(old).count
                try change { $0.books[book.id] = original }
            } catch MangaError.changed { pending.insert(book.id) }
            catch { failed += 1 }
        }
        let authors = state.following
        if !authors.isEmpty, let source = provider("pixiv"), source.enabled {
            let cursor = state.creatorCursor % authors.count
            var updated = authors
            for index in 0..<min(10, authors.count) {
                if Task.isCancelled || automatic && !state.scheduled { return }
                let i = (cursor + index) % authors.count
                do {
                    let results = try await source.find(MangaQuery(artist: authors[i].id)).works.filter(visible)
                    if let latest = results.first {
                        if !authors[i].lastWork.isEmpty && latest.key != authors[i].lastWork { changes += 1 }
                        updated[i].lastWork = latest.key
                    }
                } catch { failed += 1 }
            }
            if state.following == authors {
                set(\.following, updated)
                set(\.creatorCursor, (cursor + 10) % authors.count)
            }
        }
        if Task.isCancelled { return }
        do { try change { $0.lastCheck = Date(); $0.missing.formUnion(pending) } }
        catch { self.error = error.localizedDescription }
        checkResult = "新增 \(changes) 项 · \(pending.count) 项需核对 · \(failed) 项连接失败"
        if changes > 0, state.notify, automatic, !ProcessInfo.processInfo.readerIsTesting {
            let center = UNUserNotificationCenter.current()
            guard await center.notificationSettings().authorizationStatus == .authorized else { return }
            let notification = UNMutableNotificationContent()
            notification.title = "漫画追更"
            notification.body = "已关注的作品或画师有 \(changes) 项更新"
            try? await center.add(UNNotificationRequest(identifier: "manga-updates", content: notification, trigger: nil))
        }
    }
}
