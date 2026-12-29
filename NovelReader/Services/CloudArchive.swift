import Foundation

enum CloudArchive {
    /// Reproducible payload order. Inline image sidecars are optional and
    /// always internal paths. The Android reader can ignore this extra field.
    static func create(_ book: BookRecord, pages: Bool) throws -> Data {
        guard !book.chapters.isEmpty, book.chapters.count <= 60_000 else { throw CloudError.limit }
        var files = [(String,Data)](), total = 0
        func add(_ path: String, _ data: Data) throws {
            guard !data.isEmpty, data.count <= 128 * 1024 * 1024, total <= ComicLimits.archive - data.count,
                  files.count < 65_534 else { throw CloudError.limit }
            files.append((path,data))
            total += data.count
        }
        if pages {
            guard let original = book.originalData else { throw CloudError.missing }
            let archive = try ZIPArchive(data:original)
            for (n, chapter) in book.chapters.enumerated() {
                try Task.checkCancellation()
                guard chapter.content.hasPrefix("image:"), n < ComicLimits.pages,
                      let bytes = try archive.data(for:String(chapter.content.dropFirst(6))),
                      bytes.count <= ComicLimits.image, ComicParser.imageExtension(bytes) != nil else { throw CloudError.corrupt }
                try add("p\(n)",bytes)
            }
        } else {
            var metadata: CloudMap = ["format":1,"original":"","cover":""]
            if let bytes = book.originalData, !bytes.isEmpty {
                let path = "payload/original/book." + book.exportExtension
                try add(path,bytes)
                metadata["original"] = .string(path)
            }
            if let cover = book.coverData, !cover.isEmpty {
                try add("payload/cover/cover.png",cover)
                metadata["cover"] = "payload/cover/cover.png"
            }
            var entries = [CloudMap]()
            let source = book.chapters.contains { $0.images?.isEmpty == false } ? book.originalData.flatMap { try? ZIPArchive(data:$0) } : nil
            for (n, chapter) in book.chapters.enumerated() {
                try Task.checkCancellation()
                let prefix = "payload/chapters/" + String(format: "%05d",n)
                let path = prefix + "/chapter.txt"
                guard !chapter.content.isEmpty else { throw CloudError.corrupt }
                try add(path,Data(chapter.content.utf8))
                var row: CloudMap = ["index":.int(n),"title":.string(chapter.title),"path":.string(path)]
                if let images = chapter.images, !images.isEmpty {
                    var refs = [String]()
                    for (i, image) in images.enumerated() {
                        guard let data = image.data(in:source), data.count <= ComicLimits.image,
                              ComicParser.imageExtension(data) != nil else { throw CloudError.corrupt }
                        let key = prefix + "/media-\(i)"
                        try add(key,data)
                        refs.append(key)
                    }
                    row["images"] = .strings(refs)
                }
                entries.append(row)
            }
            metadata["chapters"] = .records(entries)
            let data = try CloudValue.bytes(metadata)
            guard data.count <= DAVListing.maxBytes else { throw CloudError.limit }
            try add("book.json",data)
        }
        return StoredZIP.create(entries:files)
    }

    static func read(_ bytes: Data, content: CloudMap, archive: Bool) throws -> AndroidBookPayload {
        guard !bytes.isEmpty, bytes.count <= CloudDAV.objectLimit,
              CloudValue.hash(bytes) == content.text("contentHash") else { throw CloudError.corrupt }
        let zip = try ZIPArchive(data:bytes)
        if archive {
            let count = content.num("archivePages")
            guard content.num("totalChapters") == 1, (1...ComicLimits.pages).contains(count),
                  zip.paths().count == count else { throw CloudError.corrupt }
            var chapters = [Chapter](), cover: Data?, total = 0
            for n in 0..<count {
                try Task.checkCancellation()
                let name = "p\(n)"
                try ComicLimits.add(zip.size(of:name),count:n+1,total:&total)
                guard let data = try zip.data(for:name), ComicParser.imageExtension(data) != nil,
                      ComicParser.thumbnail(data,pixels:32) != nil else { throw CloudError.corrupt }
                if n == 0 { cover = data }
                chapters.append(Chapter(title:"第 \(n+1) 页",content:"image:\(name)"))
            }
            return AndroidBookPayload(chapters:chapters,coverData:cover,original:bytes)
        }
        guard zip.size(of:"book.json") <= DAVListing.maxBytes, let raw = try zip.data(for:"book.json") else { throw CloudError.corrupt }
        var budget = 0
        let meta = try CloudValue.parse(raw,limit:DAVListing.maxBytes,count:&budget)
        let entries = meta.records("chapters")
        guard meta.num("format") == 1, !entries.isEmpty, entries.count == content.num("totalChapters"),
              meta.values("chapters").count == entries.count else { throw CloudError.corrupt }
        var paths = Set<String>(), total = 0
        func get(_ path:String, limit:Int = 128 * 1024 * 1024) throws -> Data {
            let parts = path.components(separatedBy:"/")
            guard path.hasPrefix("payload/"), !path.contains("\\"), !path.contains("\0"), !path.contains(":"),
                  !parts.contains(where:{ ["",".",".."].contains($0) }),
                  paths.insert(path).inserted, zip.size(of:path) > 0, zip.size(of:path) <= limit,
                  total <= ComicLimits.archive - zip.size(of:path), let data = try zip.data(for:path) else { throw CloudError.corrupt }
            total += data.count
            return data
        }
        let original = meta.text("original").isEmpty ? nil : try get(meta.text("original"))
        let cover = meta.text("cover").isEmpty ? nil : try get(meta.text("cover"),limit:ComicLimits.image)
        if let cover, ComicParser.imageExtension(cover) == nil { throw CloudError.corrupt }
        let illustrated = content.text("fileType") == "epub-comic"
        let comic = try illustrated ? original.map { try ZIPArchive(data:$0) } : nil
        if illustrated && (comic == nil || entries.count > ComicLimits.pages) { throw CloudError.corrupt }
        var chapters = [Chapter](), pageBytes = 0
        for (i,row) in entries.enumerated() {
            try Task.checkCancellation()
            guard row.num("index",-1) == i, let title = row["title"]?.string,
                  let text = try String(data:get(row.text("path")),encoding:.utf8), !text.isEmpty else { throw CloudError.corrupt }
            if let comic, !text.hasPrefix("text:") {
                let path = String(text.dropFirst(6))
                try ComicLimits.add(comic.size(of:path),count:i+1,total:&pageBytes)
                guard text.hasPrefix("image:"), let image = try comic.data(for:path),
                      ComicParser.thumbnail(image,pixels:32) != nil else { throw CloudError.corrupt }
            }
            var images = [ChapterImage]()
            if row["images"] != nil {
                guard row["images"]?.items?.count == row.ids("images").count else { throw CloudError.corrupt }
                for ref in row.ids("images") {
                    let bytes = try get(ref,limit:ComicLimits.image)
                    guard ComicParser.imageExtension(bytes) != nil else { throw CloudError.corrupt }
                    images.append(ChapterImage(bytes:bytes))
                }
            }
            chapters.append(Chapter(title: title,content:text,images:images.isEmpty ? nil : images))
        }
        return AndroidBookPayload(chapters:chapters,coverData:cover,original:original)
    }
}
