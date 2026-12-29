import Foundation

struct CloudPair: Codable, Sendable {
    let here: String
    let there: String
    var localItems: [String:String]?
    var remoteItems: [String:String]?
    init(local: CloudMap, remote: CloudMap, key: String) {
        here = local.digest(key)
        there = remote.digest(key)
        if CloudOption.annotations.contains(key) {
            localItems = CloudLedger.byID(local.records(key)).mapValues(\.digest)
            remoteItems = CloudLedger.byID(remote.records(key)).mapValues(\.digest)
        }
    }
}

struct CloudBaseline: Codable, Sendable {
    var groups = [String:CloudPair]()
    var deletable = false
    mutating func remember(_ local: CloudMap, _ remote: CloudMap, fields: Set<String>, blocked: Set<String> = []) {
        for key in fields.subtracting(blocked) where local[key] != nil || remote[key] != nil {
            groups[key] = CloudPair(local:local,remote:remote,key:key)
        }
        deletable = blocked.isEmpty && fullyBacked(local,remote)
    }
    func fullyBacked(_ local: CloudMap, _ remote: CloudMap) -> Bool {
        guard groups["content"]?.here == local.digest("content"), groups["content"]?.there == remote.digest("content"),
              !CloudMerge.differentEdition(local.dict("content"),remote.dict("content")) else { return false }
        for key in CloudOption.fields where local[key] != nil {
            if let base = groups[key], base.here == local.digest(key), base.there == remote.digest(key) { continue }
            if local[key] == remote[key] { continue }
            if ["bookmarks","notes"].contains(key), local.values(key).isEmpty { continue }
            if ["pin","finished"].contains(key), local.num(key) == 0 { continue }
            if key == "category", local.text(key) == "未分类" { continue }
            if key == "progress", CloudLedger.samePosition(local.dict(key),remote.dict(key)) { continue }
            return false
        }
        return true
    }
}

struct CloudConflict: Codable, Identifiable, Sendable {
    var id: String
    var title: String
    var fields: Set<String>
    var local: CloudMap
    var remote: CloudMap
    var branches: [String:CloudMap]
    var reference: String
    var localRevision: String
}

enum CloudResolution: Sendable {
    case local
    case latest
    case branch(String)
}

/// The remote event replay and the local three-way merge are separate.
/// Baselines keep both normalized representations. A page reflow, missing
/// platform font or omitted optional field must not generate an echo.
struct CloudMerge {
    private(set) var patch = CloudMap()
    private(set) var pull = Set<String>()
    private(set) var blocked = Set<String>()
    init(local: CloudMap, remote: CloudMap, base: CloudBaseline, fields: Set<String>,
         removed: Set<String> = [], conflict: Bool = false, resolution: CloudMap? = nil) {
        for key in fields {
            let old = base.groups[key]
            if CloudOption.annotations.contains(key) {
                annotations(key,local:local,remote:remote,base:old,removed:removed)
                continue
            }
            if key == "progress" {
                if let chosen = resolution {
                    patch[key] = .object(chosen)
                    if chosen != local.dict(key) { pull.insert(key) }
                    continue
                }
                if conflict { blocked.insert(key); continue }
            }
            guard local[key] != remote[key] else { continue }
            let here = local.digest(key), there = remote.digest(key)
            let mine = old?.here != here, theirs = old?.there != there
            if remote[key] == nil {
                if mine && local[key] != nil { put(key,local) }
            } else if local[key] == nil || old == nil && !["content","progress"].contains(key) {
                pull.insert(key)
            } else if mine && theirs {
                if key == "progress" && !CloudLedger.samePosition(local.dict(key),remote.dict(key)) { blocked.insert(key) }
                else if key == "content" && Self.differentEdition(local.dict(key),remote.dict(key)) { blocked.insert(key) }
                else { pull.insert(key) }
            } else if mine { put(key,local) }
            else if theirs { pull.insert(key) }
        }
        if blocked.contains("content") { patch = [:]; pull = [] }
    }
    static func differentEdition(_ local: CloudMap, _ remote: CloudMap) -> Bool {
        if let a = local["publicComic"]?.map, let b = remote["publicComic"]?.map {
            return a.text("source") != b.text("source") || a.text("id") != b.text("id")
        }
        return local.text("contentHash") != remote.text("contentHash")
    }
    private mutating func put(_ field: String, _ local:CloudMap) {
        patch[field] = local[field]
        if field == "content" { for key in CloudOption.headers { patch[key] = local[key] } }
    }
    private mutating func annotations(_ key: String, local: CloudMap, remote: CloudMap, base: CloudPair?, removed: Set<String>) {
        if let base, base.here == local.digest(key), base.there == remote.digest(key), removed.isEmpty { return }
        let here = CloudLedger.byID(local.records(key)), there = CloudLedger.byID(remote.records(key))
        let name = CloudOption.removed(key), gone = Set(remote.ids(name))
        var edits = [CloudMap](), deletions = [String]()
        for id in here.keys.sorted() {
            guard let value = here[id] else { continue }
            let before = base?.localItems?[id], prior = base?.remoteItems?[id]
            let changed = before != value.digest
            guard let other = there[id] else {
                if !gone.contains(id) || changed && before != nil { edits.append(value) }
                else { pull.insert(key) }
                continue
            }
            if value == other { continue }
            if changed && prior != other.digest && key == "notes" && CloudLedger.distinct(value,other) {
                let copy = CloudLedger.copy(value), copyID = copy.text("syncId")
                if here[copyID] == nil && there[copyID] == nil && !gone.contains(copyID) { edits.append(copy) }
                pull.insert(key)
            } else if changed && (before != nil || value.num("updatedAt") > other.num("updatedAt")) {
                if key == "bookmarks", prior != nil, prior != other.digest { pull.insert(key) }
                else { edits.append(value) }
            } else { pull.insert(key) }
        }
        for id in there.keys.sorted() where here[id] == nil {
            let tag = (key == "notes" ? "note:" : "bookmark:") + id
            if removed.contains(tag), base?.localItems?[id] != nil, let old = base?.remoteItems?[id], old == there[id]?.digest {
                deletions.append(id)
            } else { pull.insert(key) }
        }
        if !edits.isEmpty { patch[key] = .records(edits) }
        if !deletions.isEmpty { patch[name] = .strings(deletions) }
    }
}
