import Foundation

enum CloudOption {
    static let fields = ["content","progress","category","pin","finished","bookmarks","notes"]
    static let headers = ["id","title","author","fileType","comic","archive","size"]
    static let personal: Set<String> = ["profile","statistics","newBooks"]
    static let enabled: Set<String> = ["content","comics","category","progress","bookmarks","notes","finished","auto","wifi"]
    static let groups = ["profile","font","theme","layout"]
    static let perBook = ["content","comics","archives","category","pin","progress","bookmarks","notes","finished"]
    static let all = perBook + groups + ["statistics","auto","wifi","newBooks"]
    static let annotations = ["bookmarks","notes"]
    static func removed(_ k: String) -> String { k == "notes" ? "deletedNotes" : "deletedBookmarks" }
    static func contentKey(_ book: CloudMap) -> String {
        book.on("archive") ? "archives" : book.on("comic") ? "comics" : "content"
    }
}

struct CloudDevice: Sendable, Identifiable {
    let id: String
    var name = "未命名设备"
    var last: Date?
    var paused = false
    var removed = false
    var options = Dictionary(uniqueKeysWithValues: CloudOption.all.map { ($0, CloudOption.enabled.contains($0)) })
    var overrides = [String: [String: Bool]]()
    var selection = Set<String>()
    func on(_ key: String) -> Bool { options[key] == true }
    func fields(_ book: CloudMap) -> Set<String> {
        let choice = overrides[book.text("id")] ?? [:]
        return Set(CloudOption.fields.filter { field in
            let key = field == "content" ? CloudOption.contentKey(book) : field
            return choice[key] ?? on(key)
        })
    }
}

struct CloudEvent: Identifiable, Sendable {
    static let maxBytes = 8 * 1024 * 1024
    static let maxSequence = 9_007_199_254_740_990
    static let types: Set<String> = ["device","select","options","book","import","revert","trash","restore","settings","statistics"]
    static func valid(_ value: String, max: Int = 160) -> Bool {
        value.utf8.count <= max && value.matchesRule("[a-zA-Z0-9_:-][a-zA-Z0-9_.:-]{0,159}")
    }
    static func uuid(_ value: String) -> Bool {
        value.utf8.count == 36 && UUID(uuidString: value)?.uuidString.lowercased() == value
    }
    static func validHash(_ value: String) -> Bool { value.utf8.count == 64 && value.matchesRule("[a-f0-9]{64}") }
    let raw: Data
    let id: String
    let device: String
    let target: String
    let seq: Int
    let date: Date
    let kind: String
    let payload: CloudMap
    let parents: [String]
    let expected: CloudMap
    let count: Int
    init(_ raw: Data, filename: String? = nil) throws {
        var count = 0
        let obj = try CloudValue.parse(raw, limit: Self.maxBytes, count: &count)
        guard obj.num("schema") == 2, Self.types.contains(obj.text("kind")) else { throw CloudError.unsupported }
        let id = obj.text("id")
        guard Self.uuid(id), filename == nil || filename == id + ".json",
              Self.valid(obj.text("device")), Self.valid(obj.text("target")),
              (1...Self.maxSequence).contains(obj.num("seq")),
              let date = obj.milliseconds("time"), let patch = obj["data"]?.map else { throw CloudError.invalid }
        if let list = obj["parents"] {
            guard list.items?.count == obj.ids("parents").count, obj.ids("parents").allSatisfy(Self.uuid) else { throw CloudError.invalid }
        }
        if let base = obj["annotationBase"] {
            guard let map = base.map else { throw CloudError.invalid }
            for (key, group) in map {
                guard CloudOption.annotations.contains(key), let items = group.map else { throw CloudError.invalid }
                for (mark, value) in items {
                    guard Self.valid(mark, max: 128), let digest = value.string,
                          digest.isEmpty || Self.validHash(digest) else { throw CloudError.invalid }
                }
            }
        }
        self.raw = raw
        self.count = count
        self.id = id
        self.date = date
        device = obj.text("device")
        target = obj.text("target")
        seq = obj.num("seq")
        kind = obj.text("kind")
        payload = patch
        parents = obj.ids("parents")
        expected = obj.dict("annotationBase")
    }
    func canRestore(_ now: Date = .now) -> Bool { kind == "trash" && now.timeIntervalSince(date) < 30 * 86400 }
}

struct CloudLedger: Sendable {
    private(set) var devices = [String: CloudDevice]()
    private(set) var books = [String: CloudMap]()
    private(set) var trash = [String: CloudEvent]()
    private(set) var groups = CloudMap()
    private(set) var stats = [String: CloudMap]()
    private(set) var heads = [String: [String: CloudEvent]]()
    private(set) var history = [CloudEvent]()
    private var seen = [String: Int]()
    private(set) var clock = 0
    private(set) var byteCount = 0
    private(set) var count = 0
    private var owners: [String: String] = [:]
    static let limit = 32 * 1024 * 1024

