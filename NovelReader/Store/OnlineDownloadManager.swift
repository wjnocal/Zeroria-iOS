import BackgroundTasks
import Combine
import Foundation
import UIKit

enum OnlineDownloadState: String, Codable, Sendable {
    case paused
    case queued
    case running
    case completed
    case failed

    var label: String {
        switch self {
        case .paused: "已暂停"
        case .queued: "等待继续"
        case .running: "正在下载"
        case .completed: "已加入书架"
        case .failed: "下载失败"
        }
    }
}

struct OnlineDownloadJob: Identifiable, Codable, Sendable {
    var id: UUID
    var detail: OnlineBookDetail
    var state: OnlineDownloadState
    var completedIndices: Set<Int>
    var currentChapter: String
    var errorMessage: String?
    var createdAt: Date
    var completedBook: BookRecord?
    var deliveredToLibrary: Bool

    var format: BookFileType?
    var appendingTo: UUID?
    var baseCount: Int?
    var baseLastID: UUID?
    var searchID: UUID?
    var fanqieDecoderVersion: Int?
    var textOptions: DownloadTextOptions?
    var needsTextRepair: Bool {
        detail.source.id == "fanqie" && (fanqieDecoderVersion ?? 1) < FanqieTextDecoder.version
    }
    var completedCount: Int { completedIndices.count }
    var totalCount: Int { detail.chapters.count }
    var progress: Double { totalCount == 0 ? 0 : Double(completedCount) / Double(totalCount) }
}

@MainActor
final class OnlineDownloadManager: ObservableObject {
    static let shared = OnlineDownloadManager()
    static let backgroundTaskIdentifier = ReaderIdentity.id + ".online-download"

    @Published private(set) var jobs: [OnlineDownloadJob] = []

    @Published private(set) var repairs: [UUID: String] = [:]

    private let rootDirectory: URL
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder
    private let service: OnlineBookService?
    private weak var library: LibraryStore?
    private var activeTasks: [UUID: Task<Void, Never>] = [:]
    private var applicationBackgroundTasks: [UUID: UIBackgroundTaskIdentifier] = [:]
    private var canRun = false
    private var enteringBackground = false
    private var processingTask: BGProcessingTask?
#if targetEnvironment(macCatalyst)
    private var canContinue = false
#else
    private static let continuedID = ReaderIdentity.id + ".download.queue"
    private var continuedTask: BGTask?
    private var requestingContinuation = false
    private var continuedJobs = Set<UUID>()
    private var canContinue = false
#endif

    init(directory: URL? = nil, service: OnlineBookService? = nil) {
        let support = ReaderIdentity.storageRoot
        var location = directory
        #if DEBUG
        if location == nil && ProcessInfo.processInfo.readerIsTesting {
            location = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        }
        #endif
        rootDirectory = location ?? support
            .appendingPathComponent("NovelReader", isDirectory: true)
            .appendingPathComponent("OnlineDownloads", isDirectory: true)
        try? FileManager.default.createDirectory(at: rootDirectory, withIntermediateDirectories: true)

        encoder = JSONEncoder()
        encoder.outputFormatting = []
        encoder.dateEncodingStrategy = .iso8601
        decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        self.service = service ?? (try? OnlineBookService())

        loadJobs()
    }

    static func registerBackgroundTask() {
#if targetEnvironment(macCatalyst)
        return
#else
        if #available(iOS 26.0, *) {
            shared.canContinue = BGTaskScheduler.shared.register(forTaskWithIdentifier: continuedID, using: nil) { task in
                guard let task = task as? BGContinuedProcessingTask else { task.setTaskCompleted(success: false); return }
                Task { @MainActor in shared.handleContinuation(task) }
            }
        }
        BGTaskScheduler.shared.register(
            forTaskWithIdentifier: backgroundTaskIdentifier,
            using: nil
        ) { task in
            guard let task = task as? BGProcessingTask else {
                task.setTaskCompleted(success: false)
                return
            }
            Task { @MainActor in shared.handle(task) }
        }
#endif
    }

    // Only explicit downloads and user-initiated retries request a visible system task.
    private func requestContinuation(for job: OnlineDownloadJob) {
#if targetEnvironment(macCatalyst)
        return
#else
        guard #available(iOS 26.0, *), canContinue, UIApplication.shared.applicationState == .active else { return }
        continuedJobs.insert(job.id)
        if continuedTask != nil { reportProgress(); return }
        guard !requestingContinuation else { return }
        let request = BGContinuedProcessingTaskRequest(identifier: Self.continuedID,
                                                        title: "下载《\(job.detail.title)》", subtitle: "正在准备章节")
        request.strategy = .fail
        requestingContinuation = true
        do { try BGTaskScheduler.shared.submit(request) }
        catch { requestingContinuation = false; continuedJobs.removeAll() }
#endif
    }

