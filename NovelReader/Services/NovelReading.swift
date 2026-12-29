import Foundation

struct DownloadTextOptions: Codable, Hashable, Sendable {
    enum Script: String, Codable, CaseIterable, Sendable {
        case original = "保持原文", simplified = "简体中文", traditional = "繁體中文"
    }
    var filterAds = true
    var script = Script.original
    static let legacy = Self(filterAds: false)
    static var current: Self {
        let defaults = UserDefaults.standard
        return Self(filterAds: defaults.object(forKey: "download.filterAds") as? Bool ?? true,
                    script: Script(rawValue: defaults.string(forKey: "download.script") ?? "") ?? .original)
    }

    func apply(_ value: String, title: String, source: String) throws -> String {
        let header = value.hasPrefix(title + "\n\n") ? title + "\n\n" : value.hasPrefix(title + "\n") ? title + "\n" : ""
        var body = String(value.dropFirst(header.count))
        if filterAds, !["fanqie", "tomato"].contains(source) { body = Self.clean(body) }
        guard !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw OnlineBookError.unsupportedPage("处理后正文为空，请检查书源或关闭去广告")
        }
        if script != .original {
            let transform = StringTransform(rawValue: script == .simplified ? "Traditional-Simplified" : "Simplified-Traditional")
            guard let result = body.applyingTransform(transform, reverse: false) else {
                throw OnlineBookError.unsupportedPage("当前系统无法完成简繁转换")
            }
            body = result
        }
        return header + body
    }

    // Require a promotion phrase AND an address at the end. Preserve dialogue and narrative.
    static func clean(_ text: String) -> String {
        text.split(whereSeparator: \.isNewline).compactMap { raw -> String? in
            var line = String(raw).trimmingCharacters(in: .whitespaces)
            let suffix = line.suffix(180)
            let pattern = #"(?:请|請)?(?:牢记本站|記住本站|记住本站|收藏本站|收藏本书|收藏本書|记住本书|記住本書|一秒记住|一秒記住|最新网址|最新網址|本站地址|本站网址|本站網址|本书首发于|本書首發於|本书来自|本書來自|更多精彩小说|更多精彩小說|无弹窗阅读|無彈窗閱讀|最快更新|免费阅读|免費閱讀|投稿邮箱|联系邮箱|纠错邮箱|举报邮箱|广告联系|廣告聯繫)"#
            if let match = suffix.range(of: pattern, options: .regularExpression) {
                let tail = line[match.lowerBound...]
                let probe = String(tail).precomposedStringWithCompatibilityMapping
                    .replacingOccurrences(of: #"[\s　·•_\-]*[.。．点點][\s　·•_\-]*"#, with: ".", options: .regularExpression)
                    .replacingOccurrences(of: #"[\s\u200B\uFEFF]+"#, with: "", options: .regularExpression)
                var start = match.lowerBound
                if start > line.startIndex && "【[(（".contains(line[line.index(before: start)]) { start = line.index(before: start) }
                let boundary = start == line.startIndex || "。！…）】.! \t".contains(line[line.index(before: start)]) || tail.hasPrefix("请") || tail.hasPrefix("請")
                if boundary, tail.rangeOfCharacter(from: CharacterSet(charactersIn: "“”「」『』‘’\"？?")) == nil,
                   probe.range(of: #"(?i)(?:[a-z0-9-]{1,63}\.){1,5}(?:com|net|org|cn|cc|io|me|xyz|top|vip|info|co|tv|la|tw|hk|app)(?![a-z0-9])[a-z0-9./_~#=+%&:!，,。！、】)）\]\-]*$"#, options: .regularExpression) != nil {
                    line = String(line[..<start]).trimmingCharacters(in: .whitespaces)
                }
            }
            return line.isEmpty ? nil : line
        }.joined(separator: "\n\n")
    }
}

actor NovelSearchCache {
    struct Key: Hashable, Sendable {
        let keyword: String
        let source: OnlineBookSource
        let session: String
    }
    private var entries: [Key: (Date, [OnlineBookResult])] = [:]

    func value(_ key: Key, at now: Date = .now) -> [OnlineBookResult]? {
        guard let item = entries[key], (0..<45).contains(now.timeIntervalSince(item.0)) else {
            entries.removeValue(forKey: key)
            return nil
        }
        return item.1
    }

    func save(_ rows: [OnlineBookResult], for key: Key, at now: Date = .now) {
        if entries.count >= 64, let oldest = entries.min(by: { $0.value.0 < $1.value.0 })?.key { entries.removeValue(forKey: oldest) }
        entries[key] = (now, Array(rows.prefix(100)))
    }
}

struct RecentPreview: Identifiable, Codable, Hashable {
    var result: OnlineBookResult
    var chapter: OnlineChapterReference
    var offset: Int
    var id: String { result.id }

    static func decode(_ bytes: Data) -> [Self] {
        (try? JSONDecoder().decode([Self].self, from: bytes)) ?? []
    }
    func saving(in bytes: Data) -> Data {
        let updated = [self] + Self.decode(bytes).filter { $0.id != id }.prefix(11)
        return (try? JSONEncoder().encode(updated)) ?? bytes
    }
    func index(in detail: OnlineBookDetail) -> Int? {
        guard detail.id == id else { return nil }
        return detail.chapters.firstIndex { $0.url == chapter.url && $0.title == chapter.title }
    }
}

struct NovelCheckpoint: Codable {
    let reference: OnlineChapterReference
    let chapter: Chapter
    let digest: String

    init(reference: OnlineChapterReference, chapter: Chapter) throws {
        self.reference = reference
        self.chapter = chapter
        digest = try Self.fingerprint(chapter)
    }
    private static func fingerprint(_ chapter: Chapter) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return AndroidBookArchive.sha256(try encoder.encode(chapter))
    }
    func validated(for expected: OnlineChapterReference) -> Chapter? {
        guard expected == reference, chapter.title == expected.title, !chapter.content.isEmpty,
              digest == (try? Self.fingerprint(chapter)) else { return nil }
        return chapter
    }
}
