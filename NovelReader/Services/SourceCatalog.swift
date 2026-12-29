import Combine
import Foundation

enum PublicTransfer {
    final class RedirectPolicy: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
    }
    static let isolated: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.httpMaximumConnectionsPerHost = 4
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 35
        return URLSession(configuration: config)
    }()

    static func get(_ url: URL, limit: Int, session: URLSession = isolated) async throws -> Data {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.httpShouldHandleCookies = false
        let (stream, response) = try await session.bytes(for: request, delegate: RedirectPolicy())
        defer { stream.task.cancel() }
        guard let http = response as? HTTPURLResponse, http.statusCode == 200, response.url == url else {
            throw RuleError.unavailable
        }
        guard response.expectedContentLength <= limit else { throw RuleError.tooLarge }
        var result = Data()
        for try await byte in stream {
            guard result.count < limit else { throw RuleError.tooLarge }
            result.append(byte)
        }
        try Task.checkCancellation()
        return result
    }
}

struct CatalogProof: Codable, Equatable {
    let index: Data
    let signature: Data

    func verify(_ kind: RuleKind, key: Data) throws -> RuleIndex {
        try RuleIndex.verified(kind: kind, index: index, signature: signature, key: key)
    }
}

struct InstalledRule: Codable, Equatable {
    let entry: RuleEntry
    let bytes: Data
    let proof: CatalogProof

    func validate(_ kind: RuleKind, key: Data, synthetic: Bool = false) throws {
        let index = try proof.verify(kind, key: key)
        guard index.byID[entry.id] == entry else { throw RuleError.digest }
        try validateBody(kind, synthetic: synthetic)
    }
    func validateBody(_ kind: RuleKind, synthetic: Bool = false) throws {
        if kind == .novels { _ = try NovelRules.unpack(bytes, entry: entry) }
        else { _ = try ComicRule.parse(bytes, entry: entry, synthetic: synthetic) }
    }
}

struct CatalogBatch {
    let basedOn: UUID
    let index: RuleIndex
    let proof: CatalogProof
    let rules: [String: InstalledRule]
    let needsApproval: Set<String>
}

@MainActor
final class SourceCatalog: ObservableObject {
    static let novels = SourceCatalog(kind: .novels)
    static let comics = SourceCatalog(kind: .comics)

    struct State: Codable {
        var current: [String: InstalledRule] = [:]
        var previous: [String: InstalledRule] = [:]
        var newest: CatalogProof?
        var lastCheck: Date?
        var automaticCheck: Bool
        var automaticInstall = false
        var disabled = Set<String>()
        var suspended = Set<String>()
        var aggregate = Set<String>()
    }

    let kind: RuleKind
    let baseline: RuleIndex?
    private let storage: URL
    private let key: Data
    private let synthetic: Bool
    private let write: (Data, URL) throws -> Void
    private var protected = false
    @Published private(set) var state: State
    @Published private(set) var remote: RuleIndex?
    @Published private(set) var generation = UUID()
    @Published private(set) var pending: CatalogBatch?
    @Published private(set) var working = false
    @Published var message = ""

    var autoCheck: Bool { state.automaticCheck }
    var autoInstall: Bool { state.automaticInstall }

    init(kind: RuleKind, directory: URL? = nil, initial: RuleIndex? = nil,
         key: Data = CatalogSignature.pinnedSPKI, synthetic: Bool = false,
         write: @escaping (Data, URL) throws -> Void = { try $0.write(to: $1, options: .atomic) }) {
        self.kind = kind
        self.key = key
        self.synthetic = synthetic
        self.write = write
        let folder = (directory ?? ReaderIdentity.storageRoot).appendingPathComponent("RuleCatalog", isDirectory: true)
        storage = folder.appendingPathComponent(kind.rawValue + ".json")
        state = State(automaticCheck: kind == .novels)
        if let initial { baseline = initial }
        else if kind == .novels, let url = Bundle.main.url(forResource: "source_versions", withExtension: "json"),
                let bytes = try? Data(contentsOf: url) { baseline = try? RuleIndex.decode(kind: kind, index: bytes) }
        else { baseline = nil }
        guard FileManager.default.fileExists(atPath: storage.path) else { return }
        do {
            let bytes = try Data(contentsOf: storage)
            let saved = try JSONDecoder().decode(State.self, from: bytes)
            let verified = try saved.newest?.verify(kind, key: key)
            var next = saved
            for (id, active) in saved.current {
                guard active.entry.id == id else { throw RuleError.store }
                try active.validate(kind, key: key, synthetic: synthetic)
                if let builtin = baseline?.byID[id], builtin.version >= active.entry.version {
                    next.current.removeValue(forKey: id)
                    next.previous.removeValue(forKey: id)
                }
            }
            for (id, past) in next.previous {
                guard past.entry.id == id else { throw RuleError.store }
                try past.validate(kind, key: key, synthetic: synthetic)
            }
            if let verified, verified.revision >= baseline?.revision ?? 0 {
                try verified.check(after: baseline, kind: kind)
                remote = verified
            }
            state = next
        } catch {
            protected = true
            message = RuleError.store.localizedDescription
        }
    }

