import Foundation
import Combine

struct ComicBundle {
    let index: RuleIndex
    let key: Data?
    let proof: CatalogProof?
    let files: [String: Data]
    var fingerprint: String? { key.map(AndroidBookArchive.sha256) }

    init(_ raw: Data, synthetic: Bool = false) throws {
        let object = try RuleJSON.object(raw, limit: 2 * 1024 * 1024)
        guard let kind = object["kind"] as? String else { throw RuleError.incompatible }
        if kind == "signedComics" {
            try RuleJSON.require(object, allowed: "kind publicKey signature index rules", mandatory: "kind publicKey signature index rules")
            func binary(_ s: String?) throws -> Data {
                guard let s, let bytes = Data(base64Encoded: s), bytes.base64EncodedString() == s else { throw RuleError.untrusted }
                return bytes
            }
            let key = try binary(object["publicKey"] as? String)
            let signed = try CatalogProof(index: binary(object["index"] as? String), signature: binary(object["signature"] as? String))
            let index = try signed.verify(.comics, key: key)
            guard let files = object["rules"] as? [String: String], Set(files.keys) == Set(index.entries.map(\.sha256)) else {
                throw RuleError.digest
            }
            var validated = [String: Data]()
            for entry in index.entries {
                let data = try binary(files[entry.sha256])
                guard (1...65536).contains(data.count), AndroidBookArchive.sha256(data) == entry.sha256 else { throw RuleError.digest }
                if entry.compatible {
                    _ = try ComicRule.parse(data, entry: entry, synthetic: synthetic)
                    validated[entry.id] = data
                }
            }
            self.index = index
            self.proof = signed
            self.key = key
            self.files = validated
            return
        }
        var pieces = [Data]()
        var revision: Int
        if kind == "comicRule" {
            pieces = [raw]
            revision = try ComicRule.parse(raw, synthetic: synthetic).version
        } else if kind == "comicPack" {
            try RuleJSON.require(object, allowed: "kind schema revision rules", mandatory: "kind schema revision rules")
            struct Header: Decodable { let schema, revision: Int }
            let header = try JSONDecoder().decode(Header.self, from: raw)
            guard header.schema == 1, header.revision > 0, let rules = object["rules"] as? [JSONObject],
                  (1...64).contains(rules.count) else { throw RuleError.invalid("规则包") }
            revision = header.revision
            pieces = try rules.map { try JSONSerialization.data(withJSONObject: $0, options: [.sortedKeys, .withoutEscapingSlashes]) }
        } else { throw RuleError.incompatible }
        var files = [String: Data](), entries = [RuleEntry]()
        for bytes in pieces {
            let item = try ComicRule.parse(bytes, synthetic: synthetic)
            guard files[item.id] == nil else { throw RuleError.invalid("规则包中含有重复编号") }
            files[item.id] = bytes
            entries.append(RuleEntry(id: item.id, name: nil, version: item.version, api: item.api, adapter: item.adapter,
                                     sha256: AndroidBookArchive.sha256(bytes)))
        }
        self.files = files
        self.index = RuleIndex(revision: revision, entries: entries, digest: AndroidBookArchive.sha256(raw))
        self.key = nil
        self.proof = nil
    }
}

struct ComicVersion: Codable {
    let file: Data
    let entry: RuleEntry
    let proof: CatalogProof?

    func verified(_ key: Data?, synthetic: Bool) throws -> ComicRule {
        if let key {
            guard let proof, try proof.verify(.comics, key: key).byID[entry.id] == entry else { throw RuleError.untrusted }
        } else if proof != nil { throw RuleError.untrusted }
        return try ComicRule.parse(file, entry: entry, synthetic: synthetic)
    }
}

struct ComicChannel: Codable, Identifiable {
    let id: String
    var subscription: URL?
    var latest: RuleIndex?
    var proof: CatalogProof?
    var key: Data?
    var lastChecked: Date?
    var installed = [String: ComicVersion]()
    var backup = [String: ComicVersion]()
    var disabled = Set<String>()
    var paused = Set<String>()
    var aggregate = Set<String>()
    var publisher: String? { key.map(AndroidBookArchive.sha256) }
    var origin: String { subscription?.host ?? "本地文件" }
    func sourceID(_ rule: String) -> String { "\(id)-\(rule)" }
}

