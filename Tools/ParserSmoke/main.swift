import Foundation

func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
    guard condition() else {
        FileHandle.standardError.write(Data("FAILED: \(message)\n".utf8))
        exit(1)
    }
}

do {
    let text = """
    这是序言。

    第一章 初见
    这是第一章正文。

    第二章 重逢
    这是第二章正文。
    """
    let txt = try TXTParser.parse(data: Data(text.utf8), fallbackTitle: "测试小说")
    expect(txt.title == "测试小说", "TXT 书名")
    expect(txt.chapters.count == 3, "TXT 应解析序章和两章，实际为 \(txt.chapters.count)")

    let root = FileManager.default.temporaryDirectory.appendingPathComponent("NovelReaderParserSmoke-\(UUID().uuidString)")
    let meta = root.appendingPathComponent("META-INF", isDirectory: true)
    let content = root.appendingPathComponent("OEBPS", isDirectory: true)
    try FileManager.default.createDirectory(at: meta, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: content, withIntermediateDirectories: true)

    try """
    <?xml version="1.0"?>
    <container><rootfiles><rootfile full-path="OEBPS/content.opf"/></rootfiles></container>
    """.write(to: meta.appendingPathComponent("container.xml"), atomically: true, encoding: .utf8)
    try """
    <?xml version="1.0"?>
    <package xmlns:dc="http://purl.org/dc/elements/1.1/">
      <metadata><dc:title>EPUB 测试书</dc:title><dc:creator>测试作者</dc:creator></metadata>
      <manifest><item id="c1" href="chapter1.xhtml" media-type="application/xhtml+xml"/></manifest>
      <spine><itemref idref="c1"/></spine>
    </package>
    """.write(to: content.appendingPathComponent("content.opf"), atomically: true, encoding: .utf8)
    try """
    <html><head><title>第一章</title></head><body><h1>第一章</h1><p>这是 EPUB 正文。</p></body></html>
    """.write(to: content.appendingPathComponent("chapter1.xhtml"), atomically: true, encoding: .utf8)

    let epubURL = root.appendingPathComponent("sample.epub")
    let zip = Process()
    zip.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
    zip.currentDirectoryURL = root
    zip.arguments = ["-qr", epubURL.path, "META-INF", "OEBPS"]
    try zip.run()
    zip.waitUntilExit()
    expect(zip.terminationStatus == 0, "创建 EPUB 测试包")

    let epub = try EPUBParser.parse(data: Data(contentsOf: epubURL), fallbackTitle: "回退书名")
    expect(epub.title == "EPUB 测试书", "EPUB 元数据书名")
    expect(epub.author == "测试作者", "EPUB 元数据作者")
    expect(epub.chapters.count == 1, "EPUB 章节数")
    expect(epub.chapters[0].content.contains("这是 EPUB 正文"), "EPUB 正文")

    try? FileManager.default.removeItem(at: root)
    print("Parser smoke tests passed")
} catch {
    FileHandle.standardError.write(Data("FAILED: \(error.localizedDescription)\n".utf8))
    exit(1)
}
