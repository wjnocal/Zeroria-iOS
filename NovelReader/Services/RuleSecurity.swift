import Foundation
import Security

enum RuleError: LocalizedError, Equatable {
    case invalid(String), untrusted, digest, stale, replaced, incompatible, confirmation, changed
    case tooLarge, blocked, virtualAddress, unavailable, store
    var errorDescription: String? {
        switch self {
        case .invalid(let reason): "无效规则 · \(reason)"
        case .untrusted: "签名或发布者校验失败，已保留当前规则"
        case .digest: "规则摘要不符，可能正在发布新版本"
        case .stale: "已拒绝比本机记录旧的批次或版本"
        case .replaced: "同一批次或版本的内容发生了变化"
        case .incompatible: "当前客户端尚不支持此来源"
        case .confirmation: "首次安装、更换域名或增加权限需要确认"
        case .changed: "本机规则已变化，请重新检查后再安装"
        case .tooLarge: "响应或规则超过大小限制"
        case .blocked: "地址不符合来源授权范围"
        case .virtualAddress: "网络返回了 VPN 虚拟地址，无法确认路由。请为此应用启用直连或关闭 Fake-IP 后重试。"
        case .unavailable: "尚未发布目录或网络不可用"
        case .store: "本机规则库异常，已保留原文件并停用自动写入"
        }
    }
}

extension String {
    func matchesRule(_ pattern: String) -> Bool {
        guard let range = range(of: pattern, options: .regularExpression) else { return false }
        return range.lowerBound == startIndex && range.upperBound == endIndex
    }
}

/// Foundation decoders accept duplicate keys and floating point spellings of
/// integers. Validate lexical forms and depth before handing bytes to Codable.
struct RuleJSON {
    private let bytes: [UInt8]
    private var position = 0
    private var count = 0
    private var response = false
    private var depthLimit = 32
    private var countLimit = 100_000
    private static let invalid = RuleError.invalid("JSON 字段或格式错误")

    static func check(_ data: Data, limit: Int = 65536, response: Bool = false) throws {
        _ = try countValues(data, limit: limit, response: response, depth: 32, maxValues: 100_000)
    }

    static func countValues(_ data: Data, limit: Int, response: Bool, depth: Int, maxValues: Int) throws -> Int {
        guard !data.isEmpty, data.count <= limit else { throw RuleError.tooLarge }
        guard !data.starts(with: [239,187,191]), String(data: data, encoding: .utf8) != nil else { throw invalid }
        var scanner = Self(bytes: Array(data))
        scanner.response = response
        scanner.depthLimit = depth
        scanner.countLimit = maxValues
        try scanner.value(depth: 0)
        scanner.white()
        guard scanner.position == data.count else { throw invalid }
        return scanner.count
    }