struct ComicImportPreview: Identifiable {
    let id = UUID()
    let generation: UUID
    let channel: ComicChannel
    let bundle: ComicBundle
    let rules: [ComicRule]
    let confirm: Set<String>
}

@MainActor
final class ComicImports: ObservableObject {
    static let shared = ComicImports()
    @Published private(set) var channels = [ComicChannel]()
    @Published private(set) var generation = UUID()
    @Published var message = ""
    @Published private(set) var busy = false
    private let file: URL
    private let synthetic: Bool
    private var locked = false
    private let writer: (Data, URL) throws -> Void
    init(directory: URL? = nil, synthetic: Bool = false,
         writer: @escaping (Data, URL) throws -> Void = { try $0.write(to: $1, options: .atomic) }) {
        self.synthetic = synthetic
        self.writer = writer
        file = (directory ?? ReaderIdentity.storageRoot).appendingPathComponent("RuleCatalog/comic-imports.json")
        guard FileManager.default.fileExists(atPath: file.path) else { return }
        do {
            let data = try JSONDecoder().decode([ComicChannel].self, from: Data(contentsOf: file))
            var ids = Set<String>()
            for source in data {
                guard ids.insert(source.id).inserted else { throw RuleError.store }
                if let key = source.key {
                    guard let proof = source.proof, try proof.verify(.comics, key: key) == source.latest else { throw RuleError.untrusted }
                }
                for map in [source.installed, source.backup] {
                    for (id, item) in map {
                        guard try item.verified(source.key, synthetic: synthetic).id == id else { throw RuleError.store }
                    }
                }
            }
            channels = data
        } catch { locked = true; message = RuleError.store.localizedDescription }
    }

    func rule(_ channel: ComicChannel, _ id: String) -> ComicRule? {
        guard let item = channel.installed[id] else { return nil }
        return try? ComicRule.parse(item.file, entry: item.entry, synthetic: synthetic)
    }

    private func save(_ channel: ComicChannel) throws {
        guard !locked else { throw RuleError.store }
        var copy = channels
        if let i = copy.firstIndex(where: { $0.id == channel.id }) { copy[i] = channel }
        else { copy.append(channel) }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try writer(JSONEncoder().encode(copy), file)
        channels = copy
        generation = UUID()
    }

    func subscription(_ address: String) async throws -> ComicImportPreview {
        guard !busy else { throw RuleError.changed }
        busy = true
        defer { busy = false }
        let url = try Self.subscriptionURL(address)
        let before = generation
        let raw = try await ComicPublicHTTP.get(url, hosts: [url.host!], limit: 2 * 1024 * 1024)
        try Task.checkCancellation()
        guard before == generation else { throw RuleError.changed }
        return try preview(raw, subscription: url)
    }
    static func subscriptionURL(_ raw: String) throws -> URL {
        guard let url = URL(string: raw.trimmingCharacters(in: .whitespacesAndNewlines)),
              url.query == nil, url.absoluteString.utf8.count <= 2048, !url.path.isEmpty,
              !url.absoluteString.contains("\\") else { throw MangaError.address }
        _ = try RuleDomain.origin(url)
        return url
    }

