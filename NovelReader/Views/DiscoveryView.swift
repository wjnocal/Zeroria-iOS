import Combine
import SwiftUI
import WebKit

struct DiscoveryView: View {
    @Environment(\.readerRequest) private var request
    @Environment(\.accessibilityReduceMotion) private var reduced
    @EnvironmentObject private var library: LibraryStore
    @StateObject private var browser = BrowserModel()
    @Binding var searchRequest: PlazaSearch?
    @State private var address = ""
    @State private var statusMessage: String?
    @Environment(\.guideFocus) private var guide
    @State private var savedMode = 0
    private var mode: Int {
        get {
            guard let step = guide?.step else { return savedMode }
            return step == .pixiv || step == .preview ? 2 : 0
        }
        nonmutating set { savedMode = newValue }
    }
    @State private var page: WebReadingPage?

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("发现方式", selection: Binding(get:{ mode },set:{ mode = $0 })) {
                    Text("在线搜书").tag(0)
                    Text("搜漫画").tag(2)
                    Text("网页浏览").tag(1)
                }
                .pickerStyle(.segmented)
                .frame(maxWidth:ReaderWidth.form).guideSpot(.discover)
                .padding(.horizontal)
                .padding(.vertical, 8)

                if mode == 0 {
                    OnlineSearchView(searchRequest: $searchRequest) { url in
                        address = url
                        mode = 1
                        browser.navigate(url)
                    }
                    .readingSurface(ReaderWidth.list)
                } else if mode == 2 {
                    MangaSearchView(embedded: true)
                } else {
                    browserContent
                }
            }
            .background(Color.paper.ignoresSafeArea())
            .navigationTitle(mode != 1 ? "发现" : (browser.title.isEmpty ? "网页浏览" : browser.title))
            .navigationBarTitleDisplayMode(.inline)
            .animation(reduced ? nil : .snappy,value:mode)
            .task(id:request.wrappedValue?.id) {
                guard let command = request.wrappedValue?.command else { return }
                if command == .novelSearch { mode = 0 }
                if command == .mangaSearch { mode = 2 }
            }
            .onChange(of: searchRequest?.id, initial: true) { _, id in
                if id != nil { mode = 0 }
            }
            .onChange(of: browser.currentURL) { _, url in
                if let url { address = url.absoluteString }
            }
            .fullScreenCover(item: $page) { page in
                WebReadingView(browser: browser, page: page)
            }
            .onChange(of: browser.error) { _, error in statusMessage = error }
            .alert("提示", isPresented: Binding(
                get: { statusMessage != nil },
                set: { if !$0 { statusMessage = nil } }
            )) {
                Button("知道了", role: .cancel) { statusMessage = nil }
            } message: {
                Text(statusMessage ?? "")
            }
        }
    }

    private var browserContent: some View {
        VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Image(systemName: browser.currentURL?.scheme == "https" ? "lock.fill" : "globe").font(.caption).foregroundStyle(.secondary)
                    TextField("输入小说网页地址", text: $address)
                        .textInputAutocapitalization(.never)
                        .keyboardType(.URL)
                        .submitLabel(.go)
                        .onSubmit { browser.navigate(address) }
                    if browser.isLoading {
                        ProgressView().controlSize(.small)
                    } else {
                        Button { browser.navigate(address) } label: { Image(systemName: "arrow.right.circle.fill") }
                    }
                }
                .padding(11)
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 13))
                .padding(.horizontal)
                .padding(.vertical, 8)

                if browser.currentURL == nil {
                    ContentUnavailableView {
                        Label("在线阅读", systemImage: "safari")
                    } description: {
                        Text("打开你有权访问的小说网页；进入正文页后可将当前页面保存到本地书架。")
                    } actions: {
                        Button("选择书源") { mode = 0 }
                        .buttonStyle(.bordered)
                    }
                    .frame(maxHeight: .infinity)
                } else {
                    WebView(webView: browser.webView)
                }

                HStack {
                    Button { browser.webView.goBack() } label: { Image(systemName: "chevron.left") }
                        .disabled(!browser.canGoBack)
                    Button { browser.webView.goForward() } label: { Image(systemName: "chevron.right") }
                        .disabled(!browser.canGoForward)
                    Button { browser.webView.reload() } label: { Image(systemName: "arrow.clockwise") }
                    Spacer()
                    Button("阅读") {
                        Task {
                            do { page = try await browser.extractReadablePage() }
                            catch { statusMessage = error.localizedDescription }
                        }
                    }.disabled(browser.currentURL == nil || browser.isLoading || browser.error != nil)
                    Button("保存正文") { saveCurrentPage() }
                        .disabled(browser.currentURL == nil || browser.isLoading || browser.error != nil)
                }
                .buttonStyle(.bordered)
                .padding(.horizontal)
                .padding(.vertical, 9)
                .background(.bar)
            }
    }

    private func saveCurrentPage() {
        Task {
            do {
                let page = try await browser.extractReadablePage()
                guard page.text.count >= 100 else { throw LibraryError.emptyBook }
                try library.importWebPage(title: page.title, sourceURL: browser.currentURL, text: page.text)
                statusMessage = "《\(page.title)》已保存到书架"
            } catch {
                statusMessage = error.localizedDescription
            }
        }
    }
}

