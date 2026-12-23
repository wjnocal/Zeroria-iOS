import Foundation

enum BookExport: String, CaseIterable, Identifiable {
    case txt, epub, comic, md
    var id: String { rawValue }
    var label: String {
        switch self {
        case .md: "笔记与评论 · Markdown"
        case .comic: "漫画原文件"
        default: rawValue.uppercased()
        }
    }

    static func file(_ book: BookRecord, format: Self) throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let name = book.title.components(separatedBy: CharacterSet(charactersIn: "/\\:\n")).joined(separator: "-")
        let extensionName = format == .comic ? book.comicExtension : format.rawValue
        let url = folder.appendingPathComponent(String(name.prefix(64)) + "." + extensionName)
        if format == .comic, book.originalData?.isEmpty != false {
            throw LibraryError.invalidEPUB("漫画原始压缩包缺失")
        }
        try data(book, format: format).write(to: url, options: .atomic)
        return url
    }

    static func data(_ book: BookRecord, format: Self) -> Data {
        switch format {
        case .txt:
            let header = book.origin.map { "\(book.title)\n\(book.author)\nsource=\($0.sourceName)\nurl=\($0.url)" }
                ?? "《\(book.title)》\n作者：\(book.author)"
            return Data(([header] + book.chapters.map {
                $0.content.hasPrefix($0.title + "\n") ? $0.content : $0.title + "\n\n" + $0.content
            }).joined(separator: "\n\n").utf8)
        case .md:
            var blocks = ["# \(book.title) · \(book.author)"]
            for note in book.notes.sorted(by: { ($0.chapterIndex, $0.pageStartOffset ?? 0) < ($1.chapterIndex, $1.pageStartOffset ?? 0) }) {
                let quote = note.selectedText.replacingOccurrences(of: "\n", with: "\n> ")
                blocks.append("## \(note.chapterTitle)\n\n> \(quote)\n\n\(note.displayText)")
            }
            return Data(blocks.joined(separator: "\n\n").utf8)
        case .epub: return epubData(book)
        case .comic: return book.originalData ?? Data()
        }
    }

    private static func epubData(_ book: BookRecord) -> Data {
        func xml(_ text: String) -> String {
            text.replacingOccurrences(of: #"[\x00-\x08\x0B\x0C\x0E-\x1F]"#, with: "", options: .regularExpression)
                .replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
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
        if let cover = book.coverData {
            let png = cover.starts(with: [137, 80, 78, 71])
            let ext = png ? "png" : "jpeg"
            if png || cover.starts(with: [255, 216]) {
                entries.append(("cover.\(ext)", cover))
                manifest += "<item id=\"cover\" href=\"cover.\(ext)\" media-type=\"image/\(ext)\" properties=\"cover-image\"/>"
            }
        }
        for (i, chapter) in book.chapters.enumerated() {
            let file = "c\(i).xhtml"
            let heading = xml(chapter.title)
            let text = chapter.content.hasPrefix(chapter.title + "\n") ? String(chapter.content.dropFirst(chapter.title.count)) : chapter.content
            let body = text.split(whereSeparator: \.isNewline).map { "<p>\(xml(String($0)))</p>" }.joined()
            entries.append((file, page(chapter.title, "<h1>\(heading)</h1>" + body)))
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
        <dc:title>\(xml(book.title))</dc:title><dc:creator>\(xml(book.author))</dc:creator>
        <dc:description>\(xml(book.bookDescription))</dc:description>
        <meta property="dcterms:modified">\(ISO8601DateFormatter().string(from: book.updatedAt))</meta>
        </metadata><manifest>\(manifest)</manifest><spine>\(spine)</spine></package>
        """
        entries.append(("book.opf", Data(opf.utf8)))
        return StoredZIP.create(entries: entries)
    }
}
