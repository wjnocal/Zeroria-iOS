import Foundation

enum CloudMigration {
    static func preview(_ dav: CloudDAV, existing: Set<String>) async throws -> [String:CloudMap] {
        var sources = [CloudMap](), deleted = [String:Int](), excluded = Set<String>()
        for name in ["manifest.json","comics.json"] {
            guard let file = try await dav.get(CloudDAV.root + name, limit:DAVListing.maxBytes) else { continue }
            var count = 0
            let manifest = try CloudValue.parse(file,limit:DAVListing.maxBytes,count:&count)
            guard manifest["schema"] == 1 else { throw CloudError.unsupported }
            for key in ["books","localArchives","bookmarks","notes","tombstones"] where manifest[key] != nil {
                guard manifest[key]?.items?.count == manifest.records(key).count else { throw CloudError.invalid }
            }
            for item in manifest.records("tombstones") {
                let key = item.text("type") + ":" + item.text("syncId")
                guard !item.text("syncId").isEmpty, item.num("deletedAt") > 0 else { throw CloudError.invalid }
                deleted[key] = max(deleted[key] ?? 0,item.num("deletedAt"))
            }
            for record in manifest.records("books") + manifest.records("localArchives") {
                if let remote = record["publicComic"]?.map, !CloudBook.validCatalogID(remote.text("source"), remote.text("id")) {
                    excluded.insert(record.text("syncId"))
                }
            }
            sources.append(manifest)
        }
        var result = [String:CloudMap](), version = [String:Int]()
        for manifest in sources {
            for source in manifest.records("books") + manifest.records("localArchives") {
                let id = source.text("syncId"), updated = source.num("updatedAt",1)
                guard !existing.contains(id), !excluded.contains(id), CloudEvent.valid(id,max:128),
                      (deleted["book:"+id] ?? 0) < updated, (version[id] ?? 0) <= updated else { continue }
                var data = convert(source)
                if (try? CloudBook.check(data)) == nil { continue }
                for field in CloudOption.annotations {
                    let prefix = field == "notes" ? "note:" : "bookmark:"
                    let list = manifest.records(field).filter {
                        $0.text("bookSyncId") == id && CloudEvent.valid($0.text("syncId"),max:128) &&
                        (deleted[prefix + $0.text("syncId")] ?? 0) < $0.num("updatedAt",1)
                    }
                    let keys: Set<String> = ["syncId","bookSyncId","chapterIndex","pageIndex","pageStartOffset","chapterTitle","summary",
                        "selectedText","noteText","color","createdAt","updatedAt","replyToSyncId"]
                    data[field] = .records(list.map { $0.filter { keys.contains($0.key) } })
                }
                result[id] = data
                version[id] = updated
            }
        }
        return result
    }
    private static func convert(_ raw: CloudMap) -> CloudMap {
        let fields: Set<String> = ["syncId","title","author","fileType","description","totalChapters","chapterSplitMode","createdAt","contentHash","archivePages"]
        var content = raw.filter { fields.contains($0.key) }
        let type = raw.text("fileType","txt")
        content["fileType"] = .string(type)
        let positions: Set<String> = ["currentChapterIndex","currentPageIndex","scrollY","currentPageStartOffset","readAt"]
        var p = raw.filter { positions.contains($0.key) }
        if let comic = raw["publicComic"]?.map {
            let rowFields: Set<String> = ["id","title","volume","number","language","group","pages","unavailable","published"]
            let rows = comic.records("chapters").map { $0.filter { rowFields.contains($0.key) } }
            content["publicComic"] = .object(["source":.string(comic.text("source")),"id":.string(comic.text("id")),"chapters":.records(rows)])
            if content["totalChapters"] == nil { content["totalChapters"] = .int(rows.count) }
            content["contentHash"] = ""
            if let time = comic["readAt"] { p["readAt"] = time }
            if let issue = rows[safe:p.num("currentChapterIndex")] { p["remoteChapterId"] = issue["id"] }
        }
        return ["id":.string(raw.text("syncId")),"title":.string(raw.text("title")),"author":.string(raw.text("author")),
                "fileType":.string(type),"comic":.bool(["remote-manga","epub-comic"].contains(type)),
                "archive":.bool(raw["archivePages"] != nil),"content":.object(content),"progress":.object(p),
                "category":.string(raw.text("category","未分类")),"pin":.int(raw.num("pinnedAt")),"finished":.int(raw.num("finishedAt"))]
    }
}
