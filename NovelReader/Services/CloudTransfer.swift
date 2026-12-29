import Foundation

extension CloudSession {
    func sync() async throws {
        state.notifications = [:]
        try await runJobs()
        for id in ledger.trash.keys.sorted() {
            do { try await applyTrash(id) }
            catch is CancellationError { throw CancellationError() }
            catch { state.notifications[id] = error.localizedDescription }
        }
        var stop = Set<String>()
        let selected = me.selection
        for id in selected.sorted() where state.jobs[id] == nil {
            try Task.checkCancellation()
            do {
                guard let remote = ledger.books[id], ledger.trash[id] == nil else { continue }
                if try local.local(id) == nil, state.bases[id] != nil, let deleted = deletions["book:"+id] {
                    stop.insert(id)
                    state.removedAt["book:"+id] = deleted
                    continue
                }
                try await merge(remote,fields:me.fields(remote))
            } catch is CancellationError { throw CancellationError() }
              catch { state.notifications[id] = error.localizedDescription }
        }
        if !stop.isEmpty { try await select(stop,device:state.device,on:false) }
        state.conflicts = state.conflicts.filter { me.selection.contains($0.key) || state.jobs[$0.key] != nil }
        let current = Set(local.items.map(\.id))
        if me.on("newBooks") {
            for id in current.subtracting(state.known).subtracting(state.excluded).sorted()
                where ledger.books[id] == nil && state.jobs[id] == nil {
                guard let book = try? local.local(id), me.fields(book.header).contains("content") else { continue }
                do { try await upload(book,continuous:true) }
                catch is CancellationError { throw CancellationError() }
                catch {
                    state.jobs[id] = CloudJob(id:id,direction:.upload,continuous:true,message:error.localizedDescription)
                    state.notifications[id] = error.localizedDescription
                }
            }
        }
        state.known.formUnion(current)
        try await preferences()
        if me.on("statistics") { try await statistics() }
        state.lastSync = .now
        status = summary
    }

    func runJobs() async throws {
        for id in state.jobs.keys.sorted() {
            try Task.checkCancellation()
            guard let task = state.jobs[id] else { continue }
            if ledger.trash[id] != nil { state.jobs[id] = nil; continue }
            do {
                switch task.direction {
                case .upload:
                    guard let book = try local.local(id) else { state.jobs[id] = nil; continue }
                    try await upload(book,continuous:task.continuous)
                case .download:
                    guard let item = ledger.books[id] else { throw CloudError.missing }
                    if try local.local(id) == nil {
                        try await merge(item,fields:me.fields(item).union(["content"]))
                    }
                    if task.continuous {
                        if !me.selection.contains(id) { try await select([id],device:state.device,on:true) }
                        if let date = deletions["book:"+id] { state.removedAt["book:"+id] = date }
                    }
                }
                state.jobs[id] = nil
                state.notifications[id] = nil
            } catch is CancellationError { throw CancellationError() }
              catch {
                state.jobs[id]?.message = error.localizedDescription
                state.notifications[id] = error.localizedDescription
            }
        }
    }
    private func canTransfer(_ row: CloudMap) -> Bool {
        !me.on("wifi") || wifi || (row.on("comic") && !row.on("archive") && row.text("fileType") == "remote-manga")
    }
    private func object(_ hash: String) async throws -> Data {
        if let cached = objects[hash] { return cached }
        let data = try await journal.remote.object(hash)
        if cachedSize + data.count <= 32 * 1024 * 1024 { objects[hash] = data; cachedSize += data.count }
        return data
    }
    func checkedObject(_ row: CloudMap) async throws -> Data? {
        try CloudBook.check(row)
        let content = row.dict("content")
        if content["publicComic"] != nil { return nil }
        guard canTransfer(row) else { throw CloudError.wifi }
        let bytes = try await object(content.text("contentHash"))
        _ = try CloudArchive.read(bytes,content:content,archive:row.on("archive"))
        return bytes
    }
    private func ensure(_ book: CloudBook, fields: Set<String>, export source: CloudBook.Export) async throws -> CloudBook.Export {
        let content = source.data.dict("content")
        guard fields.contains("content"), content["publicComic"] == nil else { return source }
        guard canTransfer(source.data) else { throw CloudError.wifi }
        let hash = content.text("contentHash")
        var result = source
        if result.bytes == nil {
            do { _ = try await object(hash); return result }
            catch CloudError.missing { result = try book.export(fields:fields,repack:true) }
        }
        guard let bytes = result.bytes else { throw CloudError.missing }
        let next = result.data.dict("content")
        _ = try CloudArchive.read(bytes,content:next,archive:result.data.on("archive"))
        try await journal.remote.upload(bytes,hash:next.text("contentHash"))
        return result
    }
    private func linked(_ book: CloudBook, _ data: CloudMap) -> CloudBook {
        if case .novel(var value) = book, let hash = data.dict("content")["contentHash"]?.string, CloudEvent.validHash(hash) {
            value.syncContentHash = hash
            return .novel(value)
        }
        return book
    }
    private func remember(_ id:String, _ book:CloudBook, _ remote:CloudMap, fields:Set<String>, blocked:Set<String> = []) throws {
        var base = state.bases[id] ?? CloudBaseline()
        let recorded = try book.export(fields:fields).data
        base.remember(recorded,remote,fields:fields,blocked:blocked)
        state.bases[id] = base
        state.known.insert(id)
        for group in CloudOption.annotations where fields.contains(group) && !blocked.contains(group) {
            let prefix = group == "bookmarks" ? "bookmark:" : "note:"
            for mark in Set(remote.ids(CloudOption.removed(group)) + remote.records(group).map({ $0.text("syncId") })) {
                let tag = prefix + mark
                if let time = deletions[tag] { state.removedAt[tag] = time }
            }
        }
    }
    private func upload(_ book:CloudBook, continuous:Bool) async throws {
        let id = book.id
        guard ledger.trash[id] == nil else { throw CloudError.conflict }
        let fields = me.fields(book.header).union(["content"])
        if let remote = ledger.books[id] {
            try await merge(remote,fields:fields)
            if state.conflicts[id] != nil { throw CloudError.conflict }
        } else {
            let item = try await ensure(book,fields:fields,export:book.export(fields:fields))
            try CloudBook.check(item.data)
            try await publish("book",id,item.data)
            guard let stored = ledger.books[id] else { throw CloudError.lost }
            let kept = linked(book,item.data)
            try local.replace(kept)
            try remember(id,kept,stored,fields:fields)
            uploaded += 1
        }
        if continuous != me.selection.contains(id) { try await select([id],device:state.device,on:continuous) }
    }