    static func object(_ data: Data, limit: Int = 65536) throws -> [String: Any] {
        try check(data, limit: limit)
        guard let dictionary = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw invalid }
        return dictionary
    }

    static func require(_ object: [String: Any], allowed: String, mandatory: String = "") throws {
        let supplied = Set(object.keys)
        guard supplied.isSubset(of: allowed.split(separator: " ").map(String.init)),
              Set(mandatory.split(separator: " ").map(String.init)).isSubset(of: supplied),
              !object.values.contains(where: { $0 is NSNull }) else { throw invalid }
    }

    private var next: UInt8 { position < bytes.count ? bytes[position] : 0 }

    private mutating func white() {
        while next == 32 || next == 10 || next == 13 || next == 9 { position += 1 }
    }

    private mutating func take(_ byte: UInt8) -> Bool {
        guard next == byte else { return false }
        position += 1
        return true
    }

    private mutating func string() throws -> String {
        let start = position
        guard take(34) else { throw Self.invalid }
        while position < bytes.count {
            guard next >= 32 else { throw Self.invalid }
            if take(34) {
                return try JSONDecoder().decode(String.self, from: Data(bytes[start..<position]))
            }
            if take(92) { guard position < bytes.count else { throw Self.invalid } }
            position += 1
        }
        throw Self.invalid
    }

    private mutating func value(depth: Int) throws {
        count += 1
        guard depth <= depthLimit, count <= countLimit else { throw Self.invalid }
        white()
        switch next {
        case 123, 91:
            let object = next == 123
            let end: UInt8 = object ? 125 : 93
            position += 1
            white()
            if take(end) { return }
            var keys = Set<String>()
            repeat {
                if object {
                    white()
                    guard keys.insert(try string()).inserted else { throw RuleError.invalid("字段重复") }
                    white()
                    guard take(58) else { throw Self.invalid }
                }
                try value(depth: depth + 1)
                white()
                if take(end) { break }
                guard take(44) else { throw Self.invalid }
            } while true
        case 34: _ = try string()
        case 110 where response:
            for byte in "null".utf8 { guard take(byte) else { throw Self.invalid } }
        case 45, 48...57:
            if response {
                let start = position
                while position < bytes.count && ![9,10,13,32,44,93,125].contains(next) { position += 1 }
                guard position - start <= 64 else { throw Self.invalid }
                let token = String(decoding: bytes[start..<position], as: UTF8.self)
                guard token.matchesRule(#"-?(?:0|[1-9][0-9]*)(?:\.[0-9]+)?(?:[eE][+-]?[0-9]+)?"#),
                      Double(token)?.isFinite == true else { throw Self.invalid }
                return
            }
            guard next != 45 else { throw Self.invalid }
            let start = position
            if !take(48) { while (48...57).contains(next) { position += 1 } }
            guard position - start <= 10, Int32(String(decoding: bytes[start..<position], as: UTF8.self)) != nil else { throw Self.invalid }
        case 116, 102:
            for byte in (next == 116 ? "true" : "false").utf8 {
                guard take(byte) else { throw Self.invalid }
            }
        default: throw Self.invalid
        }
    }
}

enum CatalogSignature {
    static let pinnedSPKI = Data(base64Encoded: "MIIBojANBgkqhkiG9w0BAQEFAAOCAY8AMIIBigKCAYEArmNs0qzj7SHxCIgEeI4JPWOqFIOgCPlytZjBq0wLNaA1fLPSeGXdRTRGQZH/jZEgH226sLWjgAr7xqg6GOV3SiurdxT1sPs8pfX1Q/3PLj5HC8eqBHfTwVV+24YNy/JECn2SVW32O0QmM742OYj716SMrVw4HMC220CXHnfHDi3zWca+5eXW5bpDKIHfCsz1Bj7CX1gpz9OEnxsB3mrB5AxRHnfa6mEkotSClu+IMWu8RTOPHzXFhUn/wL1SW+Bdl4tDBzPiK8kSjMcBWAb5RVLX+Gc+kse58LlEaYxAAkc3W28H+nvBSlpI/nQbj+Y3gJJj91pwE60A3WmOc6u2+Cr47gRI0Lb7HVobpnv0ZQ/NwX3H5czY06IsdJKd2+39NkrRwhVrF0vKJIg3fucmzKzxmdBMEnQuXF9Baxg1jRT/0i/au0bc91Cgnuy/r/8F+59PL6uxi8YAXGkaAqOFLiIQYXxieMz2jCtOaGKkq/L/O1lbXNSSMZEfiCQZM7lZAgMBAAE=")!
    static let fingerprint = "6fce7816d7dca46a05983a71086edc9d7a111a8933f33f11762966fae54ce99b"

    static func decode(_ bytes: Data) throws -> Data {
        guard bytes.count <= 1024 else { throw RuleError.tooLarge }
        let encoded = bytes.last == 10 ? Data(bytes.dropLast()) : bytes
        guard let value = Data(base64Encoded: encoded), value.base64EncodedData() == encoded else { throw RuleError.untrusted }
        return value
    }

