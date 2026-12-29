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
        // Optional for pre-parity indexes, which placed originals in each JSON body.
        var originals: [UUID: UUID]?
    }
    private let index: URL
    private let replaceIndex: (Data, URL) throws -> Void
    private let directory: URL
    private var cache = [UUID: (UUID, Payload)]()
    private var sourceFiles: [UUID: UUID] = [:]
    private var loadFailed = false
    private func originalURL(_ ref: UUID) -> URL { directory.appendingPathComponent(ref.uuidString + ".original") }

    init(directory: URL, replaceIndex: @escaping (Data, URL) throws -> Void = { try $0.write(to: $1, options: .atomic) }) {
        self.replaceIndex = replaceIndex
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
            guard legacy.schemaVersion == 1, Self.valid(legacy) else { throw LibraryError.invalidBackup }
            loadFailed = false
            return legacy
        }
        var archive = saved.archive
        guard archive.schemaVersion == 1 else { throw LibraryError.invalidBackup }
        for i in archive.books.indices {
            let id = archive.books[i].id
            guard let ref = saved.bodies[id] else { throw LibraryError.invalidBackup }
            var payload = try decoder.decode(Payload.self, from: Data(contentsOf: url(ref), options: .mappedIfSafe))
            guard !payload.chapters.isEmpty else { throw LibraryError.invalidBackup }
            if let source = saved.originals?[id] {
                let location = originalURL(source)
                // Missing originals can be rebound without making the reading copy inaccessible.
                if FileManager.default.fileExists(atPath: location.path) {
                    payload.original = try Data(contentsOf: location, options: .mappedIfSafe)
                    sourceFiles[id] = source
                }
            }
            archive.books[i].chapters = payload.chapters
            archive.books[i].originalData = payload.original
            archive.books[i].coverData = payload.cover
            cache[id] = (ref, payload)
        }
        guard Self.valid(archive) else { throw LibraryError.invalidBackup }
        loadFailed = false
        return archive
    }

    // A partially imported or duplicate book must never become the next index.
    static func valid(_ archive: LibraryArchive) -> Bool {
        let books = archive.books
        return archive.schemaVersion == 1 && Set(books.map(\.id)).count == books.count
            && books.allSatisfy { !$0.chapters.isEmpty }
    }

    func save(_ archive: LibraryArchive, restoring: Bool = false) throws {
        guard (!loadFailed || restoring), Self.valid(archive) else { throw LibraryError.invalidBackup }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        let files = FileManager.default
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        var next = [UUID: (UUID, Payload)]()
        var originals = [UUID: UUID]()
        // Keep previously referenced bodies until the new index is installed.
        var staged: [URL] = []
        var committed = false
        defer {
            if !committed { for file in staged { try? files.removeItem(at: file) } }
        }
        var small = archive
        for i in small.books.indices {
            let book = archive.books[i]
            guard !book.chapters.isEmpty else { throw LibraryError.emptyBook }
            let payload = Payload(chapters: book.chapters, original: book.originalData, cover: book.coverData)
            if let saved = cache[book.id], saved.1 == payload {
                next[book.id] = saved
                originals[book.id] = sourceFiles[book.id]
            } else {
                var body = payload
                if let bytes = payload.original {
                    if let old = sourceFiles[book.id], cache[book.id]?.1.original == bytes, files.fileExists(atPath: originalURL(old).path) {
                        originals[book.id] = old
                    } else {
                        let key = UUID()
                        let target = originalURL(key)
                        try bytes.write(to: target, options: .atomic)
                        staged.append(target)
                        originals[book.id] = key
                    }
                    body.original = nil
                }
                let ref = UUID()
                try encoder.encode(body).write(to: url(ref), options: .atomic)
                staged.append(url(ref))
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
        let data = try encoder.encode(Index(archive: small, bodies: next.mapValues { $0.0 }, originals: originals))
        try replaceIndex(data, index)
        committed = true
        if !loadFailed {
            let retainedOriginals = Set(originals.values)
            for source in sourceFiles.values where !retainedOriginals.contains(source) {
                try? files.removeItem(at: originalURL(source))
            }
            let retained = Set(next.values.map { $0.0 })
            for (_, previous) in cache where !retained.contains(previous.0) { try? files.removeItem(at: url(previous.0)) }
        }
        loadFailed = false
        cache = next
        sourceFiles = originals
    }
}
