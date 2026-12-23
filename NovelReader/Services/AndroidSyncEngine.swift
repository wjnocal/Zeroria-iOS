import Foundation

struct WebDAVSyncResult: Sendable {
    var archive: LibraryArchive
    var uploadedBooks: Int
    var downloadedBooks: Int
}

struct ProgressConflict: LocalizedError, Identifiable {
    var id: UUID
    var remoteID: UUID
    var title: String
    var local: Int
    var remote: Int
    var errorDescription: String? { "《\(title)》有两条阅读进度，请选择保留哪条" }
}

extension BookRecord {
    // Android measures UTF-16 offsets in "title\n\nbody"; iOS measures in stored chapter text.
    private func displayShift(_ index: Int) -> Int {
        guard let chapter = chapters[safe: index] else { return 0 }
        let title = chapter.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return 0 }
        let raw = chapter.content
        let whitespace: (Character) -> Bool = { $0.unicodeScalars.allSatisfy { $0.value <= 32 } }
        var body = raw.drop(while: whitespace)
        if body.hasPrefix(title) { body = body.dropFirst(title.count).drop(while: whitespace) }
        return title.utf16.count + 2 - raw[..<body.startIndex].utf16.count
    }

    func androidOffset(_ offset: Int?, chapter: Int, annotation: Bool = false) -> Int {
        guard let offset, offset > 0 || annotation, let text = chapters[safe: chapter]?.content else { return 0 }
        return max(0, min(text.utf16.count, max(0,offset)) + displayShift(chapter))
    }

    func localOffset(_ offset: Int, chapter: Int) -> Int {
        guard offset > 0, let text = chapters[safe:chapter]?.content else { return 0 }
        return min(text.utf16.count, max(0, min(offset, text.utf16.count + chapters[chapter].title.utf16.count + 2) - displayShift(chapter)))
    }
}

enum AndroidSyncEngine {
    private static let root = "NovelReaderSync/"
    private static let manifestPath = root + "manifest.json"

    static func synchronize(
        archive: LibraryArchive,
        configuration: WebDAVConfiguration,
        password: String,
        resolutions: [UUID: Bool] = [:],
        session: URLSession = .shared
    ) async throws -> WebDAVSyncResult {
        let client = try WebDAVClient(configuration: configuration, password: password, session: session)
        try await client.testConnection()
        try await client.ensureDirectory(root + "objects/")
        try await client.ensureDirectory(root + "avatars/")
        try await client.ensureDirectory(root + "tmp/")
        try await client.ensureDirectory(root + "history/")

        do {
            return try await synchronizeOnce(archive: archive, client: client, resolutions: resolutions)
        } catch WebDAVError.concurrentModification {
            // Matches Android: re-read, merge, and publish once more after an ETag race.
            return try await synchronizeOnce(archive: archive, client: client, resolutions: resolutions)
        }
    }

