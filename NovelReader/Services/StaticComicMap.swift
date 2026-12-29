import Foundation
import libxml2

/// Only parsed, bounded values are returned to the reader. This path has
/// neither a JavaScript engine nor a WebView, and never fetches subresources.
struct StaticComicMap {
    var entries: [[String: String]]
    var next: String
    static func parse(_ bytes: Data, rule: ComicRule, endpoint: ComicEndpoint, limit: Int, detail: Bool = false) throws -> Self {
        guard !bytes.isEmpty, bytes.count <= 2 * 1024 * 1024 else { throw RuleError.tooLarge }
        if rule.adapter == "htmlV1" { return try html(bytes, endpoint: endpoint, limit: limit, detail: detail) }
        guard rule.adapter == "jsonV1" else { throw RuleError.incompatible }
        try RuleJSON.check(bytes, limit: 2 * 1024 * 1024, response: true)
        let root = try JSONSerialization.jsonObject(with: bytes, options: [.fragmentsAllowed])
        let selection = pointer(root, path: endpoint.items ?? "")
        let values: [Any]
        if detail, let selection { values = [selection] }
        else if let rows = selection as? [Any] { values = rows }
        else { throw MangaError.invalid }
        guard values.count <= limit else { throw RuleError.tooLarge }
        let rows = try values.map { value in
            guard !(value is NSNull) else { throw MangaError.invalid }
            return try endpoint.fields.mapValues { try scalar(pointer(value, path: $0)) }
        }
        let next = try endpoint.next.map { try scalar(pointer(root, path: $0)) } ?? ""
        return Self(entries: rows, next: next)
    }

    static func pointer(_ source: Any, path: String) -> Any? {
        if path.isEmpty { return source }
        guard path.hasPrefix("/") else { return nil }
        var value: Any? = source
        for segment in path.dropFirst().split(separator: "/", omittingEmptySubsequences: false) {
            let field = String(segment).replacingOccurrences(of: "~1", with: "/").replacingOccurrences(of: "~0", with: "~")
            if let object = value as? JSONObject { value = object[field] }
            else if let list = value as? [Any], field.matchesRule("0|[1-9][0-9]{0,5}"), let index = Int(field) { value = list[safe: index] }
            else { return nil }
        }
        return value
    }

    static func scalar(_ value: Any?) throws -> String {
        guard let value, !(value is NSNull) else { return "" }
        let text: String
        if let value = value as? String { text = value.trimmingCharacters(in: .whitespacesAndNewlines) }
        else if let n = value as? NSNumber {
            text = CFGetTypeID(n) == CFBooleanGetTypeID() ? (n.boolValue ? "true" : "false") : n.stringValue
        } else { throw MangaError.invalid }
        guard text.utf16.count <= 16384 else { throw RuleError.tooLarge }
        return text
    }

    /// Translating a deliberately small CSS subset prevents rules from
    /// supplying their own XPath, operators, functions or literals.
    static func xpath(_ selector: String) throws -> String {
        guard selector.utf16.count <= 112 else { throw RuleError.invalid("选择器过长") }
        var path = ".", separator = "//", depth = 0
        for token in selector.replacingOccurrences(of: ">", with: " > ").split(whereSeparator: \.isWhitespace) {
            if token == ">" { separator = "/"; continue }
            depth += 1
            guard depth <= 6 else { throw RuleError.invalid("选择器层级过多") }
            var rest = token
            let tag = rest.prefix { $0 != "." && $0 != "#" }
            guard tag.isEmpty || String(tag).matchesRule("[a-zA-Z][a-zA-Z0-9-]*") else { throw MangaError.invalid }
            path += separator + (tag.isEmpty ? "*" : tag.lowercased())
            rest = rest.dropFirst(tag.count)
            while let key = rest.first {
                rest = rest.dropFirst()
                let part = rest.prefix { $0 != "." && $0 != "#" }
                guard (key == "." || key == "#"), String(part).matchesRule("[A-Za-z_-][A-Za-z0-9_-]*") else { throw MangaError.invalid }
                path += key == "#" ? "[@id='\(part)']" : "[contains(concat(' ',normalize-space(@class),' '),' \(part) ')]"
                rest = rest.dropFirst(part.count)
            }
            separator = "//"
        }
        return path
    }

