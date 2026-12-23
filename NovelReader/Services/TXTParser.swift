import CoreFoundation
import Foundation

enum ChapterSplit: Int, CaseIterable, Sendable {
    // Values are shared with Android's chapterSplitMode in the WebDAV manifest.
    case automatic = 0, chinese, arabic, numbered, english, section, volume, prologue

    var label: String {
        switch self {
        case .automatic: "自动识别"
        case .chinese: "第一章"
        case .arabic: "第1章"
        case .numbered: "1、标题"
        case .english: "Chapter 1"
        case .section: "第一节 / 第1节"
        case .volume: "第一卷 / 第1卷"
        case .prologue: "序章 / 楔子 / 后记"
        }
    }

    var pattern: String {
        let prefix: String
        let number = #"第[\d一二三四五六七八九十百千万零〇两]+"#
        switch self {
        case .automatic: prefix = number + #"[章节節卷回部篇話话]|chapter[ \t]+\d+\b"#
        case .chinese: prefix = "第[一二三四五六七八九十百千万零〇两]+章"
        case .arabic: prefix = #"第\d+章"#
        case .numbered: prefix = #"\d+、"#
        case .english: prefix = #"(?:chapter|chap|ch)[. \t]*\d+"#
        case .section: prefix = number + "[节節]"
        case .volume: prefix = number + "卷"
        case .prologue: prefix = "序章|序言|楔子|引子|正文|番外|后记|後記"
        }
        return #"(?im)^[\t 　]*((?:"# + prefix + #")[^\r\n]{0,90})[\t 　]*$"#
    }
}

enum TXTParser {
    static func androidSource(in data: Data) -> (name: String, url: String)? {
        let head = String(decoding: data.prefix(4096), as: UTF8.self).replacingOccurrences(of: "\r", with: "")
        guard let match = head.firstMatch(of: /^[^\n]+\n[^\n]*\nsource=([^\n]+)\nurl=(https?:\/\/[^\n]+)\n/) else { return nil }
        return (String(match.1), String(match.2))
    }

    static func parse(data: Data, fallbackTitle: String, split: ChapterSplit = .automatic) throws -> BookRecord {
        var text = try decode(data)
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        guard !text.isEmpty else { throw LibraryError.emptyBook }

        var title = fallbackTitle, author = "本地 TXT", description = ""
        if let source = androidSource(in: data), let end = text.range(of: "\n\n") {
            let header = text[..<end.lowerBound].components(separatedBy: "\n")
            title = header[0]
            author = header[1]
            description = "来源：\(source.name)\n\(source.url)"
            text.removeSubrange(..<end.upperBound)
        } else if let header = text.firstMatch(of: /^《([^\n]+)》\n作者[：:]([^\n]+)(?:\n(来源：[^\n]+\nhttps?:\/\/[^\n]+))?\n\n/) {
            title = String(header.1)
            author = String(header.2)
            description = String(header.3 ?? "")
            text.removeSubrange(header.range)
        }
        let expression = try NSRegularExpression(pattern: split.pattern)
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        let matches = expression.matches(in: text, range: range)
        var chapters: [Chapter] = []

        if matches.isEmpty {
            chapters = [Chapter(title: title, content: text)]
        } else {
            if let first = matches.first,
               let headingRange = Range(first.range, in: text),
               text.startIndex < headingRange.lowerBound {
                let preface = String(text[text.startIndex..<headingRange.lowerBound])
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !preface.isEmpty {
                    chapters.append(Chapter(title: "序章", content: preface))
                }
            }

            for (index, match) in matches.enumerated() {
                guard let titleRange = Range(match.range(at: 1), in: text),
                      let fullRange = Range(match.range, in: text) else { continue }
                let contentEnd: String.Index
                if matches.indices.contains(index + 1),
                   let nextRange = Range(matches[index + 1].range, in: text) {
                    contentEnd = nextRange.lowerBound
                } else {
                    contentEnd = text.endIndex
                }
                let title = String(text[titleRange]).trimmingCharacters(in: .whitespacesAndNewlines)
                let content = String(text[fullRange.upperBound..<contentEnd])
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                chapters.append(Chapter(title: title, content: content.isEmpty ? title : content))
            }
        }

        return BookRecord(
            title: title,
            author: author,
            fileType: .txt,
            bookDescription: description,
            chapters: chapters.flatMap(splitLongText)
        )
    }

