import Foundation

enum BookExport: String, CaseIterable, Identifiable {
    case txt, epub, comic, md, original
    var id: String { rawValue }
    var label: String {
        switch self {
        case .md: "笔记与评论 · Markdown"
        case .comic: "漫画原文件"
        case .original: "导出原文件"
        default: rawValue.uppercased()
        }
    }

    static func formats(for book: BookRecord) -> [Self] {
        let available = book.originalData?.isEmpty == false
        if book.fileType == .comic { return available ? [.comic, .md] : [.md] }
        let readable: [Self] = book.chapters.isEmpty ? [] : [.txt,.epub]
        return (available ? [.original] : []) + readable + [.md]
    }

    static func file(_ book: BookRecord, format: Self) throws -> URL {
        if format == .comic || format == .original, book.originalData?.isEmpty != false {
            throw LibraryError.invalidEPUB("原始文件缺失，请先重新关联")
        }
        if format == .txt || format == .epub, book.chapters.isEmpty {
            throw LibraryError.invalidEPUB("还没有可以导出的章节")
        }
        let forbidden = CharacterSet.controlCharacters.union(CharacterSet(charactersIn:"/\\:"))
        let clean = book.title.components(separatedBy:forbidden).joined(separator:"-")
            .trimmingCharacters(in:.whitespacesAndNewlines.union(CharacterSet(charactersIn:".")))
        // A single composed emoji can occupy many bytes on disk.
        var name = ""
        for character in clean {
            guard name.utf8.count + character.utf8.count <= 216 else { break }
            name.append(character)
        }
        if name.isEmpty { name = "未命名作品" }
        let extensionName = format == .comic || format == .original ? book.exportExtension : format.rawValue
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let url = folder.appendingPathComponent(name + "." + extensionName)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        do {
            try data(book, format: format).write(to: url, options: .atomic)
            return url
        } catch {
            try? FileManager.default.removeItem(at:folder)
            throw error
        }
    }

    static func data(_ book: BookRecord, format: Self) -> Data {
        switch format {
        case .txt:
            let header = book.origin.map { "\(book.title)\n\(book.author)\nsource=\($0.sourceName)\nurl=\($0.url)" }
                ?? "《\(book.title)》\n作者：\(book.author)"
            return Data(([header] + book.chapters.map {
                $0.content.hasPrefix($0.title + "\n") ? $0.content : $0.title + "\n\n" + $0.content
            }).joined(separator: "\n\n").replacingOccurrences(of: "\u{fffc}", with: "").utf8)
        case .md:
            var blocks = ["# \(book.title) · \(book.author)"]
            for note in book.notes.sorted(by: { ($0.chapterIndex, $0.pageStartOffset ?? 0) < ($1.chapterIndex, $1.pageStartOffset ?? 0) }) {
                let quote = note.selectedText.replacingOccurrences(of: "\n", with: "\n> ")
                blocks.append("## \(note.chapterTitle)\n\n> \(quote)\n\n\(note.displayText)")
            }
            return Data(blocks.joined(separator: "\n\n").utf8)
        case .epub: return epubData(book)
        case .comic, .original: return book.originalData ?? Data()
        }
    }

    static func imageFormat(_ bytes: Data) -> String? {
        if bytes.starts(with: [137,80,78,71]) { return "png" }
        if bytes.starts(with: [255,216]) { return "jpeg" }
        if bytes.starts(with: Data("GIF8".utf8)) { return "gif" }
        if bytes.starts(with: Data("RIFF".utf8)), bytes.dropFirst(8).starts(with: Data("WEBP".utf8)) { return "webp" }
        return nil
    }

