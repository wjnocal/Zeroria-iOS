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
    @State private var submitted: UUID?
    @State private var expanded = Set<UUID>()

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
                        ScrollViewReader { proxy in
                            List(items) { note in
                                VStack(alignment: .leading, spacing: 9) {
                                    Button { go(note.chapterIndex, note.pageStartOffset ?? 0) } label: {
                                        VStack(alignment: .leading, spacing: 6) {
                                            Text(note.chapterTitle).font(.caption).foregroundStyle(.secondary)
                                            if let parent = items.first(where: { $0.id == note.parentID }) {
                                                Text("回复 · " + parent.displayText).font(.caption).lineLimit(2)
                                            }
                                            Text(note.selectedText).lineLimit(expanded.contains(note.id) ? nil : 4).font(.callout).foregroundStyle(.secondary)
                                                .padding(.leading, 10).overlay(alignment: .leading) {
                                                    Capsule().fill(note.isComment ? Color.seal : note.color.color).frame(width: 3)
                                                }
                                            if !note.displayText.isEmpty { Text(note.displayText) }
                                        }
                                    }.buttonStyle(.plain)
                                    HStack {
                                        if note.selectedText.count > 80 || note.selectedText.contains("\n") {
                                            Button(expanded.contains(note.id) ? "收起摘录" : "展开摘录") {
                                                if !expanded.insert(note.id).inserted { expanded.remove(note.id) }
                                            }.accessibilityIdentifier("notes.expand")
                                        }
                                        Button("编辑") {
                                            noteChapter = note.chapterIndex
                                            compose = ReaderSelection(offset: note.pageStartOffset ?? 0, text: note.selectedText, comment: note.isComment, editing: note)
                                        }
                                        if note.isComment {
                                            Button("回复") {
                                                noteChapter = note.chapterIndex
                                                compose = ReaderSelection(offset: note.pageStartOffset ?? 0, text: note.selectedText, comment: true, parent: note)
                                            }.accessibilityIdentifier("notes.reply")
                                        }
                                    }.buttonStyle(.borderless).font(.footnote)
                                }.accessibilityElement(children:.contain).accessibilityIdentifier("notes.row")
                                .swipeActions {
                                    Button("删除", role: .destructive) { library.deleteNote(bookID: bookID, noteID: note.id) }
                                }
                            }.overlay {
                                if items.isEmpty {
                                    ContentUnavailableView("暂无" + tab.rawValue, systemImage: "highlighter", description: Text("长按正文选择文字，即可添加" + tab.rawValue))
                                }
                            }
                            .onChange(of: submitted) { _, id in
                                guard let id, items.contains(where: { $0.id == id }) else { return }
                                proxy.scrollTo(id, anchor: .center)
                                submitted = nil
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
            .readingSurface()
            .navigationTitle(tab == .comments
                ? "评论 · \(library.book(id:bookID)?.notes.filter(\.isComment).count ?? 0) 条"
                : "目录与标记")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.confirmationAction) { Button("完成") { dismiss() } }
                if tab == .comments, let book = library.book(id:bookID),
                   let current = book.chapters[safe:chapter] {
                    ToolbarItem(placement:.cancellationAction) {
                        Button("写评论",systemImage:"plus.bubble") {
                            noteChapter = chapter
                            let string = current.content as NSString
                            let anchor = min(string.length,max(0,book.currentChapterIndex == chapter ? book.currentPageStartOffset ?? 0 : 0))
                            let sample = String(string.substring(from:anchor).prefix(220))
                            compose = ReaderSelection(offset:anchor,text:sample,chapterIndex:chapter,comment:true)
                        }.accessibilityIdentifier("notes.compose")
                    }
                }
            }
            .onAppear { tab = initial }
            .onChange(of: tab) { _, _ in query = "" }
            .sheet(item: $compose) { item in
                NoteEditorSheet(bookID: bookID, chapter: noteChapter, page: item.editing?.pageIndex ?? item.parent?.pageIndex ?? 0, selection: item, afterSaving: { submitted = $0 })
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
    var afterSaving: ((UUID) -> Void)? = nil
    @State private var text = ""
    @State private var color: NoteColor = .yellow
    @FocusState private var focus: Bool
    @State private var fullQuote = false
    @State private var submitting = false
    @State private var failure = ""

    var body: some View {
        NavigationStack {
            Form {
                Section(selection.parent == nil ? "选中文字" : "回复") {
                    let quote = selection.parent?.displayText ?? selection.text
                    Text(quote).font(.callout).lineLimit(fullQuote ? nil : (focus ? 2 : 4)).accessibilityIdentifier("editor.quote")
                        .fixedSize(horizontal:false,vertical:true)
                    if quote.count > 80 || quote.contains("\n") {
                        Button(fullQuote ? "收起摘录" : "展开摘录") { fullQuote.toggle() }.accessibilityIdentifier("editor.expand")
                    }
                }
                Section(selection.comment ? "评论内容" : "想法（留空仅划线）") {
                    TextEditor(text: $text).frame(minHeight: 100).focused($focus)
                        .accessibilityIdentifier("editor.input")
                    if !failure.isEmpty { Text(failure).foregroundStyle(.red).font(.callout) }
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
            .scrollDismissesKeyboard(.interactively)
            .readingSurface(ReaderWidth.form)
            .navigationTitle(selection.comment ? "写评论" : "记笔记").navigationBarTitleDisplayMode(.inline)
            .onAppear { text = selection.editing?.displayText ?? ""; color = selection.editing?.color ?? .yellow; focus = true }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        guard !submitting else { return }
                        submitting = true
                        do {
                            try library.submitNote(selection,bookID:bookID,chapter:chapter,page:page,color:color,text:text)
                            afterSaving?(selection.editing?.id ?? selection.id)
                            focus = false
                            dismiss()
                        } catch {
                            failure = error.localizedDescription
                            submitting = false
                        }
                    }.disabled(submitting || selection.comment && text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityIdentifier("editor.save")
                }
            }
        }
    }
}

extension LibraryStore {
    func submitNote(_ selection:ReaderSelection, bookID:UUID, chapter:Int, page:Int,
                    color:NoteColor, text:String) throws {
        guard let record = book(id:bookID), let source = record.chapters[safe:chapter],
              !selection.comment || !text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else { throw CloudError.stale }
        let id = selection.editing?.id ?? selection.id
        let current = record.notes.first { $0.id == id }
        if selection.editing == nil, current != nil { return }
        guard current == selection.editing else { throw CloudError.stale }
        if let parent = selection.parent, !record.notes.contains(where: { $0.id == parent.id }) { throw CloudError.stale }
        var note = selection.editing ?? ReadingNote(id:id,chapterIndex:chapter,pageIndex:page,pageStartOffset:selection.offset,
                                                     chapterTitle:source.title,selectedText:selection.text,text:"")
        note.color = color
        note.androidColor = selection.comment ? 0 : nil
        note.updatedAt = Date()
        if let parent = selection.parent { note.parentID = parent.id }
        let prefix = note.text.hasPrefix("\u{1}reply:") ? String(note.text.dropLast(note.displayText.count)) : ""
        note.text = prefix + text
        var next = archive
        guard let bookIndex = next.books.firstIndex(where:{ $0.id == bookID }) else { throw CloudError.stale }
        if let i = record.notes.firstIndex(where:{ $0.id == id }) { next.books[bookIndex].notes[i] = note }
        else { next.books[bookIndex].notes.append(note) }
        next.books[bookIndex].updatedAt = .now
        try persist(next)
        archive = next
    }
}
