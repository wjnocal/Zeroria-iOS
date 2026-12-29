import Foundation

struct ComicEndpoint: Codable, Hashable {
    var path: String
    var items: String?
    var fields: [String: String]
    var firstPage: Int?
    var pageSize: Int?
    var next: String?
}

struct ComicRule: Codable, Hashable, Identifiable {
    let kind: String
    let id: String
    let api: Int
    let version: Int
    let adapter: String
    let label: [String: String]
    let origin: String
    let capabilities: [String]
    let imageHosts: [String]?
    let probePath: String?
    let minIntervalMs: Int?
    let idSchema: String?
    let search, details, chapters, pages: ComicEndpoint
    var name: String { label["zh-Hans"] ?? label["zh"] ?? label["en"] ?? label.sorted { $0.key < $1.key }.first?.value ?? id }
    var host: String { String(origin.dropFirst(8)) }
    var hosts: Set<String> { Set([host] + (imageHosts ?? [])) }
    var identity: [String] { [id, adapter, idSchema ?? "v1", search.fields["id"] ?? "", chapters.fields["id"] ?? ""] }

    func needsConfirmation(from old: Self?) throws -> Bool {
        guard let old else { return true }
        guard identity == old.identity else { throw RuleError.incompatible }
        return origin != old.origin || !hosts.isSubset(of: old.hosts) || !Set(capabilities).isSubset(of: old.capabilities)
    }

    static func parse(_ data: Data, entry: RuleEntry? = nil, synthetic: Bool = false) throws -> Self {
        let raw = try RuleJSON.object(data)
        let required = "kind id api version adapter label origin capabilities search details chapters pages"
        try RuleJSON.require(raw, allowed: required + " imageHosts probePath minIntervalMs idSchema", mandatory: required)
        let rule = try JSONDecoder().decode(Self.self, from: data)
        if let entry {
            guard rule.id == entry.id, rule.adapter == entry.adapter, rule.version == entry.version,
                  rule.api == entry.api, AndroidBookArchive.sha256(data) == entry.sha256 else { throw RuleError.digest }
        }
        guard rule.kind == "comicRule", rule.id.matchesRule("[a-z][a-z0-9_]{0,47}"), rule.api == 1,
              rule.version > 0, ["htmlV1", "jsonV1"].contains(rule.adapter),
              !["xkcd","ndl","peppercarrot","mangadex","pixiv","komga","kavita","bangumi"].contains(rule.id),
              (1...16).contains(rule.label.count),
              rule.label.allSatisfy({ $0.key.matchesRule("[a-zA-Z][a-zA-Z0-9-]{0,31}") &&
                  (1...64).contains($0.value.utf16.count) && !$0.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }),
              rule.capabilities.count == 4, Set(rule.capabilities) == Set(["search","details","chapters","read"]),
              (100...5000).contains(rule.minIntervalMs ?? 200),
              (rule.idSchema ?? "v1").matchesRule("[a-zA-Z0-9._-]{1,64}") else { throw RuleError.invalid("漫画规则") }
        guard rule.origin.hasPrefix("https://"), rule.imageHosts?.count ?? 0 <= 12,
              rule.hosts.count == 1 + (rule.imageHosts?.count ?? 0),
              rule.hosts.allSatisfy({ RuleDomain.isPublicName($0) || (synthetic && $0.matchesRule("[a-z0-9-]+[.]example")) }) else {
            throw RuleError.blocked
        }
        try checkPath(rule.probePath ?? "/", required: [], allowed: [])
        for (key, endpoint) in [("search",rule.search), ("details",rule.details), ("chapters",rule.chapters), ("pages",rule.pages)] {
            guard let obj = raw[key] as? [String: Any] else { throw RuleError.invalid("缺少端点") }
            let common = "path items fields"
            try RuleJSON.require(obj, allowed: common + (key == "search" ? " firstPage pageSize next" : ""),
                                 mandatory: key == "details" ? "path fields" : common)
            let paths: Set<String> = key == "search" ? ["query","page","offset","cursor"] : key == "pages" ? ["work","chapter"] : ["work"]
            try checkPath(endpoint.path, required: [key == "search" ? "query" : key == "pages" ? "chapter" : "work"], allowed: paths)
            let work: Set<String> = ["title","id","zhTitle","author","description","zhSummary","cover","web","language","year"]
            let fields: Set<String> = key == "chapters" ? ["id","title","number","volume","group","language","pageCount"] :
                key == "pages" ? ["url"] : work
            let mandatory: Set<String> = key == "details" ? ["title"] : key == "pages" ? ["url"] : ["id","title"]
            guard Set(endpoint.fields.keys).isSubset(of: fields), mandatory.isSubset(of: endpoint.fields.keys),
                  (0...1).contains(endpoint.firstPage ?? 1), (1...100).contains(endpoint.pageSize ?? 20) else { throw RuleError.invalid("字段映射") }
            if let items = endpoint.items {
                try checkSelector(items, adapter: rule.adapter, rows: true)
                if items.isEmpty, key != "details", rule.adapter == "htmlV1" { throw RuleError.invalid("缺少列表选择器") }
            }
            for selector in endpoint.fields.values { try checkSelector(selector, adapter: rule.adapter) }
            if let next = endpoint.next {
                try checkSelector(next, adapter: rule.adapter)
                guard ["{page}","{offset}","{cursor}"].contains(where: { endpoint.path.contains($0) }) else { throw RuleError.invalid("分页") }
            } else if endpoint.path.contains("{cursor}") { throw RuleError.invalid("缺少游标") }
        }
        return rule
    }

