import Foundation
import ImageIO

enum CloudExtras {
    private static func number(_ value:Double) -> CloudValue {
        if let n = Int(exactly:value) { return .int(n) }
        return .decimal(value)
    }
    static func snapshot(_ archive: LibraryArchive, _ key: String) -> CloudMap {
        let p = archive.preferences
        switch key {
        case "profile":
            return ["name":.string(archive.userName),"avatarHash":.string(archive.avatar.map(CloudValue.hash) ?? "")]
        case "font":
            return ["fontMode":.int(p.font == .monospaced ? 2 : p.font == .serif ? 1 : 0),"textSizeSp":number(p.textSize)]
        case "theme":
            return ["themeMode":.int(AndroidSyncEngine.themeMode(p.theme)),"followSystemTheme":.bool(p.followsSystemTheme == true)]
        case "layout":
            return ["readMode":.int(p.mode == .scroll ? 1 : 0),"pageTurnMode":.int(p.simulatedTurn == true ? 1 : 0),
                    "pageMarginDp":number(p.pageMargin.rounded()),"paragraphSpacingDp":number(p.paragraphSpacing),
                    "lineSpacingMultiplier":number(1 + p.lineSpacing / max(1,p.textSize)), "firstLineIndentEm":.int(p.firstLineIndent)]
        default: return [:]
        }
    }
    static func validateAvatar(_ bytes: Data) throws {
        guard bytes.count <= CloudDAV.avatarLimit,
              let source = CGImageSourceCreateWithData(bytes as CFData, nil),
              let meta = CGImageSourceCopyPropertiesAtIndex(source,0,nil) as? [CFString:Any],
              let width = meta[kCGImagePropertyPixelWidth] as? Int, let height = meta[kCGImagePropertyPixelHeight] as? Int,
              (1...2048).contains(width), (1...2048).contains(height), ComicParser.thumbnail(bytes,pixels:60) != nil else {
            throw CloudError.corrupt
        }
    }
    /// Ignore unsupported values locally. Keeping them in the remote snapshot
    /// prevents a subsequent change to another setting from replacing them.
    static func apply(_ key:String, _ values:CloudMap, to archive:inout LibraryArchive) throws {
        var p = archive.preferences
        func number(_ field:String, _ range:ClosedRange<Double>) -> Double? {
            guard let value = values[field]?.number, range.contains(value) else { return nil }
            return value
        }
        switch key {
        case "profile":
            if let name = values["name"] {
                guard let text = name.string, !text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,
                      text.utf16.count <= 128 else { throw CloudError.invalid }
                archive.userName = text
            }
        case "font":
            if let mode = values["fontMode"]?.int, (0...2).contains(mode) { p.font = [.system,.serif,.monospaced][mode] }
            if let size = number("textSizeSp",6...100) { p.textSize = size }
        case "theme":
            if let mode = values["themeMode"]?.int, (0...5).contains(mode) { p.theme = AndroidSyncEngine.theme(mode) }
            if let follow = values["followSystemTheme"]?.bool { p.followsSystemTheme = follow }
        case "layout":
            if let mode = values["readMode"]?.int, (0...1).contains(mode) { p.mode = mode == 0 ? .paged : .scroll }
            if let mode = values["pageTurnMode"]?.int, (0...1).contains(mode) { p.simulatedTurn = mode == 1 }
            if let margin = number("pageMarginDp",0...128) { p.pageMargin = margin }
            if let x = number("lineSpacingMultiplier",0.5...5) { p.lineSpacing = max(0,(x-1)*p.textSize) }
            if let x = number("paragraphSpacingDp",0...128) { p.paragraphSpacing = x }
            if let n = number("firstLineIndentEm",0...16), let indent = Int(exactly:n) { p.firstLineIndent = indent }
        default: throw CloudError.unsupported
        }
        archive.preferences = p
    }
    static func dateFormatter() -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier:"en_US_POSIX")
        formatter.calendar = Calendar(identifier:.gregorian)
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.isLenient = false
        return formatter
    }
}

