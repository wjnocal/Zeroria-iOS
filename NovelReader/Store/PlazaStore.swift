import Foundation
import Combine

@MainActor final class PlazaStore: ObservableObject {
    @Published private(set) var charts = [PlazaList: PlazaSnapshot]()
    @Published private(set) var errors = [PlazaList: String]()
    @Published private(set) var loading = Set<PlazaList>()
    @Published private(set) var loadingMore = false
    @Published private(set) var channel: PlazaChannel = .male
    private var services = [PlazaList: QidianCharts]()
    private var generation = UUID()

    func load(_ channel: PlazaChannel, force: Bool = false) async {
        let token = UUID()
        generation = token
        self.channel = channel
        loadingMore = false
        errors = [:]
        services = [:]
        charts = [:]
        loading = []
        for kind in PlazaList.allCases {
            if let data = try? Data(contentsOf: cacheURL(kind)),
               let snapshot = try? JSONDecoder().decode(PlazaSnapshot.self, from: data),
               snapshot.currentMonth, !snapshot.books.isEmpty {
                QidianCoverLookup.shared.remember(snapshot.books)
                charts[kind] = snapshot
                if !force && Date().timeIntervalSince(snapshot.date) < 900 { continue }
            }
            services[kind] = QidianCharts()
            loading.insert(kind)
        }
        async let recent: Void = update(.newBooks, token: token)
        async let votes: Void = update(.monthly, token: token)
        _ = await (recent, votes)
    }

    private func update(_ kind: PlazaList, token: UUID) async {
        guard let service = services[kind], token == generation else { return }
        defer { if token == generation { loading.remove(kind) } }
        do {
            let rows = try await service.fetch(kind,channel:channel)
            guard token == generation, !Task.isCancelled else { return }
            guard !rows.isEmpty else { throw PlazaError.unavailable }
            store(PlazaSnapshot(books: rows, date: Date(), boardName: service.publicBoardName), for: kind)
            if kind == .newBooks { services[kind] = nil }
        } catch {
            if token == generation && !Task.isCancelled { errors[kind] = error.localizedDescription }
        }
    }

    func more() async {
        guard !loadingMore, !loading.contains(.monthly), let chart = charts[.monthly] else { return }
        guard chart.currentMonth else { await load(channel,force:true); return }
        let token = generation
        loadingMore = true
        errors[.monthly] = nil
        defer { if generation == token { loadingMore = false } }
        let service = services[.monthly] ?? QidianCharts()
        services[.monthly] = service
        do {
            let rows = try await service.fetch(.monthly, channel:channel, after:chart.books)
            guard !Task.isCancelled, generation == token else { return }
            store(PlazaSnapshot(books:rows,date:chart.date,boardName:service.publicBoardName),for:.monthly)
        } catch {
            if token == generation && !Task.isCancelled { errors[.monthly] = error.localizedDescription }
        }
    }

    private func cacheURL(_ kind: PlazaList) -> URL {
        URL.cachesDirectory.appendingPathComponent("plaza-v2-\(channel.host)-\(kind.rawValue).json")
    }

    private func store(_ snapshot: PlazaSnapshot, for kind: PlazaList) {
        QidianCoverLookup.shared.remember(snapshot.books)
        charts[kind] = snapshot
        try? JSONEncoder().encode(snapshot).write(to:cacheURL(kind),options:.atomic)
    }
}
