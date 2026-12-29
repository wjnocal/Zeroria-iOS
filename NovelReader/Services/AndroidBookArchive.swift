import Compression
import CryptoKit
import zlib
import Foundation

enum AndroidBookArchiveError: LocalizedError {
    case invalidArchive(String)

    var errorDescription: String? {
        switch self {
        case .invalidArchive(let reason): "Android 书籍同步包无效：\(reason)"
        }
    }
}

struct AndroidBookPayload {
    var chapters: [Chapter]
    var coverData: Data?
    var original: Data?
}

/// Codec for the portable ZIP produced by Android's `BookArchive`.
enum AndroidBookArchive {
    static func create(book: BookRecord) throws -> Data {
        var entries: [(String, Data)] = []
        var chapterMetadata: [[String: Any]] = []

        for (index, chapter) in book.chapters.enumerated() {
            let path = "payload/chapters/\(String(format: "%05d", index)).txt"
            entries.append((path, Data(chapter.content.utf8)))
            chapterMetadata.append(["index": index, "title": chapter.title, "path": path])
        }

        var coverPath = ""
        if let cover = book.coverData, !cover.isEmpty {
            coverPath = "payload/cover/cover.png"
            entries.append((coverPath, cover))
        }
        let originalExtension: String
        let originalData: Data
        switch book.fileType {
        case .epub:
            originalExtension = "epub"
            originalData = book.originalData ?? BookExport.data(book, format: .epub)
        case .comic:
            originalExtension = book.comicExtension
            guard let data = book.originalData, !data.isEmpty else {
                throw AndroidBookArchiveError.invalidArchive("漫画原始压缩包缺失")
            }
            originalData = data
        default:
            originalExtension = "txt"
            originalData = book.originalData ?? BookExport.data(book, format: .txt)
        }
        let original = "payload/original/book.\(originalExtension)"
        entries.append((original, originalData))
        let metadata: [String: Any] = [
            "format": 1,
            "original": original,
            "cover": coverPath,
            "chapters": chapterMetadata
        ]
        let bookJSON = try JSONSerialization.data(withJSONObject: metadata, options: [.sortedKeys])
        entries.append(("book.json", bookJSON))
        return StoredZIP.create(entries: entries)
    }

    static func restore(from data: Data) throws -> AndroidBookPayload {
        let archive = try ReadableZIP(data: data)
        guard let metadataData = try archive.data(for: "book.json"),
              let metadata = try JSONSerialization.jsonObject(with: metadataData) as? [String: Any] else {
            throw AndroidBookArchiveError.invalidArchive("缺少 book.json")
        }
        let chapterItems = metadata["chapters"] as? [[String: Any]] ?? []
        var chapters: [(Int, Chapter)] = []
        for item in chapterItems {
            let index = item["index"] as? Int ?? chapters.count
            let title = item["title"] as? String ?? ""
            guard let path = item["path"] as? String,
                  path.hasPrefix("payload/"),
                  let contentData = try archive.data(for: path),
                  let content = String(data: contentData, encoding: .utf8) else {
                throw AndroidBookArchiveError.invalidArchive("章节文件缺失或编码错误")
            }
            chapters.append((index, Chapter(title: title, content: content)))
        }
        chapters.sort { $0.0 < $1.0 }

        var cover: Data?
        if let coverPath = metadata["cover"] as? String, !coverPath.isEmpty {
            guard coverPath.hasPrefix("payload/") else {
                throw AndroidBookArchiveError.invalidArchive("封面路径不安全")
            }
            cover = try archive.data(for: coverPath)
        }
        guard !chapters.isEmpty else { throw LibraryError.emptyBook }
        let path = metadata["original"] as? String ?? ""
        let original = path.hasPrefix("payload/") ? try archive.data(for: path) : nil
        return AndroidBookPayload(chapters: chapters.map(\.1), coverData: cover, original: original)
    }

    static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

enum StoredZIP {
    private struct CentralEntry {
        var name: Data
        var crc: UInt32
        var size: UInt32
        var localOffset: UInt32
    }

