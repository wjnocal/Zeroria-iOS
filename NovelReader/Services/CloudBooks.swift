import Foundation

enum CloudBook: Sendable, Identifiable {
    case novel(BookRecord)
    case online(MangaFavorite)

    var id: String {
        switch self { case .novel(let b): b.syncID; case .online(let m): m.cloudID }
    }
    var type: String {
        switch self {
        case .online: return "remote-manga"
        case .novel(let b):
            if b.fileType == .comic { return b.comicExtension == "epub" ? "epub-comic" : "remote-manga" }
            return b.fileType == .web ? "txt" : b.syncFileType
        }
    }
    var archive: Bool { if case .novel = self { return type == "remote-manga" }; return false }
    var title: String {
        switch self { case .novel(let b): b.title; case .online(let m): m.work.displayTitle }
    }
    var typeIsComic: Bool { type == "epub-comic" || type == "remote-manga" }
    var selectable: Bool {
        guard CloudEvent.valid(id,max:128), !title.isEmpty else { return false }
        switch self {
        case .novel(let book):
            return book.pendingDownloadID == nil && !book.chapters.isEmpty &&
                (book.expectedChapters ?? 0) <= book.chapters.count &&
                (!typeIsComic || book.originalData != nil)
        case .online(let item):
            return item.work.canSync && !item.readable.isEmpty && (try? Self.catalog(item)) != nil
        }
    }
    var header: CloudMap {
        let author: String
        switch self { case .novel(let book):author = book.author; case .online(let m):author = m.work.author }
        return ["id":.string(id), "title":.string(title),"author":.string(author),"fileType":.string(type),
                "comic":.bool(typeIsComic),"archive":.bool(archive)]
    }

    struct Export: Sendable {
        var data: CloudMap
        var bytes: Data?
    }
    func export(fields: Set<String> = Set(CloudOption.fields), repack: Bool = false) throws -> Export {
        guard selectable else { throw CloudError.unsafe }
        var body = header, bytes: Data?
        var content = header
        content["syncId"] = .string(id)
        content["id"] = nil
        content["archive"] = nil
        content["comic"] = nil
        switch self {
        case .online(let item):
            if fields.contains("content") {
                content["description"] = ""
                content["chapterSplitMode"] = 0
                content["totalChapters"] = .int(item.issues.count)
                content["contentHash"] = ""
                content["publicComic"] = try .object(Self.catalog(item))
                content["createdAt"] = .int(item.added.cloudTime)
            }
            let index = item.issues.firstIndex { $0.id == item.current } ?? item.issues.firstIndex { !$0.unavailable } ?? 0
            var p: CloudMap = ["currentChapterIndex":.int(index), "currentPageIndex":.int(item.page),
                               "remoteChapterId":.string(item.issues[index].id), "currentPageStartOffset":0,"scrollY":0]
            if let read = item.lastRead { p["readAt"] = .int(read.cloudTime) }
            body["progress"] = .object(p)
            body["category"] = .string(item.category)
            body["pin"] = .int(item.pinned ? (item.cloudPin ?? item.added.cloudTime) : 0)
            body["finished"] = .int(item.manuallyFinished ? (item.cloudFinished ?? item.added.cloudTime) : 0)
            if fields.contains("bookmarks") {
                var rows = [CloudMap]()
                for mark in item.marks.sorted(by: { $0.id < $1.id }) {
                    guard let row = item.issues.firstIndex(where: { $0.id == mark.issueID }) else { continue }
                    let name = item.wireMarks?[mark.id] ?? "page-" + CloudValue.hash(Data((id + "|" + mark.id).utf8))
                    rows.append(["syncId":.string(name),"bookSyncId":.string(id),"chapterIndex":.int(row),
                                 "chapterTitle":.string(item.issues[row].title),"pageIndex":.int(mark.page),
                                 "pageStartOffset":0,"summary":"","createdAt":.int(item.added.cloudTime),"updatedAt":.int(item.added.cloudTime)])
                }
                body["bookmarks"] = .records(rows)
            }
        case .novel(let book):
            if fields.contains("content") {
                let hash: String
                if !repack, let existing = book.syncContentHash, CloudEvent.validHash(existing) { hash = existing }
                else {
                    let payload = try CloudArchive.create(book,pages:archive)
                    hash = CloudValue.hash(payload)
                    body["size"] = .int(payload.count)
                    bytes = payload
                }
                content["contentHash"] = .string(hash)
                content["description"] = .string(book.bookDescription)
                content["chapterSplitMode"] = .int(book.chapterSplitMode ?? 0)
                content["totalChapters"] = .int(archive ? 1 : book.chapters.count)
                if archive { content["archivePages"] = .int(book.chapters.count) }
                content["createdAt"] = .int(book.createdAt.cloudTime)
            }
            body["pin"] = .int(book.isPinned ? (book.pinnedAt ?? book.createdAt).cloudTime : 0)
            body["finished"] = .int(book.finishedAt?.cloudTime ?? 0)
            body["category"] = .string(book.category)
            if fields.contains("progress") { body["progress"] = try .object(position(book)) }
            if fields.contains("bookmarks") || fields.contains("notes") { try annotations(book,fields:fields,into:&body) }
        }
        if fields.contains("content") { body["content"] = .object(content) }
        for field in CloudOption.fields where !fields.contains(field) { body[field] = nil }
        return Export(data:body,bytes:bytes)
    }

