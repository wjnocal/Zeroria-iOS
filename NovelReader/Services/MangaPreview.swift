#if DEBUG
import Foundation

/// Synthetic offline responses shared by visual tests on all three Apple targets.
enum MangaPreview {
    static let transport = MangaTransport { request, _ in
        guard let url = request.url else { throw MangaError.invalid }
        if url.host == "uploads.mangadex.org",
           let image = Bundle.main.url(forResource: "River", withExtension: "png") {
            return try Data(contentsOf: image)
        }
        guard url.host == "api.mangadex.org" else { throw MangaError.missing }
        func key(_ n: Int) -> String { "00000000-0000-4000-8000-" + String(format: "%012d", n) }
        func work(_ index: Int, _ name: String) -> JSONObject {
            let attributes: JSONObject = ["title": ["en":"Reader \(index)"], "altTitles": [["zh": name]],
                "description": ["zh":"沿河而行，寻找一封写给远方的信。"], "contentRating":"safe",
                "status":"ongoing","year":2025, "availableTranslatedLanguages":["zh","en"]]
            let links: [JSONObject] = [["type":"cover_art", "attributes":["fileName":"sample.jpg"]],
                                       ["type":"author","attributes":["name":"山南"]]]
            return ["id":key(index), "attributes":attributes, "relationships":links]
        }
        let books = [work(1, "山河画卷"), work(2, "花信风"), work(3, "海上来信"), work(4, "雨后的森林")]
        var value: JSONObject = ["result":"ok", "offset":0]
        if url.path == "/manga" {
            let title = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "title" }?.value
            let rows = books.filter { title?.isEmpty != false || MangaDex.parse($0)?.displayTitle.contains(title ?? "") == true }
            value["total"] = rows.count
            value["data"] = rows
        } else if url.path.hasSuffix("/feed") {
            let rows: [JSONObject] = (1...2).map { n in
                let attr: JSONObject = ["title":n == 1 ? "沿河而行" : "重逢", "pages":3, "translatedLanguage":"zh", "chapter":String(n)]
                return ["id": key(n + 100), "attributes":attr]
            }
            value["data"] = rows
            value["total"] = rows.count
        } else if url.path.hasPrefix("/at-home/") {
            value["baseUrl"] = "https://uploads.mangadex.org"
            value["chapter"] = ["hash":String(repeating:"a",count:32),"data":["1.jpg","2.jpg","3.jpg"]]
        } else if let row = books.first(where: { $0.string("id") == url.lastPathComponent }) {
            value["data"] = row
        } else { throw MangaError.empty }
        return try JSONSerialization.data(withJSONObject: value)
    }
}
#endif
