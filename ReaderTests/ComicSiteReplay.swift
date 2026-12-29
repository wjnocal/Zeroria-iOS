import XCTest
@testable import NovelReader

/// Public response captures are supplied by the operator in the isolated
/// test environment. No site rules or response bodies are bundled or published.
final class ComicSiteReplay: XCTestCase {
    func testCapturedPublicCatalogs() async throws {
        let v = try ParityVectors()
        try XCTSkipUnless(v.files["cases"] != nil)
        let cases = try JSONDecoder().decode([[String]].self, from: v.file("cases"))
        let proof = try CatalogProof(index: v.file("proof.json"), signature: CatalogSignature.decode(v.file("proof.sig")))
        let index = try proof.verify(.comics, key: CatalogSignature.pinnedSPKI)
        XCTAssertEqual(cases.count, 4)
        for example in cases {
            let source = example[0], work = example[1], chapter = example[2]
            let entry = try XCTUnwrap(index.byID[source])
            let rule = try ComicRule.parse(v.file(source), entry: entry)
            let path = source + "/" + work
            let mapped = MappedManga(source: "catalog-" + source, rule: rule) { url, hosts, _ in
                guard hosts == [rule.host] else { throw MangaError.address }
                let route = String(url.absoluteString.dropFirst(rule.origin.count))
                if route == rule.search.path.replacingOccurrences(of: "{query}", with: MangaQuery(text: "猫").encoded)
                    .replacingOccurrences(of: "{page}", with: "1") { return try v.file(source + "/search") }
                if route == rule.details.path.replacingOccurrences(of: "{work}", with: work) { return try v.file(path + "/detail") }
                if route == rule.pages.path.replacingOccurrences(of: "{work}", with: work)
                    .replacingOccurrences(of: "{chapter}", with: chapter) { return try v.file(path + "/page") }
                throw MangaError.invalid
            }
            let found = try await mapped.search(MangaQuery(text: "猫"))
            XCTAssertTrue(found.works.contains { $0.key == work })
            let detail = try await mapped.detail(work)
            XCTAssertFalse(detail.work.title.isEmpty)
            let issue = try XCTUnwrap(detail.issues.first { $0.id == "\(work):\(chapter)" })
            let pages = try await mapped.pages(issue.id)
            XCTAssertGreaterThan(pages.pictures.count, 1)
            XCTAssertNotEqual(pages.pictures[0], pages.pictures[1])
            XCTAssertTrue(pages.pictures.allSatisfy { $0.standard.scheme == "https" && rule.hosts.contains($0.standard.host ?? "") })
            print("PARITY_CATALOG", source, found.works.count, detail.issues.count, pages.pictures.count)
        }
    }
}