    private static func synchronizeOnce(archive source: LibraryArchive, client: WebDAVClient, resolutions: [UUID: Bool]) async throws -> WebDAVSyncResult {
        let etag = try await client.etag(manifestPath)
        let remoteData = try await client.get(manifestPath)
        let remote = try remoteData.map(parseManifest) ?? [:]
        var archive = source
        let unfinished = archive.books.filter { $0.pendingDownloadID != nil }
        archive.books.removeAll { $0.pendingDownloadID != nil }
        var metadata = archive.syncMetadata ?? SyncMetadata()
        if archive.syncMetadata == nil, !remote.isEmpty {
            // An upgraded iOS library has no historic sync timestamps. Seed epoch
            // timestamps so an established Android manifest wins profile/settings
            // on the first interoperable sync instead of being overwritten by defaults.
            metadata.nameFingerprint = archive.userName
            metadata.settingsFingerprint = preferenceFingerprint(archive.preferences)
            metadata.nameUpdatedAt = Date(timeIntervalSince1970: 0)
            metadata.settingsUpdatedAt = Date(timeIntervalSince1970: 0)
        }
        normalizeLocalSyncState(archive: &archive, metadata: &metadata)
        mergeTombstones(remote["tombstones"], archive: &archive, metadata: &metadata)

        var downloads = 0
        if let books = remote["books"] as? [[String: Any]] {
            for item in books where !isDeleted(item, type: "book", metadata: metadata) {
                downloads += try await mergeBook(item, into: &archive, client: client, resolutions: resolutions)
            }
        }
        mergeBookmarks(remote["bookmarks"], into: &archive, metadata: metadata)
        mergeNotes(remote["notes"], into: &archive, metadata: metadata)
        mergeFolders(remote["folders"], metadata: &metadata)
        let previousHash = metadata.avatarHash
        mergeProfile(remote["profile"], archive: &archive, metadata: &metadata)
        if metadata.avatarHash.isEmpty {
            archive.avatar = nil
        } else {
            let hash = metadata.avatarHash
            guard validHash(hash) else { throw LibraryError.invalidBackup }
            let path = root + "avatars/\(hash).png"
            if previousHash != hash || archive.avatar == nil {
                guard let image = try await client.get(path), AndroidBookArchive.sha256(image) == hash else {
                    throw AndroidBookArchiveError.invalidArchive("头像校验失败")
                }
                archive.avatar = image
            } else if let image = archive.avatar, try await !client.exists(path) {
                guard AndroidBookArchive.sha256(image) == hash else { throw LibraryError.invalidBackup }
                try await client.putAtomic(image, path: path)
            }
        }
        mergeSettings(remote["readerSettings"], archive: &archive, metadata: &metadata)
        mergeReadingEvents(remote["readingEvents"], archive: &archive)
        normalizeLocalSyncState(archive: &archive, metadata: &metadata)

        var uploads = 0
        for index in archive.books.indices {
            if let hash = archive.books[index].syncContentHash, validHash(hash), try await client.exists(root + "objects/\(hash).zip") { continue }
            let data = try AndroidBookArchive.create(book: archive.books[index])
            let hash = AndroidBookArchive.sha256(data)
            if try await !client.exists(root + "objects/\(hash).zip") {
                try await client.putAtomic(data, path: root + "objects/\(hash).zip")
                uploads += 1
            }
            archive.books[index].syncContentHash = hash
        }
        archive.syncMetadata = metadata
        let manifest = try buildManifest(archive: archive, metadata: metadata)
        if let remoteData {
            try await client.putAtomic(remoteData, path: root + "history/previous-manifest.json")
        }
        try await client.putAtomic(manifest, path: manifestPath, ifMatch: etag, createOnly: remoteData == nil)
        archive.books += unfinished.filter { pending in !archive.books.contains(where: { $0.id == pending.id }) }
        return WebDAVSyncResult(archive: archive, uploadedBooks: uploads, downloadedBooks: downloads)
    }

    private static func normalizeLocalSyncState(archive: inout LibraryArchive, metadata: inout SyncMetadata) {
        let now = Date()
        let nameFingerprint = archive.userName
        if metadata.nameFingerprint != nameFingerprint {
            metadata.nameFingerprint = nameFingerprint
            metadata.nameUpdatedAt = now
        } else if metadata.nameUpdatedAt == nil {
            metadata.nameUpdatedAt = now
        }

        let settingsFingerprint = preferenceFingerprint(archive.preferences)
        if metadata.settingsFingerprint != settingsFingerprint {
            metadata.settingsFingerprint = settingsFingerprint
            metadata.settingsUpdatedAt = now
            metadata.androidLineSpacingMultiplier = 1 + archive.preferences.lineSpacing / max(1, archive.preferences.textSize)
        } else if metadata.settingsUpdatedAt == nil {
            metadata.settingsUpdatedAt = now
        }

        for bookIndex in archive.books.indices {
            if archive.books[bookIndex].isPinned, archive.books[bookIndex].pinnedAt == nil {
                archive.books[bookIndex].pinnedAt = archive.books[bookIndex].updatedAt
            }
            for bookmarkIndex in archive.books[bookIndex].bookmarks.indices
            where archive.books[bookIndex].bookmarks[bookmarkIndex].updatedAt == nil {
                archive.books[bookIndex].bookmarks[bookmarkIndex].updatedAt = archive.books[bookIndex].bookmarks[bookmarkIndex].createdAt
            }
        }
        for eventIndex in archive.readingEvents.indices where archive.readingEvents[eventIndex].syncID?.isEmpty != false {
            archive.readingEvents[eventIndex].syncID = archive.readingEvents[eventIndex].id.uuidString
        }
        let categories = Set(archive.books.map(\.category).filter { !$0.isEmpty && $0 != "未分类" })
        for category in categories where !metadata.folders.contains(where: { $0.name == category }) {
            metadata.folders.append(SyncFolder(syncID: UUID().uuidString, name: category, pinnedAt: nil, updatedAt: now))
        }
        metadata.tombstones = Dictionary(grouping: metadata.tombstones, by: { "\($0.type):\($0.syncID)" })
            .compactMap { $0.value.max(by: { $0.deletedAt < $1.deletedAt }) }
    }

