import SwiftUI

enum ReaderLibraryTab: String, CaseIterable, Identifiable {
    case chapters = "目录", bookmarks = "书签", notes = "笔记", comments = "评论", search = "搜索"
    var id: String { rawValue }
}

struct ReaderLibrarySheet: View {
    @EnvironmentObject var library: LibraryStore
    @Environment(\.dismiss) var dismiss
    let bookID: UUID
    let initial: ReaderLibraryTab
    let chapter: Int
    let onSelect: (Int, Int) -> Void
    @State private var tab = ReaderLibraryTab.chapters
    @State private var query = ""
    @State private var matches = [Match]()
    @State private var searching = false
    @State private var compose: ReaderSelection?
    @State private var noteChapter = 0

    struct Match: Identifiable, Sendable {
        var id = UUID()
        var index: Int
        var offset: Int
        var summary: String
    }

    var body: some View {
        NavigationStack {
            VStack {
                Picker("内容", selection: $tab) {
                    let tabs: [ReaderLibraryTab] = library.book(id: bookID)?.fileType == .comic
                        ? [.chapters, .bookmarks] : ReaderLibraryTab.allCases
                    ForEach(tabs) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented).padding(.horizontal)
                if let book = library.book(id: bookID) {
                    if tab == .chapters || tab == .search {
                        TextField(tab == .chapters ? "输入章节名" : "搜索全书正文", text: $query)
                            .textFieldStyle(.roundedBorder).padding(.horizontal)
                    }
                    switch tab {
                    case .chapters:
                        ScrollViewReader { proxy in
                            List(book.chapters.indices.filter { query.isEmpty || book.chapters[$0].title.localizedCaseInsensitiveContains(query) }, id: \.self) { index in
                                Button { go(index, 0) } label: {
                                    HStack {
                                        Text(book.chapters[index].title).foregroundStyle(index == chapter ? Color.pine : .primary)
                                        Spacer()
                                        if index == chapter { Image(systemName: "book.fill") }
                                    }
                                }.id(index)
                            }.onAppear { proxy.scrollTo(chapter, anchor: .center) }
                        }
                    case .bookmarks:
                        List(book.bookmarks.sorted { $0.createdAt > $1.createdAt }) { item in
                            Button { go(item.chapterIndex, item.pageStartOffset ?? 0) } label: {
                                VStack(alignment: .leading, spacing: 6) {
                                    Text(item.chapterTitle).font(.headline)
                                    Text(item.summary).font(.callout).foregroundStyle(.secondary).lineLimit(3)
                                }
                            }.swipeActions {
                                Button("删除", role: .destructive) { library.removeBookmark(bookID: bookID, id: item.id) }
                            }
                        }.overlay { if book.bookmarks.isEmpty { ContentUnavailableView("还没有书签", systemImage: "bookmark") } }
                    case .notes, .comments:
                        let items = book.notes.filter { $0.isComment == (tab == .comments) }.sorted { $0.createdAt < $1.createdAt }
                        List(items) { note in
                            VStack(alignment: .leading, spacing: 9) {
                                Button { go(note.chapterIndex, note.pageStartOffset ?? 0) } label: {
                                    VStack(alignment: .leading, spacing: 6) {
                                        Text(note.chapterTitle).font(.caption).foregroundStyle(.secondary)
                                        if let parent = items.first(where: { $0.id == note.parentID }) {
                                            Text("回复 · " + parent.displayText).font(.caption).lineLimit(2)
                                        }
                                        Text(note.selectedText).lineLimit(4).font(.callout).foregroundStyle(.secondary)
                                            .padding(.leading, 10).overlay(alignment: .leading) {
                                                Capsule().fill(note.isComment ? Color.seal : note.color.color).frame(width: 3)
                                            }
                                        if !note.displayText.isEmpty { Text(note.displayText) }
                                    }
                                }.buttonStyle(.plain)
                                HStack {
                                    Button("编辑") {
                                        noteChapter = note.chapterIndex
                                        compose = ReaderSelection(offset: note.pageStartOffset ?? 0, text: note.selectedText, comment: note.isComment, editing: note)
                                    }
                                    if note.isComment {
                                        Button("回复") {
                                            noteChapter = note.chapterIndex
                                            compose = ReaderSelection(offset: note.pageStartOffset ?? 0, text: note.selectedText, comment: true, parent: note)
                                        }
                                    }
                                }.buttonStyle(.borderless).font(.footnote)
                            }.swipeActions {
                                Button("删除", role: .destructive) { library.deleteNote(bookID: bookID, noteID: note.id) }
                            }
                        }.overlay {
                            if items.isEmpty {
                                ContentUnavailableView("暂无" + tab.rawValue, systemImage: "highlighter", description: Text("长按正文选择文字，即可添加" + tab.rawValue))
                            }
                        }
                    case .search:
                        List(matches) { hit in
                            Button { go(hit.index, hit.offset) } label: {
                                VStack(alignment: .leading, spacing: 6) {
                                    Text(book.chapters[safe: hit.index]?.title ?? "").font(.headline)
                                    Text(hit.summary).font(.callout).foregroundStyle(.secondary)
                                }
                            }
                        }.overlay {
                            if searching { ProgressView() }
                            else if matches.isEmpty && !query.isEmpty { ContentUnavailableView.search(text: query) }
                        }.task(id: query) { await search(book, query: query) }
                    }
                }
            }
            .listStyle(.plain)
            .navigationTitle("目录与标记").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("完成") { dismiss() } }
            .onAppear { tab = initial }
            .onChange(of: tab) { _, _ in query = "" }
            .sheet(item: $compose) { item in
                NoteEditorSheet(bookID: bookID, chapter: noteChapter, page: item.editing?.pageIndex ?? item.parent?.pageIndex ?? 0, selection: item)
            }
        }
    }

    private func go(_ chapter: Int, _ offset: Int) { dismiss(); onSelect(chapter, offset) }

    private func search(_ book: BookRecord, query: String) async {
        matches = []
        searching = !query.isEmpty
        guard !query.isEmpty else { return }
        try? await Task.sleep(for: .milliseconds(250))
        guard !Task.isCancelled else { return }
        let work = Task.detached {
            var hits = [Match]()
            for (index, chapter) in book.chapters.enumerated() {
                let text = chapter.content as NSString
                var start = 0
                while start < text.length && hits.count < 500 && !Task.isCancelled {
                    let match = text.range(of: query, options: [.caseInsensitive], range: NSRange(location: start, length: text.length - start))
                    if match.location == NSNotFound || match.length == 0 { break }
                    let left = max(0, match.location - 20)
                    let excerpt = text.substring(with: NSRange(location: left, length: min(text.length - left, match.length + 52)))
                    hits.append(Match(index: index, offset: match.location, summary: excerpt))
                    start = NSMaxRange(match)
                }
                if hits.count >= 500 || Task.isCancelled { break }
            }
            return hits
        }
        let hits = await withTaskCancellationHandler(operation: { await work.value }, onCancel: { work.cancel() })
        guard !Task.isCancelled else { return }
        matches = hits
        searching = false
    }
}