    static func html(_ bytes: Data, endpoint: ComicEndpoint, limit: Int, detail: Bool) throws -> Self {
        guard String(data: bytes, encoding: .utf8) != nil, !bytes.contains(0) else { throw MangaError.invalid }
        let flags = HTML_PARSE_NONET.rawValue | HTML_PARSE_NOERROR.rawValue | HTML_PARSE_NOWARNING.rawValue |
                    HTML_PARSE_NODEFDTD.rawValue
        let doc = bytes.withUnsafeBytes {
            htmlReadMemory($0.bindMemory(to: CChar.self).baseAddress, Int32(bytes.count), nil, "UTF-8", Int32(flags))
        }
        guard let doc else { throw MangaError.invalid }
        defer { xmlFreeDoc(doc) }
        guard let context = xmlXPathNewContext(doc) else { throw MangaError.invalid }
        defer { xmlXPathFreeContext(context) }
        let blocked: Set<String> = ["script","style","iframe","object","embed","noscript","template"]
        var budget = 100_000
        func prune(_ parent: xmlNodePtr?, _ depth: Int) throws {
            guard depth < 160 else { throw RuleError.tooLarge }
            var node = parent
            while let current = node {
                budget -= 1
                guard budget >= 0 else { throw RuleError.tooLarge }
                node = current.pointee.next
                if current.pointee.type == XML_ELEMENT_NODE,
                   let raw = current.pointee.name, blocked.contains(String(cString: raw).lowercased()) {
                    xmlUnlinkNode(current)
                    xmlFreeNode(current)
                } else if current.pointee.type == XML_ELEMENT_NODE {
                    try prune(current.pointee.children, depth + 1)
                }
            }
        }
        try prune(xmlDocGetRootElement(doc), 0)
        let root = UnsafeMutableRawPointer(doc).assumingMemoryBound(to: xmlNode.self)
        var compiled = [String: String]()
        func find(_ parent: xmlNodePtr, _ selector: String, maxCount: Int, first: Bool) throws -> [xmlNodePtr] {
            if selector.isEmpty { return [parent] }
            if compiled[selector] == nil { compiled[selector] = try xpath(selector) }
            guard let query = compiled[selector] else { throw MangaError.invalid }
            context.pointee.node = parent
            guard let result = xmlXPathEvalExpression(query, context) else { throw MangaError.invalid }
            defer { xmlXPathFreeObject(result) }
            guard let list = result.pointee.nodesetval, let nodes = list.pointee.nodeTab, list.pointee.nodeNr > 0 else { return [] }
            let count = first ? 1 : Int(list.pointee.nodeNr)
            guard count <= maxCount else { throw RuleError.tooLarge }
            return (0..<count).compactMap { nodes[$0] }
        }
        var textLimit = 4 * 1024 * 1024
        func field(_ parent: xmlNodePtr, _ path: String) throws -> String {
            let parts = path.components(separatedBy: "@")
            guard let match = try find(parent, parts[0], maxCount: 1, first: true).first else { return "" }
            let value = parts.count == 1 ? xmlNodeGetContent(match) : xmlGetProp(match, parts[1])
            guard let value else { return "" }
            defer { xmlFree(value) }
            let size = Int(xmlStrlen(value))
            guard size <= 65536, size <= textLimit else { throw RuleError.tooLarge }
            textLimit -= size
            let text = String(cString: value)
            return try scalar(parts.count == 1 ? text.split(whereSeparator: \.isWhitespace).joined(separator: " ") : text)
        }
        let rows = try find(root, endpoint.items ?? "", maxCount: limit, first: detail)
        let values = try rows.map { item in try endpoint.fields.mapValues { try field(item, $0) } }
        return try Self(entries: values, next: endpoint.next.map { try field(root, $0) } ?? "")
    }
}
