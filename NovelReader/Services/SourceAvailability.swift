import Combine
import Foundation
import Network

enum SourceOutcome: String, Codable {
    case available = "首页可连接"
    case connected = "请求成功"
    case connection = "连接失败"
    case offline = "设备未联网"
    case cancelled = "已取消"
    case limited = "请求过于频繁"
    case verification = "需要登录或站点验证"
    case unconfirmed = "响应未确认"
    case format = "页面结构待核对"

    static func classify(_ error: Error, online: Bool = true) -> Self {
        if error is CancellationError || (error as? URLError)?.code == .cancelled { return .cancelled }
        guard online else { return .offline }
        if let error = error as? URLError {
            switch error.code {
            case .notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff: return .offline
            case .timedOut, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed,
                 .networkConnectionLost, .secureConnectionFailed: return .connection
            case .userAuthenticationRequired: return .verification
            default: return .unconfirmed
            }
        }
        if case OnlineBookError.httpStatus(let code) = error { return status(code) }
        if case FanqieNativeError.sessionUnavailable = error { return .verification }
        if error is FanqieNativeError { return .unconfirmed }
        return .format
    }

    static func status(_ code: Int) -> Self {
        switch code {
        case 401,403,407,451: .verification
        case 429: .limited
        case 202: .unconfirmed
        case 200..<300: .available
        default: .unconfirmed
        }
    }
}

struct SourceHealth: Codable {
    var count = 0
    var failedAt: Date?
    var recent: [UUID] = []
    var last: SourceOutcome?
    func unavailable(now: Date = .now) -> Bool {
        guard let failedAt else { return false }
        return count >= 3 && (0..<1800).contains(now.timeIntervalSince(failedAt))
    }
    mutating func record(_ event: UUID, _ outcome: SourceOutcome, now: Date = .now) {
        guard outcome != .cancelled, !recent.contains(event) else { return }
        recent = Array((recent + [event]).suffix(32))
        last = outcome
        switch outcome {
        case .connection:
            if let failedAt, now.timeIntervalSince(failedAt) >= 1800 { count = 0 }
            count = min(3, count + 1)
            failedAt = now
        case .available, .connected: count = 0; failedAt = nil
        default: break
        }
    }
}

@MainActor
final class SourceAvailability: ObservableObject {
    static let shared = SourceAvailability()
    @Published private(set) var records: [String: SourceHealth] = [:]
    @Published private(set) var probing = Set<String>()
    @Published private(set) var checking = false
    private let monitor = NWPathMonitor()
    private var offline = false
    private let key = "source.availability.v1"

    init() {
        if !ProcessInfo.processInfo.readerIsTesting, let data = UserDefaults.standard.data(forKey: key),
           let cached = try? JSONDecoder().decode([String: SourceHealth].self, from: data) { records = cached }
        monitor.pathUpdateHandler = { [weak self] path in
            let down = path.status == .unsatisfied
            Task { @MainActor [weak self] in self?.offline = down }
        }
        monitor.start(queue: DispatchQueue(label: "reader.availability"))
    }
    deinit { monitor.cancel() }

    func record(_ id: String, event: UUID = UUID(), outcome: SourceOutcome) {
        records[id, default: .init()].record(event, outcome == .connection && offline ? .offline : outcome)
        if !ProcessInfo.processInfo.readerIsTesting {
            UserDefaults.standard.set(try? JSONEncoder().encode(records), forKey: key)
        }
    }

    func check(_ source: OnlineBookSource, session: URLSession = PublicTransfer.isolated) async {
        guard probing.insert(source.id).inserted else { return }
        defer { probing.remove(source.id) }
        guard let url = URL(string: source.baseURL), source.permits(url), url.path == "/", url.query == nil else { return }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        request.httpShouldHandleCookies = false
        request.setValue(source.browserAgent, forHTTPHeaderField: "User-Agent")
        do {
            let (bytes, response) = try await session.bytes(for: request, delegate: PublicTransfer.RedirectPolicy())
            defer { bytes.task.cancel() }
            guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
            var outcome = SourceOutcome.status(http.statusCode)
            if outcome == .available {
                var sample = Data()
                for try await byte in bytes {
                    sample.append(byte)
                    if sample.count >= 4096 { break }
                }
                let text = String(decoding: sample, as: UTF8.self).lowercased()
                if text.isEmpty { outcome = .unconfirmed }
                else if ["captcha", "challenge-platform", "安全验证", "访问验证", "just a moment..."].contains(where: { text.contains($0) }) {
                    outcome = .verification
                }
            }
            try Task.checkCancellation()
            record(source.id, outcome: outcome)
        } catch { record(source.id, outcome: SourceOutcome.classify(error)) }
    }

    func checkAll(_ sources: [OnlineBookSource]) async {
        guard !checking else { return }
        checking = true
        defer { checking = false }
        await withTaskGroup(of: Void.self) { group in
            for (index, source) in sources.enumerated() {
                if Task.isCancelled { group.cancelAll(); break }
                if index >= 4 { await group.next() }
                group.addTask { await self.check(source) }
            }
        }
    }
}
