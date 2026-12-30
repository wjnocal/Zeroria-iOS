import Combine
import Foundation

@MainActor
final class LibraryStore: ObservableObject {
    @Published var archive: LibraryArchive {
        didSet { revision &+= 1; scheduleSave(); cloud.shelfChanged() }
    }
    let existingInstallation: Bool
    let cloud: CloudHub
    @Published var errorMessage: String?
    @Published var isImporting = false
    @Published var syncStatus = ""
    @Published var syncing = false
    @Published var conflict: ProgressConflict?
    private var resolutions: [UUID: Bool] = [:]

    func sync(automatic: Bool = false) async {
        guard !syncing, conflict == nil, let config = archive.webDAV else { return }
        if config.protocolVersion == 2 || cloud.state?.enabled == true {
            await cloud.execute(.sync, automatic: automatic)
            return
        }
        guard !cloud.busy, !cloud.blocked, (config.protocolVersion ?? 1) == 1 else { return }
        let password = WebDAVPasswordStore.load(for: config)
        guard !password.isEmpty else { syncStatus = "请重新输入密码"; return }
        syncing = true
        defer { syncing = false }
        syncStatus = "正在合并书架与进度…"
        let baseline = revision
        do {
            var legacy = archive
            legacy.readingEvents.removeAll { $0.cloudAccount != nil }
            legacy.syncMetadata?.tombstones.removeAll { $0.cloudAccount != nil }
            let result = try await AndroidSyncEngine.synchronize(archive: legacy, configuration: config,
                                                                  password: password, resolutions: resolutions)
            guard revision == baseline else {
                syncStatus = "同步期间本地内容已变化，已保留本机修改，请再次同步。"
                return
            }
            var merged = result.archive
            merged.syncMetadata?.tombstones.append(contentsOf: (archive.syncMetadata?.tombstones ?? []).filter { $0.cloudAccount != nil })
            let logged = Set(merged.readingEvents.map(\.id))
            merged.readingEvents += archive.readingEvents.filter { $0.cloudAccount != nil && !logged.contains($0.id) }
            try persist(merged)
            archive = merged
            resolutions.removeAll()
            syncStatus = "同步完成 · 上传 \(result.uploadedBooks) 本，下载 \(result.downloadedBooks) 本"
            UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: "webdav.last")
        } catch let issue as ProgressConflict {
            syncStatus = issue.localizedDescription
            if !automatic { conflict = issue }
        } catch {
            syncStatus = error.localizedDescription
        }
    }

    func resolve(_ issue: ProgressConflict, keepRemote: Bool) {
        resolutions[issue.remoteID] = keepRemote
        conflict = nil
        Task { await sync() }
    }

    func disconnect() {
        guard !syncing, let current = archive.webDAV else { return }
        cloud.stop()
        var updated = archive
        updated.webDAV = nil
        do { try persist(updated) }
        catch { syncStatus = CloudError.local.localizedDescription; return }
        let cleared = WebDAVPasswordStore.save("", for: current)
        UserDefaults.standard.removeObject(forKey: "webdav.last")
        UserDefaults.standard.removeObject(forKey: "webdav.auto")
        archive = updated
        resetDAVContext()
        syncStatus = cleared ? "" : "已经断开连接，本机钥匙串暂时无法清除凭据"
    }

    func resetDAVContext() {
        resolutions = [:]
        conflict = nil
        cloud.attach(self)
    }

    func persist(_ snapshot: LibraryArchive) throws {
        pendingSave?.cancel()
        do { try writer.sync { try disk.save(snapshot) } }
        catch { scheduleSave(); throw error }
    }

    func setAvatar(_ data: Data?) {
        archive.avatar = data
        var metadata = archive.syncMetadata ?? SyncMetadata()
        metadata.avatarUpdatedAt = Date()
        metadata.avatarHash = data.map(AndroidBookArchive.sha256) ?? ""
        archive.syncMetadata = metadata
    }

    private(set) var revision = 0
    private var pendingSave: DispatchWorkItem?
    private let writer = DispatchQueue(label: "reader.archive", qos: .utility)
    private let disk: LibraryDisk
    private let encoder: JSONEncoder

    init(directoryOverride: URL? = nil) {
        let applicationSupport = ReaderIdentity.storageRoot
        var directory = applicationSupport.appendingPathComponent("NovelReader", isDirectory: true)
        #if DEBUG
        if ProcessInfo.processInfo.readerIsTesting {
            directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        }
        #endif
        if let directoryOverride { directory = directoryOverride }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        existingInstallation = FileManager.default.fileExists(atPath:directory.appendingPathComponent("Library.json").path)
        disk = LibraryDisk(directory: directory)
        cloud = CloudHub(root: directory)

        let encoder = JSONEncoder()
        encoder.outputFormatting = []
        encoder.dateEncodingStrategy = .millisecondsSince1970
        self.encoder = encoder

        do { archive = try disk.load() }
        catch {
            archive = LibraryArchive()
            errorMessage = "本机书架读取失败，已禁止覆盖原数据。请重新打开应用或从备份恢复。"
        }
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-ReaderUITest") && ProcessInfo.processInfo.arguments.contains("-LongPagedFixture") {
            let text = (1...86).map { "第\($0)段。清风徐来，水波不兴。窗前明月与江水，照见独行人的归途。🌙" }.joined(separator:"\n")
            let chapter = Chapter(title:"第一章",content:text)
            archive = LibraryArchive(books:[BookRecord(title:"横江记",author:"样本",fileType:.txt,chapters:[chapter])])
        }
        if ProcessInfo.processInfo.arguments.contains("-ReaderUITest") && ProcessInfo.processInfo.arguments.contains("-LongScrollFixture") {
            let chapters = (1...12).map { i in
                Chapter(title:"第\(i)章 · 江畔",content:String(repeating:"山色有无中，江流天地外。轻舟已过万重山。\n\n",count: 7))
            }
            archive = LibraryArchive(books:[BookRecord(title:"江畔纪行",author:"测试",fileType:.txt,chapters:chapters)],
                                     preferences:ReaderPreferences(mode:.scroll))
        }
        if ProcessInfo.processInfo.arguments.contains("-ReaderUITest"),
           ProcessInfo.processInfo.arguments.contains("-ComicFixture"),
           let image = Bundle.main.url(forResource: "River", withExtension: "png"),
           let data = try? Data(contentsOf: image) {
            let zip = StoredZIP.create(entries: [("1.png", data), ("2.png", data)])
            if let comic = try? ComicParser.parse(data: zip, fallbackTitle: "江畔画册") {
                archive = LibraryArchive(books: [comic])
            }
        }
        #endif
        cloud.attach(self)
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-CloudFixture") { prepareCloudPreview() }
        #endif
    }

    var books: [BookRecord] { archive.books }

    func book(id: UUID) -> BookRecord? {
        archive.books.first { $0.id == id }
    }

    private var importsInProgress = 0

    @discardableResult
    func importBooks(from urls: [URL]) async -> BookRecord? {
        guard !urls.isEmpty else { return nil }
        var lastImported: BookRecord?
        importsInProgress += 1
        isImporting = true
        defer {
            importsInProgress -= 1
            isImporting = importsInProgress != 0
        }

        for url in urls {
            do {
                let imported = try await Task.detached(priority: .userInitiated) {
                    try BookImporter.importBook(from: url)
                }.value
                guard !archive.books.contains(where: { $0.title == imported.title && $0.author == imported.author && ($0.fileType == .comic) == (imported.fileType == .comic) }) else {
                    throw LibraryError.duplicateBook(imported.title)
                }
                archive.books.insert(imported, at: 0)
                lastImported = imported
            } catch {
                errorMessage = error.localizedDescription
            }
        }
        return lastImported
    }

    @discardableResult
    func rebind(_ id: UUID, to new: BookRecord) -> Bool {
        guard !new.chapters.isEmpty, let position = archive.books.firstIndex(where:{ $0.id == id }),
              archive.books[position].pendingDownloadID == nil else { return false }
        var snapshot = archive
        var copy = snapshot.books[position]
        var map = BookRelocation(from:copy.chapters,to:new.chapters)
        let anchor = map.position(copy.currentChapterIndex,copy.currentPageStartOffset)
        copy.chapters = new.chapters
        copy.author = new.author
        copy.coverData = new.coverData ?? copy.coverData
        copy.originalData = new.originalData
        copy.originalExtension = new.originalExtension
        copy.fileType = new.fileType
        copy.chapterSplitMode = new.chapterSplitMode
        copy.bookDescription = new.bookDescription
        copy.origin = nil
        copy.remoteFileType = nil
        copy.expectedChapters = nil
        copy.syncContentHash = nil
        copy.currentChapterIndex = anchor.index
        copy.currentPageStartOffset = anchor.offset ?? 0
        copy.currentPageIndex = 0
        copy.scrollY = nil
        copy.updatedAt = Date()
        for i in copy.bookmarks.indices {
            let mark = copy.bookmarks[i]
            let spot = map.position(mark.chapterIndex,mark.pageStartOffset)
            copy.bookmarks[i].chapterIndex = spot.index
            copy.bookmarks[i].chapterTitle = new.chapters[spot.index].title
            copy.bookmarks[i].pageStartOffset = spot.offset
            copy.bookmarks[i].pageIndex = 0
            copy.bookmarks[i].updatedAt = copy.updatedAt
        }
        for i in copy.notes.indices {
            let note = copy.notes[i]
            let spot = map.position(note.chapterIndex,note.pageStartOffset,quote:note.selectedText)
            copy.notes[i].chapterIndex = spot.index
            copy.notes[i].chapterTitle = new.chapters[spot.index].title
            copy.notes[i].pageStartOffset = spot.offset
            copy.notes[i].pageIndex = 0
            copy.notes[i].updatedAt = copy.updatedAt
        }
        // The old body and any pending updates remain intact if disk writes fail.
        snapshot.books[position] = copy
        do { try persist(snapshot) }
        catch { return false }
        archive = snapshot
        for job in OnlineDownloadManager.shared.jobs where job.appendingTo == id && job.state != .completed {
            OnlineDownloadManager.shared.cancel(job.id)
        }
        UserDefaults.standard.removeObject(forKey: "auto.\(id)")
        return true
    }

    func importWebPage(title: String, sourceURL: URL?, text: String) throws {
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "网页小说" : title
        var book = try TXTParser.parse(data: Data(text.utf8), fallbackTitle: cleanTitle)
        book.fileType = .web
        book.author = sourceURL?.host ?? "在线阅读"
        book.bookDescription = sourceURL?.absoluteString ?? ""
        guard !archive.books.contains(where: { $0.title == book.title && $0.author == book.author }) else {
            throw LibraryError.duplicateBook(book.title)
        }
        archive.books.insert(book, at: 0)
    }

    func addDownloadedBook(_ book: BookRecord) throws {
        guard !archive.books.contains(where: {
            ($0.fileType == .comic) == (book.fileType == .comic)
                && ($0.origin != nil && book.origin != nil ? $0.origin?.id == book.origin?.id :
                    $0.title.localizedCaseInsensitiveCompare(book.title) == .orderedSame && $0.author == book.author)
        }) else {
            throw LibraryError.duplicateBook(book.title)
        }
        archive.books.insert(book, at: 0)
        queueMissingCovers([book])
    }

    private var coverQueue = [UUID]()
    private var coverWorker: Task<Void, Never>?
    private var lastCoverAttempt = [UUID: Date]()

    func queueMissingCovers(_ candidates: [BookRecord]) {
        guard !ProcessInfo.processInfo.readerIsTesting else { return }
        for book in candidates.reversed() where book.coverData == nil && book.origin != nil {
            guard !coverQueue.contains(book.id),
                  Date().timeIntervalSince(lastCoverAttempt[book.id] ?? .distantPast) > 3600 else { continue }
            coverQueue.insert(book.id, at: 0)
        }
        guard coverWorker == nil, !coverQueue.isEmpty else { return }
        coverWorker = Task { [weak self] in
            guard let self else { return }
            defer { self.coverWorker = nil }
            while !self.coverQueue.isEmpty {
                let id = self.coverQueue.removeFirst()
                self.lastCoverAttempt[id] = Date()
                await self.fillMissingCover(id) { title, author in
                    await QidianCoverLookup.shared.cover(title:title, author:author)
                }
                if !self.coverQueue.isEmpty { try? await Task.sleep(for:.seconds(1)) }
            }
        }
    }

    func fillMissingCover(_ id: UUID, lookup: (String, String) async -> Data?) async {
        guard let book = book(id:id), book.coverData == nil, let source = book.origin,
              let bytes = await lookup(source.bookName, source.author),
              QidianCoverStore.validImage(bytes) else { return }
        // The reader may have changed the cover, replaced the file, or deleted
        // the book during the request. Never write an old copy of the book back.
        while syncing && !Task.isCancelled { try? await Task.sleep(for:.milliseconds(300)) }
        guard !Task.isCancelled, let current = self.book(id:id), current.origin == source,
              current.coverData == nil else { return }
        updateBook(id:id) {
            $0.coverData = bytes
            $0.syncContentHash = nil
        }
    }

    func deleteBooks(_ ids: Set<UUID>) {
        for id in ids {
            for job in OnlineDownloadManager.shared.jobs where job.appendingTo == id && job.state != .completed {
                OnlineDownloadManager.shared.cancel(job.id)
            }
            if let job = book(id: id)?.pendingDownloadID { OnlineDownloadManager.shared.cancel(job) }
            deleteBook(id: id)
        }
    }

    func deleteBook(id: UUID) {
        addTombstone(type: "book", syncID: book(id: id)?.syncID ?? id.uuidString.lowercased())
        if let book = archive.books.first(where: { $0.id == id }) {
            for bookmark in book.bookmarks { addTombstone(type: "bookmark", syncID: bookmark.syncID) }
            for note in book.notes { addTombstone(type: "note", syncID: note.syncID) }
        }
        archive.books.removeAll { $0.id == id }
        // Statistics are an immutable history, independent of shelf membership.
        for i in archive.readingEvents.indices where archive.readingEvents[i].bookID == id { archive.readingEvents[i].bookID = nil }
    }

    func updateBook(id: UUID, _ update: (inout BookRecord) -> Void) {
        guard let index = archive.books.firstIndex(where: { $0.id == id }) else { return }
        let before = archive.books[index]
        update(&archive.books[index])
        let after = archive.books[index]
        if before.chapters != after.chapters || before.originalData != after.originalData || before.coverData != after.coverData {
            archive.books[index].syncContentHash = nil
        }
        archive.books[index].updatedAt = Date()
    }

    func togglePin(id: UUID) {
        updateBook(id: id) {
            $0.isPinned.toggle()
            $0.pinnedAt = $0.isPinned ? Date() : nil
        }
    }

    var categories: [String] { categories(comics: false) }

    func folders(comics: Bool) -> [SyncFolder] {
        (comics ? archive.comicFolders : archive.syncMetadata?.folders) ?? []
    }

    func categories(comics: Bool) -> [String] {
        let folders = folders(comics: comics)
        var names = Set(folders.map(\.name))
        let snapshot = books
        for i in snapshot.indices where (snapshot[i].fileType == .comic) == comics {
            names.insert(snapshot[i].category)
        }
        names.subtract(["全部","在读","已读完",""])
        return names.sorted { a,b in
            let x = folders.first { $0.name == a }?.pinnedAt
            let y = folders.first { $0.name == b }?.pinnedAt
            if x != y { return (x ?? .distantPast) > (y ?? .distantPast) }
            return a.localizedStandardCompare(b) == .orderedAscending
        }
    }

    func editFolder(_ old: String? = nil, name: String, pin: Bool? = nil, comics: Bool = false) {
        let value = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, !["全部","在读","已读完","未分类"].contains(value),
              old == value || !categories(comics: comics).contains(value) else { errorMessage = "请使用未占用的分类名称"; return }
        var meta = archive.syncMetadata ?? SyncMetadata()
        var group = folders(comics: comics)
        let existing = group.first { $0.name == old }
        var folder = existing ?? SyncFolder(syncID: UUID().uuidString.lowercased(), name: value, updatedAt: Date())
        folder.name = value
        folder.updatedAt = Date()
        if let pin { folder.pinnedAt = pin ? Date() : nil }
        group.removeAll { $0.syncID == folder.syncID }
        group.append(folder)
        if comics { archive.comicFolders = group }
        else { meta.folders = group; archive.syncMetadata = meta }
        if let old, old != value {
            for book in books where (book.fileType == .comic) == comics && book.category == old { updateBook(id: book.id) { $0.category = value } }
        }
    }

    func dissolveFolder(_ name: String, comics: Bool = false) {
        guard name != "未分类" else { return }
        if comics { archive.comicFolders?.removeAll { $0.name == name } }
        else if let folder = archive.syncMetadata?.folders.first(where: { $0.name == name }) {
            archive.syncMetadata?.folders.removeAll { $0.syncID == folder.syncID }
            addTombstone(type: "folder", syncID: folder.syncID)
        }
        for book in books where (book.fileType == .comic) == comics && book.category == name { updateBook(id: book.id) { $0.category = "未分类" } }
    }

    func toggleFinished(id: UUID) {
        updateBook(id: id) { book in
            if book.finishedAt == nil {
                book.finishedAt = Date()
            } else {
                book.finishedAt = nil
            }
        }
    }

    func updateProgress(bookID: UUID, chapterIndex: Int, pageIndex: Int = 0, offset: Int = 0, scrollY: Int = 0) {
        updateBook(id: bookID) { book in
            guard !book.chapters.isEmpty else { return }
            book.currentChapterIndex = min(max(0, chapterIndex), book.chapters.count - 1)
            book.currentPageIndex = max(0, pageIndex)
            book.currentPageStartOffset = offset
            book.scrollY = scrollY
            book.lastReadAt = Date()
        }
    }

    func toggleBookmark(bookID: UUID, chapterIndex: Int, pageIndex: Int, offset: Int = 0, summary: String) {
        var removedSyncID: String?
        updateBook(id: bookID) { book in
            if let existing = book.bookmarks.firstIndex(where: {
                $0.chapterIndex == chapterIndex && ($0.pageStartOffset.map { $0 == offset } ?? ($0.pageIndex == pageIndex))
            }) {
                let removedID = book.bookmarks[existing].syncID
                book.bookmarks.remove(at: existing)
                removedSyncID = removedID
            } else {
                let title = book.chapters.indices.contains(chapterIndex)
                    ? book.chapters[chapterIndex].title
                    : "未知章节"
                book.bookmarks.append(
                    Bookmark(
                        chapterIndex: chapterIndex,
                        pageIndex: pageIndex,
                        pageStartOffset: offset,
                        chapterTitle: title,
                        summary: summary
                    )
                )
            }
        }
        if let removedSyncID { addTombstone(type: "bookmark", syncID: removedSyncID) }
    }

    func isBookmarked(bookID: UUID, chapterIndex: Int, pageIndex: Int, offset: Int = 0) -> Bool {
        book(id: bookID)?.bookmarks.contains {
            $0.chapterIndex == chapterIndex && ($0.pageStartOffset.map { $0 == offset } ?? ($0.pageIndex == pageIndex))
        } == true
    }

    func removeBookmark(bookID: UUID, id: UUID) {
        guard let mark = book(id: bookID)?.bookmarks.first(where: { $0.id == id }) else { return }
        updateBook(id: bookID) { $0.bookmarks.removeAll { $0.id == id } }
        addTombstone(type: "bookmark", syncID: mark.syncID)
    }

    func addNote(bookID: UUID, chapterIndex: Int, selectedText: String, text: String, color: NoteColor) {
        updateBook(id: bookID) { book in
            let chapterTitle = book.chapters.indices.contains(chapterIndex)
                ? book.chapters[chapterIndex].title
                : "未知章节"
            book.notes.append(
                ReadingNote(
                    chapterIndex: chapterIndex,
                    chapterTitle: chapterTitle,
                    selectedText: selectedText,
                    text: text,
                    color: color
                )
            )
        }
    }

    func deleteNote(bookID: UUID, noteID: UUID) {
        guard let note = book(id: bookID)?.notes.first(where: { $0.id == noteID }) else { return }
        addTombstone(type: "note", syncID: note.syncID)
        updateBook(id: bookID) { $0.notes.removeAll { $0.id == noteID } }
    }

    func recordReadingSession(bookID: UUID?, startedAt: Date, until end: Date = Date(), calendar: Calendar = .current) {
        guard end.timeIntervalSince(startedAt) >= 3 else { return }
        var cursor = startedAt
        while cursor < end, let day = calendar.dateInterval(of: .day, for: cursor) {
            let stop = min(end, day.end)
            archive.readingEvents.append(ReadingEvent(bookID: bookID, startedAt: cursor, duration: stop.timeIntervalSince(cursor), syncID: UUID().uuidString, cloudAccount: archive.webDAV?.v2Scope))
            cursor = stop
        }
    }

    func minutesRead(on date: Date, calendar: Calendar = .current) -> Int {
        Int(archive.readingEvents
            .filter { calendar.isDate($0.startedAt, inSameDayAs: date) }
            .reduce(0) { $0 + $1.duration } / 60)
    }

    var totalReadingMinutes: Int {
        Int(archive.readingEvents.reduce(0) { $0 + $1.duration } / 60)
    }

    var currentStreak: Int {
        let calendar = Calendar.current
        var day = calendar.startOfDay(for: Date())
        var streak = 0
        let days = Set(archive.readingEvents.filter { $0.duration > 0 }.map { calendar.startOfDay(for: $0.startedAt) })
        if !days.contains(day) { day = calendar.date(byAdding: .day, value: -1, to: day) ?? day }
        while days.contains(day) {
            streak += 1
            guard let previous = calendar.date(byAdding: .day, value: -1, to: day) else { break }
            day = previous
        }
        return streak
    }

    func backupData() throws -> Data {
        guard !archive.books.contains(where: { $0.pendingDownloadID != nil }) else { throw LibraryError.incompleteBook }
        var backup = archive
        backup.webDAV = nil
        return try encoder.encode(backup)
    }

    func restore(from data: Data) throws {
        let decoder = LibraryDisk.decoder()
        guard let restored = try? decoder.decode(LibraryArchive.self, from: data), LibraryDisk.valid(restored) else {
            throw LibraryError.invalidBackup
        }
        var safe = restored
        safe.webDAV = archive.webDAV
        for i in safe.books.indices {
            let total = safe.books[i].chapters.count
            guard total > 0 else { throw LibraryError.invalidBackup }
            safe.books[i].currentChapterIndex = max(0, min(safe.books[i].currentChapterIndex, total - 1))
        }
        guard Set(safe.books.map(\.id)).count == safe.books.count else { throw LibraryError.invalidBackup }
        pendingSave?.cancel()
        try writer.sync { try disk.save(safe, restoring: true) }
        archive = safe
    }

    func replaceAfterSync(_ synchronized: LibraryArchive) {
        archive = synchronized
    }

    func addTombstone(type: String, syncID: String) {
        var metadata = archive.syncMetadata ?? SyncMetadata()
        let tombstone = SyncTombstone(type: type, syncID: syncID, deletedAt: Date(), cloudAccount: archive.webDAV?.v2Scope)
        metadata.tombstones.removeAll { $0.type == type && $0.syncID == syncID && $0.cloudAccount == tombstone.cloudAccount }
        metadata.tombstones.append(tombstone)
        archive.syncMetadata = metadata
    }

    private func scheduleSave() {
        pendingSave?.cancel()
        let snapshot = archive
        let work = DispatchWorkItem { [weak self, disk] in
            do {
                try disk.save(snapshot)
            } catch {
                Task { @MainActor in self?.errorMessage = "保存失败：\(error.localizedDescription)" }
            }
        }
        pendingSave = work
        writer.asyncAfter(deadline: .now() + 0.5, execute: work)
    }

    func commit() throws {
        pendingSave?.cancel()
        let snapshot = archive
        try writer.sync { try disk.save(snapshot) }
    }

    func flush() {
        do {
            try commit()
        } catch {
            errorMessage = "保存失败：\(error.localizedDescription)"
        }
    }
}