    private func position(_ book: BookRecord) throws -> CloudMap {
        let index = book.currentChapterIndex
        guard let chapter = book.chapters[safe:index] else { throw CloudError.chapter }
        var result: CloudMap = ["currentChapterIndex":.int(archive ? 0 : index),
                                "currentPageIndex":.int(archive ? index : max(0,book.currentPageIndex)),
                                "currentPageStartOffset":0,"scrollY":.int(max(0,book.scrollY ?? 0))]
        if typeIsComic {
            if let last = book.lastReadAt { result["readAt"] = .int(last.cloudTime) }
        } else {
            let anchor = CloudAnchor(id:id,index:index,chapter:chapter)
            let offset = anchor.displayed(book.currentPageStartOffset ?? 0)
            result["currentPageStartOffset"] = .int(offset)
            result["chapterTitle"] = .string(chapter.title)
            if let value = anchor.create(display:offset) { result["textAnchor"] = .object(value) }
        }
        return result
    }
    private func annotations(_ book: BookRecord, fields: Set<String>, into data: inout CloudMap) throws {
        var anchors = [Int:CloudAnchor]()
        func entry(_ key:String, _ chapter:Int, _ page:Int, _ offset:Int?, _ title:String, _ created:Date, _ updated:Date,
                   note:Bool) throws -> CloudMap {
            guard let ch = book.chapters[safe:chapter], CloudEvent.valid(key,max:128) else { throw CloudError.invalid }
            if anchors[chapter] == nil && !typeIsComic { anchors[chapter] = CloudAnchor(id:id,index:chapter,chapter:ch) }
            let value = anchors[chapter]?.displayed(offset ?? 0,mark:note) ?? 0
            return ["syncId":.string(key),"bookSyncId":.string(id),"chapterIndex":.int(archive ? 0 : chapter),
                    "chapterTitle":.string(title),"pageIndex":.int(archive ? chapter : max(0,page)),
                    "pageStartOffset":.int(value),"createdAt":.int(created.cloudTime),"updatedAt":.int(updated.cloudTime)]
        }
        if fields.contains("bookmarks") {
            data["bookmarks"] = try .records(book.bookmarks.sorted { $0.syncID < $1.syncID }.map { mark in
                var row = try entry(mark.syncID,mark.chapterIndex,mark.pageIndex,mark.pageStartOffset,mark.chapterTitle,
                                    mark.createdAt,mark.updatedAt ?? mark.createdAt,note:false)
                row["summary"] = .string(mark.summary)
                return row
            })
        }
        if fields.contains("notes") {
            data["notes"] = try .records(book.notes.sorted { $0.syncID < $1.syncID }.map { note in
                var row = try entry(note.syncID,note.chapterIndex,note.pageIndex ?? 0,note.pageStartOffset,note.chapterTitle,
                                    note.createdAt,note.updatedAt,note:true)
                row["selectedText"] = .string(note.selectedText)
                row["noteText"] = .string(note.text)
                row["color"] = .int(note.androidColor ?? AndroidSyncEngine.androidColor(note.color))
                if let parent = note.parentID, let other = book.notes.first(where: { $0.id == parent }) {
                    row["replyToSyncId"] = .string(other.syncID)
                }
                return row
            })
        }
    }
}