    private static func checkPath(_ path: String, required: Set<String>, allowed: Set<String>) throws {
        let decoded = path.removingPercentEncoding ?? path
        guard path.utf16.count <= 2048, path.hasPrefix("/"), !decoded.hasPrefix("//"),
              !decoded.contains("\\"), !decoded.contains("#"), !decoded.contains("\r"), !decoded.contains("\n"),
              !decoded.components(separatedBy: "/").contains(where: { $0 == "." || $0 == ".." }),
              !decoded.contains("%"), !path.contains("://") else { throw RuleError.blocked }
        var plain = path
        for key in required where !plain.contains("{\(key)}") { throw RuleError.invalid("缺少占位符") }
        for key in allowed { plain = plain.replacingOccurrences(of: "{\(key)}", with: "1") }
        guard !plain.contains("{"), !plain.contains("}"), let url = URLComponents(string: "https://example.org" + plain),
              url.host == "example.org", url.fragment == nil else { throw RuleError.invalid("请求路径") }
        for part in (path.split(separator: "?", maxSplits: 1).dropFirst().first ?? "").split(separator: "&") {
            let key = String(part.prefix(while: { $0 != "=" })).lowercased()
            guard key.matchesRule("[a-z_][a-z0-9_.-]{0,63}"), !["key","apikey","api_key","token","access_token","password","secret","cookie","auth","session","authorization"].contains(key) else { throw RuleError.blocked }
        }
    }

    private static func checkSelector(_ value: String, adapter: String, rows: Bool = false) throws {
        guard value.utf16.count <= 192 else { throw RuleError.invalid("选择器过长") }
        if value.isEmpty { return }
        if adapter == "jsonV1" {
            guard value.hasPrefix("/"), value.components(separatedBy: "/").count <= 17,
                  value.range(of: "~(?![01])", options: .regularExpression) == nil else { throw RuleError.invalid("JSON Pointer") }
        } else {
            let parts = value.components(separatedBy: "@")
            guard parts.count <= (rows ? 1 : 2), parts.count < 2 || parts[1].matchesRule("[a-zA-Z][a-zA-Z0-9_-]{0,63}") else {
                throw RuleError.invalid("属性")
            }
            let css = parts[0]
            if css.isEmpty { return }
            let levels = css.split { $0.isWhitespace || $0 == ">" }
            guard css.utf16.count <= 112, (1...6).contains(levels.count), !css.hasPrefix(">"), !css.hasSuffix(">"),
                  css.range(of: #">\s*>"#, options: .regularExpression) == nil,
                  levels.allSatisfy({ String($0).matchesRule(#"(?:[a-zA-Z][a-zA-Z0-9-]*|[.#][a-zA-Z_-][a-zA-Z0-9_-]*)(?:[.#][a-zA-Z_-][a-zA-Z0-9_-]*)*"#) }) else { throw RuleError.invalid("静态 HTML 选择器") }
        }
    }
}