    func local(_ id: String) -> RuleEntry? { state.current[id]?.entry ?? baseline?.byID[id] }

    func currentNovels(from builtins: [OnlineBookSource]) -> [OnlineBookSource] {
        let applied = state.current.compactMapValues { try? NovelRules.unpack($0.bytes, entry: $0.entry) }
        let ids = Set(builtins.map(\.id))
        return builtins.map { $0.id == "fanqie" ? $0 : applied[$0.id] ?? $0 }
            + applied.values.filter { !ids.contains($0.id) }.sorted { $0.id < $1.id }
    }

    func currentComics() -> [ComicRule] {
        state.current.values.compactMap { try? ComicRule.parse($0.bytes, entry: $0.entry, synthetic: synthetic) }
            .sorted { $0.name < $1.name }
    }

    private func save(_ updated: State, activeChanged: Bool = false) throws {
        guard !protected else { throw RuleError.store }
        try FileManager.default.createDirectory(at: storage.deletingLastPathComponent(), withIntermediateDirectories: true)
        try write(JSONEncoder().encode(updated), storage)
        state = updated
        if activeChanged { generation = UUID(); pending = nil }
    }

    func settings(check: Bool? = nil, install: Bool? = nil) {
        do {
            var updated = state
            if let check { updated.automaticCheck = check }
            if let install { updated.automaticInstall = install }
            try save(updated)
        } catch { message = error.localizedDescription }
    }

    func setEnabled(_ id: String, enabled: Bool) throws {
        var updated = state
        if enabled { updated.disabled.remove(id) }
        else { updated.disabled.insert(id); updated.aggregate.remove(id) }
        try save(updated, activeChanged: true)
    }

    func setAggregate(_ id: String, allowed: Bool) throws {
        var updated = state
        if allowed { updated.aggregate.insert(id) } else { updated.aggregate.remove(id) }
        try save(updated)
    }

    func shouldCheck(at now: Date = Date()) -> Bool {
        guard !working, !protected, state.automaticCheck else { return false }
        guard let checked = state.lastCheck else { return true }
        return now.timeIntervalSince(checked) >= 86400
    }

    func refresh(automatic: Bool = false, session: URLSession = PublicTransfer.isolated) async {
        guard !working, !protected, !automatic || shouldCheck() else { return }
        working = true
        defer { working = false }
        let token = generation
        do {
            let root = kind.root
            async let raw = PublicTransfer.get(root.appendingPathComponent("index.json"), limit: 131072, session: session)
            async let signature = PublicTransfer.get(root.appendingPathComponent("index.sig"), limit: 1024, session: session)
            let proof = try await CatalogProof(index: raw, signature: CatalogSignature.decode(signature))
            let index = try proof.verify(kind, key: key)
            try index.check(after: remote ?? baseline, kind: kind)
            let requested = index.entries.filter { eligible($0) }
            var files = [String: Data]()
            var aggregate = 0
            for entry in requested {
                try Task.checkCancellation()
                let path = kind == .novels ? "novels/\(entry.id).json" : "rules/\(entry.sha256).json"
                let bytes = try await PublicTransfer.get(root.appendingPathComponent(path), limit: 65536, session: session)
                aggregate += bytes.count
                guard aggregate <= (kind == .comics ? 2 : 8) * 1024 * 1024 else { throw RuleError.tooLarge }
                files[entry.id] = bytes
            }
            guard generation == token else { throw RuleError.changed }
            let batch = try preview(proof: proof, files: files)
            try accept(batch)
            if automatic, state.automaticInstall {
                let selected = Set(batch.rules.keys.filter {
                    local($0) != nil && !batch.needsApproval.contains($0) && !state.suspended.contains($0)
                })
                if !selected.isEmpty { try install(batch, selected: selected, confirmed: false) }
            }
        } catch { if !Task.isCancelled { message = error.localizedDescription } }
    }