    private static func mergeTombstones(_ value: Any?, archive: inout LibraryArchive, metadata: inout SyncMetadata) {
        guard let items = value as? [[String: Any]] else { return }
        for item in items {
            let type = string(item, "type")
            let syncID = string(item, "syncId")
            let deletedAt = date(item, "deletedAt")
            guard !type.isEmpty, !syncID.isEmpty, deletedAt.timeIntervalSince1970 > 0 else { continue }
            if let current = metadata.tombstones.first(where: { $0.type == type && $0.syncID.caseInsensitiveCompare(syncID) == .orderedSame }), current.deletedAt >= deletedAt {
                continue
            }
            metadata.tombstones.removeAll { $0.type == type && $0.syncID.caseInsensitiveCompare(syncID) == .orderedSame }
            metadata.tombstones.append(SyncTombstone(type: type, syncID: syncID, deletedAt: deletedAt))
            switch type {
            case "book":
                if let id = UUID(uuidString: syncID), let book = archive.books.first(where: { $0.id == id }), book.updatedAt <= deletedAt {
                    archive.books.removeAll { $0.id == id }
                }
            case "bookmark":
                for index in archive.books.indices {
                    archive.books[index].bookmarks.removeAll { $0.id == UUID(uuidString: syncID) && ($0.updatedAt ?? $0.createdAt) <= deletedAt }
                }
            case "note":
                for index in archive.books.indices {
                    archive.books[index].notes.removeAll { $0.id == UUID(uuidString: syncID) && $0.updatedAt <= deletedAt }
                }
            case "folder":
                metadata.folders.removeAll { $0.syncID.caseInsensitiveCompare(syncID) == .orderedSame && $0.updatedAt <= deletedAt }
            default: break
            }
        }
    }

    private static func validHash(_ value: String) -> Bool {
        value.utf8.count == 64 && value.allSatisfy { $0.isHexDigit }
    }