extension CloudBook {
    static func validCatalogID(_ source: String, _ value: String) -> Bool {
        switch source {
        case "mangadex": MangaDex.validID(value)
        case "pixiv","xkcd": value.matchesRule("[1-9][0-9]{0,14}")
        default: false
        }
    }
    static func catalog(_ item: MangaFavorite) throws -> CloudMap {
        guard item.work.canSync else { throw CloudError.unsafe }
        let format = ISO8601DateFormatter()
        let chapters: [CloudMap] = item.issues.map { issue in
            let time = Int(issue.published) ?? format.date(from: issue.published)?.cloudTime ?? 0
            return ["id":.string(issue.id),"title":.string(issue.title),"volume":.string(issue.volume),
                    "number":.string(issue.number),"language":.string(issue.language),"group":.string(issue.group),
                    "pages":.int(issue.pages),"unavailable":.bool(issue.unavailable),"published":.int(time)]
        }
        let data: CloudMap = ["source":.string(item.work.source),"id":.string(item.work.key),"chapters":.records(chapters)]
        _ = try parseCatalog(data,count:chapters.count)
        return data
    }
    static func parseCatalog(_ data: CloudMap, count: Int) throws -> [MangaIssue] {
        let source = data.text("source"), key = data.text("id")
        let rows = data.records("chapters")
        guard validCatalogID(source,key), (1...20_000).contains(count), rows.count == count,
              data.values("chapters").count == count else { throw CloudError.corrupt }
        var seen = Set<String>()
        let issues = try rows.map { row -> MangaIssue in
            let issue = row.text("id")
            guard validCatalogID(source,issue), seen.insert(issue.lowercased()).inserted,
                  source == "mangadex" || issue == key, (0...Int(Int32.max)).contains(row.num("pages",-1)) else {
                throw CloudError.corrupt
            }
            return MangaIssue(id:issue,title:row.text("title"),volume:row.text("volume"),number:row.text("number"),
                              language:row.text("language"),group:row.text("group"),pages:row.num("pages"),
                              unavailable:row.on("unavailable"),published:String(row.num("published")))
        }
        guard issues.contains(where: { !$0.unavailable }) else { throw CloudError.corrupt }
        return issues
    }

    static func check(_ data: CloudMap) throws {
        let id = data.text("id"), c = data.dict("content")
        let type = c.text("fileType"), total = c.num("totalChapters")
        guard CloudEvent.valid(id,max:128), id == c.text("syncId"), type == data.text("fileType"),
              !c.text("title").trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,
              (1...60_000).contains(total), c.text("title") == data.text("title") else { throw CloudError.corrupt }
        if type == "remote-manga" {
            guard data.on("comic") else { throw CloudError.corrupt }
            if data.on("archive") {
                guard total == 1, (1...ComicLimits.pages).contains(c.num("archivePages")), c["publicComic"] == nil,
                      CloudEvent.validHash(c.text("contentHash")) else { throw CloudError.corrupt }
            } else {
                guard c.text("contentHash").isEmpty else { throw CloudError.corrupt }
                _ = try parseCatalog(c.dict("publicComic"),count:total)
            }
        } else {
            guard ["txt","epub","online-txt","online-epub","epub-comic"].contains(type) else { throw CloudError.unsupported }
            guard data.on("comic") == (type == "epub-comic"), !data.on("archive"), c["publicComic"] == nil,
                  CloudEvent.validHash(c.text("contentHash")) else { throw CloudError.corrupt }
        }
    }

