import Foundation
import Combine

enum ChapterMatcher {
    private struct Title {
        var number = 0
        var volume = 0
        var part = 0
        var name: String
        var key: String { "\(volume).\(number).\(part).\(name)" }
        var notice: Bool {
            number == 0 && ["请假条", "请假", "今天请假", "请假一天", "更新说明", "上架感言", "通知", "暂停更新"].contains(name)
        }

        init(_ raw: String) {
            var value = raw.precomposedStringWithCompatibilityMapping.lowercased()
                .replacingOccurrences(of: #"^\s*正文\s*"#, with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            name = ""
            if let m = value.firstMatch(of: /^第\s*([0-9零〇一二两三四五六七八九十百千万]+)\s*卷[\s:、-]*/) {
                volume = Self.parse(m.1)
                value.removeSubrange(m.range)
            }
            if let m = value.firstMatch(of: /^(?:第?\s*([0-9零〇一二两三四五六七八九十百千万]+)\s*[章节回話话]|(?:chapter|chap\.?|ch\.?)\s*(\d+)|(\d+)(?:[、.:\s]|$))/) {
                number = Self.parse(m.1 ?? m.2 ?? m.3 ?? "")
                value.removeSubrange(m.range)
            }
            value = value.replacingOccurrences(of: #"[\(【\[](求月票|求订阅|求推荐票|求票|本章完|第\d+页).{0,40}[\)】\]]$"#, with: "", options: .regularExpression)
            if let m = value.firstMatch(of: /[\(【\[]([上中下])[\)】\]]$/) {
                part = ["上": 1, "中": 2, "下": 3][String(m.1)] ?? 0
                value.removeSubrange(m.range)
            }
            name = OnlineBookResultGroup.normalizedTitle(value)
        }

        private static func parse(_ text: Substring) -> Int {
            guard text.count <= 10 else { return 0 }
            var total = 0, section = 0, digit = 0
            for c in text {
                if c == "万" { total = (section + digit) * 10000; section = 0; digit = 0 }
                else if let scale = ["千": 1000, "百": 100, "十": 10][String(c)] {
                    section += max(1, digit) * scale
                    digit = 0
                } else { digit = digit * 10 + (c.wholeNumberValue ?? (c == "两" ? 2 : 0)) }
            }
            return total + section + digit
        }

        func matches(_ other: Title) -> Bool {
            if key == other.key { return true }
            return name.count > 1 && name == other.name && part == other.part &&
                !["无题","未命名","正文","番外","序章","后记","大结局","完结"].contains(name)
        }
    }

    static func sameBook(_ book: BookRecord, _ result: OnlineBookResult) -> Bool {
        func clean(_ s: String) -> String {
            s.precomposedStringWithCompatibilityMapping.trimmingCharacters(in: CharacterSet(charactersIn: "《》 ").union(.whitespacesAndNewlines))
        }
        let author = clean(book.author)
        return book.fileType != .comic && !author.isEmpty && !["未知作者","未知","佚名","匿名","无名氏","暂无","本地 TXT","本地 EPUB","unknown","null"].contains(author)
            && clean(book.title) == clean(result.bookName) && author == clean(result.author)
    }

    static func additions(_ local: [Chapter], _ remote: [OnlineChapterReference]) -> [OnlineChapterReference] {
        let saved = local.map { Title($0.title) }.filter { !$0.notice }
        let catalog = remote.map { (Title($0.title), $0) }.filter { !$0.0.notice }
        guard let tail = saved.last else { return [] }
        var best = -1, anchor: Int?
        for i in catalog.indices where tail.matches(catalog[i].0) {
            var score = 0
            while score < min(4, i, saved.count - 1), saved[saved.count - 2 - score].matches(catalog[i - 1 - score].0) {
                score += 1
            }
            if score > best { anchor = i; best = score } else if score == best { anchor = nil }
        }
        guard let anchor else { return [] }
        var previous = catalog[anchor].0
        if best == 0 && previous.key != tail.key && saved.dropLast().contains(where: { $0.matches(tail) }) { return [] }
        var known = Set(saved.map(\.key))
        var result = [OnlineChapterReference]()
        var number = previous.number
        for (next, chapter) in catalog.dropFirst(anchor + 1) {
            if next.key == previous.key { continue }
            let part = previous.part > 0 && next.part > previous.part && next.number == number && previous.name == next.name
            let volume = next.volume > previous.volume && next.number == 1
            if !known.insert(next.key).inserted || (number > 0 && next.number > 0 && next.number != number + 1 && !part && !volume) { break }
            result.append(chapter)
            previous = next
            if next.number > 0 { number = next.number }
        }
        return result
    }
}

struct BookUpdate: Identifiable {
    let id: UUID
    let detail: OnlineBookDetail
    let last: UUID?
}

@MainActor final class UpdateCenter: ObservableObject {
    @Published var offers = [BookUpdate]()
    /// One sheet owns one offer. SwiftUI can dismiss it after the button
    /// already removed that book, so never drop an arbitrary next element.
    @Published private(set) var presentingWindow: UUID?
    private var presentedBook: UUID?

