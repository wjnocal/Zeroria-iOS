import SwiftUI

struct OfflinePicker: View {
    let book: MangaFavorite
    let source: MangaProvider
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var offline = MangaOffline.shared
    @State private var chosen = Set<String>()
    @State private var consent = false
    @State private var error = ""
    var body: some View {
        NavigationStack {
            List {
                Section {
                    Toggle("仅 Wi-Fi 或有线网络下载", isOn: $offline.wifiOnly)
                    Toggle("我拥有作品或已获授权，且站点允许离线保存", isOn: $consent)
                } footer: {
                    Text("离线阅读保存在本机私有目录，不会上传 WebDAV。Pixiv 使用标准画质，Komga 需要服务器同时允许下载与页面读取。")
                }
                Section {
                    HStack {
                        Button("全选") { chosen = Set(book.readable.prefix(500).map(\.id)) }
                        Spacer()
                        Button("选未读") { chosen = Set(book.readable.filter { book.lastPages[$0.id] == nil }.prefix(500).map(\.id)) }
                        Spacer()
                        Button("清空") { chosen.removeAll() }
                    }.buttonStyle(.borderless)
                } header: { Text("选择分册 · 每批最多 500 话") }
                if !error.isEmpty { Text(error).foregroundStyle(.red) }
                ForEach(book.readable) { issue in
                    if let job = offline.job(book.work, issue: issue) {
                        LabeledContent(issue.label, value: job.label)
                    } else {
                        Button {
                            if chosen.contains(issue.id) { chosen.remove(issue.id) }
                            else if chosen.count < 500 { chosen.insert(issue.id) }
                        } label: { Label(issue.label, systemImage: chosen.contains(issue.id) ? "checkmark.circle.fill" : "circle") }
                    }
                }
            }.navigationTitle("离线阅读").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("保存 \(chosen.count) 话") {
                            do {
                                let list = book.readable.filter { chosen.contains($0.id) }
                                try offline.enqueue(book.work, issues: list, source: source, confirmed: consent)
                                dismiss()
                            } catch { self.error = error.localizedDescription }
                        }.disabled(!consent || chosen.isEmpty)
                    }
                }
                .onAppear {
                    if book.readable.count == 1, let issue = book.readable.first, offline.job(book.work, issue: issue) == nil { chosen.insert(issue.id) }
                }
        }
    }
}

struct OfflineListView: View {
    @Environment(\.readManga) private var read
    @ObservedObject private var store = MangaLibrary.shared
    @ObservedObject private var manager = MangaOffline.shared
    @State private var deleting: MangaOfflineJob?
    @State private var info = ""
    var body: some View {
        List {
            Toggle("仅 Wi-Fi 或有线网络下载", isOn: $manager.wifiOnly)
            if manager.jobs.isEmpty {
                ComicMessage(message: "暂无离线分册。收藏获得授权的 Pixiv 作品或 Komga 分册后，可从详情选择离线保存。")
            }
            if !info.isEmpty { Text(info).font(.footnote) }
            ForEach(manager.jobs) { job in
                VStack(alignment: .leading, spacing: 8) {
                    Text(job.work.displayTitle).font(.headline)
                    Text(job.issue.label).font(.subheadline)
                    LabeledContent(job.label, value: "\(job.receipts.count) / \(job.total)").font(.caption)
                    if job.total > 0 { ProgressView(value: Double(job.receipts.count), total: Double(job.total)) }
                    if !job.message.isEmpty { Text(job.message).font(.footnote).foregroundStyle(.secondary) }
                    HStack {
                        let provider = store.provider(job.work.source)
                        if job.status == .queued || job.status == .running {
                            Button("暂停") { manager.pause(job.id) }
                        } else {
                            if job.status == .completed {
                                Button("阅读") {
                                    if job.work.personal && provider?.library == nil { info = MangaError.missing.localizedDescription; return }
                                    let book = store.item(job.work.id) ?? MangaFavorite(work: job.work, issues: [job.issue])
                                    read(ComicOpening(item: book, issue: job.issue, provider: provider, offline: job))
                                }
                                Button("校验缺页") {
                                    Task {
                                        do { let holes = try await manager.verifyFiles(job); info = holes == 0 ? "所有图片校验通过" : "缺失或损坏 \(holes) 页，可点修复" }
                                        catch { info = error.localizedDescription }
                                    }
                                }
                            } else {
                                Button(job.status == .paused ? "继续" : "重试修复") {
                                    guard let provider, provider.enabled else { info = MangaError.missing.localizedDescription; return }
                                    do { try manager.resume(job.id, provider: provider) }
                                    catch { info = error.localizedDescription }
                                }
                            }
                        }
                        Spacer()
                        Button("移除", role: .destructive) { deleting = job }
                    }.buttonStyle(.bordered)
                }.padding(.vertical, 5)
            }
        }.navigationTitle("漫画离线管理")
            .alert("移除本机离线分册？", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { job in
                Button("从本机移除", role: .destructive) {
                    Task {
                        do { try await manager.remove(job) }
                        catch { info = error.localizedDescription }
                    }
                }
                Button("取消", role: .cancel) {}
            } message: { _ in Text("书架收藏和阅读进度会保留。") }
    }
}