    static func create(entries: [(String, Data)]) -> Data {
        var output = Data()
        var central: [CentralEntry] = []
        for (nameString, payload) in entries {
            let name = Data(nameString.utf8)
            let crc = CRC32.checksum(payload)
            let offset = UInt32(output.count)
            output.appendLE(UInt32(0x04034B50))
            output.appendLE(UInt16(20))
            output.appendLE(UInt16(0x0800))
            output.appendLE(UInt16(0))
            output.appendLE(UInt16(0))
            output.appendLE(UInt16(0))
            output.appendLE(crc)
            output.appendLE(UInt32(payload.count))
            output.appendLE(UInt32(payload.count))
            output.appendLE(UInt16(name.count))
            output.appendLE(UInt16(0))
            output.append(name)
            output.append(payload)
            central.append(CentralEntry(name: name, crc: crc, size: UInt32(payload.count), localOffset: offset))
        }

        let centralOffset = UInt32(output.count)
        for item in central {
            output.appendLE(UInt32(0x02014B50))
            output.appendLE(UInt16(20))
            output.appendLE(UInt16(20))
            output.appendLE(UInt16(0x0800))
            output.appendLE(UInt16(0))
            output.appendLE(UInt16(0))
            output.appendLE(UInt16(0))
            output.appendLE(item.crc)
            output.appendLE(item.size)
            output.appendLE(item.size)
            output.appendLE(UInt16(item.name.count))
            output.appendLE(UInt16(0))
            output.appendLE(UInt16(0))
            output.appendLE(UInt16(0))
            output.appendLE(UInt16(0))
            output.appendLE(UInt32(0))
            output.appendLE(item.localOffset)
            output.append(item.name)
        }
        let centralSize = UInt32(output.count) - centralOffset
        output.appendLE(UInt32(0x06054B50))
        output.appendLE(UInt16(0))
        output.appendLE(UInt16(0))
        output.appendLE(UInt16(central.count))
        output.appendLE(UInt16(central.count))
        output.appendLE(centralSize)
        output.appendLE(centralOffset)
        output.appendLE(UInt16(0))
        return output
    }
}

private struct ReadableZIP {
    private struct Entry {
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
            throw AndroidBookArchiveError.invalidArchive("ZIP 目录损坏")
        }
        let count = Int(Self.uint16(data, endOffset + 10))
        var cursor = Int(Self.uint32(data, endOffset + 16))
        var parsed: [String: Entry] = [:]
        for _ in 0..<count {
            guard cursor + 46 <= data.count, Self.uint32(data, cursor) == 0x02014B50 else {
                throw AndroidBookArchiveError.invalidArchive("ZIP 中央目录不完整")
            }
            let nameLength = Int(Self.uint16(data, cursor + 28))
            let extraLength = Int(Self.uint16(data, cursor + 30))
            let commentLength = Int(Self.uint16(data, cursor + 32))
            let recordLength = 46 + nameLength + extraLength + commentLength
            guard cursor + recordLength <= data.count else {
                throw AndroidBookArchiveError.invalidArchive("ZIP 条目越界")
            }
            let nameData = data.subdata(in: (cursor + 46)..<(cursor + 46 + nameLength))
            if let name = String(data: nameData, encoding: .utf8) {
                parsed[name] = Entry(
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
            throw AndroidBookArchiveError.invalidArchive("ZIP 本地条目损坏")
        }
        let start = offset + 30 + Int(Self.uint16(source, offset + 26)) + Int(Self.uint16(source, offset + 28))
        let end = start + entry.compressedSize
        guard start >= 0, end <= source.count else {
            throw AndroidBookArchiveError.invalidArchive("ZIP 数据越界")
        }
        let compressed = source.subdata(in: start..<end)
        if entry.compressionMethod == 0 { return compressed }
        guard entry.compressionMethod == 8 else {
            throw AndroidBookArchiveError.invalidArchive("不支持压缩方式 \(entry.compressionMethod)")
        }
        guard entry.uncompressedSize > 0 else { return Data() }
        guard !compressed.isEmpty, entry.uncompressedSize <= 256 * 1024 * 1024 else { throw AndroidBookArchiveError.invalidArchive("文件大小异常") }
        var output = Data(count: entry.uncompressedSize)
        let decoded = output.withUnsafeMutableBytes { destination in
            compressed.withUnsafeBytes { input in
                compression_decode_buffer(
                    destination.bindMemory(to: UInt8.self).baseAddress!, entry.uncompressedSize,
                    input.bindMemory(to: UInt8.self).baseAddress!, entry.compressedSize,
                    nil, COMPRESSION_ZLIB
                )
            }
        }
        guard decoded == entry.uncompressedSize else { throw AndroidBookArchiveError.invalidArchive("DEFLATE 解压失败") }
        output.count = decoded
        return output
    }

    private static func findSignature(_ signature: UInt32, in data: Data) -> Int? {
        guard data.count >= 4 else { return nil }
        let lower = max(0, data.count - 65_557)
        var index = data.count - 4
        while index >= lower {
            if uint32(data, index) == signature { return index }
            if index == 0 { break }
            index -= 1
        }
        return nil
    }

    private static func uint16(_ data: Data, _ offset: Int) -> UInt16 {
        UInt16(data[offset]) | UInt16(data[offset + 1]) << 8
    }

    private static func uint32(_ data: Data, _ offset: Int) -> UInt32 {
        UInt32(data[offset]) | UInt32(data[offset + 1]) << 8 | UInt32(data[offset + 2]) << 16 | UInt32(data[offset + 3]) << 24
    }
}

enum CRC32 {
    static func checksum(_ data: Data) -> UInt32 {
        data.withUnsafeBytes { (buffer: UnsafeRawBufferPointer) in
            UInt32(crc32_z(0, buffer.bindMemory(to: UInt8.self).baseAddress, buffer.count))
        }
    }
}

private extension Data {
    mutating func appendLE<T: FixedWidthInteger>(_ value: T) {
        var little = value.littleEndian
        Swift.withUnsafeBytes(of: &little) { append(contentsOf: $0) }
    }
}

extension StoredZIP {
    /// Copy one page at a time. The returned mapping owns the temporary file's
    /// contents until LibraryDisk has written the permanent private copy.
    static func comicFolder(_ urls: [URL]) throws -> Data {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data().write(to: url, options: .withoutOverwriting)
        defer { try? FileManager.default.removeItem(at: url) }
        let output = try FileHandle(forWritingTo: url)
        defer { try? output.close() }
        var central = Data(), total = 0, count = 0, offset = 0
        for source in urls {
            try Task.checkCancellation()
            let props = try source.resourceValues(forKeys: [.fileSizeKey, .isSymbolicLinkKey, .isRegularFileKey])
            guard props.isRegularFile == true, props.isSymbolicLink != true, let length = props.fileSize, length > 0 else { continue }
            guard length <= ComicLimits.image else { throw LibraryError.invalidEPUB("单个文件超过 40 MiB") }
            let stream = try FileHandle(forReadingFrom: source)
            defer { try? stream.close() }
            guard let payload = try stream.read(upToCount: length + 1), payload.count == length else {
                throw LibraryError.invalidEPUB("导入期间文件发生变化")
            }
            guard let ext = ComicParser.imageExtension(payload) else { continue }
            count += 1
            try ComicLimits.add(length, count: count, total: &total)
            let name = Data(String(format: "%05d.", count).appending(ext).utf8)
            var common = Data()
            common.appendLE(UInt16(20))
            common.appendLE(UInt16(0x0800))
            common.append(Data(count: 6))
            common.appendLE(CRC32.checksum(payload))
            common.appendLE(UInt32(length))
            common.appendLE(UInt32(length))
            common.appendLE(UInt16(name.count))
            common.appendLE(UInt16(0))
            var header = Data()
            header.appendLE(UInt32(0x04034B50))
            header.append(common)
            header.append(name)
            central.appendLE(UInt32(0x02014B50))
            central.appendLE(UInt16(20))
            central.append(common)
            central.append(Data(count: 10))
            central.appendLE(UInt32(offset))
            central.append(name)
            try output.write(contentsOf: header)
            try output.write(contentsOf: payload)
            offset += header.count + length
        }
        guard count > 0 else { throw LibraryError.invalidEPUB("文件夹里没有可读图片") }
        let size = central.count
        central.appendLE(UInt32(0x06054B50))
        central.appendLE(UInt32(0))
        central.appendLE(UInt16(count))
        central.appendLE(UInt16(count))
        central.appendLE(UInt32(size))
        central.appendLE(UInt32(offset))
        central.appendLE(UInt16(0))
        try output.write(contentsOf: central)
        try output.synchronize()
        return try Data(contentsOf: url, options: .alwaysMapped)
    }
}