extension CloudSession {
    func preferences() async throws {
        let enabled = CloudOption.groups.filter { me.on($0) }
        if enabled.isEmpty { return }
        var patch = CloudMap(), next = local.archive
        var changed = false
        for key in enabled {
            let current = CloudExtras.snapshot(local.archive,key)
            let remote = ledger.groups.dict(key)
            var desired = remote, pull = CloudMap()
            for field in current.keys {
                let old = state.extras[key+"."+field]
                if current[field] == remote[field] { continue }
                if remote[field] != nil && (old == nil || old?.there != remote.digest(field)) {
                    pull[field] = remote[field]
                } else if old == nil || old?.here != current.digest(field) || remote[field] == nil {
                    desired[field] = current[field]
                }
            }
            if !pull.isEmpty {
                if key == "profile", let incoming = pull["avatarHash"] {
                    guard let hash = incoming.string else { throw CloudError.corrupt }
                    if hash.isEmpty { next.avatar = nil }
                    else {
                        let bytes = try await journal.remote.object(hash,avatar:true)
                        try CloudExtras.validateAvatar(bytes)
                        next.avatar = bytes
                    }
                }
                try CloudExtras.apply(key,pull,to:&next)
                changed = true
            }
            if desired != remote {
                if key == "profile" {
                    guard !desired.text("name").trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,
                          desired.text("name").utf16.count <= 128 else { throw CloudError.invalid }
                    if let avatar = next.avatar, desired["avatarHash"] != remote["avatarHash"] {
                        try CloudExtras.validateAvatar(avatar)
                        try await journal.remote.upload(avatar,hash:desired.text("avatarHash"),avatar:true)
                    }
                }
                patch[key] = .object(desired)
            }
        }
        if !patch.isEmpty { try await publish("settings",state.device,patch) }
        for key in enabled {
            let values = CloudExtras.snapshot(next,key)
            for field in values.keys {
                state.extras[key+"."+field] = CloudPair(local:values,remote:ledger.groups.dict(key),key:field)
            }
        }
        if changed { local.archive = next; local.changedBooks = true }
    }
    func statistics() async throws {
        guard me.on("statistics") else { return }
        let formatter = CloudExtras.dateFormatter()
        var events = local.archive.readingEvents
        var seen = Set<String>()
        var outgoing = [CloudMap]()
        let account = state.account
        for index in events.indices {
            let record = events[index]
            let key = record.syncID ?? record.id.uuidString.lowercased()
            guard seen.insert(key).inserted, record.cloudAccount == nil || record.cloudAccount == account else { continue }
            guard CloudEvent.valid(key,max:128), record.duration.isFinite, record.duration > 0,
                  record.duration < Double(Int.max / 1000) else { continue }
            events[index].cloudAccount = account
            events[index].syncID = key
            let date = record.syncDate ?? formatter.string(from:record.startedAt)
            let amount = Int((record.duration * 1000).rounded())
            if ledger.stats[key] == nil, amount > 0 {
                outgoing.append(["syncId":.string(key),"date":.string(date),"readingMillis":.int(amount),
                                 "createdAt":.int((record.syncCreatedAt ?? record.startedAt).cloudTime)])
            }
        }
        var total = 0
        for id in ledger.stats.keys.sorted() {
            guard let item = ledger.stats[id] else { continue }
            let day = item.text("date"), amount = item.num("readingMillis")
            guard let date = formatter.date(from:day), formatter.string(from:date) == day,
                  amount > 0, amount <= Int.max - total, CloudEvent.valid(id,max:128) else { throw CloudError.invalid }
            total += amount
            if seen.insert(id).inserted {
                events.append(ReadingEvent(bookID:nil,startedAt:date,duration:Double(amount)/1000,
                                           syncID:id,syncDate:day,syncCreatedAt:item.milliseconds("createdAt"),cloudAccount:account))
            }
        }
        for offset in stride(from:0,to:outgoing.count,by:500) {
            try await publish("statistics",state.device,["events":.records(Array(outgoing[offset..<min(offset+500,outgoing.count)]))])
        }
        if events != local.archive.readingEvents { local.archive.readingEvents = events; local.changedBooks = true }
    }
}
