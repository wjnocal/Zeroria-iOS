import BackgroundTasks
import Foundation

struct MangaEnrichment {
    let http: MangaTransport
    static func match(_ work: MangaWork, records: [JSONObject]) -> MangaMetadata? {
        guard work.isDex else { return nil }
        let year = String(work.year.prefix(4))
        let authors = Set(work.author.components(separatedBy: " / ").map(MangaWork.normalized).filter { !$0.isEmpty })
        var matches = [MangaMetadata]()
        for row in records where row.int("type") == 1 && !row.flag("nsfw", or: true) {
            let id = row.int("id")
            guard id > 0 else { continue }
            var aliases = [row.string("name"), row.string("name_cn")], creators = [String]()
            for info in row.rows("infobox") {
                let words = info.rows("value").map { $0.string("v") } + [info.string("value")]
                if ["别名","原名","中文名"].contains(info.string("key")) { aliases += words }
                if ["作者","作画","原作","漫画"].contains(info.string("key")) { creators += words }
            }
            let exact = work.names.intersection(aliases.map(MangaWork.normalized))
            let date = String(row.string("date").prefix(4))
            let author = !authors.isDisjoint(with: creators.map(MangaWork.normalized))
            guard !exact.isEmpty, exact.count >= 2 || author || (year.count == 4 && date == year) else { continue }
            if year.count == 4 && date.count == 4 && date != year && !author { continue }
            let score = row.object("rating").string("score")
            let web = URL(string: "https://bgm.tv/subject/\(id)")
            matches.append(MangaMetadata(title: row.string("name_cn"), summary: row.string("summary"),
                                         score: score == "0" ? "" : score, web: web))
        }
        return matches.count == 1 ? matches[0] : nil
    }

    func bangumi(_ work: MangaWork) async throws -> MangaMetadata? {
        guard work.isDex, !work.displayTitle.isEmpty else { throw MangaError.denied }
        var request = try MangaTransport.request(MangaTransport.url("https://api.bgm.tv/v0/search/subjects", query: [("limit","10"),("offset","0")]))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var records = [JSONObject]()
        var seen = Set<Int>()
        var queries = Set<String>()
        for keyword in [work.displayTitle, work.title] where !keyword.isEmpty && queries.insert(MangaWork.normalized(keyword)).inserted {
            try Task.checkCancellation()
            request.httpBody = try JSONSerialization.data(withJSONObject: ["keyword":keyword,"filter":["type":[1],"nsfw":false]])
            let batch = try await http.json(request).rows("data")
            records += batch.filter { seen.insert($0.int("id")).inserted }
            if let hit = Self.match(work, records: records) { return hit }
        }
        return nil
    }

    static func endpoint(_ raw: String) throws -> URL {
        guard let url = URL(string: raw.trimmingCharacters(in: .whitespacesAndNewlines)), url.scheme == "https",
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil, url.host?.isEmpty == false else {
            throw MangaError.address
        }
        return url.lastPathComponent == "translate" ? url : url.appendingPathComponent("translate")
    }

    func translate(_ work: MangaWork, address: String, confirmed: Bool) async throws -> MangaMetadata {
        guard confirmed, work.isPixiv || work.isDex else { throw MangaError.denied }
        let url = try Self.endpoint(address)
        func translated(_ text: String) async throws -> String {
            if text.isEmpty { return "" }
            var request = try MangaTransport.request(url)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONEncoder().encode(["source":"auto", "target":"zh", "format":"text", "q":String(text.prefix(4000))])
            let result = try await http.json(request, limit: 128 * 1024).string("translatedText")
            guard !result.isEmpty else { throw MangaError.invalid }
            return result
        }
        if work.isDex {
            guard work.zhSummary.isEmpty, !work.summary.isEmpty else { throw MangaError.invalid }
            return try await MangaMetadata(summary: translated(work.summary), machine: true)
        }
        let title = try await translated(work.title)
        let description = try await translated(work.summary)
        let tags = try await translated(work.tags.joined(separator: "\n"))
        return MangaMetadata(title: title, summary: description, machine: true, tags: tags.components(separatedBy: "\n"))
    }
}

@MainActor
enum MangaSchedule {
    static var identifier: String { ReaderIdentity.id + ".manga-updates" }
    static func register() {
        #if !targetEnvironment(macCatalyst)
        guard !ProcessInfo.processInfo.readerIsTesting else { return }
        BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: nil) { task in
            let run = Task { @MainActor in
                await MangaLibrary.shared.scheduledCheck()
                task.setTaskCompleted(success: !Task.isCancelled)
                schedule()
            }
            task.expirationHandler = { run.cancel() }
        }
        #endif
    }
    static func schedule() {
        #if !targetEnvironment(macCatalyst)
        guard !ProcessInfo.processInfo.readerIsTesting else { return }
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: identifier)
        guard MangaLibrary.shared.state.scheduled else { return }
        let job = BGProcessingTaskRequest(identifier: identifier)
        job.earliestBeginDate = max(Date().addingTimeInterval(60), (MangaLibrary.shared.state.lastCheck ?? .now).addingTimeInterval(21600))
        job.requiresNetworkConnectivity = true
        job.requiresExternalPower = false
        try? BGTaskScheduler.shared.submit(job)
        #endif
    }
}
