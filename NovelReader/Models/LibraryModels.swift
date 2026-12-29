import Foundation
import SwiftUI

enum BookFileType: String, Codable, CaseIterable {
    case txt
    case epub
    /// Android-compatible image archive books use the existing epub-comic wire value.
    case comic = "epub-comic"
    case web

    var label: String {
        switch self {
        case .comic: "漫画"
        default: rawValue.uppercased()
        }
    }
}

enum LibrarySort: String, CaseIterable, Identifiable {
    case recent = "最近阅读"
    case created = "最近导入"
    case title = "书名"

    var id: String { rawValue }
}

/// U+FFFC in the body holds one UTF-16 position. Imported files refer to their
/// original archive, downloaded illustrations carry their own offline copy.
struct ChapterImage: Codable, Hashable, Sendable {
    var path: String?
    var bytes: Data?

    func data(in archive: ZIPArchive?) -> Data? {
        if let bytes { return bytes }
        guard let path, let archive, archive.size(of: path) <= ComicLimits.image else { return nil }
        return try? archive.data(for: path)
    }
}

struct Chapter: Identifiable, Codable, Hashable, Sendable {
    var id = UUID()
    var title: String
    var content: String
    var images: [ChapterImage]?
}

struct Bookmark: Identifiable, Codable, Hashable, Sendable {
    var id = UUID()
    var wireID: String?
    var syncID: String { wireID ?? id.uuidString.lowercased() }
    var chapterIndex: Int
    var pageIndex: Int = 0
    var pageStartOffset: Int?
    var chapterTitle: String
    var summary: String
    var createdAt = Date()
    var updatedAt: Date?
}

struct ReadingNote: Identifiable, Codable, Hashable, Sendable {
    var id = UUID()
    var wireID: String?
    var syncID: String { wireID ?? id.uuidString.lowercased() }
    var chapterIndex: Int
    var pageIndex: Int?
    var pageStartOffset: Int?
    var chapterTitle: String
    var selectedText: String
    var text: String
    var color: NoteColor = .yellow
    /// Preserves Android's ARGB value even when it has no exact iOS palette match.
    var androidColor: Int?
    var createdAt = Date()
    var updatedAt = Date()
    var parentID: UUID?
    var isComment: Bool { androidColor == 0 }
    var displayText: String {
        guard text.hasPrefix("\u{1}reply:") else { return text }
        return text.split(separator: "\u{1}", omittingEmptySubsequences: false).dropFirst(2).joined(separator: "\u{1}")
    }
}

enum NoteColor: String, Codable, CaseIterable, Identifiable, Sendable {
    case yellow
    case green
    case blue
    case pink

    var id: String { rawValue }

    var color: Color {
        switch self {
        case .yellow: Color(red: 0.96, green: 0.78, blue: 0.24)
        case .green: Color(red: 0.43, green: 0.76, blue: 0.48)
        case .blue: Color(red: 0.38, green: 0.67, blue: 0.92)
        case .pink: Color(red: 0.93, green: 0.50, blue: 0.62)
        }
    }
}

struct BookRecord: Identifiable, Codable, Hashable, Sendable {
    var id = UUID()
    var wireID: String?
    var syncID: String { wireID ?? id.uuidString.lowercased() }
    var title: String
    var author: String
    var fileType: BookFileType
    var category = "未分类"
    var bookDescription = ""
    var coverData: Data?
    var chapters: [Chapter]
    var currentChapterIndex = 0
    var currentPageIndex = 0
    var currentPageStartOffset: Int?
    var scrollY: Int?
    var chapterSplitMode: Int?
    var isPinned = false
    var pinnedAt: Date?
    var finishedAt: Date?
    var createdAt = Date()
    var updatedAt = Date()
    /// SHA-256 of the Android-compatible object ZIP stored in WebDAV.
    var syncContentHash: String?
    var bookmarks: [Bookmark] = []
    var notes: [ReadingNote] = []