    private static func mergeBook(_ item: [String: Any], into archive: inout LibraryArchive, client: WebDAVClient, resolutions: [UUID: Bool]) async throws -> Int {
        guard let remoteID = UUID(uuidString: string(item, "syncId")) else { return 0 }
        let remoteUpdatedAt = date(item, "updatedAt")
        let hash = string(item, "contentHash")
        var keepRemote: Bool?
        var index = archive.books.firstIndex { $0.id == remoteID }
        if index == nil {
            let title = string(item, "title")
            let author = string(item, "author")
            if let same = archive.books.firstIndex(where: {
                $0.title.trimmingCharacters(in: .whitespaces) == title.trimmingCharacters(in: .whitespaces)
                && ($0.author == author || ["", "本地 TXT", "本地 EPUB", "未知作者"].contains($0.author)
                    || ["", "本地 TXT", "本地 EPUB", "未知作者"].contains(author))
            }) {
                let oldID = archive.books[same].id
                let local = archive.books[same]
                if local.currentChapterIndex != int(item, "currentChapterIndex") ||
                   local.androidOffset(local.currentPageStartOffset, chapter: local.currentChapterIndex) != int(item, "currentPageStartOffset") ||
                   local.currentPageIndex != int(item, "currentPageIndex") {
                    guard let resolution = resolutions[remoteID] else {
                        throw ProgressConflict(id: oldID, remoteID: remoteID, title: title,
                                               local: local.currentChapterIndex, remote: int(item, "currentChapterIndex"))
                    }
                    keepRemote = resolution
                }
                archive.books[same].id = remoteID
                for eventIndex in archive.readingEvents.indices where archive.readingEvents[eventIndex].bookID == oldID {
                    archive.readingEvents[eventIndex].bookID = remoteID
                }
                index = same
            }
        }

        var payload: AndroidBookPayload?
        let needsPayload = index == nil || archive.books[index!].syncContentHash != hash
        if needsPayload, !hash.isEmpty {
            guard validHash(hash) else { throw LibraryError.invalidBackup }
            guard let data = try await client.get(root + "objects/\(hash).zip") else { throw WebDAVError.emptyBackup }
            guard AndroidBookArchive.sha256(data) == hash else {
                throw AndroidBookArchiveError.invalidArchive("SHA-256 校验失败")
            }
            payload = try AndroidBookArchive.restore(from: data)
        }

        if let index {
            archive.books[index].wireID = string(item, "syncId")
            let previous = archive.books[index]
            // A new split or a comic rebind can legitimately have fewer chapters.
            let sameLayout = previous.fileType != .comic && string(item, "fileType") != "epub-comic"
                && (previous.chapterSplitMode ?? 0) == int(item, "chapterSplitMode")
            let remoteLonger = sameLayout && (payload?.chapters.count ?? 0) > previous.chapters.count
            if previous.updatedAt <= remoteUpdatedAt || keepRemote == true {
                let keepLonger = sameLayout && previous.chapters.count > (payload?.chapters.count ?? Int.max)
                applyBookMetadata(item, payload: keepLonger ? nil : payload, to: &archive.books[index])
                if keepLonger { archive.books[index].syncContentHash = previous.syncContentHash }
            } else if remoteLonger, let payload {
                archive.books[index].chapters = payload.chapters
                archive.books[index].originalData = payload.original
                archive.books[index].coverData = payload.coverData
                archive.books[index].syncContentHash = hash
            }
            if keepRemote == false {
                archive.books[index].currentChapterIndex = clamped(previous.currentChapterIndex, count: archive.books[index].chapters.count)
                archive.books[index].currentPageIndex = previous.currentPageIndex
                archive.books[index].currentPageStartOffset = previous.currentPageStartOffset
                archive.books[index].scrollY = previous.scrollY
                archive.books[index].finishedAt = previous.finishedAt
                archive.books[index].updatedAt = Date()
            }
        } else {
            guard let payload else { return 0 }
            var book = BookRecord(
                id: remoteID, wireID: string(item, "syncId"),
                title: string(item, "title"),
                author: string(item, "author"),
                fileType: BookFileType(rawValue: string(item, "fileType")) ?? .txt,
                chapters: payload.chapters
            )
            applyBookMetadata(item, payload: payload, to: &book)
            archive.books.append(book)
        }
        return payload == nil ? 0 : 1
    }

    private static func applyBookMetadata(_ item: [String: Any], payload: AndroidBookPayload?, to book: inout BookRecord) {
        book.title = string(item, "title")
        book.author = string(item, "author")
        let format = string(item, "fileType")
        book.remoteFileType = format
        book.fileType = BookFileType(rawValue: format.replacingOccurrences(of: "online-", with: "")) ?? .txt
        book.category = string(item, "category", fallback: "未分类")
        book.bookDescription = string(item, "description")
        if let payload {
            book.chapters = payload.chapters
            book.coverData = payload.coverData
            book.originalData = payload.original
        }
        if format == "online-txt", book.origin == nil, let data = book.originalData,
           let source = TXTParser.androidSource(in: data), !book.bookDescription.contains(source.url) {
            book.bookDescription += "\n来源：\(source.name)\n\(source.url)"
        }
        book.currentChapterIndex = clamped(int(item, "currentChapterIndex"), count: book.chapters.count)
        book.currentPageIndex = max(0, int(item, "currentPageIndex"))
        book.currentPageStartOffset = book.localOffset(int(item, "currentPageStartOffset"), chapter: book.currentChapterIndex)
        book.scrollY = max(0, int(item, "scrollY"))
        book.chapterSplitMode = int(item, "chapterSplitMode")
        let pin = date(item, "pinnedAt")
        book.pinnedAt = pin.timeIntervalSince1970 > 0 ? pin : nil
        book.isPinned = book.pinnedAt != nil
        let finished = date(item, "finishedAt")
        book.finishedAt = finished.timeIntervalSince1970 > 0 ? finished : nil
        let created = date(item, "createdAt")
        if created.timeIntervalSince1970 > 0 { book.createdAt = created }
        book.updatedAt = date(item, "updatedAt")
        if book.currentChapterIndex > 0 || book.currentPageIndex > 0 || (book.currentPageStartOffset ?? 0) > 0 { book.lastReadAt = book.updatedAt }
        book.syncContentHash = string(item, "contentHash")
    }