    func beginOffer(in window: UUID) -> BookUpdate? {
        guard presentingWindow == nil, let offer = offers.first else { return nil }
        presentedBook = offer.id
        presentingWindow = window
        return offer
    }

    func endOffer(in window: UUID, viewed: Bool) {
        guard presentingWindow == window else { return }
        if viewed, let id = presentedBook { offers.removeAll { $0.id == id } }
        presentedBook = nil
        presentingWindow = nil
    }

    @Published var status = [String: String]()
    private var lastCheck: Date?
    private var checking = Set<UUID>()
    private var cached: (UUID, OnlineBookService)?
    private var service: OnlineBookService? {
        let generation = SourceCatalog.novels.generation
        if let cached, cached.0 == generation { return cached.1 }
        guard let current = try? OnlineBookService() else { return nil }
        cached = (generation, current)
        return current
    }

    func monitor(_ library: LibraryStore) async {
        while !Task.isCancelled {
            if Date().timeIntervalSince(lastCheck ?? .distantPast) >= 3600, let service {
                for book in library.books where book.fileType != .comic && book.pendingDownloadID == nil {
                    if Task.isCancelled { return }
                    if let origin = book.origin {
                        await check(book, result: origin, manual: false, library: library)
                    } else if book.remoteFileType == "online-txt" || (book.remoteFileType == nil && book.originalData == nil && book.fileType != .web),
                              book.bookDescription.contains("来源："),
                              let url = book.bookDescription.split(separator: "\n").last, url.hasPrefix("http"),
                              let detail = try? await service.detail(forBookURL: String(url)),
                              ChapterMatcher.sameBook(book, detail.result) {
                        library.updateBook(id: book.id) { $0.origin = detail.result }
                        propose(book, detail: detail, manual: false, library: library)
                    }
                }
                if !Task.isCancelled { lastCheck = Date() }
            }
            try? await Task.sleep(for: .seconds(60))
        }
    }

    func check(_ book: BookRecord, result: OnlineBookResult, manual: Bool, library: LibraryStore, searchID: UUID? = nil) async {
        guard let service, book.fileType != .comic, book.pendingDownloadID == nil, checking.insert(book.id).inserted else { return }
        defer { checking.remove(book.id) }
        do {
            let detail = try await service.detail(for: result)
            try Task.checkCancellation()
            propose(book, detail: detail, manual: manual, library: library, searchID: searchID)
        } catch {
            if !Task.isCancelled { status[result.id] = "查更失败" }
        }
    }

    private func propose(_ book: BookRecord, detail: OnlineBookDetail, manual: Bool, library: LibraryStore, searchID: UUID? = nil) {
        guard !Task.isCancelled, library.book(id: book.id)?.chapters.last?.id == book.chapters.last?.id,
              !manual || ChapterMatcher.sameBook(book, detail.result),
              !OnlineDownloadManager.shared.jobs.contains(where: { $0.appendingTo == book.id && $0.state != .completed }) else { return }
        var update = detail
        update.chapters = ChapterMatcher.additions(book.chapters, detail.chapters)
        let n = update.chapters.count
        status[detail.id] = n == 0 ? "没有可安全追加的章节" : "可更新 \(n) 章"
        guard n > 0 else { return }
        let offer = BookUpdate(id: book.id, detail: update, last: book.chapters.last?.id)
        // A cross-site match discovered while searching is a suggestion only.
        if !manual && book.origin?.id == detail.result.id && UserDefaults.standard.bool(forKey: "auto.\(book.id)") {
            accept(offer, library: library, searchID: searchID)
        } else if !offers.contains(where: { $0.id == book.id }) { offers.append(offer) }
    }

    func accept(_ offer: BookUpdate, library: LibraryStore, searchID: UUID? = nil) {
        offers.removeAll { $0.id == offer.id }
        guard let book = library.book(id: offer.id), book.chapters.last?.id == offer.last else { return }
        OnlineDownloadManager.shared.enqueue(offer.detail, format: book.fileType, updating: book, searchID: searchID)
        status[offer.detail.id] = "已提交更新 · \(offer.detail.chapters.count) 章"
    }
}