    static func resplit(_ book: BookRecord, using mode: ChapterSplit) throws -> BookRecord {
        guard book.fileType == .txt, let data = book.originalData, book.pendingDownloadID == nil,
              book.origin == nil, book.remoteFileType?.hasPrefix("online-") != true else { throw LibraryError.unsupportedFile }
        let chapters = try parse(data: data, fallbackTitle: book.title, split: mode).chapters
        let source = try decode(data).replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n") as NSString
        // Locate the same body text in both layouts before moving progress and annotations.
        func starts(_ list: [Chapter]) throws -> [Int] {
            var cursor = 0
            return try list.map { chapter in
                let range = source.range(of: chapter.content, options: .literal,
                                         range: NSRange(location: cursor, length: source.length - cursor))
                guard range.location != NSNotFound else { throw LibraryError.splitMismatch }
                cursor = NSMaxRange(range)
                return range.location
            }
        }
        let old = try starts(book.chapters), new = try starts(chapters)
        func locate(_ index: Int, _ offset: Int?) -> (Int, Int) {
            let absolute = (old.indices.contains(index) ? old[index] : 0) + min(source.length, max(0, offset ?? 0))
            let target = new.lastIndex { $0 <= absolute } ?? 0
            return (target, min(chapters[target].content.utf16.count, max(0, absolute - new[target])))
        }
        var copy = book
        copy.chapters = chapters
        copy.chapterSplitMode = mode.rawValue
        copy.syncContentHash = nil
        let progress = locate(book.currentChapterIndex, book.currentPageStartOffset)
        copy.currentChapterIndex = progress.0
        copy.currentPageStartOffset = progress.1
        copy.currentPageIndex = 0
        copy.scrollY = nil
        for i in copy.bookmarks.indices {
            let mark = book.bookmarks[i]
            let (chapter, offset) = locate(mark.chapterIndex, mark.pageStartOffset)
            copy.bookmarks[i].chapterIndex = chapter
            copy.bookmarks[i].chapterTitle = chapters[chapter].title
            copy.bookmarks[i].pageIndex = 0
            copy.bookmarks[i].pageStartOffset = offset
            copy.bookmarks[i].updatedAt = Date()
        }
        for i in copy.notes.indices {
            let note = book.notes[i]
            let (chapter, offset) = locate(note.chapterIndex, note.pageStartOffset)
            copy.notes[i].chapterIndex = chapter
            copy.notes[i].chapterTitle = chapters[chapter].title
            copy.notes[i].pageIndex = 0
            copy.notes[i].pageStartOffset = offset
            copy.notes[i].updatedAt = Date()
        }
        return copy
    }

    // Bound the amount of text that needs to be paginated at once for unstructured TXT.
    private static func splitLongText(_ chapter: Chapter) -> [Chapter] {
        guard chapter.content.utf8.count > 24_000 else { return [chapter] }
        var rest = chapter.content[...]
        var output = [Chapter]()
        while let end = rest.index(rest.startIndex, offsetBy: 12_000, limitedBy: rest.endIndex), end != rest.endIndex {
            let cut = rest[..<end].suffix(3000).lastIndex(where: { "\n。！？".contains($0) }).map { rest.index(after: $0) } ?? end
            output.append(Chapter(title: "\(chapter.title) · \(output.count + 1)", content: String(rest[..<cut])))
            rest = rest[cut...]
        }
        if output.isEmpty { return [chapter] }
        output.append(Chapter(title: "\(chapter.title) · \(output.count + 1)", content: String(rest)))
        return output
    }

    private static func decode(_ data: Data) throws -> String {
        let gb18030 = String.Encoding(
            rawValue: CFStringConvertEncodingToNSStringEncoding(
                CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
            )
        )
        let big5 = String.Encoding(
            rawValue: CFStringConvertEncodingToNSStringEncoding(
                CFStringEncoding(CFStringEncodings.big5.rawValue)
            )
        )
        if data.starts(with: [0xff,0xfe,0,0]) || data.starts(with: [0,0,0xfe,0xff]),
           let value = String(data: data, encoding: .utf32) { return value }
        if data.starts(with: [0xfe,0xff]) || data.starts(with: [0xff,0xfe]),
           let value = String(data: data, encoding: .utf16) { return value }
        if let value = String(data: data, encoding: .utf8) {
            return value.hasPrefix("\u{FEFF}") ? String(value.dropFirst()) : value
        }
        let candidates = [gb18030, big5].compactMap { String(data: data, encoding: $0) }
        if let decoded = candidates.max(by: { score($0) < score($1) }) { return decoded }
        if let value = String(data: data, encoding: .isoLatin1) { return value }
        throw CocoaError(.fileReadInapplicableStringEncoding)
    }
    private static func score(_ string: String) -> Int {
        let frequent = Set("的了一是我不在人有他这這为為之来來上个個们們到说說时時和道也她要就会會那你着著第一二三四五六七八九十章回卷，。！？、：「」“”")
        return string.prefix(6000).reduce(0) { $0 + (frequent.contains($1) ? 1 : 0) }
    }
}