    private static func mergeBookmarks(_ value: Any?, into archive: inout LibraryArchive, metadata: SyncMetadata) {
        guard let items = value as? [[String: Any]] else { return }
        for item in items where !isDeleted(item, type: "bookmark", metadata: metadata) {
            guard let id = UUID(uuidString: string(item, "syncId")),
                  let bookID = UUID(uuidString: string(item, "bookSyncId")),
                  let bookIndex = archive.books.firstIndex(where: { $0.id == bookID }) else { continue }
            let updatedAt = date(item, "updatedAt")
            if let localIndex = archive.books[bookIndex].bookmarks.firstIndex(where: { $0.id == id }) {
                archive.books[bookIndex].bookmarks[localIndex].wireID = string(item, "syncId")
                if (archive.books[bookIndex].bookmarks[localIndex].updatedAt ?? archive.books[bookIndex].bookmarks[localIndex].createdAt) > updatedAt { continue }
                archive.books[bookIndex].bookmarks[localIndex] = bookmark(item, id: id, book: archive.books[bookIndex])
            } else {
                archive.books[bookIndex].bookmarks.append(bookmark(item, id: id, book: archive.books[bookIndex]))
            }
        }
    }

    private static func bookmark(_ item: [String: Any], id: UUID, book: BookRecord) -> Bookmark {
        Bookmark(
            id: id, wireID: string(item, "syncId"),
            chapterIndex: int(item, "chapterIndex"),
            pageIndex: int(item, "pageIndex"),
            pageStartOffset: book.localOffset(int(item, "pageStartOffset"), chapter: int(item, "chapterIndex")),
            chapterTitle: string(item, "chapterTitle"),
            summary: string(item, "summary"),
            createdAt: date(item, "createdAt"),
            updatedAt: date(item, "updatedAt")
        )
    }

    private static func mergeNotes(_ value: Any?, into archive: inout LibraryArchive, metadata: SyncMetadata) {
        guard let items = value as? [[String: Any]] else { return }
        for item in items where !isDeleted(item, type: "note", metadata: metadata) {
            guard let id = UUID(uuidString: string(item, "syncId")),
                  let bookID = UUID(uuidString: string(item, "bookSyncId")),
                  let bookIndex = archive.books.firstIndex(where: { $0.id == bookID }) else { continue }
            let updatedAt = date(item, "updatedAt")
            if let localIndex = archive.books[bookIndex].notes.firstIndex(where: { $0.id == id }) {
                archive.books[bookIndex].notes[localIndex].wireID = string(item, "syncId")
                if archive.books[bookIndex].notes[localIndex].updatedAt > updatedAt { continue }
                archive.books[bookIndex].notes[localIndex] = note(item, id: id, book: archive.books[bookIndex])
            } else {
                archive.books[bookIndex].notes.append(note(item, id: id, book: archive.books[bookIndex]))
            }
        }
    }

    private static func note(_ item: [String: Any], id: UUID, book: BookRecord) -> ReadingNote {
        let androidColor = int(item, "color")
        return ReadingNote(
            id: id, wireID: string(item, "syncId"),
            chapterIndex: int(item, "chapterIndex"),
            pageIndex: int(item, "pageIndex"),
            pageStartOffset: book.localOffset(int(item, "pageStartOffset"), chapter: int(item, "chapterIndex")),
            chapterTitle: string(item, "chapterTitle"),
            selectedText: string(item, "selectedText"),
            text: string(item, "noteText"),
            color: noteColor(androidColor),
            androidColor: androidColor,
            createdAt: date(item, "createdAt"),
            updatedAt: date(item, "updatedAt"),
            parentID: UUID(uuidString: string(item, "replyToSyncId"))
        )
    }