    init(_ events: [CloudEvent] = []) throws {
        for event in events.sorted(by: { ($0.seq,$0.id) < ($1.seq,$1.id) }) { try apply(event) }
    }
    func event(device: String, kind: String, target: String, data: CloudMap, at date: Date = .now) throws -> CloudEvent {
        guard clock < CloudEvent.maxSequence else { throw CloudError.limit }
        var object: CloudMap = ["schema":2, "id":.string(UUID().uuidString.lowercased()), "seq":.int(clock + 1),
                                "device":.string(device), "time":.int(date.cloudTime), "kind":.string(kind),
                                "target":.string(target), "data":.object(data)]
        if data["progress"] != nil, let prior = heads[target], !prior.isEmpty { object["parents"] = .strings(prior.keys.sorted()) }
        var base = CloudMap()
        for key in CloudOption.annotations {
            let touched = Set(data.ids(CloudOption.removed(key)) + data.records(key).map { $0.text("syncId") })
            if touched.isEmpty { continue }
            let existing = Self.byID(books[target]?.records(key) ?? [])
            var values = CloudMap()
            for id in touched { values[id] = .string(existing[id]?.digest ?? "") }
            base[key] = .object(values)
        }
        if !base.isEmpty { object["annotationBase"] = .object(base) }
        let event = try CloudEvent(CloudValue.bytes(object))
        try checkSize(event)
        return event
    }

    func checkSize(_ event: CloudEvent) throws {
        guard byteCount + event.raw.count <= Self.limit, count + event.count <= 750_000 else { throw CloudError.limit }
    }
    func snapshot(at id: String) throws -> Self {
        guard let index = seen[id] else { throw CloudError.stale }
        return try Self(Array(history.prefix(index + 1)))
    }
    func conflict(_ id: String) -> Bool {
        guard let records = heads[id]?.values, let first = records.first, records.count > 1 else { return false }
        return records.contains { !Self.samePosition($0.payload.dict("progress"), first.payload.dict("progress")) }
    }
    static func samePosition(_ a: CloudMap, _ b: CloudMap) -> Bool {
        if a.num("currentChapterIndex") != b.num("currentChapterIndex") { return false }
        if let x = a["remoteChapterId"], let y = b["remoteChapterId"], x != y { return false }
        let x = a.num("currentPageStartOffset"), y = b.num("currentPageStartOffset")
        if x != 0 || y != 0 { return x == y }
        return a.num("currentPageIndex") == b.num("currentPageIndex") && a.num("scrollY") == b.num("scrollY")
    }

    mutating func apply(_ event: CloudEvent) throws {
        if let existing = seen[event.id] {
            guard history[existing].raw == event.raw else { throw CloudError.collision }
            return
        }
        if let last = history.last, (last.seq,last.id) > (event.seq,event.id) {
            self = try Self(history + [event])
            return
        }
        try checkSize(event)
        let target = event.target, data = event.payload
        switch event.kind {
        case "device","select","options": try configure(event)
        case "book","import","revert":
            if trash[target] == nil { try patch(event) }
        case "trash":
            guard data["all"]?.bool != nil else { throw CloudError.invalid }
            if books[target] != nil {
                trash[target] = event
                for key in devices.keys { devices[key]?.selection.remove(target) }
            }
        case "restore":
            guard CloudEvent.uuid(data.text("trashId")) else { throw CloudError.invalid }
            if trash[target]?.id == data.text("trashId") { trash[target] = nil }
        case "settings":
            for key in CloudOption.groups where data[key] != nil {
                guard data[key]?.map != nil else { throw CloudError.invalid }
                groups[key] = data[key]
            }
        case "statistics":
            guard let list = data["events"]?.items else { throw CloudError.invalid }
            for item in list {
                guard let stat = item.map, CloudEvent.valid(stat.text("syncId")),
                      stat.text("date").matchesRule("[0-9]{4}-[0-9]{2}-[0-9]{2}"),
                      stat.num("readingMillis") > 0 else { throw CloudError.invalid }
                if stats[stat.text("syncId")] == nil { stats[stat.text("syncId")] = stat }
            }
        default: throw CloudError.unsupported
        }
        devices[event.device]?.last = event.date
        seen[event.id] = history.count
        history.append(event)
        byteCount += event.raw.count
        count += event.count
        clock = max(event.seq, clock)
    }

