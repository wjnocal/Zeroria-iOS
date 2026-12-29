import Compression
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum EPUBParser {
    private struct ManifestItem {
        var id: String
        var href: String
        var mediaType: String
        var properties: String
    }

    static func parse(data: Data, fallbackTitle: String) throws -> BookRecord {
        let archive = try ZIPArchive(data: data)
        guard let containerData = try archive.data(for: "META-INF/container.xml"),
              let container = decodeText(containerData),
              let opfPath = firstCapture(#"full-path\s*=\s*["']([^"']+)["']"#, in: container) else {
            throw LibraryError.invalidEPUB("缺少 META-INF/container.xml 或 OPF 路径")
        }
        guard let opfData = try archive.data(for: opfPath), let opf = decodeText(opfData) else {
            throw LibraryError.invalidEPUB("无法读取书籍清单")
        }

        let basePath = parentPath(of: opfPath)
        let title = cleanMetadata(firstCapture(#"<(?:\w+:)?title\b[^>]*>(.*?)</(?:\w+:)?title>"#, in: opf)) ?? fallbackTitle
        let author = cleanMetadata(firstCapture(#"<(?:\w+:)?creator\b[^>]*>(.*?)</(?:\w+:)?creator>"#, in: opf)) ?? "本地 EPUB"
        let description = cleanMetadata(firstCapture(#"<(?:\w+:)?description\b[^>]*>(.*?)</(?:\w+:)?description>"#, in: opf)) ?? ""

        let items = manifestItems(from: opf)
        let manifest = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let spineIDs = captures(#"<itemref\b[^>]*\bidref\s*=\s*["']([^"']+)["'][^>]*>"#, in: opf)
        var chapters: [Chapter] = []

        // Match Android's spine order and distinguish an illustrated novel from a comic.
        var pages = [Chapter]()
        var firstImage: String?
        var illustrated = 0, prose = 0, imageCount = 0
        var imageBytes = 0
        var textBytes = 0
        guard spineIDs.count <= 50_000 else { throw LibraryError.invalidEPUB("目录条目过多") }
        for (index, id) in spineIDs.enumerated() {
            guard let item = manifest[id] else { continue }
            let itemPath = normalizedPath(basePath + item.href)
            var images = [String]()
            if ComicParser.isImage(itemPath) && archive.contains(itemPath) {
                images.append(itemPath)
            } else if item.mediaType.contains("html") || item.mediaType.contains("svg") {
                textBytes += archive.size(of: itemPath)
                guard textBytes <= 256 * 1024 * 1024 else { throw LibraryError.invalidEPUB("正文过大") }
                guard let chapterData = try archive.data(for: itemPath), let html = decodeText(chapterData) else { continue }
                let tags = try NSRegularExpression(pattern: #"<(?:img|(?:\w+:)?image|object)\b[^>]*>"#, options: .caseInsensitive)
                let marked = NSMutableString(string: html)
                var positions = [NSRange]()
                for match in tags.matches(in: html, range: NSRange(location: 0, length: marked.length)) {
                    let tag = marked.substring(with: match.range)
                    guard let ref = ["src", "xlink:href", "href", "data"].compactMap({ attribute($0, in: tag) }).first,
                          !ref.contains(":"), !ref.hasPrefix("//"),
                          let raw = ref.components(separatedBy: CharacterSet(charactersIn: "?#")).first, !raw.isEmpty else { continue }
                    let decoded = raw.removingPercentEncoding ?? raw
                    let path = normalizedPath((decoded.hasPrefix("/") ? "" : parentPath(of: itemPath)) + decoded)
                    if ComicParser.isImage(path), archive.contains(path) {
                        images.append(path)
                        positions.append(match.range)
                    }
                }
                for range in positions.reversed() { marked.replaceCharacters(in: range, with: "\n\u{fffc}\n") }
                var content = htmlToText(marked as String)
                if !content.isEmpty {
                    let heading = cleanMetadata(firstCapture(#"<title\b[^>]*>(.*?)</title>"#, in: html))
                        ?? firstHeading(in: html) ?? "第 \(index + 1) 章"
                    if content.hasPrefix(heading + "\n") {
                        content = String(content.dropFirst(heading.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                    }
                    let plain = content.replacingOccurrences(of: "\u{fffc}", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
                    if !plain.isEmpty || !images.isEmpty {
                        chapters.append(Chapter(title: heading, content: content,
                                                images: images.isEmpty ? nil : images.map { ChapterImage(path: $0) }))
                    }
                    content = plain
                    if content.utf16.count > 180 { prose += 1 }
                    if !content.isEmpty, content != heading, Int(content) == nil {
                        pages.append(Chapter(title: heading, content: "text:" + content))
                    }
                }
            }
            if !images.isEmpty { illustrated += 1 }
            for path in images {
                if firstImage == nil { firstImage = path }
                imageCount += 1
                try ComicLimits.add(archive.size(of: path), count: imageCount, total: &imageBytes)
                pages.append(Chapter(title: "第 \(pages.count + 1) 页", content: "image:" + path))
            }
        }
        let imageLed = imageCount >= 2 && imageCount > prose * 3
            && (illustrated >= chapters.count || imageCount >= chapters.count * 2)
        let onlyImages = !chapters.contains { !$0.content.replacingOccurrences(of: "\u{fffc}", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        let comic = imageCount > 0 && (onlyImages || (imageLed && !opf.contains("<dc:type>Text</dc:type>")))
        if comic { chapters = pages }
        guard !chapters.isEmpty else { throw LibraryError.invalidEPUB("没有找到可阅读的章节") }

        var coverData: Data?
        if let coverItem = items.first(where: { $0.properties.contains("cover-image") })
            ?? items.first(where: { $0.id.lowercased().contains("cover") && $0.mediaType.hasPrefix("image/") }) {
            coverData = try archive.data(for: normalizedPath(basePath + coverItem.href))
        }

        if comic, coverData == nil, let firstImage { coverData = try archive.data(for: firstImage) }
        return BookRecord(
            title: title,
            author: author,
            fileType: comic ? .comic : .epub,
            bookDescription: description,
            coverData: coverData,
            chapters: chapters, originalData: data, originalExtension: "epub"
        )
    }

    private static func manifestItems(from opf: String) -> [ManifestItem] {
        guard let regex = try? NSRegularExpression(pattern: #"<item\b([^>]*)/?>"#, options: [.caseInsensitive]) else { return [] }
        let range = NSRange(opf.startIndex..<opf.endIndex, in: opf)
        return regex.matches(in: opf, range: range).compactMap { match in
            guard let attributesRange = Range(match.range(at: 1), in: opf) else { return nil }
            let attributes = String(opf[attributesRange])
            guard let id = attribute("id", in: attributes), let href = attribute("href", in: attributes) else { return nil }
            return ManifestItem(
                id: id,
                href: href.removingPercentEncoding ?? href,
                mediaType: attribute("media-type", in: attributes) ?? "",
                properties: attribute("properties", in: attributes) ?? ""
            )
        }
    }

    private static func attribute(_ name: String, in text: String) -> String? {
        firstCapture("\\b\(NSRegularExpression.escapedPattern(for: name))\\s*=\\s*[\"']([^\"']+)[\"']", in: text)
    }

    private static func firstHeading(in html: String) -> String? {
        cleanMetadata(firstCapture(#"<h[1-6]\b[^>]*>(.*?)</h[1-6]>"#, in: html))
    }

    private static func htmlToText(_ html: String) -> String {
        var value = replacing(#"<head\b[\s\S]*?</head>"#, in: html, with: "")
        value = replacing(#"<script\b[\s\S]*?</script>"#, in: value, with: "")
        value = replacing(#"<style\b[\s\S]*?</style>"#, in: value, with: "")
        value = replacing(#"<br\s*/?>"#, in: value, with: "\n")
        value = replacing(#"</(?:p|div|section|article|blockquote|li|h[1-6]|tr)>"#, in: value, with: "\n\n")
        value = replacing(#"<[^>]+>"#, in: value, with: "")
        value = decodeHTMLEntities(value)
        value = value.replacingOccurrences(of: "\r", with: "")

        let lines = value.components(separatedBy: "\n").map {
            $0.replacingOccurrences(of: #"[\t ]+"#, with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespaces)
        }
        var result: [String] = []
        for line in lines {
            if line.isEmpty {
                if result.last?.isEmpty == false { result.append("") }
            } else {
                result.append(line)
            }
        }
        return result.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func decodeHTMLEntities(_ text: String) -> String {
        var value = text
        let named = ["&nbsp;": " ", "&amp;": "&", "&lt;": "<", "&gt;": ">", "&quot;": "\"", "&apos;": "'"]
        for (entity, replacement) in named { value = value.replacingOccurrences(of: entity, with: replacement) }

        guard let regex = try? NSRegularExpression(pattern: #"&#(x?[0-9A-Fa-f]+);"#) else { return value }
        let matches = regex.matches(in: value, range: NSRange(value.startIndex..<value.endIndex, in: value)).reversed()
        for match in matches {
            guard let fullRange = Range(match.range, in: value), let numberRange = Range(match.range(at: 1), in: value) else { continue }
            let token = String(value[numberRange])
            let number = token.lowercased().hasPrefix("x")
                ? UInt32(token.dropFirst(), radix: 16)
                : UInt32(token, radix: 10)
            if let number, let scalar = UnicodeScalar(number) {
                value.replaceSubrange(fullRange, with: String(Character(scalar)))
            }
        }
        return value
    }

    private static func cleanMetadata(_ value: String?) -> String? {
        guard let value else { return nil }
        let cleaned = decodeHTMLEntities(replacing(#"<[^>]+>"#, in: value, with: ""))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? nil : cleaned
    }

    private static func decodeText(_ data: Data) -> String? {
        String(data: data, encoding: .utf8)
            ?? String(data: data, encoding: .utf16)
            ?? String(data: data, encoding: .isoLatin1)
    }

    private static func parentPath(of path: String) -> String {
        guard let slash = path.lastIndex(of: "/") else { return "" }
        return String(path[...slash])
    }

    private static func normalizedPath(_ path: String) -> String {
        var components: [String] = []
        for component in path.split(separator: "/").map(String.init) {
            switch component {
            case ".", "": continue
            case "..": if !components.isEmpty { components.removeLast() }
            default: components.append(component)
            }
        }
        return components.joined(separator: "/")
    }

    private static func firstCapture(_ pattern: String, in text: String) -> String? {
        captures(pattern, in: text).first
    }

    private static func captures(_ pattern: String, in text: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]) else { return [] }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.matches(in: text, range: range).compactMap { match in
            guard match.numberOfRanges > 1, let capture = Range(match.range(at: 1), in: text) else { return nil }
            return String(text[capture])
        }
    }

    private static func replacing(_ pattern: String, in text: String, with replacement: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return text }
        return regex.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..<text.endIndex, in: text), withTemplate: replacement)
    }
}

enum ComicLimits {
    static let pages = 5_000
    static let image = 40 * 1024 * 1024
    static let archive = 2 * 1024 * 1024 * 1024
    static func add(_ length: Int, count: Int, total: inout Int) throws {
        guard count <= pages else { throw LibraryError.invalidEPUB("漫画超过 5000 页") }
        guard (0...image).contains(length) else { throw LibraryError.invalidEPUB("单张图片超过 40 MiB") }
        guard total <= archive - length else { throw LibraryError.invalidEPUB("图片总大小超过 2 GiB") }
        total += length
    }
}

enum ComicParser {
    private static let extensions = Set(["jpg", "jpeg", "png", "gif", "webp", "heic", "heif", "bmp", "avif"])

    static func isImage(_ path: String) -> Bool {
        extensions.contains((path.lowercased() as NSString).pathExtension)
    }

    static func parse(data: Data, fallbackTitle: String) throws -> BookRecord {
        let archive = try ZIPArchive(data: data)
        let paths = archive.paths().filter { path in
            !path.hasSuffix("/") && !path.split(separator: "/").contains { $0.hasPrefix(".") || $0.lowercased() == "__macosx" }
        }.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        var total = 0, examined = 0
        var valid: [String] = []
        for path in paths {
            try Task.checkCancellation()
            let length = archive.size(of: path)
            guard length > 0 else { continue }
            // Bound the bytes expanded for non-image sidecars, too.
            guard length <= ComicLimits.image, examined <= ComicLimits.archive + 8 * 1024 * 1024 - length else {
                throw LibraryError.invalidEPUB("图片或附加文件超出大小限制")
            }
            examined += length
            guard let bytes = try archive.data(for: path), imageExtension(bytes) != nil else { continue }
            try ComicLimits.add(length, count: valid.count + 1, total: &total)
            valid.append(path)
        }
        guard !valid.isEmpty else { throw LibraryError.invalidEPUB("漫画压缩包中的图片无法读取") }
        let cover = try archive.data(for: valid[0])
        let chapters = valid.enumerated().map { index, path in
            Chapter(title: "第 \(index + 1) 页", content: "image:\(path)")
        }
        return BookRecord(title: fallbackTitle, author: "本地漫画", fileType: .comic,
                          bookDescription: "图片漫画 · 共 \(chapters.count) 页", coverData: cover, chapters: chapters, originalData: data)
    }

    static func pageImage(from data: Data, reference: String) -> CGImage? {
        guard reference.hasPrefix("image:"), let archive = try? ZIPArchive(data: data),
              let bytes = try? archive.data(for: String(reference.dropFirst(6))) else { return nil }
        return thumbnail(bytes, pixels: 4096)
    }

    static func thumbnail(_ bytes: Data, pixels: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(bytes as CFData, nil) else { return nil }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                        kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceThumbnailMaxPixelSize: pixels]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}

struct ZIPArchive {
    private struct Entry {
        var checksum: UInt32
        var compressionMethod: UInt16
        var compressedSize: Int
        var uncompressedSize: Int
        var localHeaderOffset: Int
    }

    private let source: Data
    private let entries: [String: Entry]

    init(data: Data) throws {
        source = data
        guard let endOffset = Self.findSignature(0x06054B50, in: data), endOffset + 22 <= data.count else {
            throw LibraryError.invalidEPUB("ZIP 目录损坏")
        }
        let entryCount = Int(Self.uint16(data, endOffset + 10))
        var cursor = Int(Self.uint32(data, endOffset + 16))
        var parsed: [String: Entry] = [:]

        for _ in 0..<entryCount {
            guard cursor + 46 <= data.count, Self.uint32(data, cursor) == 0x02014B50 else {
                throw LibraryError.invalidEPUB("ZIP 中央目录不完整")
            }
            let nameLength = Int(Self.uint16(data, cursor + 28))
            let extraLength = Int(Self.uint16(data, cursor + 30))
            let commentLength = Int(Self.uint16(data, cursor + 32))
            let recordLength = 46 + nameLength + extraLength + commentLength
            guard cursor + recordLength <= data.count else { throw LibraryError.invalidEPUB("ZIP 条目越界") }
            let nameData = data.subdata(in: (cursor + 46)..<(cursor + 46 + nameLength))
            if let name = String(data: nameData, encoding: .utf8) {
                guard parsed[name] == nil, !name.contains("\0"), Self.uint16(data, cursor + 8) & 1 == 0 else {
                    throw LibraryError.invalidEPUB("ZIP 条目重复或已加密")
                }
                parsed[name] = Entry(
                    checksum: Self.uint32(data, cursor + 16),
                    compressionMethod: Self.uint16(data, cursor + 10),
                    compressedSize: Int(Self.uint32(data, cursor + 20)),
                    uncompressedSize: Int(Self.uint32(data, cursor + 24)),
                    localHeaderOffset: Int(Self.uint32(data, cursor + 42))
                )
            }
            cursor += recordLength
        }
        entries = parsed
    }

    func data(for path: String) throws -> Data? {
        guard let entry = entries[path] else { return nil }
        let offset = entry.localHeaderOffset
        guard offset + 30 <= source.count, Self.uint32(source, offset) == 0x04034B50 else {
            throw LibraryError.invalidEPUB("ZIP 本地条目损坏")
        }
        let nameLength = Int(Self.uint16(source, offset + 26))
        let extraLength = Int(Self.uint16(source, offset + 28))
        let payloadStart = offset + 30 + nameLength + extraLength
        let payloadEnd = payloadStart + entry.compressedSize
        guard payloadStart >= 0, payloadEnd <= source.count else { throw LibraryError.invalidEPUB("ZIP 数据越界") }
        guard max(entry.compressedSize, entry.uncompressedSize) <= 128 * 1024 * 1024 else { throw LibraryError.invalidEPUB("单个文件过大") }
        let compressed = source.subdata(in: payloadStart..<payloadEnd)

        switch entry.compressionMethod {
        case 0:
            guard compressed.count == entry.uncompressedSize, CRC32.checksum(compressed) == entry.checksum else {
                throw LibraryError.invalidEPUB("ZIP 条目校验失败")
            }
            return compressed
        case 8:
            guard entry.uncompressedSize > 0 else { return Data() }
            guard !compressed.isEmpty else { throw LibraryError.invalidEPUB("压缩内容为空") }
            var output = Data(count: entry.uncompressedSize)
            let decodedSize = output.withUnsafeMutableBytes { destination in
                compressed.withUnsafeBytes { input in
                    compression_decode_buffer(
                        destination.bindMemory(to: UInt8.self).baseAddress!,
                        entry.uncompressedSize,
                        input.bindMemory(to: UInt8.self).baseAddress!,
                        entry.compressedSize,
                        nil,
                        COMPRESSION_ZLIB
                    )
                }
            }
            guard decodedSize == entry.uncompressedSize, CRC32.checksum(output) == entry.checksum else { throw LibraryError.invalidEPUB("不支持的压缩数据") }
            output.count = decodedSize
            return output
        default:
            throw LibraryError.invalidEPUB("不支持 ZIP 压缩方式 \(entry.compressionMethod)")
        }
    }

    func size(of path: String) -> Int { entries[path]?.uncompressedSize ?? 0 }
    func contains(_ path: String) -> Bool { entries[path] != nil }
    func paths() -> [String] { Array(entries.keys) }

    private static func findSignature(_ signature: UInt32, in data: Data) -> Int? {
        guard data.count >= 4 else { return nil }
        let lowerBound = max(0, data.count - 65_557)
        var index = data.count - 4
        while index >= lowerBound {
            if uint32(data, index) == signature { return index }
            if index == 0 { break }
            index -= 1
        }
        return nil
    }

    private static func uint16(_ data: Data, _ offset: Int) -> UInt16 {
        UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
    }

    private static func uint32(_ data: Data, _ offset: Int) -> UInt32 {
        UInt32(data[offset])
            | (UInt32(data[offset + 1]) << 8)
            | (UInt32(data[offset + 2]) << 16)
            | (UInt32(data[offset + 3]) << 24)
    }
}

extension ComicParser {
    static func imageExtension(_ data: Data) -> String? {
        guard !data.isEmpty, data.count <= ComicLimits.image,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let uti = CGImageSourceGetType(source) as String?,
              let type = UTType(uti), type.conforms(to: .image),
              let ext = type.preferredFilenameExtension, extensions.contains(ext.lowercased()),
              CGImageSourceGetCount(source) > 0, CGImageSourceGetStatus(source) == .statusComplete,
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int,
              (1...100_000).contains(w), (1...100_000).contains(h), w * h <= 200_000_000 else { return nil }
        return ext
    }

    static func folder(_ root: URL) throws -> BookRecord {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .isDirectoryKey]
        guard try root.resourceValues(forKeys: keys).isSymbolicLink != true else { throw LibraryError.unsupportedFile }
        var failure: Error?
        guard let walk = FileManager.default.enumerator(at: root, includingPropertiesForKeys: Array(keys),
                    options: [.skipsHiddenFiles, .skipsPackageDescendants], errorHandler: { _, error in
            failure = error
            return false
        }) else { throw LibraryError.unsupportedFile }
        var files = [URL]()
        for case let url as URL in walk {
            try Task.checkCancellation()
            let attrs = try url.resourceValues(forKeys: keys)
            if attrs.isSymbolicLink == true || url.lastPathComponent.lowercased() == "__macosx" {
                walk.skipDescendants()
                continue
            }
            guard attrs.isRegularFile == true else { continue }
            guard files.count < 10_000 else { throw LibraryError.invalidEPUB("文件夹项目过多，请按卷导入") }
            files.append(url)
        }
        if let failure { throw failure }
        files.sort { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        let data = try StoredZIP.comicFolder(files)
        var book = try parse(data: data, fallbackTitle: root.lastPathComponent)
        book.originalExtension = "cbz"
        return book
    }
}