    private static func mergeFolders(_ value: Any?, metadata: inout SyncMetadata) {
        guard let items = value as? [[String: Any]] else { return }
        for item in items where !isDeleted(item, type: "folder", metadata: metadata) {
            let syncID = string(item, "syncId")
            let name = string(item, "name")
            guard !syncID.isEmpty, !name.isEmpty, name != "未分类" else { continue }
            let incoming = SyncFolder(syncID: syncID, name: name, pinnedAt: optionalDate(item, "pinnedAt"), updatedAt: date(item, "updatedAt"))
            if let index = metadata.folders.firstIndex(where: { $0.syncID.caseInsensitiveCompare(syncID) == .orderedSame || $0.name == name }) {
                if metadata.folders[index].updatedAt <= incoming.updatedAt { metadata.folders[index] = incoming }
            } else { metadata.folders.append(incoming) }
        }
    }

    private static func mergeProfile(_ value: Any?, archive: inout LibraryArchive, metadata: inout SyncMetadata) {
        guard let item = value as? [String: Any] else { return }
        let remoteNameAt = date(item, "nameUpdatedAt")
        if remoteNameAt > (metadata.nameUpdatedAt ?? .distantPast) {
            archive.userName = string(item, "name", fallback: "书友")
            metadata.nameUpdatedAt = remoteNameAt
            metadata.nameFingerprint = archive.userName
        }
        let remoteAvatarAt = date(item, "avatarUpdatedAt")
        if remoteAvatarAt > (metadata.avatarUpdatedAt ?? .distantPast) {
            metadata.avatarHash = string(item, "avatarHash")
            metadata.avatarUpdatedAt = remoteAvatarAt
        }
    }

    private static func mergeSettings(_ value: Any?, archive: inout LibraryArchive, metadata: inout SyncMetadata) {
        guard let item = value as? [String: Any] else { return }
        let updatedAt = date(item, "updatedAt")
        guard updatedAt > (metadata.settingsUpdatedAt ?? .distantPast) else { return }
        archive.preferences.textSize = double(item, "textSizeSp", fallback: archive.preferences.textSize)
        let multiplier = double(item, "lineSpacingMultiplier", fallback: 1.5)
        archive.preferences.lineSpacing = max(0, (multiplier - 1) * archive.preferences.textSize)
        archive.preferences.theme = theme(int(item, "themeMode"))
        archive.preferences.mode = int(item, "readMode") == 0 ? .paged : .scroll
        archive.preferences.font = font(int(item, "fontMode"))
        archive.preferences.paragraphSpacing = double(item, "paragraphSpacingDp", fallback: archive.preferences.paragraphSpacing)
        archive.preferences.firstLineIndent = int(item, "firstLineIndentEm")
        archive.preferences.pageMargin = double(item, "pageMarginDp", fallback: archive.preferences.pageMargin)
        metadata.settingsUpdatedAt = updatedAt
        metadata.androidLineSpacingMultiplier = multiplier
        metadata.androidPageTurnMode = int(item, "pageTurnMode")
        archive.preferences.simulatedTurn = metadata.androidPageTurnMode == 1
        metadata.settingsFingerprint = preferenceFingerprint(archive.preferences)
    }

    private static func mergeReadingEvents(_ value: Any?, archive: inout LibraryArchive) {
        guard let items = value as? [[String: Any]] else { return }
        var known = Set(archive.readingEvents.compactMap(\.syncID))
        for item in items {
            let syncID = string(item, "syncId")
            guard !syncID.isEmpty, known.insert(syncID).inserted else { continue }
            archive.readingEvents.append(ReadingEvent(
                bookID: nil,
                startedAt: parsedDay(string(item, "date")) ?? date(item, "createdAt"),
                duration: Double(int64(item, "readingMillis")) / 1000,
                syncID: syncID,
                syncDate: string(item, "date"),
                syncCreatedAt: date(item, "createdAt")
            ))
        }
    }

