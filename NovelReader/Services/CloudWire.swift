import Foundation
import CryptoKit

enum CloudError: LocalizedError, Equatable {
    case invalid, unsupported, limit, listing, cache, lost, collision, unsafe
    case missing, corrupt, chapter, local, conflict, stale, wifi, paused, unavailable, expired
    var errorDescription: String? {
        switch self {
        case .invalid: "云端记录无效，已停止同步并保留原件"
        case .unsupported: "云端包含当前版本不支持的数据，请升级后重试"
        case .limit: "云端记录超过兼容上限，未截断或清理历史"
        case .listing: "服务器返回了无效目录"
        case .cache: "本机同步记录异常，暂停自动同步以保护数据"
        case .lost: "事件目录不完整，请检查服务器后重试"
        case .collision: "远端同名记录与本次写入内容不同，已停止覆盖"
        case .unsafe: "此书尚未完成下载或不允许同步"
        case .missing: "找不到所需的书籍文件，请检查云端对象"
        case .corrupt: "正文、目录或图片校验失败，已保留本机版本"
        case .chapter: "章节缺失或无法唯一定位，已保留本机阅读位置"
        case .local: "本机文件写入失败，原数据已保留"
        case .conflict: "发现未确认的版本差异，请先处理冲突"
        case .stale: "操作期间数据有变化，请刷新后重试"
        case .wifi: "等待 Wi-Fi 或有线网络后再传输正文"
        case .paused: "这台设备已暂停同步或被移除"
        case .unavailable: "请先连接并启用云端书架"
        case .expired: "仅可恢复 30 天内移入回收站的书籍"
        }
    }
}

typealias CloudMap = [String: CloudValue]

/// Lossless for protocol scalars. Do not decode JSON booleans or fractions as
/// sequence numbers. Keep unknown settings fields when another field changes.
enum CloudValue: Hashable, Codable, Sendable, ExpressibleByIntegerLiteral, ExpressibleByStringLiteral, ExpressibleByBooleanLiteral {
    case string(String), int(Int), decimal(Double), bool(Bool), null, object(CloudMap), array([CloudValue])
    init(integerLiteral value: Int) { self = .int(value) }
    init(stringLiteral value: String) { self = .string(value) }
    init(booleanLiteral value: Bool) { self = .bool(value) }
    static func strings<S: Sequence>(_ ids: S) -> Self where S.Element == String { .array(ids.map(Self.string)) }
    static func records(_ values: [CloudMap]) -> Self { .array(values.map(Self.object)) }
    var string: String? { if case .string(let value) = self { return value }; return nil }
    var int: Int? { if case .int(let value) = self { return value }; return nil }
    var number: Double? {
        switch self { case .int(let value): Double(value); case .decimal(let value): value; default: nil }
    }
    var bool: Bool? { if case .bool(let value) = self { return value }; return nil }
    var map: CloudMap? { if case .object(let value) = self { return value }; return nil }
    var items: [Self]? { if case .array(let value) = self { return value }; return nil }