struct NoteEditorSheet: View {
    @EnvironmentObject var library: LibraryStore
    @Environment(\.dismiss) var dismiss
    let bookID: UUID
    let chapter: Int
    let page: Int
    let selection: ReaderSelection
    @State private var text = ""
    @State private var color: NoteColor = .yellow
    @FocusState private var focus: Bool

    var body: some View {
        NavigationStack {
            Form {
                Section(selection.parent == nil ? "选中文字" : "回复") {
                    Text(selection.parent?.displayText ?? selection.text).font(.callout).lineLimit(6)
                }
                Section(selection.comment ? "评论内容" : "想法（留空仅划线）") {
                    TextEditor(text: $text).frame(minHeight: 100).focused($focus)
                }
                if !selection.comment {
                    HStack {
                        ForEach(NoteColor.allCases) { choice in
                            Button { color = choice } label: {
                                Circle().fill(choice.color).frame(width: 34, height: 34)
                                    .overlay { if choice == color { Image(systemName: "checkmark").foregroundStyle(.black) } }
                            }.buttonStyle(.plain).frame(maxWidth: .infinity)
                        }
                    }
                }
            }
            .navigationTitle(selection.comment ? "写评论" : "记笔记").navigationBarTitleDisplayMode(.inline)
            .onAppear { text = selection.editing?.displayText ?? ""; color = selection.editing?.color ?? .yellow; focus = true }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        library.updateBook(id: bookID) { book in
                            guard let source = book.chapters[safe: chapter] else { return }
                            var note = selection.editing ?? ReadingNote(chapterIndex: chapter, pageIndex: page,
                                pageStartOffset: selection.offset, chapterTitle: source.title, selectedText: selection.text, text: "")
                            note.color = color
                            note.androidColor = selection.comment ? 0 : nil
                            note.updatedAt = Date()
                            if let parent = selection.parent { note.parentID = parent.id }
                            let prefix = note.text.hasPrefix("\u{1}reply:") ? String(note.text.dropLast(note.displayText.count)) : ""
                            note.text = prefix + text
                            if let i = book.notes.firstIndex(where: { $0.id == note.id }) { book.notes[i] = note }
                            else { book.notes.append(note) }
                        }
                        dismiss()
                    }.disabled(selection.comment && text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }
}