    static func buildManifest(archive: LibraryArchive, metadata: SyncMetadata) throws -> Data {
        let finished = archive.books.filter { $0.pendingDownloadID == nil }
        let books: [[String: Any]] = finished.map { book in
            [
                "syncId": book.syncID, "contentHash": book.syncContentHash ?? "", "updatedAt": millis(book.updatedAt),
                "title": book.title, "author": book.author, "fileType": book.syncFileType, "category": book.category,
                "description": book.bookDescription, "totalChapters": book.chapters.count,
                "currentChapterIndex": book.currentChapterIndex, "scrollY": book.scrollY ?? 0,
                "currentPageIndex": book.currentPageIndex, "currentPageStartOffset": book.androidOffset(book.currentPageStartOffset, chapter: book.currentChapterIndex),
                "chapterSplitMode": book.chapterSplitMode ?? 0,
                "pinnedAt": book.isPinned ? millis(book.pinnedAt ?? book.updatedAt) : 0,
                "finishedAt": book.finishedAt.map(millis) ?? 0, "createdAt": millis(book.createdAt)
            ]
        }
        let bookmarks = finished.flatMap { book in
            book.bookmarks.map { bookmark -> [String: Any] in
                [
                    "syncId": bookmark.syncID, "bookSyncId": book.syncID,
                    "chapterIndex": bookmark.chapterIndex, "pageIndex": bookmark.pageIndex,
                    "pageStartOffset": book.androidOffset(bookmark.pageStartOffset, chapter: bookmark.chapterIndex), "chapterTitle": bookmark.chapterTitle,
                    "summary": bookmark.summary, "createdAt": millis(bookmark.createdAt),
                    "updatedAt": millis(bookmark.updatedAt ?? bookmark.createdAt)
                ]
            }
        }
        let notes = finished.flatMap { book in
            book.notes.map { note -> [String: Any] in
                [
                    "syncId": note.syncID, "bookSyncId": book.syncID,
                    "chapterIndex": note.chapterIndex, "pageIndex": note.pageIndex ?? 0,
                    "pageStartOffset": book.androidOffset(note.pageStartOffset, chapter: note.chapterIndex, annotation: true), "chapterTitle": note.chapterTitle,
                    "selectedText": note.selectedText, "noteText": note.text, "replyToSyncId": note.parentID?.uuidString.lowercased() ?? "",
                    "color": note.androidColor ?? androidColor(note.color),
                    "createdAt": millis(note.createdAt), "updatedAt": millis(note.updatedAt)
                ]
            }
        }
        let folders = metadata.folders.map { folder -> [String: Any] in
            ["syncId": folder.syncID, "name": folder.name, "pinnedAt": folder.pinnedAt.map(millis) ?? 0, "updatedAt": millis(folder.updatedAt)]
        }
        let events = archive.readingEvents.map { event -> [String: Any] in
            [
                "syncId": event.syncID ?? event.id.uuidString,
                "date": event.syncDate ?? dayString(event.startedAt),
                "readingMillis": Int64(max(0, event.duration) * 1000),
                "createdAt": millis(event.syncCreatedAt ?? event.startedAt)
            ]
        }
        let tombstones = metadata.tombstones.map { ["type": $0.type, "syncId": $0.syncID, "deletedAt": millis($0.deletedAt)] as [String: Any] }
        let preferences = archive.preferences
        let settings: [String: Any] = [
            "updatedAt": millis(metadata.settingsUpdatedAt ?? Date()),
            "textSizeSp": preferences.textSize,
            "lineSpacingMultiplier": metadata.androidLineSpacingMultiplier ?? (1 + preferences.lineSpacing / max(1, preferences.textSize)),
            "themeMode": themeMode(preferences.theme), "readMode": preferences.mode == .paged ? 0 : 1,
            "fontMode": fontMode(preferences.font), "paragraphSpacingDp": preferences.paragraphSpacing,
            "firstLineIndentEm": preferences.firstLineIndent, "pageMarginDp": Int(preferences.pageMargin.rounded()),
            "pageTurnMode": preferences.simulatedTurn.map { $0 ? 1 : 0 } ?? metadata.androidPageTurnMode ?? 0
        ]
        let rootObject: [String: Any] = [
            "schema": 1, "deviceId": metadata.deviceID, "updatedAt": millis(Date()),
            "profile": [
                "name": archive.userName, "nameUpdatedAt": millis(metadata.nameUpdatedAt ?? Date()),
                "avatarHash": metadata.avatarHash, "avatarUpdatedAt": metadata.avatarUpdatedAt.map(millis) ?? 0
            ],
            "readerSettings": settings, "books": books, "bookmarks": bookmarks, "notes": notes,
            "folders": folders, "readingEvents": events, "tombstones": tombstones
        ]
        return try JSONSerialization.data(withJSONObject: rootObject, options: [.sortedKeys])
    }

