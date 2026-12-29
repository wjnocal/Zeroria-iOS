import Foundation

/// Android counts UTF-16 code units in title + two line feeds + trimmed body.
/// Preserve LF/CR and non-ASCII whitespace exactly, without Unicode folding.
struct CloudAnchor {
    private let id: String
    private let index: Int
    private let title: String
    private let start: Int
    private let text: [UInt16]
    private let enabled: Bool
    private var prefix: Int { title.isEmpty ? 0 : title.utf16.count + 2 }
    private var scope: String { "zeroria-text-v1\n\(id)\n\(index)\n\(title)\n" }

    init(id: String, index: Int, chapter: Chapter) {
        self.id = id
        self.index = index
        let heading = chapter.title.trimmingCharacters(in: CharacterSet(charactersIn: UnicodeScalar(0)!...UnicodeScalar(32)!))
        title = heading
        var units = Array(chapter.content.utf16)[...]
        while let x = units.first, x <= 32 { units.removeFirst() }
        while let x = units.last, x <= 32 { units.removeLast() }
        if !heading.isEmpty && units.starts(with: heading.utf16) {
            units.removeFirst(heading.utf16.count)
            while let x = units.first, x <= 32 { units.removeFirst() }
        }
        start = units.startIndex
        text = Array(units)
        enabled = chapter.content.utf8.count <= 1_048_576 && units.count >= 32
    }
    func displayed(_ local: Int, mark: Bool = false) -> Int {
        if local <= 0 && !mark { return 0 }
        return max(0, min(text.count + prefix, min(text.count + start, max(0, local)) - start + prefix))
    }
    func local(_ display: Int) -> Int {
        if display <= 0 { return 0 }
        return start + min(text.count, max(0, display - prefix))
    }
    private func bisects(_ offset: Int) -> Bool {
        offset > 0 && offset < text.count && (0xdc00...0xdfff).contains(text[offset]) && (0xd800...0xdbff).contains(text[offset - 1])
    }
    private func hash(_ range: Range<Int>) -> String {
        CloudValue.hash(Data((scope + String(decoding: text[range], as: UTF16.self)).utf8))
    }
    private func unique(_ range: Range<Int>) -> Bool {
        let string = String(decoding: text, as: UTF16.self) as NSString
        let window = String(decoding: text[range], as: UTF16.self)
        return string.range(of: window, options: .literal).location == range.lowerBound &&
            string.range(of: window, options: [.literal, .backwards]).location == range.lowerBound
    }
    func create(display: Int) -> CloudMap? {
        let offset = display - prefix
        guard enabled, display > 0, offset >= 0, offset <= text.count, !bisects(offset) else { return nil }
        var anchor: CloudMap = ["v":1, "unit":"utf16", "offset":.int(offset), "length":.int(text.count),
                                "bodyHash":.string(hash(0..<text.count))]
        var left = max(0, min(offset - 24, text.count - 48))
        var right = min(text.count, left + 48)
        if bisects(left) { left -= 1 }
        if bisects(right) { right += 1 }
        if unique(left..<right) {
            anchor["before"] = .int(offset - left)
            anchor["width"] = .int(right - left)
            anchor["contextHash"] = .string(hash(left..<right))
        }
        return anchor
    }
    func resolve(_ source: CloudMap) -> (local: Int, scroll: Int) {
        let display = source.num("currentPageStartOffset")
        let fallback = (local(display), max(0,source.num("scrollY")))
        let anchor = source.dict("textAnchor"), offset = anchor.num("offset", -1), size = anchor.num("length")
        guard enabled, display > 0, anchor.num("v") == 1, anchor.text("unit") == "utf16",
              (32...1_048_576).contains(size), offset >= 0, offset <= size, display == prefix + offset,
              CloudEvent.validHash(anchor.text("bodyHash")) else { return fallback }
        if size == text.count, !bisects(offset), hash(0..<size) == anchor.text("bodyHash") { return (start + offset, 0) }
        let width = anchor.num("width"), before = anchor.num("before",-1), radius = min(256,max(16,size / 8))
        guard abs(text.count - size) <= radius, (32...50).contains(width), before >= 0,
              before <= min(offset,width), offset - before + width <= size, text.count >= width,
              CloudEvent.validHash(anchor.text("contextHash")) else { return fallback }
        let left = offset - before, lo = max(0,left - radius), hi = min(text.count - width,left + radius)
        guard lo <= hi else { return fallback }
        for x in lo...hi where !bisects(x) && !bisects(x + width) && !bisects(x + before) {
            let range = x..<(x + width)
            guard hash(range) == anchor.text("contextHash") else { continue }
            if unique(range) { return (start + x + before, 0) }
            return fallback
        }
        return fallback
    }

    static func locate(index: Int, title: String, in chapters: [Chapter]) throws -> Int {
        if let ch = chapters[safe: index], title.isEmpty || ch.title == title { return index }
        guard !title.isEmpty else { throw CloudError.chapter }
        let options = chapters.indices.filter { chapters[$0].title == title }
        guard options.count == 1, let first = options.first else { throw CloudError.chapter }
        return first
    }
}