    private static func epubData(_ book: BookRecord) -> Data {
        func xml(_ text: String) -> String {
            text.replacingOccurrences(of: #"[\x00-\x08\x0B\x0C\x0E-\x1F\x{FFFE}\x{FFFF}]"#, with: "", options: .regularExpression)
                .replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
        }
        func nonempty(_ text: String, fallback: String) -> String {
            xml(text).trimmingCharacters(in:.whitespacesAndNewlines).isEmpty ? fallback : text
        }
        func optionalMetadata(_ key:String,_ value:String) -> String {
            let escaped = xml(value).trimmingCharacters(in:.whitespacesAndNewlines)
            return escaped.isEmpty ? "" : "<dc:\(key)>\(escaped)</dc:\(key)>"
        }
        func page(_ title: String, _ content: String) -> Data {
            Data("""
            <?xml version="1.0" encoding="utf-8"?>
            <html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops" xml:lang="zh">
            <head><title>\(xml(title))</title></head><body>\(content)</body></html>
            """.utf8)
        }
        var entries = [
            ("mimetype", Data("application/epub+zip".utf8)),
            ("META-INF/container.xml", Data(#"<?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="book.opf" media-type="application/oebps-package+xml"/></rootfiles></container>"#.utf8))
        ]
        var manifest = #"<item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>"#
        var spine = "", links = ""
        if let cover = book.coverData, let ext = imageFormat(cover) {
            entries.append(("cover.\(ext)", cover))
            manifest += "<item id=\"cover\" href=\"cover.\(ext)\" media-type=\"image/\(ext)\" properties=\"cover-image\"/>"
        }
        let archive = book.fileType == .epub ? book.originalData.flatMap { try? ZIPArchive(data: $0) } : nil
        var assets = [String: String]()
        for (i, chapter) in book.chapters.enumerated() {
            let file = "c\(i).xhtml"
            let chapterTitle = nonempty(chapter.title,fallback:"第\(i+1)章")
            let heading = xml(chapterTitle)
            let text = chapter.content.hasPrefix(chapter.title + "\n") ? String(chapter.content.dropFirst(chapter.title.count)) : chapter.content
            var body = ""
            for (j, chunk) in text.components(separatedBy: "\u{fffc}").enumerated() {
                if j > 0, let illustration = chapter.images?[safe: j - 1],
                   let bytes = illustration.data(in: archive), let ext = imageFormat(bytes) {
                    let key = AndroidBookArchive.sha256(bytes)
                    let path = "images/\(key).\(ext)"
                    if assets[key] == nil {
                        assets[key] = path
                        entries.append((path, bytes))
                        manifest += "<item id=\"img\(assets.count)\" href=\"\(path)\" media-type=\"image/\(ext)\"/>"
                    }
                    body += "<p><img src=\"\(path)\" style=\"max-width:100%;height:auto\" alt=\"插图 \(j)\"/></p>"
                }
                body += chunk.split(whereSeparator: \.isNewline).map { "<p>\(xml(String($0)))</p>" }.joined()
            }
            entries.append((file, page(chapterTitle, "<h1>\(heading)</h1>" + body)))
            manifest += "<item id=\"c\(i)\" href=\"\(file)\" media-type=\"application/xhtml+xml\"/>"
            spine += "<itemref idref=\"c\(i)\"/>"
            links += "<li><a href=\"\(file)\">\(heading)</a></li>"
        }
        entries.append(("nav.xhtml", page("目录", "<nav epub:type=\"toc\"><ol>\(links)</ol></nav>")))
        let opf = """
        <?xml version="1.0" encoding="utf-8"?>
        <package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="uid">
        <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
        <dc:identifier id="uid">urn:uuid:\(book.id)</dc:identifier><dc:language>zh</dc:language>
        <dc:title>\(xml(nonempty(book.title,fallback:"未命名作品")))</dc:title>
        \(optionalMetadata("creator",book.author))
        <dc:type>Text</dc:type>
        \(optionalMetadata("description",book.bookDescription))
        <meta property="dcterms:modified">\(ISO8601DateFormatter().string(from: book.updatedAt))</meta>
        </metadata><manifest>\(manifest)</manifest><spine>\(spine)</spine></package>
        """
        entries.append(("book.opf", Data(opf.utf8)))
        return StoredZIP.create(entries: entries)
    }
}