    init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer()
        if value.decodeNil() { self = .null }
        else if let v = try? value.decode(Int.self) { self = .int(v) }
        else if let v = try? value.decode(String.self) { self = .string(v) }
        else if let v = try? value.decode(Bool.self) { self = .bool(v) }
        else if let v = try? value.decode(Double.self) { self = .decimal(v) }
        else if let v = try? value.decode(CloudMap.self) { self = .object(v) }
        else { self = try .array(value.decode([Self].self)) }
    }

    func encode(to encoder: Encoder) throws {
        var value = encoder.singleValueContainer()
        switch self {
        case .null: try value.encodeNil()
        case .bool(let v): try value.encode(v)
        case .int(let v): try value.encode(v)
        case .decimal(let v): try value.encode(v)
        case .string(let v): try value.encode(v)
        case .array(let v): try value.encode(v)
        case .object(let v): try value.encode(v)
        }
    }

    private init(json: Any) throws {
        switch json {
        case let s as String: self = .string(s)
        case let n as NSNumber:
            if CFGetTypeID(n) == CFBooleanGetTypeID() { self = .bool(n.boolValue) }
            else if ["f","d"].contains(String(cString: n.objCType)) {
                guard n.doubleValue.isFinite else { throw CloudError.invalid }
                self = .decimal(n.doubleValue)
            } else if let i = Int(n.stringValue) { self = .int(i) }
            else { throw CloudError.invalid }
        case let m as [String: Any]: self = try .object(m.mapValues { try Self(json: $0) })
        case let a as [Any]: self = try .array(a.map { try Self(json: $0) })
        case is NSNull: self = .null
        default: throw CloudError.invalid
        }
    }

    static func parse(_ data: Data, limit: Int, count: inout Int) throws -> CloudMap {
        guard data.count <= limit, count < 750_000 else { throw CloudError.limit }
        do {
            let n = try RuleJSON.countValues(data, limit: limit, response: true, depth: 64, maxValues: 750_000 - count)
            guard let value = try Self(json: JSONSerialization.jsonObject(with: data)).map else { throw CloudError.invalid }
            count += n
            return value
        } catch { throw CloudError.invalid }
    }

    static func bytes(_ object: CloudMap) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(object)
    }

    static func hash(_ data: Data) -> String { AndroidBookArchive.sha256(data) }
    var digest: String { Self.hash(Data(canonical.utf8)) }

    // Android uses JSONObject.quote, Java UTF-16 key ordering and a trailing
    // comma on every component, including the last. This is not JSON output.
    var canonical: String {
        switch self {
        case .object(let object):
            var result = "{"
            for k in object.keys.sorted(by: { $0.utf16.lexicographicallyPrecedes($1.utf16) }) {
                result += Self.quote(k) + ":" + (object[k] ?? .null).canonical + ","
            }
            return result + "}"
        case .array(let input): return "[" + input.map { $0.canonical + "," }.joined() + "]"
        case .string(let s): return Self.quote(s)
        case .bool(let v): return String(v)
        case .int(let v): return String(v)
        case .decimal(let d): return String(d)
        case .null: return "null"
        }
    }
    private static func quote(_ value: String) -> String {
        var result = "\""
        for scalar in value.unicodeScalars {
            switch scalar.value {
            case 34,47,92: result.append("\\"); result.unicodeScalars.append(scalar)
            case 8: result += "\\b"
            case 12: result += "\\f"
            case 10: result += "\\n"
            case 13: result += "\\r"
            case 9: result += "\\t"
            case 0...31: result += String(format: "\\u%04x", scalar.value)
            default: result.unicodeScalars.append(scalar)
            }
        }
        return result + "\""
    }
}

extension Dictionary where Key == String, Value == CloudValue {
    func text(_ key: String, _ fallback: String = "") -> String { self[key]?.string ?? fallback }
    func num(_ key: String, _ fallback: Int = 0) -> Int { self[key]?.int ?? fallback }
    func on(_ key: String) -> Bool { self[key]?.bool == true }
    func dict(_ key: String) -> CloudMap { self[key]?.map ?? [:] }
    func values(_ key: String) -> [CloudValue] { self[key]?.items ?? [] }
    func records(_ key: String) -> [CloudMap] { values(key).compactMap(\.map) }
    func ids(_ key: String) -> [String] { values(key).compactMap(\.string) }
    func milliseconds(_ key: String) -> Date? {
        guard let time = self[key]?.int, (1...253402300799999).contains(time) else { return nil }
        return Date(timeIntervalSince1970: Double(time) / 1000)
    }
    var digest: String { CloudValue.object(self).digest }
    func digest(_ key: String) -> String { (self[key] ?? .null).digest }
}

extension Date {
    var cloudTime: Int { Int((timeIntervalSince1970 * 1000).rounded()) }
}
