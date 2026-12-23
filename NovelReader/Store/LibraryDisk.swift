import Foundation

/// The writer queue owns this cache. Only small metadata changes on a page turn.
/// Write new book bodies first and replace the index atomically before retiring old bodies.
final class LibraryDisk: @unchecked Sendable {
    private struct Payload: Codable, Equatable {
        var chapters: [Chapter]
        var original: Data?
        var cover: Data?
    }
    private struct Index: Codable {
        var archive: LibraryArchive
        var bodies: [UUID: UUID]
    }
    private let index: URL
    private let directory: URL
    private var cache = [UUID: (UUID, Payload)]()
    private var loadFailed = false

    init(directory: URL) {
        index = directory.appendingPathComponent("Library.json")
        self.directory = directory.appendingPathComponent("BookBodies", isDirectory: true)
    }

    private func url(_ id: UUID) -> URL { directory.appendingPathComponent(id.uuidString + ".body") }

    static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let value = try decoder.singleValueContainer()
            if let ms = try? value.decode(Double.self) { return Date(timeIntervalSince1970: ms / 1000) }
            return try Date(try value.decode(String.self), strategy: .iso8601)
        }
        return decoder
    }

    func load() throws -> LibraryArchive {
        guard FileManager.default.fileExists(atPath: index.path) else { return LibraryArchive() }
        loadFailed = true
        let bytes = try Data(contentsOf: index)
        let decoder = Self.decoder()
        guard let saved = try? decoder.decode(Index.self, from: bytes) else {
            let legacy = try decoder.decode(LibraryArchive.self, from: bytes)
            guard legacy.schemaVersion == 1 else { throw LibraryError.invalidBackup }
            loadFailed = false
            return legacy
        }
        var archive = saved.archive
        guard archive.schemaVersion == 1 else { throw LibraryError.invalidBackup }
        for i in archive.books.indices {
            let id = archive.books[i].id
            guard let ref = saved.bodies[id] else { throw LibraryError.invalidBackup }
            let payload = try decoder.decode(Payload.self, from: Data(contentsOf: url(ref), options: .mappedIfSafe))
            guard !payload.chapters.isEmpty else { throw LibraryError.invalidBackup }
            archive.books[i].chapters = payload.chapters
            archive.books[i].originalData = payload.original
            archive.books[i].coverData = payload.cover
            cache[id] = (ref, payload)
        }
        loadFailed = false
        return archive
    }

    func save(_ archive: LibraryArchive, restoring: Bool = false) throws {
        guard !loadFailed || restoring else { throw LibraryError.invalidBackup }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        let files = FileManager.default
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        var next = [UUID: (UUID, Payload)]()
        var small = archive
        for i in small.books.indices {
            let book = archive.books[i]
            guard !book.chapters.isEmpty else { throw LibraryError.emptyBook }
            let payload = Payload(chapters: book.chapters, original: book.originalData, cover: book.coverData)
            if let saved = cache[book.id], saved.1 == payload {
                next[book.id] = saved
            } else {
                let ref = UUID()
                try encoder.encode(payload).write(to: url(ref), options: .atomic)
                next[book.id] = (ref, payload)
            }
            small.books[i].chapters = []
            small.books[i].originalData = nil
            small.books[i].coverData = nil
        }
        if loadFailed && restoring {
            let safety = index.deletingLastPathComponent().appendingPathComponent("Unreadable-\(UUID()).json")
            try files.copyItem(at: index, to: safety)
        }
        let data = try encoder.encode(Index(archive: small, bodies: next.mapValues { $0.0 }))
        try data.write(to: index, options: .atomic)
        if !loadFailed {
            for (id, previous) in cache where next[id]?.0 != previous.0 { try? files.removeItem(at: url(previous.0)) }
        }
        loadFailed = false
        cache = next
    }
}