    var origin: OnlineBookResult?
    var remoteFileType: String?
    var syncFileType: String {
        if let remoteFileType, remoteFileType.hasPrefix("online-") { return remoteFileType }
        return origin != nil ? "online-" + fileType.rawValue : fileType.rawValue
    }
    var pendingDownloadID: UUID?
    var expectedChapters: Int?
    var lastReadAt: Date?
    var originalData: Data?
    var originalExtension: String?
    var comicPreferences: ComicPreferences?
    var exportExtension: String {
        if let ext = originalExtension, ["txt","epub","zip","cbz"].contains(ext) { return ext }
        return fileType == .comic ? comicExtension : fileType == .epub ? "epub" : "txt"
    }

    var comicExtension: String {
        originalData?.range(of: Data("META-INF/container.xml".utf8)) != nil ? "epub" : "cbz"
    }

    var progress: Double {
        guard !chapters.isEmpty else { return 0 }
        if finishedAt != nil { return 1 }
        guard chapters.indices.contains(currentChapterIndex) else { return 0 }
        let length = max(1, chapters[currentChapterIndex].content.utf16.count)
        let fraction = Double(max(0, currentPageStartOffset ?? 0)) / Double(length)
        return min(0.999, (Double(currentChapterIndex) + min(1, fraction)) / Double(max(chapters.count, expectedChapters ?? 0)))
    }

    var currentChapterTitle: String {
        guard chapters.indices.contains(currentChapterIndex) else { return "尚未开始" }
        return chapters[currentChapterIndex].title
    }
}

struct ReadingEvent: Identifiable, Codable, Hashable, Sendable {
    var id = UUID()
    var bookID: UUID?
    var startedAt: Date
    var duration: TimeInterval
    /// Android uses an arbitrary string primary key for immutable reading events.
    var syncID: String?
    var syncDate: String?
    var syncCreatedAt: Date?
    var cloudAccount: String?
}

enum ReaderTheme: String, Codable, CaseIterable, Identifiable, Sendable {
    case light = "明亮"
    case dark = "夜间"
    case eyeCare = "护眼"
    case paper = "羊皮纸"
    case gray = "灰色"
    case deepGreen = "墨绿"

    var id: String { rawValue }

    var background: Color {
        switch self {
        case .light: Color(red: 0.98, green: 0.97, blue: 0.94)
        case .dark: Color(red: 0.08, green: 0.08, blue: 0.08)
        case .eyeCare: Color(red: 0.86, green: 0.91, blue: 0.82)
        case .paper: Color(red: 0.96, green: 0.89, blue: 0.78)
        case .gray: Color(red: 0.93, green: 0.93, blue: 0.93)
        case .deepGreen: Color(red: 0.07, green: 0.20, blue: 0.18)
        }
    }

    var foreground: Color {
        switch self {
        case .light: Color(red: 0.14, green: 0.13, blue: 0.11)
        case .dark: Color(red: 0.91, green: 0.88, blue: 0.84)
        case .eyeCare: Color(red: 0.14, green: 0.20, blue: 0.13)
        case .paper: Color(red: 0.19, green: 0.14, blue: 0.08)
        case .gray: Color(red: 0.13, green: 0.13, blue: 0.13)
        case .deepGreen: Color(red: 0.87, green: 0.91, blue: 0.84)
        }
    }
}

enum ReaderFont: String, Codable, CaseIterable, Identifiable, Sendable {
    case system = "系统"
    case serif = "宋体"
    case rounded = "圆体"
    case monospaced = "等宽"

    var id: String { rawValue }

    var design: Font.Design {
        switch self {
        case .system: .default
        case .serif: .serif
        case .rounded: .rounded
        case .monospaced: .monospaced
        }
    }
}

enum ReaderMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case paged = "翻页"
    case scroll = "滚动"

    var id: String { rawValue }
}