    private func eligible(_ entry: RuleEntry) -> Bool {
        guard entry.compatible else { return false }
        guard let active = local(entry.id) else { return true }
        return entry.version > active.version
    }

    func preview(proof: CatalogProof, files: [String: Data]) throws -> CatalogBatch {
        let index = try proof.verify(kind, key: key)
        try index.check(after: remote ?? baseline, kind: kind)
        var candidates = [String: InstalledRule]()
        var approvals = Set<String>()
        var total = 0
        for entry in index.entries where eligible(entry) {
            guard let data = files[entry.id], AndroidBookArchive.sha256(data) == entry.sha256 else { throw RuleError.digest }
            total += data.count
            guard data.count <= 65536, total <= (kind == .comics ? 2 : 8) * 1024 * 1024 else { throw RuleError.tooLarge }
            let rule = InstalledRule(entry: entry, bytes: data, proof: proof)
            try rule.validateBody(kind, synthetic: synthetic)
            if kind == .comics {
                let item = try ComicRule.parse(data, entry: entry, synthetic: synthetic)
                let old = try state.current[entry.id].map { try ComicRule.parse($0.bytes, entry: $0.entry, synthetic: synthetic) }
                if try item.needsConfirmation(from: old) { approvals.insert(entry.id) }
            } else if local(entry.id) == nil { approvals.insert(entry.id) }
            candidates[entry.id] = rule
        }
        return CatalogBatch(basedOn: generation, index: index, proof: proof, rules: candidates, needsApproval: approvals)
    }

    func accept(_ batch: CatalogBatch) throws {
        guard generation == batch.basedOn else { throw RuleError.changed }
        let verified = try batch.proof.verify(kind, key: key)
        guard verified == batch.index else { throw RuleError.digest }
        try batch.index.check(after: remote ?? baseline, kind: kind)
        var updated = state
        updated.newest = batch.proof
        updated.lastCheck = Date()
        try save(updated)
        remote = batch.index
        pending = batch
        message = batch.rules.isEmpty ? "已是最新版本" : "\(batch.rules.count) 项可安装"
    }

    func install(_ batch: CatalogBatch, selected: Set<String>, confirmed: Bool) throws {
        guard generation == batch.basedOn, batch.index == remote, state.newest == batch.proof, !selected.isEmpty,
              selected.isSubset(of: batch.rules.keys) else { throw RuleError.changed }
        guard confirmed || batch.needsApproval.isDisjoint(with: selected) else { throw RuleError.confirmation }
        var updated = state
        for id in selected {
            guard let next = batch.rules[id], next.proof == batch.proof, batch.index.byID[id] == next.entry else { throw RuleError.changed }
            try next.validateBody(kind, synthetic: synthetic)
            updated.previous[id] = state.current[id]
            updated.current[id] = next
            updated.suspended.remove(id)
            if batch.needsApproval.contains(id) { updated.aggregate.remove(id) }
        }
        try save(updated, activeChanged: true)
        pending = CatalogBatch(basedOn: generation, index: batch.index, proof: batch.proof,
                               rules: batch.rules.filter { !selected.contains($0.key) },
                               needsApproval: batch.needsApproval.subtracting(selected))
        message = "已安装 \(selected.count) 项，新的查询将使用更新后的规则"
    }

    func restore(_ id: String, builtin: Bool) throws {
        guard state.current[id] != nil else { throw RuleError.changed }
        var updated = state
        let backup = builtin ? nil : updated.previous[id]
        if let backup { try backup.validate(kind, key: key, synthetic: synthetic) }
        updated.current[id] = backup
        updated.previous.removeValue(forKey: id)
        updated.suspended.insert(id)
        updated.aggregate.remove(id)
        updated.automaticInstall = false
        try save(updated, activeChanged: true)
        message = "已恢复，自动安装已关闭。书架和进度保持不变。"
    }
}