    private func setConflict(_ id:String, _ here:CloudMap, _ remote:CloudMap, _ blocked:Set<String>) {
        if blocked.isEmpty { state.conflicts[id] = nil; return }
        state.conflicts[id] = CloudConflict(id:id,title:remote.text("title"),fields:blocked,
            local:here.dict("progress"),remote:remote.dict("progress"),
            branches:(ledger.heads[id] ?? [:]).mapValues { $0.payload.dict("progress") },
            reference:remote.digest,localRevision:here.digest)
    }

    private func merge(_ row:CloudMap, fields requested:Set<String>, resolution:CloudMap? = nil) async throws {
        let id = row.text("id")
        guard ledger.trash[id] == nil else { throw CloudError.stale }
        try CloudBook.check(row)
        var fields = requested
        let concurrent = fields.contains("progress") && ledger.conflict(id)
        guard let book = try local.local(id) else {
            guard fields.contains("content") else { return }
            guard canTransfer(row) else { throw CloudError.wifi }
            let content = row.dict("content")
            let data = content["publicComic"] != nil ? nil : try await object(content.text("contentHash"))
            if concurrent { fields.remove("progress") }
            let fresh = try CloudBook.install(row,local:nil,fields:fields,bytes:data)
            try local.replace(fresh)
            setConflict(id,try fresh.export(fields:requested).data,row,concurrent ? ["progress"] : [])
            try remember(id,fresh,row,fields:fields,blocked:concurrent ? ["progress"] : [])
            received += 1
            return
        }
        if fields.contains("content"), !canTransfer(row), case .novel(let b) = book,
           b.syncContentHash == nil || b.syncContentHash != row.dict("content").text("contentHash") {
            state.notifications[id] = CloudError.wifi.localizedDescription
            fields.remove("content")
        }
        if fields.isEmpty { return }
        var outgoing = try book.export(fields:fields)
        let old = state.bases[id] ?? CloudBaseline()
        let diff = CloudMerge(local:outgoing.data,remote:row,base:old,fields:fields,
                              removed:Set(deletions.keys),conflict:concurrent,resolution:resolution)
        if diff.blocked.contains("content") { setConflict(id,outgoing.data,row,diff.blocked); return }
        var patch = diff.patch
        if patch["content"] != nil {
            outgoing = try await ensure(book,fields:fields,export:outgoing)
            patch["content"] = outgoing.data["content"]
            patch["size"] = outgoing.data["size"]
        }
        var updated = book
        if patch["content"] != nil || fields.contains("content") && outgoing.data.dict("content")["contentHash"] == row.dict("content")["contentHash"] {
            updated = linked(book,outgoing.data)
        }
        var merged = row
        var pending: CloudEvent?
        if !patch.isEmpty {
            let event = try ledger.event(device:state.device,kind:"book",target:id,data:patch)
            var preview = ledger
            try preview.apply(event)
            guard let target = preview.books[id] else { throw CloudError.invalid }
            try CloudBook.check(target)
            merged = target
            pending = event
        }
        if !diff.pull.isEmpty {
            let remoteHash = merged.dict("content").text("contentHash")
            let needsObject = diff.pull.contains("content") && !remoteHash.isEmpty && remoteHash != outgoing.data.dict("content").text("contentHash")
            if needsObject && !canTransfer(row) { throw CloudError.wifi }
            let bytes = needsObject ? try await object(remoteHash) : nil
            updated = try CloudBook.install(merged,local:updated,fields:diff.pull,bytes:bytes)
            received += 1
        }
        if let pending { ledger = try await journal.append(pending,to:ledger); uploaded += 1 }
        try local.replace(updated)
        setConflict(id,try updated.export(fields:fields).data,merged,diff.blocked)
        try remember(id,updated,merged,fields:fields,blocked:diff.blocked)
    }