@MainActor
final class BrowserModel: NSObject, ObservableObject, WKNavigationDelegate {
    let webView: WKWebView
    @Published var title = ""
    @Published var error: String?
    @Published var revision = 0
    @Published var currentURL: URL?
    @Published var canGoBack = false
    @Published var canGoForward = false
    @Published var isLoading = false

    override init() {
        let configuration = WKWebViewConfiguration()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        webView = WKWebView(frame: .zero, configuration: configuration)
        super.init()
        webView.navigationDelegate = self
        webView.allowsBackForwardNavigationGestures = true
    }

    func navigate(_ address: String) {
        let clean = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        let completed = clean.contains("://") ? clean : "https://\(clean)"
        guard let url = URL(string: completed), ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.host != nil else {
            error = "请输入有效的网页地址"
            return
        }
        error = nil
        webView.load(URLRequest(url: url))
        currentURL = url
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        error = nil
        isLoading = true
        refreshState(webView)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        revision += 1
        isLoading = false
        refreshState(webView)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        if (error as NSError).code != NSURLErrorCancelled { self.error = error.localizedDescription }
        isLoading = false
        refreshState(webView)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if (error as NSError).code != NSURLErrorCancelled { self.error = error.localizedDescription }
        isLoading = false
        refreshState(webView)
    }

    private func refreshState(_ webView: WKWebView) {
        title = webView.title ?? ""
        currentURL = webView.url ?? currentURL
        canGoBack = webView.canGoBack
        canGoForward = webView.canGoForward
    }