    static func install(_ data: CloudMap, local: Self?, fields: Set<String>, bytes: Data? = nil) throws -> Self {
        try check(data)
        let content = data.dict("content")
        guard local == nil || local?.id == data.text("id"), local != nil || fields.contains("content") else { throw CloudError.unsafe }
        if let catalog = content["publicComic"]?.map {
            return try installOnline(data, catalog:catalog, local:local, fields:fields)
        }
        let file = content.text("fileType")
        let comic = data.on("comic"), archived = data.on("archive")
        let type: BookFileType = comic ? .comic : file.hasSuffix("epub") ? .epub : .txt
        var b: BookRecord
        if case .novel(let prior) = local {
            guard prior.pendingDownloadID == nil, (prior.fileType == .comic) == comic else { throw CloudError.conflict }
            b = prior
        } else {
            guard local == nil else { throw CloudError.conflict }
            b = BookRecord(wireID:data.text("id"), title:content.text("title"),author:content.text("author"),fileType:type,chapters:[])
        }
        if fields.contains("content") {
            let hash = content.text("contentHash")
            if let bytes {
                let body = try CloudArchive.read(bytes,content:content,archive:archived)
                if !b.chapters.isEmpty, !fields.contains("progress"), !comic {
                    let old = b.currentChapterTitle
                    b.currentChapterIndex = try CloudAnchor.locate(index:b.currentChapterIndex,title:old,in:body.chapters)
                    let length = body.chapters[b.currentChapterIndex].content.utf16.count
                    if let offset = b.currentPageStartOffset { b.currentPageStartOffset = min(offset,length) }
                }
                if !b.chapters.isEmpty, b.syncContentHash != hash {
                    if !fields.contains("notes") { try retainAnnotations(b.notes.map { ($0.chapterIndex,$0.chapterTitle) },in:body.chapters) }
                    if !fields.contains("bookmarks") { try retainAnnotations(b.bookmarks.map { ($0.chapterIndex,$0.chapterTitle) },in:body.chapters) }
                }
                b.chapters = body.chapters
                b.coverData = body.coverData
                b.originalData = body.original
                b.originalExtension = archived ? "cbz" : (type == .comic || type == .epub ? "epub" : "txt")
                b.syncContentHash = hash
            }
            guard b.syncContentHash == hash,
                  b.chapters.count == (archived ? content.num("archivePages") : content.num("totalChapters")) else { throw CloudError.missing }
            b.title = content.text("title")
            b.author = content.text("author")
            b.fileType = type
            b.remoteFileType = file
            b.bookDescription = content.text("description")
            b.chapterSplitMode = content.num("chapterSplitMode")
            if let created = content.milliseconds("createdAt") { b.createdAt = created }
        }
        if fields.contains("progress"), let position = data["progress"]?.map {
            let index = position.num("currentChapterIndex"), page = position.num("currentPageIndex")
            guard index >= 0, page >= 0 else { throw CloudError.chapter }
            if comic {
                guard !archived || index == 0, !b.chapters.isEmpty else { throw CloudError.chapter }
                b.currentChapterIndex = min(archived ? page : index,b.chapters.count - 1)
                b.currentPageIndex = archived ? 0 : page
                b.lastReadAt = readTime(position,old:b.lastReadAt)
            } else {
                let target = try CloudAnchor.locate(index:index,title:position.text("chapterTitle"),in:b.chapters)
                let anchor = CloudAnchor(id:b.syncID,index:target,chapter:b.chapters[target])
                let result = anchor.resolve(position)
                b.currentChapterIndex = target
                b.currentPageIndex = page
                b.currentPageStartOffset = result.local
                b.scrollY = result.scroll
                if result.local > 0 || page > 0 || target > 0 { b.lastReadAt = data.milliseconds("modified") ?? b.lastReadAt }
            }
        }
        if fields.contains("pin"), data["pin"] != nil { b.pinnedAt = data.milliseconds("pin"); b.isPinned = b.pinnedAt != nil }
        if fields.contains("finished"), data["finished"] != nil { b.finishedAt = data.milliseconds("finished") }
        if fields.contains("category"), let category = data["category"]?.string { b.category = category }
        try applyAnnotations(data,fields:fields,book:&b)
        guard b.chapters.indices.contains(b.currentChapterIndex) else { throw CloudError.chapter }
        b.updatedAt = max(b.updatedAt,data.milliseconds("modified") ?? b.updatedAt)
        return .novel(b)
    }
    private static func retainAnnotations(_ list: [(Int,String)], in chapters: [Chapter]) throws {
        for (index,title) in list {
            guard let chapter = chapters[safe:index], title.isEmpty || chapter.title == title else { throw CloudError.chapter }
        }
    }
    private static func readTime(_ progress: CloudMap, old: Date?) -> Date? {
        if let time = progress.milliseconds("readAt") { return time }
        if progress["readAt"] == 0, progress.num("currentChapterIndex") == 0, progress.num("currentPageIndex") == 0 { return nil }
        return old
    }


