import Foundation
import Combine
import Network

struct MangaOfflineJob: Codable, Identifiable {
    let id: String
    let work: MangaWork
    let issue: MangaIssue
    var version = ""
    var total = 0
    var receipts = [Int: String]()
    var status: OnlineDownloadState = .queued
    var message = ""
    var date = Date()
    var label: String { status == .completed ? "离线可读" : status.label }

    init(work: MangaWork, issue: MangaIssue) {
        id = Self.key(work, issue)
        self.work = work
        self.issue = issue
    }
    static func key(_ work: MangaWork, _ issue: MangaIssue) -> String {
        AndroidBookArchive.sha256(Data((work.id + "\n" + issue.id).utf8))
    }
}

actor OfflineImages {
    private let folder: URL
    init(root: URL) { folder = root.appendingPathComponent("Pages", isDirectory: true) }
    private func location(_ job: MangaOfflineJob, _ page: Int) throws -> URL {
        guard job.id == MangaOfflineJob.key(job.work, job.issue), (0..<job.total).contains(page) else { throw MangaError.invalid }
        return folder.appendingPathComponent(job.id).appendingPathComponent("\(page).img")
    }
    func save(_ data: Data, job: MangaOfflineJob, page: Int) throws -> String {
        try Task.checkCancellation()
        guard ComicParser.imageExtension(data) != nil else { throw MangaError.damaged }
        let url = try location(job, page)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
        let receipt = AndroidBookArchive.sha256(data)
        guard try AndroidBookArchive.sha256(Data(contentsOf: url, options: .mappedIfSafe)) == receipt else { throw MangaError.damaged }
        return receipt
    }
    func read(_ job: MangaOfflineJob, page: Int) throws -> Data {
        try Task.checkCancellation()
        guard let receipt = job.receipts[page],
              let data = try? Data(contentsOf: location(job, page), options: .mappedIfSafe),
              AndroidBookArchive.sha256(data) == receipt, ComicParser.imageExtension(data) != nil else { throw MangaError.damaged }
        return data
    }
    func remove(_ job: MangaOfflineJob) throws {
        guard job.id == MangaOfflineJob.key(job.work, job.issue) else { throw MangaError.invalid }
        let url = folder.appendingPathComponent(job.id)
        if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
    }
}