    private mutating func configure(_ event: CloudEvent) throws {
        let data = event.payload, target = event.target
        var device = devices[target] ?? CloudDevice(id: target)
        switch event.kind {
        case "select":
            guard let on = data["on"]?.bool, data["ids"]?.items?.count == data.ids("ids").count else { throw CloudError.invalid }
            for id in data.ids("ids") {
                guard CloudEvent.valid(id) else { throw CloudError.invalid }
                if on && trash[id] == nil { device.selection.insert(id) }
                else { device.selection.remove(id) }
            }
        case "options":
            let id = data.text("id")
            guard CloudEvent.valid(id), let values = data["options"]?.map else { throw CloudError.invalid }
            var fields = [String: Bool]()
            for (key, value) in values where CloudOption.perBook.contains(key) {
                guard let on = value.bool else { throw CloudError.invalid }
                fields[key] = on
            }
            if values.isEmpty { device.overrides[id] = nil }
            else if !fields.isEmpty { device.overrides[id] = fields }
        default:
            if let name = data["name"]?.string { device.name = name }
            if let paused = data["paused"]?.bool { device.paused = paused }
            if let removed = data["removed"]?.bool { device.removed = removed }
            for (key, value) in data.dict("options") where CloudOption.all.contains(key) {
                guard let on = value.bool else { throw CloudError.invalid }
                if event.device == target || !CloudOption.personal.contains(key) { device.options[key] = on }
            }
        }
        devices[target] = device
    }


    private mutating func patch(_ event: CloudEvent) throws {
        let id = event.target, data = event.payload
        var book = books[id] ?? ["id": .string(id)]
        guard data["id"] == nil || data.text("id") == id else { throw CloudError.invalid }
        if books[id] == nil {
            guard data["content"]?.map != nil, data["title"]?.string != nil else { throw CloudError.invalid }
        }
        if let content = data["content"] {
            guard let fields = content.map, fields.text("syncId") == id else { throw CloudError.invalid }
        }
        if let progress = data["progress"] {
            guard let whereTo = progress.map else { throw CloudError.invalid }
            for key in ["currentChapterIndex","currentPageStartOffset","currentPageIndex","scrollY"] where whereTo[key] != nil {
                guard (0...Int(Int32.max)).contains(whereTo.num(key,-1)) else { throw CloudError.invalid }
            }
        }
        for key in CloudOption.headers + CloudOption.fields where data[key] != nil && !CloudOption.annotations.contains(key) {
            book[key] = data[key]
        }
        var newOwners = [String:String]()
        for key in CloudOption.annotations {
            let removed = CloudOption.removed(key)
            if data[key] == nil && data[removed] == nil { continue }
            guard data[key] == nil || data[key]?.items?.count == data.records(key).count,
                  data[removed] == nil || data[removed]?.items?.count == data.ids(removed).count else { throw CloudError.invalid }
            let listed = data.records(key)
            for record in listed {
                guard record.text("bookSyncId") == id else { throw CloudError.invalid }
            }
            let touched = listed.map { $0.text("syncId") } + data.ids(removed)
            for name in touched {
                let ownerKey = key + ":" + name
                guard CloudEvent.valid(name, max: 128), owners[ownerKey] == nil || owners[ownerKey] == id else { throw CloudError.invalid }
                newOwners[ownerKey] = id
            }
            try Self.merge(&book, key: key, changes: data, expected: event.expected[key]?.map)
        }
        owners.merge(newOwners) { old, _ in old }
        book["modified"] = .int(event.date.cloudTime)
        books[id] = book
        if data["progress"] != nil {
            for parent in event.parents { heads[id]?[parent] = nil }
            heads[id, default: [:]][event.id] = event
        }
    }
    static func byID(_ list: [CloudMap]) -> [String: CloudMap] {
        Dictionary(list.map { ($0.text("syncId"), $0) }, uniquingKeysWith: { _, newer in newer })
    }
    static func distinct(_ a: CloudMap, _ b: CloudMap) -> Bool {
        a.text("noteText") != b.text("noteText") || a.text("selectedText") != b.text("selectedText") ||
        a.num("color",0x66FFE08A) != b.num("color",0x66FFE08A) ||
        a.num("chapterIndex") != b.num("chapterIndex") || a.num("pageStartOffset") != b.num("pageStartOffset")
    }
    static func copy(_ note: CloudMap) -> CloudMap {
        var sibling = note
        sibling["syncId"] = .string("note-copy-" + note.digest)
        return sibling
    }
    private static func merge(_ book: inout CloudMap, key: String, changes: CloudMap, expected: CloudMap?) throws {
        var current = byID(book.records(key))
        let removed = CloudOption.removed(key)
        var deleted = Set(book.ids(removed))
        for id in changes.ids(removed) {
            if let expected, let old = current[id], old.digest != expected.text(id) { continue }
            current[id] = nil
            deleted.insert(id)
        }
        let updates = byID(changes.records(key))
        guard updates.count == changes.records(key).count else { throw CloudError.invalid }
        for id in updates.keys.sorted() {
            guard let item = updates[id] else { continue }
            if let expected, let old = current[id], old.digest != expected.text(id) {
                if key == "notes" && distinct(old, item) {
                    let sibling = copy(item), newID = sibling.text("syncId")
                    if !deleted.contains(newID) && current[newID] == nil { current[newID] = sibling }
                }
                continue
            }
            current[id] = item
            deleted.remove(id)
        }
        book[key] = .records(current.keys.sorted().compactMap { current[$0] })
        book[removed] = .strings(deleted.sorted())
    }
}
