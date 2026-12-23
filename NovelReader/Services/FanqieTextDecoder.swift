import Foundation

enum FanqieTextDecoder {
    static let version = 2

    // dc027189e0ba4cd, U+E3E8...U+E55B. Keep the unused slots for positional lookup.
    private static let glyphs = Array([
        "D在主特家军然表场4要只v和_6别还g现",
        "儿岁__此象月3出战工相o男直失世F都平",
        "文什VO将真T那当_会立些u是十张学气大",
        "爱两命全后东性通被1它乐接而感车山公了常",
        "以何可话先pi叫轻M士w着变尔快l个说少",
        "色里安花远7难师放t报认面道S_克地度I",
        "好机U民写把万同水新没书电吃像斯5为y白",
        "几日教看但第加候作上拉住有法r事应位利你",
        "声身国问马女他Y比父xAHNsX边美对所",
        "金活回意到z从j知又内因点Q三定8Rb正",
        "或夫向德听更_得告并本q过记L让打f人就",
        "者去原满体做经K走如孩cG给使物_最笑部",
        "_员等受k行一条果动光门头见往自解成处天",
        "能于名其发总母的死手入路进心来h时力多开",
        "已许d至由很界n小与Z想代么分生口再妈望",
        "次西风种带J_实情才这_E我神格长觉间年",
        "眼无不亲关结0友信下却重己老2音字m呢明",
        "之前高PB目太e9起稜她也W用方子英每理",
        "便四数期中C外样a海们任",
    ].joined().unicodeScalars)

    private static let images = [
        "17545bf43c11185ce69ebb516db74816": "𡤫",
        "09a2a4aa965fcc805cdc2f3cb3895267": "𤝛",
        "aff291ed626f9d87a19cf4cccc602569": "𤟹",
        "f0ee8ab796d23e59587ea3d912d833b4": "𠺗",
        "f56414e4440d025413aafad8cfd9db90": "〔矢及〕",
        "aad03521991526745dcdb15505655a0c": "兜",
        "bf56d0e83e5260d42e7d172e49bafd5c": "兜",
        "3679c9a80ef51363c44193863cba8fc1": "𤜱",
        "b2c1bee281970ae0c4e7c3bb52d09831": "𦩅",
        "9e5ac554fd5329acdcc4c1afb1c409b7": "𦪀"
    ]

    private static let entities = [
        "nbsp": " ", "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'",
        "hellip": "…", "mdash": "—", "ndash": "–", "ldquo": "“", "rdquo": "”",
        "lsquo": "‘", "rsquo": "’", "middot": "·", "emsp": " ", "ensp": " "
    ]

    struct InvalidGlyph: LocalizedError {
        let code: UInt32
        var errorDescription: String? {
            "番茄正文含未识别字符 \(String(format: "U+%04X", code))，未保存该章"
        }
    }

    static func decode(_ html: String, words: Int = 0) throws -> String {
        var text = html.replacingOccurrences(of: #"<(script|style|noscript)\b[^>]*>[\s\S]*?</\1\s*>"#,
                                             with: "", options: [.regularExpression, .caseInsensitive])
        text = text.replacing(/(?i)<img\b[^>]*>/) { tag in
            guard let src = tag.output.firstMatch(of: /(?i)\ssrc\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]+))/),
                  let path = src.1 ?? src.2 ?? src.3,
                  let id = path.firstMatch(of: /(?i)\/novel-pic\/([0-9a-f]{32})(?:[~.?]|$)/)?.1 else { return "" }
            return images[id.lowercased()] ?? ""
        }
        text = text.replacingOccurrences(of: #"<br\s*/?>|</(?:p|div|section|h[1-6]|li|blockquote)\s*>"#,
                                         with: "\n", options: [.regularExpression, .caseInsensitive])
        text = text.replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
        // Decode once, after stripping tags, so escaped markup stays visible.
        text = text.replacing(/&(#(?:[xX][0-9a-fA-F]+|[0-9]+)|[A-Za-z]+);/) { match in
            let token = match.1
            if token.first != "#" { return entities[String(token)] ?? String(match.0) }
            let hex = token.dropFirst().first?.lowercased() == "x"
            guard let number = UInt32(token.dropFirst(hex ? 2 : 1), radix: hex ? 16 : 10),
                  let scalar = UnicodeScalar(number) else { return "\u{fffd}" }
            return String(scalar)
        }
        var body = ""
        body.reserveCapacity(text.utf8.count)
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0xe82f: body.append("㳠")
            case 0xe000...0xf8ff:
                let index = Int(scalar.value) - 0xe3e8
                guard glyphs.indices.contains(index), glyphs[index] != "_" else { throw InvalidGlyph(code: scalar.value) }
                body.unicodeScalars.append(glyphs[index])
            case 0, 0xfffd: throw InvalidGlyph(code: scalar.value)
            case 0xa0: body.append(" ")
            default: body.unicodeScalars.append(scalar)
            }
        }
        body = body.replacingOccurrences(of: #"[\t \r]*\n[\s　]*"#, with: "\n\n", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if words > 0, body.hasSuffix("\n\n..."), body.utf16.count >= words,
           body.filter({ !$0.isWhitespace }).utf16.count - 3 == words {
            body.removeLast(5)
        }
        return body
    }
}