#if !targetEnvironment(macCatalyst)
    @available(iOS 26.0, *)
    private func handleContinuation(_ task: BGContinuedProcessingTask) {
        requestingContinuation = false
        continuedTask = task
        task.expirationHandler = { [weak self, weak task] in
            Task { @MainActor in
                guard let self, let task, self.continuedTask === task else { return }
                self.continuedTask = nil
                for id in self.continuedJobs where self.jobs.contains(where: { $0.id == id && ($0.state == .running || $0.state == .queued) }) {
                    self.pause(id)
                }
                self.continuedJobs.removeAll()
                task.setTaskCompleted(success: false)
            }
        }
        for id in continuedJobs { endApplicationBackgroundTask(for: id) }
        reportProgress()
    }

    private func reportProgress() {
        guard #available(iOS 26.0, *), let task = continuedTask as? BGContinuedProcessingTask else { return }
        let tracked = jobs.filter { continuedJobs.contains($0.id) }
        let active = tracked.filter { $0.state == .running || $0.state == .queued }
        guard !active.isEmpty else {
            let success = !tracked.isEmpty && tracked.allSatisfy { $0.state == .completed && $0.deliveredToLibrary }
            if success { task.progress.completedUnitCount = task.progress.totalUnitCount }
            continuedTask = nil
            continuedJobs.removeAll()
            task.setTaskCompleted(success: success)
            return
        }
        let total = tracked.reduce(0) { $0 + $1.totalCount }
        let done = tracked.reduce(0) { $0 + $1.completedCount }
        task.progress.totalUnitCount = Int64(max(1, total))
        task.progress.completedUnitCount = Int64(done)
        task.updateTitle(active.count == 1 ? "下载《\(active[0].detail.title)》" : "下载 \(active.count) 本书",
                         subtitle: "已完成 \(done) / \(total) 章")
    }
#else
    private func reportProgress() { }
#endif

    func attach(library: LibraryStore) {
        self.library = library
        deliverCompletedBooks()
        if UIApplication.shared.applicationState != .background { foreground() }
        else if processingTask != nil { resumePendingJobs() }
    }

    func foreground() {
        canRun = true
        enteringBackground = false
        resumePendingJobs()
    }

    func background() {
        enteringBackground = true
        scheduleBackgroundProcessing()
    }

    @discardableResult
    func enqueue(_ detail: OnlineBookDetail, format: BookFileType = .txt, updating: BookRecord? = nil, searchID: UUID? = nil) -> UUID {
        let options = DownloadTextOptions.current
        if let existing = jobs.first(where: { entry in
            guard entry.state != .completed else { return false }
            if let updating { return entry.appendingTo == updating.id }
            return entry.appendingTo == nil && entry.detail.id == detail.id && (entry.format ?? .txt) == format
        }) {
            if (existing.state == .paused || existing.state == .failed) && existing.detail.id == detail.id && (existing.format ?? .txt) == format
                && existing.detail.chapters == detail.chapters { retry(existing.id) }
            else if existing.detail.chapters != detail.chapters && existing.state != .running {
                updateJob(existing.id) {
                    $0.state = .failed
                    $0.errorMessage = "目录已变化，请核对后再重试，已保存的章节仍在本机。"
                }
            }
            return existing.id
        }
        let job = OnlineDownloadJob(
            id: UUID(), detail: detail, state: .queued, completedIndices: [],
            currentChapter: "", errorMessage: nil, createdAt: Date(),
            completedBook: nil, deliveredToLibrary: false, format: format,
            appendingTo: updating?.id, baseCount: updating?.chapters.count, baseLastID: updating?.chapters.last?.id, searchID: searchID,
            fanqieDecoderVersion: detail.source.id == "fanqie" ? FanqieTextDecoder.version : nil, textOptions: options
        )
        jobs.insert(job, at: 0)
        persist(job)
        if updating == nil { requestContinuation(for: job) }
        resumePendingJobs()
        return job.id
    }

    func cancelSearchUpdates(_ searchID: UUID) {
        for job in jobs where job.searchID == searchID && job.state != .completed { cancel(job.id) }
    }

    func retry(_ id: UUID) {
        guard repairs[id] == nil else { return }
        guard let job = jobs.first(where: { $0.id == id && ($0.state == .paused || $0.state == .failed) }) else { return }
        updateJob(id) {
            $0.state = .queued
            $0.errorMessage = nil
        }
        requestContinuation(for: job)
        resumePendingJobs()
    }

    func pause(_ id: UUID) {
        updateJob(id) { $0.state = .paused }
        activeTasks[id]?.cancel()
        reportProgress()
    }

    func cancel(_ id: UUID) {
        activeTasks[id]?.cancel()
        activeTasks[id] = nil
        if let job = jobs.first(where: { $0.id == id }), let bookID = job.appendingTo,
           library?.book(id: bookID)?.pendingDownloadID == id {
            library?.updateBook(id: bookID) { $0.pendingDownloadID = nil; $0.expectedChapters = nil }
        }
        endApplicationBackgroundTask(for: id)
        jobs.removeAll { $0.id == id }
        reportProgress()
        try? FileManager.default.removeItem(at: jobDirectory(id))
        resumePendingJobs()
#if !targetEnvironment(macCatalyst)
        if jobs.allSatisfy({ $0.state == .completed || $0.state == .failed }) {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.backgroundTaskIdentifier)
        }