    func resolve(_ id: String, _ choice:CloudResolution) async throws {
        guard let pending = state.conflicts[id], pending.fields == ["progress"],
              let remote = ledger.books[id], ledger.trash[id] == nil,
              remote.digest == pending.reference, let book = try local.local(id),
              Set(ledger.heads[id]?.keys.map { $0 } ?? []) == Set(pending.branches.keys),
              try book.export(fields:["progress"]).data.dict("progress") == pending.local else { throw CloudError.stale }
        let value: CloudMap
        switch choice {
        case .local: value = pending.local
        case .latest: value = pending.remote
        case .branch(let id):
            guard let p = pending.branches[id] else { throw CloudError.stale }
            value = p
        }
        guard !value.isEmpty else { throw CloudError.invalid }
        try await merge(remote,fields:["progress"],resolution:value)
        status = "已按选择合并进度"
    }

    func keepBoth(_ id:String) async throws {
        guard let issue = state.conflicts[id], issue.fields.contains("content"), let row = ledger.books[id],
              row.digest == issue.reference, ledger.trash[id] == nil,
              let old = try local.local(id), case .novel(var copy) = old else { throw CloudError.stale }
        let fields = me.fields(row).union(["content"])
        let data = try await checkedObject(row)
        let new = try CloudBook.install(row,local:nil,fields:fields,bytes:data)
        guard case .novel = new else { throw CloudError.conflict }
        // Keep the original local UUID and notes intact. Give this independent
        // copy fresh wire identifiers so an explicit future upload is distinct.
        copy.wireID = UUID().uuidString.lowercased()
        copy.title += "（本机副本）"
        for i in copy.notes.indices { copy.notes[i].wireID = UUID().uuidString.lowercased() }
        for i in copy.bookmarks.indices { copy.bookmarks[i].wireID = UUID().uuidString.lowercased() }
        guard let index = local.archive.books.firstIndex(where: { $0.id == copy.id }) else { throw CloudError.stale }
        local.archive.books[index] = copy
        state.excluded.insert(copy.syncID)
        try local.replace(new)
        state.jobs[id] = nil
        state.conflicts[id] = nil
        try remember(id,new,row,fields:fields)
        status = "两个版本均已保留，本机副本不自动上传"
    }
}

extension CloudSession {
    func safeRemoval(_ book: CloudBook, _ remote: CloudMap) async throws -> Bool {
        guard let base = state.bases[book.id], state.conflicts[book.id] == nil, state.jobs[book.id] == nil,
              !ledger.conflict(book.id), base.deletable,
              try base.fullyBacked(book.export().data,remote) else { return false }
        let recovered = try await checkedObject(remote)
        if book.archive, case .novel(let original) = book, recovered != original.originalData {
            // A page-only cloud ZIP cannot restore sidecars in an imported CBZ.
            return false
        }
        return true
    }
    func applyTrash(_ id:String) async throws {
        guard let tomb = ledger.trash[id], !state.appliedTrash.contains(tomb.id), let remote = ledger.books[id] else { return }
        state.jobs[id] = nil
        if tomb.payload.on("all"), let book = try local.local(id) {
            if try await safeRemoval(book,remote) {
                local.remove(book)
                state.bases[id] = nil
            } else {
                state.notifications[id] = "本机副本含有本地更改或无法完整恢复，已保留"
            }
        }
        state.appliedTrash.insert(tomb.id)
        state.excluded.insert(id)
        state.conflicts[id] = nil
    }
    func revert(_ id:String,event:String,revision:String) async throws {
        guard let current = ledger.books[id], current.digest == revision, ledger.trash[id] == nil,
              ledger.history.contains(where: { $0.id == event && $0.target == id && ["book","import","revert"].contains($0.kind) }),
              !ledger.conflict(id), var prior = try ledger.snapshot(at:event).books[id] else { throw CloudError.stale }
        _ = try await checkedObject(prior)
        prior["modified"] = nil
        for key in CloudOption.annotations {
            let here = Set(current.records(key).map { $0.text("syncId") })
            let then = Set(prior.records(key).map { $0.text("syncId") })
            prior[CloudOption.removed(key)] = .strings(here.subtracting(then).sorted())
        }
        try await publish("revert",id,prior)
        status = "已恢复到选中的历史版本，原版本仍可查阅"
    }
}
