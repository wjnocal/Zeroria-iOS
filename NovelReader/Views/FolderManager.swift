import SwiftUI

struct FolderManager: View {
    @EnvironmentObject var library: LibraryStore
    @Environment(\.dismiss) private var dismiss
    @State private var oldName: String?
    @State private var name = ""
    @State private var editing = false
    @State private var removing: String?
    @State private var target: String?
    @State private var selection = Set<UUID>()

    var body: some View {
        NavigationStack {
            List {
                Button("新建分类", systemImage: "folder.badge.plus") { oldName = nil; name = ""; editing = true }
                ForEach(library.categories.filter { $0 != "未分类" }, id: \.self) { folder in
                    let pinned = library.archive.syncMetadata?.folders.first { $0.name == folder }?.pinnedAt != nil
                    Menu {
                        Button("添加书籍", systemImage: "plus") { selection = []; target = folder }
                        Button("重命名", systemImage: "pencil") { oldName = folder; name = folder; editing = true }
                        Button(pinned ? "取消置顶" : "置顶", systemImage: "pin") { library.editFolder(folder, name: folder, pin: !pinned) }
                        Button("解散分类", role: .destructive) { removing = folder }
                    } label: {
                        HStack {
                            Label(folder, systemImage: pinned ? "pin.fill" : "folder")
                            Spacer()
                            Text("\(library.books.filter { $0.category == folder }.count) 本").foregroundStyle(.secondary)
                            Image(systemName: "ellipsis.circle")
                        }
                    }
                }
            }
            .navigationTitle("管理分类").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("完成") { dismiss() } }
            .alert(oldName == nil ? "新建分类" : "重命名", isPresented: $editing) {
                TextField("分类名称", text: $name)
                Button("保存") { library.editFolder(oldName, name: name) }
                Button("取消",role:.cancel) {}
            }
            .alert("解散分类？", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing) { value in
                Button("解散", role: .destructive) { library.dissolveFolder(value) }
                Button("取消",role:.cancel) {}
            } message: { _ in Text("书籍将移回未分类，阅读记录和批注会保留。") }
            .alert("无法保存", isPresented: Binding(get: { library.errorMessage != nil }, set: { if !$0 { library.errorMessage = nil } })) {
                Button("好") {}
            } message: { Text(library.errorMessage ?? "") }
            .navigationDestination(isPresented: Binding(get: { target != nil }, set: { if !$0 { target = nil } })) {
                List(library.books.filter { $0.category != target }) { book in
                    Button {
                        if !selection.insert(book.id).inserted { selection.remove(book.id) }
                    } label: {
                        HStack { Text(book.title); Spacer(); Image(systemName: selection.contains(book.id) ? "checkmark.circle.fill" : "circle") }
                    }
                }
                .navigationTitle("移至" + (target ?? "分类"))
                .toolbar { Button("移入") {
                    if let target { for id in selection { library.updateBook(id:id) { $0.category = target } } }
                    target = nil
                }.disabled(selection.isEmpty) }
            }
        }
    }
}

struct ImportHistory: View {
    @EnvironmentObject var library: LibraryStore
    @Environment(\.dismiss) var dismiss
    @State private var reading: ReaderRoute?

    private func openReader(_ route: ReaderRoute) {
        reading = route
#if targetEnvironment(macCatalyst)
        library.activeReaderBookID = route.book
        dismiss()
#endif
    }
    var body: some View {
        NavigationStack {
            List(library.books.sorted { $0.createdAt > $1.createdAt }) { book in
                Button { openReader(ReaderRoute(id: "history", book: book.id)) } label: {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(book.title).font(.headline)
                        Text("\(book.origin?.sourceName ?? book.fileType.label) · \(book.createdAt.formatted())")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .overlay { if library.books.isEmpty { ContentUnavailableView("尚未添加书籍",systemImage:"books.vertical") } }
            .navigationTitle("导入记录").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("完成") { dismiss() } }
#if !targetEnvironment(macCatalyst)
            .fullScreenCover(item: $reading) {
                ReaderView(bookID: $0.book).environmentObject(library)
            }
#endif
        }
    }
}
