import Foundation

enum BookImporter {
    static func importBook(from url: URL) throws -> BookRecord {
        let didAccess = url.startAccessingSecurityScopedResource()
        defer {
            if didAccess { url.stopAccessingSecurityScopedResource() }
        }

        if try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true {
            return try ComicParser.folder(url)
        }
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        let title = url.deletingPathExtension().lastPathComponent
        var record: BookRecord
        switch url.pathExtension.lowercased() {
        case "txt":
            record = try TXTParser.parse(data: data, fallbackTitle: title)
        case "epub":
            record = try EPUBParser.parse(data: data, fallbackTitle: title)
        case "cbz", "zip":
            record = try ComicParser.parse(data: data, fallbackTitle: title)
        default:
            throw LibraryError.unsupportedFile
        }
        record.originalExtension = url.pathExtension.lowercased()
        record.originalData = data
        return record
    }
}