    func extractReadablePage() async throws -> WebReadingPage {
        guard let url = webView.url, !isLoading, error == nil else { throw LibraryError.emptyBook }
        let script = #"""
        (() => {
          const candidates = Array.from(document.querySelectorAll('#content,#booktxt,.read-content,.chapter-content,article,main,[role=main]'));
          const target = candidates.find(n => n.innerText.trim().length > 70) || document.body;
          const clone = target.cloneNode(true);
          clone.querySelectorAll('script,style,nav,header,footer,aside,form,button,iframe,.ad,.ads,h1,h2').forEach(n => n.remove());
          clone.querySelectorAll('br,p,div,section,li').forEach(n=>n.append(document.createTextNode('\n')));
          const links = Array.from(document.querySelectorAll('a[href]')).filter(a=>/^https?:$/.test(a.protocol)&&a.host===location.host&&a.href!==location.href);
          const find = (re,rel) => (links.find(a=>re.test(a.innerText.replace(/\s/g,'')))||links.find(a=>a.rel===rel))?.href||'';
          return {title: document.querySelector('h1,.chapter-title')?.innerText || document.title || '网页小说',
            text: clone.textContent.split(/\n+/).map(s=>s.trim()).filter(Boolean).join('\n'),
            previous: find(/上一[页章]|上[页章]|前一章/,'prev'), next: find(/下一[页章]|下[页章]|继续阅读/,'next')};
        })();
        """#
        guard let value = try await webView.evaluateJavaScript(script) as? [String: String],
              let body = value["text"], !body.isEmpty else { throw LibraryError.emptyBook }
        guard webView.url == url else { throw CancellationError() }
        return WebReadingPage(url: url, title: value["title"] ?? title, text: body, previous: value["previous"] ?? "", next: value["next"] ?? "")
    }
}

struct WebReadingPage: Identifiable {
    let id = UUID()
    let url: URL
    let title: String
    let text: String
    let previous: String
    let next: String
}

private struct WebReadingView: View {
    @ObservedObject var browser: BrowserModel
    @State var page: WebReadingPage
    @EnvironmentObject var library: LibraryStore
    @Environment(\.dismiss) var dismiss
    @State private var settings = false
    @State private var message: String?
    @State private var offset = 0
    @State private var layout: ReadingLayout?
    @State private var selected: ReaderSelection?
    private var p: ReaderPreferences { library.archive.preferences }

    var body: some View {
        VStack(spacing: 8) {
            HStack {
                RoundAction("返回浏览器", "chevron.left") { dismiss() }
                Spacer()
                Button("保存正文") { save() }
                RoundAction("排版", "textformat.size") { settings = true }
            }
            GeometryReader { geo in
                ZStack {
                    if let layout {
                        ReadingSurface(layout: layout, curl: false, background: p.theme.background, offset: offset, request: 0,
                                       action: { step in if step != 0 { navigate(step > 0 ? page.next : page.previous) } },
                                       changed: { offset = $0 }, select: { selected = $0 })
                            .id("\(layout.chapterID)-\(layout.scroll)")
                    }
                    if browser.isLoading { ProgressView().padding(16).crystal(Circle()) }
                }
                .task(id: "\(page.id)-\(p)-\(geo.size)") {
                    layout = ReadingLayout(chapter: Chapter(id: page.id, title: page.title, content: page.text), notes: [], preferences: p, size: geo.size)
                }
            }
            HStack {
                Button("上一页") { navigate(page.previous) }.disabled(page.previous.isEmpty)
                Spacer()
                Text(page.url.host ?? "").font(.caption).lineLimit(1)
                Spacer()
                Button("下一页") { navigate(page.next) }.disabled(page.next.isEmpty)
            }.disabled(browser.isLoading).padding(.vertical, 10)
        }
        .padding(.horizontal, p.pageMargin).background(p.theme.background.ignoresSafeArea())
        .preferredColorScheme(p.theme == .dark || p.theme == .deepGreen ? .dark : .light)
        .sheet(isPresented: $settings) { ReaderSettingsSheet(preferences: $library.archive.preferences) }
        .onChange(of: selected?.id) { _, _ in
            if let selected { save(selection: selected); self.selected = nil }
        }
        .onChange(of: browser.revision) { _, _ in
            Task {
                do { page = try await browser.extractReadablePage(); offset = 0 }
                catch { message = error.localizedDescription }
            }
        }
        .onChange(of: browser.error) { _, error in message = error }
        .alert("网页阅读", isPresented: Binding(get: { message != nil }, set: { _ in message = nil })) {
            Button("好") {}
        } message: { Text(message ?? "") }
        .sheet(item: $draft) { draft in
            NoteEditorSheet(bookID: draft.book, chapter: 0, page: 0, selection: draft.item)
        }
    }
    struct Draft: Identifiable {
        var id = UUID()
        var book: UUID
        var item: ReaderSelection
    }
    @State private var draft: Draft?
    private func navigate(_ url: String) { if !url.isEmpty { browser.navigate(url) } }
    private func save(selection: ReaderSelection? = nil) {
        let url = page.url
        let record = library.books.first { $0.fileType == .web && $0.bookDescription == url.absoluteString }
            ?? BookRecord(title: page.title, author: url.host ?? "网页", fileType: .web, bookDescription: url.absoluteString,
                          chapters: [Chapter(title: page.title, content: page.text)])
        if library.book(id: record.id) == nil { library.archive.books.insert(record, at: 0) }
        if let selection { draft = Draft(book: record.id, item: selection) } else { message = "已保存到书架" }
    }
}

final class FanqieWebSession {
    static let shared = FanqieWebSession()
    static let home = URL(string: "https://fanqienovel.com/")!
    private static let enabledKey = "fanqie.web.enabled"

    var enabled: Bool { UserDefaults.standard.bool(forKey: Self.enabledKey) }

    func setEnabled(_ value: Bool) {
        UserDefaults.standard.set(value, forKey: Self.enabledKey)
    }

    @MainActor func searchIdentity() async -> String {
        guard enabled else { return "public" }
        guard let value = await cookieHeader(for: Self.home, requireEnabled: false) else { return "expired" }
        return AndroidBookArchive.sha256(Data(value.utf8))
    }

    func hasSessionCookie() async -> Bool {
        !(await cookieHeader(for: Self.home, requireEnabled: false) ?? "").isEmpty
    }

    func cookieHeader(for url: URL) async -> String? {
        await cookieHeader(for: url, requireEnabled: true)
    }

    @MainActor
    private func cookieHeader(for url: URL, requireEnabled: Bool) async -> String? {
        guard let host = url.host?.lowercased(), host == "fanqienovel.com", url.scheme == "https",
              !requireEnabled || (enabled && FanqieNativeService.isAuthenticatedEndpoint(url)) else { return nil }
        let cookies = await withCheckedContinuation { continuation in
            WKWebsiteDataStore.default().httpCookieStore.getAllCookies { continuation.resume(returning: $0) }
        }
        let path = url.path.isEmpty ? "/" : url.path
        let values = cookies.filter { cookie in
            let domain = cookie.domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
            let domainMatch = host == domain || host.hasSuffix("." + domain)
            let pathMatch = path == cookie.path || path.hasPrefix(cookie.path.hasSuffix("/") ? cookie.path : cookie.path + "/")
            return domainMatch && pathMatch && !cookie.name.isEmpty && (cookie.expiresDate ?? .distantFuture) > Date()
        }.map { "\($0.name)=\($0.value)" }
        return values.isEmpty ? nil : values.joined(separator: "; ")
    }
}

@MainActor
final class FanqieLoginModel: NSObject, ObservableObject, WKNavigationDelegate {
    let webView: WKWebView
    @Published var isLoading = false
    @Published var title = "番茄官网登录"

    override init() {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        webView = WKWebView(frame: .zero, configuration: configuration)
        super.init()
        webView.navigationDelegate = self
        webView.customUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/143.0.0.0 Safari/537.36"
        webView.load(URLRequest(url: FanqieWebSession.home))
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        isLoading = true
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        isLoading = false
        title = webView.title?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? webView.title! : "番茄官网登录"
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        isLoading = false
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        isLoading = false
    }
}

struct FanqieLoginView: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var model = FanqieLoginModel()
    @State private var message: String?

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if model.isLoading { ProgressView().controlSize(.small).padding(6) }
                FanqieLoginWebView(webView: model.webView)
            }
            .navigationTitle(model.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { complete() }.fontWeight(.semibold)
                }
            }
            .alert("提示", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
                Button("知道了", role: .cancel) { message = nil }
            } message: { Text(message ?? "") }
        }
    }

    private func complete() {
        Task {
            guard await FanqieWebSession.shared.hasSessionCookie() else {
                message = "还没有检测到番茄网页登录状态，请先在网页中完成登录。"
                return
            }
            FanqieWebSession.shared.setEnabled(true)
            dismiss()
        }
    }
}

private struct FanqieLoginWebView: UIViewRepresentable {
    let webView: WKWebView
    func makeUIView(context: Context) -> WKWebView { webView }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

private struct WebView: UIViewRepresentable {
    let webView: WKWebView

    func makeUIView(context: Context) -> WKWebView { webView }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
}
