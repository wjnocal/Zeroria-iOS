import XCTest
import Network
@testable import NovelReader

final class ComicRuleTests: XCTestCase {
    func testAddressValidationAndResponseFraming() throws {
        for address in ["127.0.0.1","10.1.2.3","192.168.0.3","169.254.169.254","198.18.0.1","203.0.113.1","224.0.0.1"] {
            let ip = try XCTUnwrap(IPv4Address(address))
            XCTAssertThrowsError(try ComicPublicHTTP.check(ip))
        }
        for address in ["::1","::ffff:127.0.0.1","2001:db8::1","fd00::1","fe80::1","2002:abcd::1"] {
            let ip = try XCTUnwrap(IPv6Address(address))
            XCTAssertThrowsError(try ComicPublicHTTP.check(ip))
        }
        XCTAssertNoThrow(try ComicPublicHTTP.check(XCTUnwrap(IPv4Address("1.1.1.1"))))
        XCTAssertNoThrow(try ComicPublicHTTP.check(XCTUnwrap(IPv6Address("2606:4700:4700::1111"))))
        let site: Set<String> = ["images.example"]
        for raw in ["http://images.example/a","https://images.example:80/a","https://login@images.example/a",
                    "https://images.example.evil/a","https://images.example/a#x","file:///tmp/a"] {
            XCTAssertThrowsError(try ComicPublicHTTP.url(raw, hosts: site))
        }
        XCTAssertEqual(try ComicPublicHTTP.url("http://images.example/a", hosts: site, upgradeImage: true).absoluteString, "https://images.example/a")
        XCTAssertThrowsError(try ComicPublicHTTP.url("http://other.example/a", hosts: site, upgradeImage: true))
        func response(_ text: String) throws -> Data {
            try ComicPublicHTTP.Response.parse(Data(("HTTP/1.1 200 OK\r\n" + text).utf8), limit: 6).data
        }
        XCTAssertEqual(try response("Transfer-Encoding: chunked\r\n\r\n3\r\nabc\r\n1\r\nd\r\n0\r\n\r\n"), Data("abcd".utf8))
        XCTAssertThrowsError(try response("Content-Length: 7\r\n\r\n1234567"))
        XCTAssertThrowsError(try response("Content-Length: 6\r\n\r\n123"))
        XCTAssertThrowsError(try response("Content-Length: 3\r\nContent-Length: 3\r\n\r\n123"))
        XCTAssertThrowsError(try response("Transfer-Encoding: chunked\r\n\r\n6\r\nabc"))
    }

