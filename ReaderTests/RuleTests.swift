import XCTest
import Compression
@testable import NovelReader

struct ParityVectors {
    let files: [String: Data]
    init() throws {
        guard let encoded = ProcessInfo.processInfo.environment["PARITY_VECTORS"] else {
            throw XCTSkip("请先用 Tools/ParityVectors.py 生成独立签名样本")
        }
        let input = try XCTUnwrap(Data(base64Encoded: encoded))
        var result = [UInt8](repeating: 0, count: 4 * 1024 * 1024)
        let size = result.count
        let count = input.withUnsafeBytes { raw in
            compression_decode_buffer(&result, size, raw.bindMemory(to: UInt8.self).baseAddress!,
                                      input.count, nil, COMPRESSION_ZLIB)
        }
        guard count > 0, count < size else { throw RuleError.tooLarge }
        files = try JSONDecoder().decode([String: Data].self, from: Data(result.prefix(count)))
    }
    func file(_ name: String) throws -> Data { try XCTUnwrap(files[name], name) }
    func proof(_ number: Int) throws -> CatalogProof {
        try CatalogProof(index: file("novel\(number)/index.json"),
                         signature: CatalogSignature.decode(file("novel\(number)/index.sig")))
    }
    func novels(_ number: Int) throws -> [String: Data] {
        var output = [String: Data]()
        for entry in try proof(number).verify(.novels, key: CatalogSignature.pinnedSPKI).entries where entry.id != "fanqie" {
            output[entry.id] = try file("novel\(number)/novels/\(entry.id).json")
        }
        return output
    }
}

final class RuleTests: XCTestCase {
    func testStrictJSONAndOriginBoundaries() throws {
        XCTAssertEqual(AndroidBookArchive.sha256(CatalogSignature.pinnedSPKI), CatalogSignature.fingerprint)
        for s in [#"{"id":"ok","\u0069d":"evil"}"#, #"{"a":1.0}"#, #"{"b":1e2}"#, #"{"a":1}x"#] {
            XCTAssertThrowsError(try RuleJSON.check(Data(s.utf8)), s)
        }
        for s in ["https://user@site.com/", "https://127.0.0.1/", "https://intranet.local/",
                  "https://[::1]/", "https://site.com:443/", "http://site.com/"] {
            let url = try XCTUnwrap(URL(string: s))
            XCTAssertThrowsError(try RuleDomain.origin(url), s)
        }
        let future = RuleEntry(id: "new", name: "test", version: 2, api: 9, adapter: nil, sha256: "")
        XCTAssertFalse(future.compatible)
        let old = RuleIndex(revision: 2, entries: [future], digest: "a")
        XCTAssertThrowsError(try RuleIndex(revision: 2, entries: [future], digest: "b").check(after: old, kind: .novels))
        let replacement = RuleEntry(id: "new", name: "test", version: 2, api: 9, adapter: nil, sha256: "b")
        XCTAssertThrowsError(try RuleIndex(revision: 3, entries: [replacement], digest: "c").check(after: old, kind: .novels))
    }

    func testHealthCountsConnectionAttemptsOnly() throws {
        var health = SourceHealth()
        let now = Date()
        let attempt = UUID()
        for _ in 0..<5 { health.record(attempt, .connection, now: now) }
        for skip: SourceOutcome in [.cancelled, .limited, .offline, .verification, .unconfirmed] {
            health.record(UUID(), skip, now: now)
        }
        XCTAssertEqual(health.count, 1)
        health.record(UUID(), .connection, now: now)
        XCTAssertFalse(health.unavailable(now: now))
        health.record(UUID(), .connection, now: now)
        XCTAssertTrue(health.unavailable(now: now))
        XCTAssertFalse(health.unavailable(now: now.addingTimeInterval(1800)))
        health.record(UUID(), .available)
        XCTAssertEqual(health.count, 0)
        XCTAssertEqual(SourceOutcome.classify(URLError(.timedOut), online: false), .offline)
        XCTAssertEqual(SourceOutcome.status(429), .limited)
        XCTAssertEqual(SourceOutcome.status(403), .verification)
    }