    static func verify(_ index: Data, signature: Data, spki: Data) throws {
        guard !index.isEmpty, index.count <= 131_072, spki.count <= 4096,
              signature.count >= 256, signature.count <= 1024 else { throw RuleError.untrusted }
        // Import only the standard rsaEncryption SPKI wrapper, using Security
        // for the RSA key and signature verification. No remote key for official feeds.
        let bytes = [UInt8](spki)
        let algorithm: [UInt8] = [48,13,6,9,42,134,72,134,247,13,1,1,1,5,0]
        guard bytes.count > 24, bytes[0] == 48, bytes[1] == 130,
              Int(bytes[2]) * 256 + Int(bytes[3]) == bytes.count - 4,
              bytes[4...18].elementsEqual(algorithm),
              bytes[19] == 3, bytes[20] == 130, bytes[23] == 0,
              Int(bytes[21]) * 256 + Int(bytes[22]) == bytes.count - 23 else { throw RuleError.untrusted }
        let attributes = [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeyClass: kSecAttrKeyClassPublic] as CFDictionary
        guard let key = SecKeyCreateWithData(Data(bytes.dropFirst(24)) as CFData, attributes, nil),
              (256...1024).contains(SecKeyGetBlockSize(key)), SecKeyGetBlockSize(key) == signature.count,
              SecKeyVerifySignature(key, .rsaSignatureMessagePKCS1v15SHA256, index as CFData, signature as CFData, nil)
        else { throw RuleError.untrusted }
    }
}

struct RuleEntry: Codable, Equatable, Identifiable {
    let id: String
    let name: String?
    let version: Int
    let api: Int
    let adapter: String?
    let sha256: String
    var compatible: Bool {
        if let adapter {
            return api == 1 && ["htmlV1", "jsonV1"].contains(adapter)
                && !["xkcd","peppercarrot","ndl","mangadex","pixiv","bangumi","komga","kavita"].contains(id)
        }
        return (1...2).contains(api) && id != "fanqie"
    }
}

enum RuleKind: String, Codable {
    case novels, comics
    var root: URL {
        let base = URL(string: "https://raw.githubusercontent.com/wjnocal/Zeroria-Sources/main/")!
        return self == .novels ? base : base.appendingPathComponent("comics/v1", isDirectory: true)
    }
}

struct RuleIndex: Codable, Equatable {
    let revision: Int
    let entries: [RuleEntry]
    let digest: String
    var byID: [String: RuleEntry] { Dictionary(entries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }) }

    static func verified(kind: RuleKind, index: Data, signature: Data, key: Data = CatalogSignature.pinnedSPKI) throws -> Self {
        try CatalogSignature.verify(index, signature: signature, spki: key)
        return try decode(kind: kind, index: index)
    }

    static func decode(kind: RuleKind, index: Data) throws -> Self {
        let object = try RuleJSON.object(index, limit: 131_072)
        let comic = kind == .comics
        let fields = comic ? "kind schema revision entries" : "schema revision novels"
        try RuleJSON.require(object, allowed: fields, mandatory: fields)
        struct Directory: Decodable {
            let kind: String?
            let schema: Int
            let revision: Int
            var novels: [RuleEntry]?
            var entries: [RuleEntry]?
        }
        let parsed = try JSONDecoder().decode(Directory.self, from: index)
        guard parsed.schema == 1, parsed.revision > 0, !comic || parsed.kind == "comics",
              let entries = comic ? parsed.entries : parsed.novels,
              (1...(comic ? 64 : 128)).contains(entries.count),
              let items = object[comic ? "entries" : "novels"] as? [[String: Any]] else { throw RuleError.invalid("目录结构") }
        var known = Set<String>()
        for (entry, item) in zip(entries, items) {
            let names = comic ? "id version api adapter sha256" : "id name version api sha256"
            try RuleJSON.require(item, allowed: names, mandatory: names)
            guard entry.id.matchesRule("[a-z][a-z0-9_]{0,47}"), known.insert(entry.id).inserted,
                  entry.sha256.matchesRule("[0-9a-f]{64}"), entry.api > 0, entry.version > 0,
                  let label = entry.name ?? entry.adapter, (1...80).contains(label.utf16.count),
                  !label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw RuleError.invalid("目录条目") }
        }
        return Self(revision: parsed.revision, entries: entries, digest: AndroidBookArchive.sha256(index))
    }

    func check(after previous: Self?, kind: RuleKind) throws {
        guard let previous else { return }
        if revision < previous.revision { throw RuleError.stale }
        if revision == previous.revision, digest != previous.digest { throw RuleError.replaced }
        let old = previous.byID
        if kind == .comics, !Set(old.keys).isSubset(of: byID.keys) { throw RuleError.stale }
        for entry in entries {
            guard let before = old[entry.id] else { continue }
            guard entry.version >= before.version else { throw RuleError.stale }
            if entry.version == before.version, entry != before { throw RuleError.replaced }
        }
    }
}