    func testScalarAndOrder() throws {
        let data = Data(#"{"a/b":{"x~": ["ok",null,2.5,false]}}"#.utf8)
        try RuleJSON.check(data, response: true)
        let root = try JSONSerialization.jsonObject(with: data)
        XCTAssertEqual(try StaticComicMap.scalar(StaticComicMap.pointer(root, path: "/a~1b/x~0/0")), "ok")
        XCTAssertEqual(try StaticComicMap.scalar(StaticComicMap.pointer(root, path: "/a~1b/x~0/1")), "")
        XCTAssertEqual(try StaticComicMap.scalar(StaticComicMap.pointer(root, path: "/a~1b/x~0/3")), "false")
        XCTAssertNil(StaticComicMap.pointer(root, path: "/a~1b/x~0/00"))
        XCTAssertThrowsError(try StaticComicMap.scalar(root))
        var items = [3,2,1].map { MangaIssue(id: String($0), title: "第\($0)话") }
        XCTAssertEqual(MangaIssue.chronological(items).map(\.id), ["1","2","3"])
        items[1].title = "番外"
        XCTAssertEqual(MangaIssue.chronological(items), items)
        XCTAssertThrowsError(try StaticComicMap.xpath("a[id='injection']"))
    }

    func testPlayBothAdapters() async throws {
        let v = try ParityVectors()
        for n in 1...3 {
            let bundle = try ComicBundle(v.file("v\(n)/bundle.json"), synthetic: true)
            let fixtures = try JSONDecoder().decode([String: [String: String]].self, from: v.file("v\(n)/responses.json"))
            XCTAssertEqual(Set(bundle.files.keys), ["alpha","beta"])
            for (id, data) in bundle.files {
                let rule = try ComicRule.parse(data, synthetic: true)
                let tables = try XCTUnwrap(fixtures[id])
                let mapped = MappedManga(source: "sample-\(id)", rule: rule) { url, hosts, _ in
                    let path = String(url.absoluteString.dropFirst(rule.origin.count))
                    guard hosts == [rule.host], let text = tables[path] else { throw MangaError.address }
                    return Data(text.utf8)
                }
                let first = try await mapped.search(MangaQuery(text: "测试 &?#"))
                XCTAssertEqual(first.works.map(\.key), ["a1","b2"])
                let page2 = try await mapped.search(MangaQuery(text: "测试 &?#", page: 1, cursor: XCTUnwrap(first.next)))
                XCTAssertEqual(page2.works.map(\.key), ["d3"])
                XCTAssertNil(page2.next)
                let work = try await mapped.detail(first.works[1].key)
                XCTAssertEqual(work.work.title, "第二部详情")
                XCTAssertEqual(work.issues.map(\.id), ["b2:c1","b2:c2"])
                let pages = try await mapped.pages(work.issues[1].id)
                XCTAssertEqual(pages.pictures.map { $0.standard.absoluteString }, ["https://images.example/p1","https://reader.example/p2"])
            }
        }
    }

    @MainActor func testOfficialAndImportedSignedUpdates() throws {
        let v = try ParityVectors()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let docs = try (1...3).map { try v.file("v\($0)/bundle.json") }
        let batches = try docs.map { try ComicBundle($0, synthetic: true) }
        let key = try XCTUnwrap(batches[0].key)
        func open() -> SourceCatalog { SourceCatalog(kind: .comics, directory: root, key: key, synthetic: true) }
        var official = open()
        var custom = ComicImports(directory: root, synthetic: true)
        let sub = try ComicImports.subscriptionURL("https://books.example.org/catalog")
        var identity = ""
        for (n, batch) in batches.enumerated() {
            let preview = try official.preview(proof: XCTUnwrap(batch.proof), files: batch.files)
            let other = try custom.preview(docs[n], subscription: sub)
            let ids: Set<String> = n == 0 ? ["alpha","beta"] : ["alpha"]
            let confirm = n == 1 ? Set<String>() : ids
            XCTAssertEqual(Set(preview.rules.keys), ids)
            XCTAssertEqual(Set(other.rules.map(\.id)), ids)
            XCTAssertEqual(preview.needsApproval, confirm)
            XCTAssertEqual(other.confirm, confirm)
            try official.accept(preview)
            if n != 1 {
                XCTAssertThrowsError(try official.install(preview, selected: ids, confirmed: false))
                XCTAssertThrowsError(try custom.accept(other, selected: ids, confirmed: false))
            }
            try official.install(preview, selected: ids, confirmed: n != 1)
            try custom.accept(other, selected: ids, confirmed: n != 1)
            if n == 0 { identity = other.channel.id }
            XCTAssertEqual(identity, other.channel.id)
            XCTAssertThrowsError(try custom.accept(other, selected: ids, confirmed: true))
            custom = ComicImports(directory: root, synthetic: true)
            official = open()
            XCTAssertEqual(official.local("beta")?.version, 1)
            XCTAssertEqual(custom.channels.first?.installed["alpha"]?.entry.version, n + 1)
        }
        try official.restore("alpha", builtin: false)
        try custom.update(identity, rule: "alpha", restore: true)
        official = open()
        custom = ComicImports(directory: root, synthetic: true)
        XCTAssertEqual(official.local("alpha")?.version, 2)
        XCTAssertEqual(custom.channels.first?.installed["alpha"]?.entry.version, 2)
        XCTAssertThrowsError(try custom.preview(docs[1], subscription: sub))
        XCTAssertThrowsError(try official.preview(proof: XCTUnwrap(batches[1].proof), files: batches[1].files))
        let first = try XCTUnwrap(batches[0].files["alpha"])
        XCTAssertThrowsError(try custom.preview(first, subscription: sub))
        XCTAssertThrowsError(try ComicBundle(first))
        let unsigned = try custom.preview(first)
        XCTAssertEqual(unsigned.confirm, ["alpha"])
        try custom.accept(unsigned, selected: ["alpha"], confirmed: true)
        XCTAssertEqual(custom.channels.count, 2)
        XCTAssertNotEqual(unsigned.channel.id, identity)
        let rawRules = try batches[0].files.values.map { try JSONSerialization.jsonObject(with: $0) }
        let pack = try JSONSerialization.data(withJSONObject: ["kind":"comicPack","schema":1,"revision":1,"rules":rawRules])
        XCTAssertEqual(try custom.preview(pack).rules.count, 2)
        var bad = try RuleJSON.object(docs[2])
        bad["signature"] = Data(repeating: 0, count: 256).base64EncodedString()
        XCTAssertThrowsError(try custom.preview(JSONSerialization.data(withJSONObject: bad), subscription: sub))
        XCTAssertEqual(custom.channels.first?.installed["alpha"]?.entry.version, 2)
    }
}
