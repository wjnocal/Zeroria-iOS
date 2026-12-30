import Foundation
import Combine

struct AppRelease: Decodable, Identifiable {
    let tag_name: String
    let body: String?
    let draft: Bool
    let prerelease: Bool
    var assets: [Asset]? = nil

    struct Asset: Decodable {
        let name: String
        let state: String

        func supports(_ platform: ApplePlatform) -> Bool {
            guard state == "uploaded" else { return false }
            let file = name.lowercased()
            switch platform {
            case .mobile:
                return file.hasSuffix(".ipa")
            case .desktop:
                if file.hasSuffix(".dmg") || file.hasSuffix(".pkg") || file.hasSuffix(".app.zip") { return true }
                guard file.hasSuffix(".zip"), !file.contains(".dsym"), !file.contains("symbols"),
                      !file.contains("xcarchive"), !file.contains("source") else { return false }
                let parts = file.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
                return parts.contains { ["mac","macos","maccatalyst","catalyst"].contains($0) }
            }
        }
    }

    enum ApplePlatform: String {
        case mobile = "iOS / iPadOS", desktop = "macOS"
        static var current: Self {
            #if targetEnvironment(macCatalyst)
            .desktop
            #else
            .mobile
            #endif
        }
    }

    var id: String { tag_name }
    var page: URL { URL(string: "https://github.com/wjnocal/Zeroria-iOS/releases/tag/")!.appendingPathComponent(tag_name) }

    static func version(_ tag: String) -> [Int]? {
        guard tag.wholeMatch(of: /[vV]?[0-9]+(?:\.[0-9]+)+/) != nil else { return nil }
        let parts = tag.drop(while: { $0 == "v" || $0 == "V" }).split(separator: ".")
        var numbers = parts.compactMap { Int($0) }
        guard numbers.count == parts.count else { return nil }
        while numbers.last == 0 { numbers.removeLast() }
        return numbers
    }

    func newer(than installed: String) -> Bool {
        guard !draft, !prerelease, let remote = Self.version(tag_name), let current = Self.version(installed) else { return false }
        return current.lexicographicallyPrecedes(remote)
    }

    /// A newer phone-only release must not hide the last desktop release.
    /// Unknown or source-only archives never produce an installation prompt.
    static func available(for platform: ApplePlatform = .current, session: URLSession = .shared) async throws -> AppRelease? {
        var request = URLRequest(url:URL(string:"https://api.github.com/repos/wjnocal/Zeroria-iOS/releases?per_page=100")!)
        request.timeoutInterval = 10
        request.setValue("application/vnd.github+json", forHTTPHeaderField:"Accept")
        let (data, response) = try await session.data(for:request)
        let code = (response as? HTTPURLResponse)?.statusCode
        if code == 404 { return nil }
        guard code == 200 else { throw URLError(.badServerResponse) }
        return try JSONDecoder().decode([AppRelease].self, from:data)
            .filter { !$0.draft && !$0.prerelease && version($0.tag_name) != nil &&
                $0.assets?.contains(where: { $0.supports(platform) }) == true }
            .max { $1.newer(than: $0.tag_name) }
    }

    static func latest(session: URLSession = .shared) async throws -> AppRelease? {
        var request = URLRequest(url: URL(string: "https://api.github.com/repos/wjnocal/Zeroria-iOS/releases/latest")!)
        request.timeoutInterval = 10
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let (data, response) = try await session.data(for: request)
        let code = (response as? HTTPURLResponse)?.statusCode
        if code == 404 { return nil }
        guard code == 200 else { throw URLError(.badServerResponse) }
        let release = try JSONDecoder().decode(AppRelease.self, from: data)
        guard version(release.tag_name) != nil else { throw URLError(.cannotParseResponse) }
        return release
    }
}

@MainActor final class AppUpdateChecker: ObservableObject {
    @Published var offer: AppRelease?
    @Published var status: String?
    @Published private(set) var checking = false

    func check(manual: Bool = false) async {
        guard !checking else { return }
        let defaults = UserDefaults.standard
        let key = "appRelease.lastCheck"
        if !manual, let last = defaults.object(forKey: key) as? Date, Date().timeIntervalSince(last) < 86400 { return }
        checking = true
        status = nil
        defer { checking = false }
        do {
            let release = try await AppRelease.available()
            try Task.checkCancellation()
            defaults.set(Date(), forKey: key)
            let installed = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
            if let release, release.newer(than: installed) {
                if manual || defaults.string(forKey: "appRelease.ignored") != release.id { offer = release }
            } else if manual {
                status = release == nil ? "GitHub 暂无适用于 \(AppRelease.ApplePlatform.current.rawValue) 的正式版本" : "当前已是最新版本"
            }
        } catch {
            if manual { status = "检查更新失败，请稍后重试" }
        }
    }
}
