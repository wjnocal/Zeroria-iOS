import Foundation

/// Sort light keys rather than moving records containing entire books. The
/// lazy grid must resolve every index against the same immutable array, even
/// when a download or a sync replaces the store while cells are on screen.
struct ShelfOrder {
    struct Entry: Identifiable {
        let id: UUID
        fileprivate let position: Int
        fileprivate let pinned: Bool
        fileprivate let date: Date
    }

    private let snapshot: [BookRecord]
    let entries: [Entry]

    init(_ books: [BookRecord], comics: Bool, filter: String, query: String, sort: LibrarySort) {
        snapshot = books
        var matches = [Entry]()
        matches.reserveCapacity(books.count)
        for index in books.indices where (books[index].fileType == .comic) == comics {
            let book = books[index]
            switch filter {
            case "全部": break
            case "在读": guard book.finishedAt == nil else { continue }
            case "已读完": guard book.finishedAt != nil else { continue }
            default: guard book.category == filter else { continue }
            }
            guard query.isEmpty || book.title.localizedCaseInsensitiveContains(query)
                    || book.author.localizedCaseInsensitiveContains(query) else { continue }
            let date = sort == .created ? book.createdAt : (book.lastReadAt ?? book.updatedAt)
            matches.append(Entry(id:book.id, position:index, pinned:book.isPinned, date:date))
        }
        matches.sort { lhs,rhs in
            if lhs.pinned != rhs.pinned { return lhs.pinned }
            if sort == .title {
                return books[lhs.position].title.localizedStandardCompare(books[rhs.position].title) == .orderedAscending
            }
            return lhs.date > rhs.date
        }
        entries = matches
    }

    subscript(_ entry: Entry) -> BookRecord { snapshot[entry.position] }

    static func featured(_ books: [BookRecord], comics: Bool) -> BookRecord? {
        var best: Int?
        for index in books.indices where (books[index].fileType == .comic) == comics && books[index].finishedAt == nil {
            if let best, (books[best].lastReadAt ?? .distantPast) >= (books[index].lastReadAt ?? .distantPast) { continue }
            best = index
        }
        return best.map { books[$0] }
    }
}