    private static func installOnline(_ data: CloudMap, catalog: CloudMap, local: Self?, fields: Set<String>) throws -> Self {
        let id = data.text("id"), c = data.dict("content")
        let rows = try parseCatalog(catalog,count:c.num("totalChapters"))
        let new = MangaWork(source:catalog.text("source"),key:catalog.text("id"),title:c.text("title"),author:c.text("author"))
        var item: MangaFavorite
        if case .online(let before) = local {
            guard before.id == new.id else { throw CloudError.conflict }
            item = before
            if fields.contains("content") {
                if !before.current.isEmpty, !rows.contains(where: { $0.id == before.current && !$0.unavailable }) { throw CloudError.chapter }
                item.issues = rows
            }
        } else {
            guard local == nil else { throw CloudError.conflict }
            item = MangaFavorite(work:new, wireID:id,issues:rows)
            item.added = c.milliseconds("createdAt") ?? .now
            if !rows.contains(where: { $0.language.hasPrefix("zh") }) { item.language = "all" }
        }
        if fields.contains("progress"), let p = data["progress"]?.map {
            let index = p.num("currentChapterIndex",-1)
            let dest = p["remoteChapterId"]?.string ?? rows[safe:index]?.id
            guard let dest, let chapter = item.issues.first(where: { $0.id == dest && !$0.unavailable }) else { throw CloudError.chapter }
            let page = max(0,p.num("currentPageIndex"))
            item.current = chapter.id
            item.page = chapter.pages > 0 ? min(page,chapter.pages - 1) : page
            item.lastPages[item.current] = item.page
            item.lastRead = readTime(p,old:item.lastRead)
            item.unread.remove(chapter.logicalID)
        }
        if fields.contains("bookmarks"), data["bookmarks"] != nil {
            var marks = Set<MangaBookmark>(), keys = [String:String]()
            for record in data.records("bookmarks") {
                guard record.text("bookSyncId") == id, let issue = rows[safe:record.num("chapterIndex",-1)],
                      item.issues.contains(where: { $0.id == issue.id }), record.num("pageIndex") >= 0 else { throw CloudError.chapter }
                let page = record.num("pageIndex")
                let mark = MangaBookmark(issueID:issue.id,page:issue.pages > 0 ? min(issue.pages-1,page) : page)
                marks.insert(mark)
                keys[mark.id] = record.text("syncId")
            }
            item.marks = marks
            item.wireMarks = keys
        }
        if fields.contains("category"), let value = data["category"]?.string { item.category = value }
        if fields.contains("pin"), let value = data["pin"]?.int { item.cloudPin = value; item.pinned = value > 0 }
        if fields.contains("finished"), let value = data["finished"]?.int { item.cloudFinished = value; item.manuallyFinished = value > 0 }
        item.updated = data.milliseconds("modified") ?? item.updated
        return .online(item)
    }

    private static func applyAnnotations(_ data: CloudMap, fields: Set<String>, book: inout BookRecord) throws {
        let archived = data.on("archive")
        let id = book.syncID, chapters = book.chapters, comic = book.fileType == .comic
        var anchors = [Int:CloudAnchor]()
        func locate(_ row: CloudMap) throws -> (Int, Int, Int) {
            let index = row.num("chapterIndex",-1), page = row.num("pageIndex")
            guard row.text("bookSyncId") == id, CloudEvent.valid(row.text("syncId"),max:128),
                  index >= 0, (0...Int(Int32.max)).contains(page),
                  (0...Int(Int32.max)).contains(row.num("pageStartOffset")) else { throw CloudError.invalid }
            if comic {
                let n = archived ? page : index
                guard chapters.indices.contains(n) else { throw CloudError.chapter }
                return (n,archived ? 0 : page,0)
            }
            let n = try CloudAnchor.locate(index:index,title:row.text("chapterTitle"),in:chapters)
            if anchors[n] == nil { anchors[n] = CloudAnchor(id:id,index:n,chapter:chapters[n]) }
            return (n,page,anchors[n]?.local(row.num("pageStartOffset")) ?? 0)
        }
        let fallback = book.createdAt
        if fields.contains("bookmarks"), data["bookmarks"] != nil {
            let prior = Dictionary(book.bookmarks.map { ($0.syncID,$0.id) },uniquingKeysWith:{ old,_ in old })
            book.bookmarks = try data.records("bookmarks").map { row in
                let (idx,page,offset) = try locate(row), key = row.text("syncId")
                return Bookmark(id:prior[key] ?? UUID(),wireID:key,chapterIndex:idx,pageIndex:page,pageStartOffset:offset,
                                chapterTitle:chapters[idx].title,summary:row.text("summary"),
                                createdAt:row.milliseconds("createdAt") ?? fallback,updatedAt:row.milliseconds("updatedAt"))
            }
        }
        if fields.contains("notes"), data["notes"] != nil {
            let rows = data.records("notes")
            let prior = Dictionary(book.notes.map { ($0.syncID,$0.id) },uniquingKeysWith:{ old,_ in old })
            let ids = Dictionary(rows.map { row in (row.text("syncId"),prior[row.text("syncId")] ?? UUID()) },uniquingKeysWith:{ old,_ in old })
            guard ids.count == rows.count else { throw CloudError.invalid }
            book.notes = try rows.map { row in
                let (idx,page,offset) = try locate(row), key = row.text("syncId")
                let color = row.num("color",0x66FFE08A)
                let parent = row.text("replyToSyncId")
                let created = row.milliseconds("createdAt") ?? fallback
                return ReadingNote(id:ids[key] ?? UUID(),wireID:key,chapterIndex:idx,pageIndex:page,pageStartOffset:offset,
                                   chapterTitle:chapters[idx].title,selectedText:row.text("selectedText"),text:row.text("noteText"),
                                   color:AndroidSyncEngine.noteColor(color),androidColor:color,createdAt:created,
                                   updatedAt:row.milliseconds("updatedAt") ?? created,parentID:parent == key ? nil : ids[parent])
            }
        }
    }
}
