import Foundation

/// Move local reading positions to a replacement file. Chapter numbers alone
/// are unreliable after inserting front matter or repeating a volume title.
struct BookRelocation {
    let old: [Chapter]
    let new: [Chapter]
    private let byTitle: [String: [Int]]
    private var indices = [Int: Int]()

    init(from old: [Chapter], to new: [Chapter]) {
        self.old = old
        self.new = new
        byTitle = Dictionary(grouping: new.indices) { new[$0].title }
    }

    private mutating func chapter(_ index: Int) -> Int {
        if let mapped = indices[index] { return mapped }
        let nearby = min(max(index, 0), new.count - 1)
        guard let prior = old[safe:index] else { return nearby }
        let matches = byTitle[prior.title] ?? []
        let mapped: Int
        if matches.count == 1 {
            mapped = matches[0]
        } else {
            // Repeated chapter / comic page names occur in more than one
            // volume. Try the reading copy before falling back to occurrence.
            let pool = matches.isEmpty ? Array(new.indices) : matches
            let exact = pool.filter { new[$0].content == prior.content }
            if exact.count == 1 {
                mapped = exact[0]
            } else if !matches.isEmpty {
                let ordinal = old[..<index].lazy.filter { $0.title == prior.title }.count
                mapped = matches[min(ordinal, matches.count - 1)]
            } else {
                mapped = nearby
            }
        }
        indices[index] = mapped
        return mapped
    }

    mutating func position(_ index: Int, _ offset: Int?, quote: String? = nil) -> (index: Int, offset: Int?) {
        let target = chapter(index)
        let next = new[target].content as NSString
        let first = max(0, offset ?? 0)
        let fallback = offset.map { _ in min(first, next.length) }
        guard let previous = old[safe:index], previous.content != new[target].content else {
            return (target, fallback)
        }
        func unique(_ text: String) -> Int? {
            guard !text.isEmpty else { return nil }
            let hit = next.range(of:text, options:.literal)
            guard hit.location != NSNotFound,
                  next.range(of:text, options:[.literal,.backwards]) == hit else { return nil }
            return hit.location
        }
        if let quote, let match = unique(quote) { return (target, match) }
        let before = previous.content as NSString
        if offset != nil, first <= before.length, before.length > 0 {
            // Prefer surrounding context for repeated quotes and inserted
            // prefixes. Never split a composed sequence when forming a key.
            for (left,right) in [(40,40),(0,36),(36,0)] {
                let a = max(0, first - left), b = min(before.length, first + right)
                guard b - a >= min(12, before.length) else { continue }
                let range = before.rangeOfComposedCharacterSequences(for:NSRange(location:a,length:b-a))
                if let start = unique(before.substring(with:range)) {
                    return (target, start + (first - range.location))
                }
            }
        }
        return (target,fallback)
    }
}