enum ReaderColumns: String, Codable, Sendable, CaseIterable {
    case automatic = "自动", one = "单栏", two = "双栏"

    func count(width: CGFloat, mode: ReaderMode) -> Int {
        guard mode == .paged, self != .one else { return 1 }
        return width >= (self == .two ? 620 : 790) ? 2 : 1
    }
}

struct ReaderPreferences: Codable, Hashable, Sendable {
    var textSize: Double = 19
    var lineSpacing: Double = 10
    var paragraphSpacing: Double = 8
    var firstLineIndent = 2
    var pageMargin: Double = 22
    var theme: ReaderTheme = .light
    var font: ReaderFont = .serif
    var mode: ReaderMode = .paged
    var simulatedTurn: Bool?
    var columns: ReaderColumns?
    var followsSystemTheme: Bool?

    func readingWidth(_ available: CGFloat) -> CGFloat {
        let width = max(60, available - pageMargin * 2)
        return min(width, (columns ?? .automatic).count(width: width, mode: mode) == 2 ? 1_550 : 760)
    }
}

struct LibraryArchive: Codable, Sendable {
    var schemaVersion = 1
    var books: [BookRecord] = []
    var readingEvents: [ReadingEvent] = []
    var preferences = ReaderPreferences()
    var avatar: Data?
    var userName = "书友"
    var dailyGoalMinutes = 30
    var webDAV: WebDAVConfiguration?
    var syncMetadata: SyncMetadata?
    var comicFolders: [SyncFolder]?
}

struct SyncMetadata: Codable, Sendable {
    var deviceID = UUID().uuidString
    var nameUpdatedAt: Date?
    var nameFingerprint: String?
    var settingsUpdatedAt: Date?
    var settingsFingerprint: String?
    var androidLineSpacingMultiplier: Double?
    var androidPageTurnMode: Int?
    var avatarHash = ""
    var avatarUpdatedAt: Date?
    var folders: [SyncFolder] = []
    var tombstones: [SyncTombstone] = []
}

struct SyncFolder: Codable, Hashable, Sendable {
    var syncID: String
    var name: String
    var pinnedAt: Date?
    var updatedAt: Date
}

struct SyncTombstone: Codable, Hashable, Sendable {
    var type: String
    var syncID: String
    var deletedAt: Date
    var cloudAccount: String?
}

struct WebDAVConfiguration: Codable, Hashable, Sendable {
    var serverURL = ""
    var username = ""
    // nil denotes an existing v1 account. Newly saved accounts explicitly choose a mode.
    var protocolVersion: Int?
    var scopedCredential: Bool?
    var accountID: String {
        var url = URLComponents(string: serverURL)
        let host = url?.host?.lowercased()
        url?.host = host
        url?.scheme = "https"
        if url?.port == 443 { url?.port = nil }
        var root = url?.string ?? serverURL
        if !root.hasSuffix("/") { root += "/" }
        return CloudValue.hash(Data((root + "\u{0}" + username).utf8))
    }
    var v2Scope: String? { protocolVersion == 2 ? accountID : nil }
}

enum LibraryError: LocalizedError {
    case splitMismatch
    case unsupportedFile
    case emptyBook
    case incompleteBook
    case invalidEPUB(String)
    case duplicateBook(String)
    case invalidBackup

    var errorDescription: String? {
        switch self {
        case .splitMismatch: "原文件和当前正文不一致，已保留原目录。"
        case .unsupportedFile: "支持 TXT、EPUB、CBZ 和 ZIP 图片书"
        case .incompleteBook: "请先完成未下载完的书籍，再导出完整备份。"
        case .emptyBook: "文件中没有可读取的正文"
        case .invalidEPUB(let reason): "EPUB 解析失败：\(reason)"
        case .duplicateBook(let title): "《\(title)》已经在书架中"
        case .invalidBackup: "备份文件格式不正确"
        }
    }
}