    func testOfficialHistoryAndProfileVectors() throws {
        let v = try ParityVectors()
        for number in 1...3 {
            let proof = try v.proof(number)
            let index = try proof.verify(.novels, key: CatalogSignature.pinnedSPKI)
            XCTAssertEqual(index.entries.count, 32)
            let data = try v.novels(number)
            XCTAssertEqual(data.count, 31)
            for (id, bytes) in data {
                XCTAssertNoThrow(try NovelRules.unpack(bytes, entry: index.byID[id]), id)
            }
            XCTAssertThrowsError(try CatalogSignature.verify(proof.index + Data([32]), signature: proof.signature,
                                                           spki: CatalogSignature.pinnedSPKI))
        }
        let vector = try XCTUnwrap(JSONSerialization.jsonObject(with: v.file("browser")) as? [String: Any])
        let base = try XCTUnwrap(vector["baseRule"] as? [String: Any])
        for item in try XCTUnwrap(vector["cases"] as? [[String: Any]]) {
            let rule = try base.merging(XCTUnwrap(item["fields"] as? [String: Any])) { _, updated in updated }
            let data = try JSONSerialization.data(withJSONObject: ["api": item["api"]!, "version": 1, "rule": rule])
            let expected = try XCTUnwrap(item["expect"] as? String)
            if expected == "reject" { XCTAssertThrowsError(try NovelRules.unpack(data), String(describing: item)) }
            else { XCTAssertEqual(try NovelRules.unpack(data).browserProfile ?? "mobile", expected) }
        }
    }

    @MainActor func testAtomicPartialInstallRestartRollbackAndOutOfSpace() throws {
        let v = try ParityVectors()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let builtin = try v.proof(1).verify(.novels, key: CatalogSignature.pinnedSPKI)
        func open() -> SourceCatalog { SourceCatalog(kind: .novels, directory: root, initial: builtin) }
        var catalog = open()
        XCTAssertTrue(catalog.shouldCheck())
        XCTAssertFalse(catalog.autoInstall)
        let batch = try catalog.preview(proof: v.proof(2), files: v.novels(2))
        XCTAssertEqual(Set(batch.rules.keys), ["d8zw", "shuhaige"])
        XCTAssertEqual(try NovelRules.unpack(XCTUnwrap(batch.rules["d8zw"]).bytes).chapter?.timeoutMillis, 25000)
        XCTAssertEqual(try NovelRules.unpack(XCTUnwrap(batch.rules["shuhaige"]).bytes).search?.minIntervalMillis, 2000)
        try catalog.accept(batch)
        XCTAssertFalse(catalog.shouldCheck())
        XCTAssertTrue(catalog.shouldCheck(at: Date().addingTimeInterval(86401)))
        try catalog.install(batch, selected: ["d8zw"], confirmed: false)
        XCTAssertEqual(catalog.local("shuhaige")?.version, 1)
        XCTAssertThrowsError(try catalog.install(batch, selected: ["shuhaige"], confirmed: false))
        catalog = open()
        let pending = try catalog.preview(proof: v.proof(2), files: v.novels(2))
        XCTAssertEqual(Set(pending.rules.keys), ["shuhaige"])
        try catalog.accept(pending)
        try catalog.install(pending, selected: ["shuhaige"], confirmed: false)
        let broken = SourceCatalog(kind: .novels, directory: root, initial: builtin, write: { _, _ in throw CocoaError(.fileWriteOutOfSpace) })
        let newer = try broken.preview(proof: v.proof(3), files: v.novels(3))
        XCTAssertThrowsError(try broken.accept(newer))
        XCTAssertEqual(open().remote?.revision, 2)
        let updates = try catalog.preview(proof: v.proof(3), files: v.novels(3))
        try catalog.accept(updates)
        try catalog.install(updates, selected: ["d8zw"], confirmed: false)
        catalog.settings(install: true)
        XCTAssertEqual(open().local("d8zw")?.version, 3)
        try catalog.restore("d8zw", builtin: false)
        catalog = open()
        XCTAssertFalse(catalog.autoInstall)
        XCTAssertEqual(catalog.local("d8zw")?.version, 2)
        XCTAssertThrowsError(try catalog.preview(proof: v.proof(2), files: v.novels(2)))
        try catalog.restore("d8zw", builtin: true)
        XCTAssertEqual(open().local("d8zw")?.version, 1)
    }

    @MainActor func testLiveOfficialIndexes() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["READER_LIVE_TEST"] == "1")
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let novels = SourceCatalog(kind: .novels, directory: root)
        let comics = SourceCatalog(kind: .comics, directory: root)
        XCTAssertFalse(comics.autoCheck)
        XCTAssertFalse(comics.autoInstall)
        await novels.refresh()
        XCTAssertNotNil(novels.remote, novels.message)
        await comics.refresh()
        let batch = try XCTUnwrap(comics.pending, comics.message)
        let ids: Set<String> = ["dongman_la_zh", "ffppt_zh"]
        XCTAssertTrue(ids.isSubset(of: batch.needsApproval))
        XCTAssertThrowsError(try comics.install(batch, selected: ids, confirmed: false))
        try comics.install(batch, selected: ids, confirmed: true)
        XCTAssertEqual(Set(SourceCatalog(kind: .comics, directory: root).currentComics().map(\.id)), ids)
    }
}