#endif
    }

    func resumePendingJobs() {
        guard canRun, library != nil else { return }
        for job in jobs.reversed() where job.state == .queued && activeTasks.count < 3 {
            guard !jobs.contains(where: { ($0.state == .running || repairs[$0.id] != nil) && $0.detail.source.id == job.detail.source.id }) else { continue }
            start(job.id)
        }
        finishProcessingTaskIfPossible()
    }

    func scheduleBackgroundProcessing() {
#if targetEnvironment(macCatalyst)
        return
#else
        guard jobs.contains(where: { $0.state == .queued || $0.state == .running }) else { return }
        let request = BGProcessingTaskRequest(identifier: Self.backgroundTaskIdentifier)
        request.requiresNetworkConnectivity = true
        request.requiresExternalPower = false
        request.earliestBeginDate = Date(timeIntervalSinceNow: 30)
        try? BGTaskScheduler.shared.submit(request)
#endif
    }

    private func start(_ id: UUID) {
        guard service != nil, activeTasks[id] == nil,
              let job = jobs.first(where: { $0.id == id }),
              job.state == .queued || job.state == .failed else { return }
        updateJob(id) {
            $0.state = .running
            $0.errorMessage = nil
        }
#if targetEnvironment(macCatalyst)
        if processingTask == nil { beginApplicationBackgroundTask(for: id) }
#else
        if processingTask == nil && (continuedTask == nil || !continuedJobs.contains(id)) { beginApplicationBackgroundTask(for: id) }
#endif
        activeTasks[id] = Task { [weak self] in await self?.run(id) }
    }

    // A rendered string cannot be decoded a second time. Fetch the original references and
    // replace only the verified prefix, keeping chapter IDs, annotations and reading progress.
    func repairText(_ id: UUID) {
        guard let job = jobs.first(where: { $0.id == id }), job.needsTextRepair,
              job.state == .completed || job.state == .paused || job.state == .failed,
              activeTasks[id] == nil, let service else { return }
        guard repairs.isEmpty, !jobs.contains(where: { $0.state == .running && $0.detail.source.id == "fanqie" }) else {
            updateJob(id) { $0.errorMessage = "请等当前番茄任务完成或暂停后再修复" }
            return
        }
        repairs[id] = "正在检查目录…"
        activeTasks[id] = Task {
            defer {
                repairs[id] = nil
                activeTasks[id] = nil
                resumePendingJobs()
            }
            do { try await repairPrefix(job, service: service) }
            catch {
                if !Task.isCancelled { updateJob(id) { $0.errorMessage = error.localizedDescription } }
            }
        }
    }

    func stopRepair(_ id: UUID) {
        if repairs[id] != nil { activeTasks[id]?.cancel() }
    }

    private func repairPrefix(_ job: OnlineDownloadJob, service: OnlineBookService) async throws {
        guard let library else { throw LibraryError.invalidBackup }
        let id = job.id
        let bookID = job.appendingTo ?? id
        let base = job.baseCount ?? 0
        let saved = library.book(id: bookID)
        guard base >= 0, base <= (saved?.chapters.count ?? 0),
              job.state != .completed || saved != nil else { throw LibraryError.invalidBackup }
        let count = min(job.totalCount, (saved?.chapters.count ?? 0) - base)
        let slice = base..<(base + count)
        if let saved, count > 0 {
            let original = job.appendingTo == nil
                ? saved.origin?.url == job.detail.result.url
                : base > 0 && saved.chapters[base - 1].id == job.baseLastID
            guard original, saved.chapters[slice].map(\.title) == job.detail.chapters.prefix(count).map(\.title) else {
                throw OnlineBookError.unsupportedPage("书架目录已改变，已保留原正文")
            }
            var preview = job.detail
            preview.chapters = Array(preview.chapters.prefix(count))
            let corrected = try await service.download(preview, progress: { [weak self] done, total, _ in
                self?.repairs[id] = "正在修复正文 \(done)/\(total)"
            })
            try Task.checkCancellation()
            guard jobs.contains(where: { $0.id == id }), let current = library.book(id: bookID),
                  current.chapters.count >= slice.upperBound, current.chapters[slice] == saved.chapters[slice],
                  corrected.chapters.count == count else {
                throw OnlineBookError.unsupportedPage("书籍已变更，已保留原正文")
            }
            if job.state != .completed {
                try FileManager.default.createDirectory(at: chaptersDirectory(id), withIntermediateDirectories: true)
                for (i, chapter) in corrected.chapters.enumerated() {
                    try Data(chapter.content.utf8).write(to: chapterURL(id, i), options: .atomic)
                }
            }
            library.updateBook(id: bookID) { book in
                for i in slice { book.chapters[i].content = corrected.chapters[i - base].content }
                book.syncContentHash = nil
                book.originalData = nil
            }
            try library.commit()
        }
        updateJob(id) {
            $0.fanqieDecoderVersion = FanqieTextDecoder.version
            $0.completedIndices = Set(0..<count)
            $0.errorMessage = nil
        }
    }

    private func run(_ id: UUID) async {
        defer {
            activeTasks[id] = nil
            reportProgress()
            endApplicationBackgroundTask(for: id)
            resumePendingJobs()
        }
        guard let service, let job = jobs.first(where: { $0.id == id }) else { return }
        do {
            if job.needsTextRepair {
                repairs[id] = "正在检查旧版正文…"
                defer { repairs[id] = nil }
                try await repairPrefix(job, service: service)
            }
            guard let job = jobs.first(where: { $0.id == id && $0.state == .running }) else { return }
            let existing = job.detail.chapters.indices.map { readChapter(job, index: $0) }
            if !job.completedIndices.isEmpty, job.textOptions != nil {
                try await service.checkResumeDirectory(job)
                try Task.checkCancellation()
            }
            updateJob(id) { $0.completedIndices = Set(existing.indices.filter { existing[$0] != nil }) }
            guard let job = jobs.first(where: { $0.id == id && $0.state == .running }) else { return }
            try publishPrefix(job)
            var book = try await service.download(
                job.detail,
                existingContents: existing.map { $0?.content },
                existingImages: Dictionary(uniqueKeysWithValues: existing.indices.compactMap { index in
                    existing[index]?.images.map { (index, $0) }
                }),
                options: job.textOptions ?? .legacy,
                progress: { _, _, _ in },
                checkpoint: { [weak self] index, content in
                    try self?.saveChapter(content, index: index, jobID: id)
                }
            )
            try Task.checkCancellation()
            book.id = job.id
            book.fileType = job.format ?? .txt
            book.origin = job.detail.result
            updateJob(id) {
                $0.state = .completed
                $0.currentChapter = ""
                $0.errorMessage = nil
                $0.completedBook = book
            }
            deliverCompletedBooks()
        } catch {
            guard !Task.isCancelled, jobs.contains(where: { $0.id == id && $0.state == .running }) else { return }
            updateJob(id) {
                $0.state = .failed
                $0.errorMessage = error.localizedDescription
            }
        }
    }

    private func deliverCompletedBooks() {
        guard let library else { return }
        for job in jobs where job.state == .completed && !job.deliveredToLibrary {
            guard let book = job.completedBook else { continue }
            do {
                let id = job.appendingTo ?? job.id
                if let current = library.book(id: id) {
                    let base = job.baseCount ?? 0
                    guard current.chapters.count >= base, job.baseLastID == nil || (base > 0 && current.chapters[base-1].id == job.baseLastID) else { throw LibraryError.invalidBackup }
                    library.updateBook(id: id) { copy in
                        let missing = copy.chapters.count - base
                        copy.chapters += book.chapters.dropFirst(missing)
                        copy.expectedChapters = nil
                        copy.pendingDownloadID = nil
                        copy.syncContentHash = nil
                        if job.appendingTo != nil { copy.finishedAt = nil }
                    }
                } else if job.appendingTo == nil {
                    try library.addDownloadedBook(book)
                } else { throw LibraryError.emptyBook }
                try library.commit()
                updateJob(job.id) {
                    $0.deliveredToLibrary = true
                    $0.completedBook = nil
                }
                removeChapterFiles(for: job.id)
            } catch {
                updateJob(job.id) {
                    $0.state = .failed
                    $0.errorMessage = error.localizedDescription
                }
            }
        }
    }

    // The directory is immutable. Only publish a gap-free prefix, even when
    // requests finish out of order or the user is currently reading this book.
    private func publishPrefix(_ job: OnlineDownloadJob) throws {
        guard let library else { return }
        let existing = library.book(id: job.appendingTo ?? job.id)
        let base = job.baseCount ?? 0
        if job.appendingTo != nil {
            guard let existing, existing.chapters.count >= base,
                  job.baseLastID == nil || (base > 0 && existing.chapters[base-1].id == job.baseLastID) else { throw LibraryError.invalidBackup }
        }
        var index = (existing?.chapters.count ?? 0) - base
        var chapters: [Chapter] = []
        while index < job.totalCount && job.completedIndices.contains(index) {
            guard let chapter = readChapter(job, index: index) else { break }
            chapters.append(chapter)
            index += 1
        }
        guard !chapters.isEmpty else { return }
        if existing == nil {
            let detail = job.detail
            let record = BookRecord(id: job.id, title: detail.title, author: detail.author,
                                    fileType: job.format ?? .txt,
                                    bookDescription: detail.introduction + "\n\n来源：\(detail.source.name)\n\(detail.result.url)",
                                    chapters: chapters, origin: detail.result, pendingDownloadID: job.id,
                                    expectedChapters: job.totalCount)
            try library.addDownloadedBook(record)
        } else {
            library.updateBook(id: job.appendingTo ?? job.id) {
                $0.chapters.append(contentsOf: chapters)
                $0.pendingDownloadID = job.id
                $0.expectedChapters = base + job.totalCount
                $0.syncContentHash = nil
                if job.appendingTo != nil { $0.finishedAt = nil }
            }
        }
    }

    private func saveChapter(_ content: Chapter, index: Int, jobID: UUID) throws {
        try Task.checkCancellation()
        guard let i = jobs.firstIndex(where: { $0.id == jobID && $0.state == .running }) else { throw CancellationError() }
        try FileManager.default.createDirectory(at: chaptersDirectory(jobID), withIntermediateDirectories: true)
        if jobs[i].textOptions == nil {
            try Data(content.content.utf8).write(to: chapterURL(jobID, index), options: .atomic)
        } else {
            let checkpoint = try NovelCheckpoint(reference: jobs[i].detail.chapters[index], chapter: content)
            try encoder.encode(checkpoint).write(to: chapterURL(jobID, index), options: .atomic)
        }
        jobs[i].completedIndices.insert(index)
        jobs[i].currentChapter = jobs[i].detail.chapters[index].title
        try publishPrefix(jobs[i])
        reportProgress()
    }

    private func readChapter(_ job: OnlineDownloadJob, index: Int) -> Chapter? {
        guard let reference = job.detail.chapters[safe: index] else { return nil }
        let folder = chaptersDirectory(job.id, fanqie: job.detail.source.id == "fanqie")
        guard let data = try? Data(contentsOf: folder.appendingPathComponent("\(index).txt")) else { return nil }
        if job.textOptions != nil {
            return (try? decoder.decode(NovelCheckpoint.self, from: data))?.validated(for: reference)
        }
        guard let content = String(data: data, encoding: .utf8), !content.isEmpty else { return nil }
        return Chapter(title: reference.title, content: content)
    }

    private func updateJob(_ id: UUID, _ update: (inout OnlineDownloadJob) -> Void) {
        guard let index = jobs.firstIndex(where: { $0.id == id }) else { return }
        update(&jobs[index])
        persist(jobs[index])
    }

    private func persist(_ job: OnlineDownloadJob) {
        let directory = jobDirectory(job.id)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try encoder.encode(job).write(to: metadataURL(job.id), options: .atomic)
        } catch {
            activeTasks[job.id]?.cancel()
            if let index = jobs.firstIndex(where: { $0.id == job.id }) {
                jobs[index].state = .failed
                jobs[index].errorMessage = "无法保存下载进度，请检查可用空间后重试。"
            }
        }
    }

    private func loadJobs() {
        let directories = (try? FileManager.default.contentsOfDirectory(
            at: rootDirectory, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
        )) ?? []
        jobs = directories.compactMap { directory in
            guard let id = UUID(uuidString: directory.lastPathComponent),
                  let data = try? Data(contentsOf: metadataURL(id)),
                  var job = try? decoder.decode(OnlineDownloadJob.self, from: data) else { return nil }
            guard job.id == id else { return nil }
            if job.state == .running { job.state = .queued }
            if job.needsTextRepair, job.state == .completed, !job.deliveredToLibrary {
                job.completedBook = nil
                job.state = .queued
            }
            if job.state != .completed && !job.needsTextRepair {
                let files = (try? FileManager.default.contentsOfDirectory(at: chaptersDirectory(id, fanqie: job.detail.source.id == "fanqie"), includingPropertiesForKeys: nil)) ?? []
                job.completedIndices = Set(files.compactMap { Int($0.deletingPathExtension().lastPathComponent) }
                    .filter { readChapter(job, index: $0) != nil })
            }
            return job
        }
        .sorted { $0.createdAt > $1.createdAt }
        for job in jobs where job.state == .queued { persist(job) }
    }

    private func handle(_ task: BGProcessingTask) {
        canRun = true
        processingTask = task
        task.expirationHandler = { [weak self] in
            Task { @MainActor in self?.expireProcessingTask() }
        }
        resumePendingJobs()
    }

    private func expireProcessingTask() {
        guard enteringBackground || UIApplication.shared.applicationState != .active else {
            processingTask?.setTaskCompleted(success: false)
            processingTask = nil
            return
        }
        canRun = false
        for id in Array(activeTasks.keys) { suspend(id) }
        processingTask?.setTaskCompleted(success: false)
        processingTask = nil
        scheduleBackgroundProcessing()
    }

    private func finishProcessingTaskIfPossible() {
        guard activeTasks.isEmpty, let task = processingTask else { return }
        task.setTaskCompleted(success: !jobs.contains { $0.state == .failed })
        processingTask = nil
    }

    private func suspend(_ id: UUID) {
        guard activeTasks[id] != nil else { return }
        canRun = false
        if jobs.contains(where: { $0.id == id && $0.state == .running }) { updateJob(id) { $0.state = .queued } }
        endApplicationBackgroundTask(for: id)
        scheduleBackgroundProcessing()
        activeTasks[id]?.cancel()
    }

    private func beginApplicationBackgroundTask(for id: UUID) {
#if targetEnvironment(macCatalyst)
        return
#else
        let token = UIApplication.shared.beginBackgroundTask(withName: "下载网络小说") { [weak self] in
            MainActor.assumeIsolated { self?.suspend(id) }
        }
        if token != .invalid { applicationBackgroundTasks[id] = token }
#endif
    }

    private func endApplicationBackgroundTask(for id: UUID) {
#if targetEnvironment(macCatalyst)
        return
#else
        guard let token = applicationBackgroundTasks.removeValue(forKey: id), token != .invalid else { return }
        UIApplication.shared.endBackgroundTask(token)
#endif
    }

    private func jobDirectory(_ id: UUID) -> URL {
        rootDirectory.appendingPathComponent(id.uuidString, isDirectory: true)
    }

    private func metadataURL(_ id: UUID) -> URL {
        jobDirectory(id).appendingPathComponent("job.json")
    }

    private func chaptersDirectory(_ id: UUID) -> URL {
        let fanqie = jobs.first(where: { $0.id == id })?.detail.source.id == "fanqie"
        return chaptersDirectory(id, fanqie: fanqie)
    }

    private func chaptersDirectory(_ id: UUID, fanqie: Bool) -> URL {
        let folder = fanqie ? "chapters-fq-v\(FanqieTextDecoder.version)" : "chapters"
        return jobDirectory(id).appendingPathComponent(folder, isDirectory: true)
    }

    private func chapterURL(_ id: UUID, _ index: Int) -> URL {
        chaptersDirectory(id).appendingPathComponent("\(index).txt")
    }

    private func removeChapterFiles(for id: UUID) {
        try? FileManager.default.removeItem(at: chaptersDirectory(id))
        if jobs.first(where: { $0.id == id })?.detail.source.id == "fanqie" {
            try? FileManager.default.removeItem(at: chaptersDirectory(id, fanqie: false))
        }
    }
}