    private static func parseManifest(_ data: Data) throws -> [String: Any] {
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any], int(object, "schema") == 1, object["books"] is [[String: Any]] else {
            throw LibraryError.invalidBackup
        }
        return object
    }

    private static func isDeleted(_ item: [String: Any], type: String, metadata: SyncMetadata) -> Bool {
        let syncID = string(item, "syncId")
        let changed = date(item, "updatedAt")
        return metadata.tombstones.contains { $0.type == type && $0.syncID.caseInsensitiveCompare(syncID) == .orderedSame && $0.deletedAt >= changed }
    }

    private static func preferenceFingerprint(_ value: ReaderPreferences) -> String {
        "\(value.textSize)|\(value.lineSpacing)|\(value.paragraphSpacing)|\(value.firstLineIndent)|\(value.pageMargin)|\(value.theme.rawValue)|\(value.font.rawValue)|\(value.mode.rawValue)|\(value.simulatedTurn == true)"
    }

    private static func string(_ object: [String: Any], _ key: String, fallback: String = "") -> String {
        object[key] as? String ?? fallback
    }
    private static func int64(_ object: [String: Any], _ key: String) -> Int64 { (object[key] as? NSNumber)?.int64Value ?? 0 }
    private static func int(_ object: [String: Any], _ key: String) -> Int { (object[key] as? NSNumber)?.intValue ?? 0 }
    private static func double(_ object: [String: Any], _ key: String, fallback: Double) -> Double { (object[key] as? NSNumber)?.doubleValue ?? fallback }
    private static func date(_ object: [String: Any], _ key: String) -> Date { Date(timeIntervalSince1970: Double(int64(object, key)) / 1000) }
    private static func optionalDate(_ object: [String: Any], _ key: String) -> Date? { int64(object, key) > 0 ? date(object, key) : nil }
    private static func millis(_ date: Date) -> Int64 { Int64((date.timeIntervalSince1970 * 1000).rounded()) }
    private static func clamped(_ index: Int, count: Int) -> Int { count > 0 ? min(max(0, index), count - 1) : 0 }

    private static func dayString(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.calendar = .current
        formatter.locale = .current
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }

    private static func parsedDay(_ value: String) -> Date? {
        guard !value.isEmpty else { return nil }
        let formatter = DateFormatter()
        formatter.calendar = .current
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.date(from: value)
    }

    private static func theme(_ mode: Int) -> ReaderTheme { [.light, .dark, .eyeCare, .paper, .gray, .deepGreen][min(max(0, mode), 5)] }
    private static func themeMode(_ theme: ReaderTheme) -> Int { [ReaderTheme.light, .dark, .eyeCare, .paper, .gray, .deepGreen].firstIndex(of: theme) ?? 0 }
    private static func font(_ mode: Int) -> ReaderFont { mode == 1 ? .serif : (mode == 2 ? .rounded : .system) }
    private static func fontMode(_ font: ReaderFont) -> Int { font == .serif ? 1 : (font == .rounded ? 2 : 0) }
    private static func noteColor(_ value: Int) -> NoteColor {
        switch value & 0x00FFFFFF {
        case 0x9BE7A5, 0xA5D6A7: .green
        case 0x90CAF9, 0x81D4FA: .blue
        case 0xF48FB1, 0xF8BBD0: .pink
        default: .yellow
        }
    }
    private static func androidColor(_ value: NoteColor) -> Int {
        switch value {
        case .yellow: 0x66FFE08A
        case .green: 0x669BE7A5
        case .blue: 0x6690CAF9
        case .pink: 0x66F48FB1
        }
    }
}