@MainActor
final class MangaOffline: ObservableObject {
    static let shared = MangaOffline()
    @Published private(set) var jobs: [MangaOfflineJob] = []
    @Published var error: String?
    private let manifest: URL
    private var locked = false
    private var active: (String, UUID, Task<Void, Never>)?
    private var sources = [String: MangaProvider]()
    private let monitor = NWPathMonitor()
    private let simulateWiFi: Bool?
    private let disk: OfflineImages
    private(set) var connected = false
    var wifiOnly: Bool {
        get { UserDefaults.standard.object(forKey: "comic.wifi") as? Bool ?? true }
        set { objectWillChange.send(); UserDefaults.standard.set(newValue, forKey: "comic.wifi") }
    }
    init(directory: URL? = nil, wifi: Bool? = nil) {
        let base = directory ?? (ProcessInfo.processInfo.readerIsTesting ?
            FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString) : ReaderIdentity.storageRoot)
        let root = base.appendingPathComponent("Manga/Offline", isDirectory: true)
        manifest = root.appendingPathComponent("Jobs.json")
        disk = OfflineImages(root: root)
        simulateWiFi = wifi
        if FileManager.default.fileExists(atPath: manifest.path) {
            do {
                var saved = try JSONDecoder().decode([MangaOfflineJob].self, from: Data(contentsOf: manifest))
                guard Set(saved.map(\.id)).count == saved.count,
                      saved.allSatisfy({ $0.id == MangaOfflineJob.key($0.work, $0.issue) && $0.work.canSaveOffline && (0...50000).contains($0.total) })
                else { throw MangaError.damaged }
                for index in saved.indices where [.queued, .running].contains(saved[index].status) { saved[index].status = .paused }
                jobs = saved
            } catch { self.error = "任务清单异常，已保留原文件并停止写入"; locked = true }
        }
        monitor.pathUpdateHandler = { [weak self] path in
            let local = path.status == .satisfied && (path.usesInterfaceType(.wifi) || path.usesInterfaceType(.wiredEthernet))
            Task { @MainActor [weak self] in self?.connected = local }
        }
        monitor.start(queue: DispatchQueue(label: "comic.wifi"))
    }
    deinit { monitor.cancel() }

    func job(_ work: MangaWork, issue: MangaIssue) -> MangaOfflineJob? {
        let key = MangaOfflineJob.key(work, issue)
        return jobs.first { $0.id == key }
    }
    func enqueue(_ work: MangaWork, issues: [MangaIssue], source: MangaProvider, confirmed: Bool) throws {
        guard confirmed, work.canSaveOffline, source.enabled, source.id == work.source,
              work.isPixiv || source.library?.type == .komga else { throw MangaError.denied }
        guard !issues.isEmpty, issues.count <= 500, issues.allSatisfy({ !$0.unavailable && (!work.isPixiv || $0.id == work.key) }) else {
            throw MangaError.invalid
        }
        var copy = jobs
        for issue in issues {
            let job = MangaOfflineJob(work: work, issue: issue)
            if !copy.contains(where: { $0.id == job.id }) { copy.append(job) }
        }
        try persist(copy)
        sources[source.id] = source
        startNext()
    }

    private func persist(_ items: [MangaOfflineJob]) throws {
        guard !locked else { throw MangaError.noSpace }
        var directory = manifest.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try directory.setResourceValues(values)
        try JSONEncoder().encode(items).write(to: manifest, options: .atomic)
        jobs = items
    }

    private func replace(_ job: MangaOfflineJob) throws {
        guard let location = jobs.firstIndex(where: { $0.id == job.id }) else { throw CancellationError() }
        var next = jobs
        next[location] = job
        try persist(next)
    }

    func pause(_ id: String) {
        guard var job = jobs.first(where: { $0.id == id }), [.running,.queued].contains(job.status) else { return }
        if active?.0 == id { active?.2.cancel(); active = nil }
        job.status = .paused
        do { try replace(job) } catch { self.error = error.localizedDescription }
        startNext()
    }
    func stopSource(_ id: String) {
        sources[id] = nil
        for job in jobs where job.work.source == id { pause(job.id) }
    }

    func resume(_ id: String, provider: MangaProvider) throws {
        guard var job = jobs.first(where: { $0.id == id }), job.work.source == provider.id, provider.enabled,
              job.status != .running else { throw MangaError.missing }
        job.status = .queued
        job.message = ""
        try replace(job)
        sources[provider.id] = provider
        startNext()
    }

    func remove(_ job: MangaOfflineJob) async throws {
        pause(job.id)
        try persist(jobs.filter { $0.id != job.id })
        try await disk.remove(job)
    }

    private func startNext() {
        guard !locked, active == nil, let job = jobs.first(where: { $0.status == .queued && sources[$0.work.source] != nil }),
              let provider = sources[job.work.source] else { return }
        let nonce = UUID()
        let task = Task { [weak self] in
            guard let self else { return }
            await self.run(job, provider, nonce)
            if self.active?.1 == nonce { self.active = nil; self.startNext() }
        }
        active = (job.id, nonce, task)
    }
    private func verify(_ nonce: UUID) throws {
        guard !Task.isCancelled, active?.1 == nonce else { throw CancellationError() }
        if wifiOnly && !(simulateWiFi ?? connected) { throw MangaError.wifi }
    }

    private func run(_ initial: MangaOfflineJob, _ source: MangaProvider, _ nonce: UUID) async {
        var job = initial
        do {
            try verify(nonce)
            job.status = .running
            try replace(job)
            let pages = try await source.pages(job.issue, offline: true)
            try verify(nonce)
            guard !pages.revision.isEmpty, !pages.pictures.isEmpty,
                  job.version.isEmpty || (pages.revision == job.version && job.total == pages.pictures.count) else { throw MangaError.changed }
            job.version = pages.revision
            job.total = pages.pictures.count
            try replace(job)
            for (index, picture) in pages.pictures.enumerated() {
                try verify(nonce)
                if job.receipts[index] != nil {
                    if (try? await disk.read(job, page: index)) != nil { continue }
                    try verify(nonce)
                    job.receipts[index] = nil
                    try replace(job)
                }
                let bytes = try await source.image(picture.standard, cached: false, localNetwork: wifiOnly)
                try verify(nonce)
                let receipt = try await disk.save(bytes, job: job, page: index)
                try verify(nonce)
                job.receipts[index] = receipt
                try replace(job)
            }
            if source.library?.type == .komga {
                let last = try await source.pages(job.issue)
                guard last.revision == job.version else { throw MangaError.changed }
            }
            try verify(nonce)
            guard job.receipts.count == job.total else { throw MangaError.damaged }
            job.status = .completed
            job.message = ""
            try replace(job)
        } catch {
            guard active?.1 == nonce else { return }
            job.status = error is CancellationError || (error as? MangaError) == .wifi ? .paused : .failed
            job.message = error.localizedDescription
            do { try replace(job) }
            catch { self.error = MangaError.noSpace.localizedDescription; locked = true }
        }
    }

    func image(_ job: MangaOfflineJob, page: Int) async throws -> Data {
        try await disk.read(job, page: page)
    }
    func verifyFiles(_ job: MangaOfflineJob) async throws -> Int {
        var snapshot = job
        guard job.status != .running, job.status != .queued else { throw MangaError.changed }
        for page in job.receipts.keys {
            try Task.checkCancellation()
            if (try? await disk.read(job, page: page)) == nil { snapshot.receipts[page] = nil }
        }
        guard let current = jobs.first(where: { $0.id == job.id }), current.status == job.status, current.receipts == job.receipts else {
            throw MangaError.changed
        }
        let missing = job.total - snapshot.receipts.count
        if missing > 0 {
            snapshot.status = .failed
            snapshot.message = "缺少或损坏 \(missing) 页"
            try replace(snapshot)
        }
        return missing
    }
}