    func preview(_ data: Data, subscription: URL? = nil, update: String? = nil) throws -> ComicImportPreview {
        let package = try ComicBundle(data, synthetic: synthetic)
        let id: String
        if let subscription {
            guard update == nil, try Self.subscriptionURL(subscription.absoluteString) == subscription else { throw RuleError.changed }
            id = "sub-" + String(AndroidBookArchive.sha256(Data(subscription.absoluteString.utf8)).prefix(32))
        } else { id = update ?? "local-" + UUID().uuidString.lowercased() }
        let existing = channels.first { $0.id == id }
        if update != nil && (existing == nil || existing?.subscription != nil) { throw RuleError.changed }
        let source = existing ?? ComicChannel(id: id, subscription: subscription)
        if source.latest != nil, source.key != package.key { throw RuleError.untrusted }
        try package.index.check(after: source.latest, kind: .comics)
        var requested = [ComicRule](), confirmation = Set<String>()
        for entry in package.index.entries where entry.compatible {
            guard let bytes = package.files[entry.id] else { throw RuleError.digest }
            let value = try ComicRule.parse(bytes, entry: entry, synthetic: synthetic)
            let before = rule(source, value.id)
            if let before, before.version >= value.version { continue }
            let expanded = try value.needsConfirmation(from: before)
            if expanded || package.key == nil || source.key != package.key { confirmation.insert(value.id) }
            requested.append(value)
        }
        return ComicImportPreview(generation: generation, channel: source, bundle: package, rules: requested, confirm: confirmation)
    }

    func accept(_ pending: ComicImportPreview, selected: Set<String>, confirmed: Bool) throws {
        guard !locked, generation == pending.generation, selected.isSubset(of: pending.rules.map(\.id)) else { throw RuleError.changed }
        guard confirmed || (pending.confirm.isDisjoint(with: selected) && pending.channel.key == pending.bundle.key) else {
            throw RuleError.confirmation
        }
        var channel = pending.channel
        let package = pending.bundle
        if channel.latest == nil && selected.isEmpty { throw RuleError.confirmation }
        for item in pending.rules where selected.contains(item.id) {
            guard let file = package.files[item.id], let entry = package.index.byID[item.id] else { throw RuleError.digest }
            let version = ComicVersion(file: file, entry: entry, proof: package.proof)
            guard try version.verified(package.key, synthetic: synthetic) == item else { throw RuleError.digest }
            channel.backup[item.id] = channel.installed[item.id]
            channel.installed[item.id] = version
            channel.paused.remove(item.id)
            if pending.confirm.contains(item.id) { channel.aggregate.remove(item.id) }
        }
        channel.lastChecked = .now
        channel.key = package.key
        channel.latest = package.index
        channel.proof = package.proof
        try save(channel)
        message = "已安装 \(selected.count) 项，既有收藏仍关联原来源"
    }

    func update(_ channel: String, rule id: String, enabled: Bool? = nil, aggregate: Bool? = nil, restore: Bool = false) throws {
        guard var current = channels.first(where: { $0.id == channel }), current.installed[id] != nil else { throw RuleError.changed }
        if let enabled {
            if enabled { current.disabled.remove(id) }
            else { current.disabled.insert(id); current.aggregate.remove(id) }
        }
        if let aggregate {
            if aggregate && !current.disabled.contains(id) { current.aggregate.insert(id) }
            else { current.aggregate.remove(id) }
        }
        if restore {
            current.installed[id] = current.backup.removeValue(forKey: id)
            current.paused.insert(id)
            current.aggregate.remove(id)
        }
        try save(current)
    }

    func refreshSubscriptions(now: Date = .now) async {
        guard SourceCatalog.comics.autoCheck, !busy, !locked else { return }
        for item in channels {
            guard !Task.isCancelled, SourceCatalog.comics.autoCheck else { break }
            guard let url = item.subscription, let key = item.key, now.timeIntervalSince(item.lastChecked ?? .distantPast) >= 86400 else { continue }
            do {
                let batch = try await subscription(url.absoluteString)
                guard batch.bundle.key == key else { throw RuleError.untrusted }
                let automatic = SourceCatalog.comics.autoInstall && SourceCatalog.comics.autoCheck
                let allowed = batch.rules.map(\.id).filter {
                    automatic && !batch.confirm.contains($0) && !batch.channel.paused.contains($0) && batch.channel.installed[$0] != nil
                }
                try accept(batch, selected: Set(allowed), confirmed: false)
                if batch.rules.count > allowed.count { message = "\(item.origin) 有 \(batch.rules.count - allowed.count) 项可手动更新" }
            } catch { if !Task.isCancelled { message = error.localizedDescription } }
        }
    }
}
