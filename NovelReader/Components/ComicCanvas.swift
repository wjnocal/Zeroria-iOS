import SwiftUI
import UIKit

struct ComicPreferences: Codable, Hashable, Sendable {
    enum Mode: String, CaseIterable, Codable { case single = "单页", spread = "双页", strip = "条漫" }
    var mode: Mode = .single
    var rightToLeft = false
    var speed = 40.0
    var darkPaper = true
    var dataSaver = false
    var highQuality: Bool?
    var keepAwake: Bool?
    var showClock: Bool?

    func span(_ size: CGSize) -> Int {
        mode == .spread && size.width >= 720 && size.height > 0 ? 2 : 1
    }

    func pages(start: Int, count: Int, size: CGSize) -> [Int] {
        guard (0..<count).contains(start) else { return [] }
        let range = start..<min(count, start + span(size))
        return rightToLeft ? Array(range.reversed()) : Array(range)
    }
}

enum ComicLeaf: Sendable {
    case picture(Data)
    case text(String)
}

actor LocalComicPages {
    private let book: BookRecord
    private var archive: ZIPArchive?
    init(_ book: BookRecord) { self.book = book }

    func leaf(_ page: Int) throws -> ComicLeaf {
        guard let chapter = book.chapters[safe: page] else { throw LibraryError.unsupportedFile }
        if chapter.content.hasPrefix("text:") { return .text(String(chapter.content.dropFirst(5))) }
        if archive == nil, let data = book.originalData { archive = try ZIPArchive(data: data) }
        guard chapter.content.hasPrefix("image:"), let data = try archive?.data(for: String(chapter.content.dropFirst(6))) else {
            throw LibraryError.invalidEPUB("无法读取漫画页面，请重新关联原文件")
        }
        return .picture(data)
    }
}

typealias ComicLoader = (_ index: Int) async throws -> ComicLeaf

struct ComicAction: Identifiable {
    let title: String
    let symbol: String
    let perform: () -> Void
    var id: String { title }
}

struct ComicCanvas: View {
    let title: String
    let count: Int
    @Binding var page: Int
    @Binding var options: ComicPreferences
    let load: ComicLoader
    let close: () -> Void
    var backLabel = "返回书架"
    var marked: Bool?
    var bookmark: (() -> Void)?
    var chapters: (() -> Void)?
    var previous: (() -> Void)?
    var next: (() -> Void)?
    var online = false
    var originalQuality = false
    var extraActions: [ComicAction] = []
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.scenePhase) private var phase
    @StateObject private var guide = ReadingGuide()
    @State private var idleWasDisabled: Bool?
    @State private var visible = true
    @State private var thumbnails = false
    @State private var settings = false
    @State private var rolling = false
    @State private var position: Int?
    @State private var scrubbing: Double?
    @State private var zoom = 1.0
    @GestureState private var pinch = 1.0

    private var paper: Color { options.darkPaper ? .black : Color(white: 0.95) }
    private var motion: Animation? { reduced ? nil : .easeInOut(duration: 0.2) }

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            ZStack {
                paper.ignoresSafeArea()
                if options.mode == .strip {
                    strip(size)
                } else {
                    spread(size)
                }
                if guide.current == .artwork {
                    Color.clear.frame(width:120,height:90).guideSpot(.artwork).allowsHitTesting(false)
                }
                if visible {
                    VStack(spacing: 0) {
                        toolbar
                            .transition(reduced ? .opacity : .move(edge: .top).combined(with: .opacity))
                        Spacer()
                        controls(size)
                            .transition(reduced ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                    }.tint(.white).foregroundStyle(.white)
                } else if rolling {
                    VStack {
                        Spacer()
                        Button("暂停滚动", systemImage: "pause.fill") { rolling = false; visible = true }
                            .buttonStyle(.borderedProminent).padding()
                    }
                }
                #if targetEnvironment(macCatalyst)
                HStack {
                    Button("向左") { move(options.rightToLeft ? 1 : -1, size) }.keyboardShortcut(.leftArrow, modifiers: [])
                    Button("向右") { move(options.rightToLeft ? -1 : 1, size) }.keyboardShortcut(.rightArrow, modifiers: [])
                    Button("退出") { close() }.keyboardShortcut(.escape, modifiers: [])
                }.frame(width: 1, height: 1).clipped().opacity(0.001).accessibilityHidden(true)
                #endif
            }
            .foregroundStyle(options.darkPaper ? .white : .black)
            .onChange(of: size) { _, _ in position = page; zoom = 1 }
        }
        .guided(by:guide)
        .task { guide.openReader(comic:true) }
        .statusBarHidden(!visible)
        .onAppear {
            idleWasDisabled = UIApplication.shared.isIdleTimerDisabled
            if options.keepAwake == true { UIApplication.shared.isIdleTimerDisabled = true }
        }
        .onDisappear { if let idleWasDisabled { UIApplication.shared.isIdleTimerDisabled = idleWasDisabled } }
        .onChange(of: options.keepAwake) { _, on in UIApplication.shared.isIdleTimerDisabled = on == true || idleWasDisabled == true }
        .onChange(of: options.mode) { _, _ in rolling = false; position = page; zoom = 1 }
        .onChange(of: page) { _, value in if position != value { position = value }; zoom = 1 }
        .onChange(of: phase) { _, value in if value != .active { rolling = false } }
        .sheet(isPresented: $settings) { settingsBody }
        .sheet(isPresented: $thumbnails) { thumbnailsBody }
    }

    private func move(_ delta: Int, _ size: CGSize) {
        let target = page + delta * options.span(size)
        if target >= count { next?() }
        else if target < 0 && page == 0 { previous?() }
        else { withAnimation(motion) { page = max(0, target) } }
    }

    private func spread(_ size: CGSize) -> some View {
        let scale = min(5, max(1, zoom * pinch))
        let pages = options.pages(start: page, count: count, size: size)
        let fit = CGSize(width: size.width * scale / CGFloat(max(1, pages.count)), height: size.height * scale)
        return ScrollView([.horizontal, .vertical], showsIndicators: false) {
            HStack(spacing: 0) {
                ForEach(pages, id: \.self) { index in
                    ComicLeafView(page: index, pixels: 4096, fit: fit, load: load)
                }
            }
            .id("\(page):\(options.dataSaver):\(options.highQuality == true)")
            .transition(.opacity)
            .frame(minWidth: size.width, minHeight: size.height).contentShape(Rectangle())
            .onTapGesture(count: 2) { withAnimation(motion) { zoom = zoom > 1 ? 1 : 2.2 } }
            .onTapGesture { location in
                if zoom == 1 && (location.x < size.width * 0.22 || location.x > size.width * 0.78) {
                    move((location.x > size.width * 0.5) != options.rightToLeft ? 1 : -1, size)
                } else { withAnimation(motion) { visible.toggle() } }
            }
        }
        .simultaneousGesture(MagnificationGesture()
            .updating($pinch) { value, state, _ in state = value }
            .onEnded { zoom = min(5, max(1, zoom * $0)) })
        .simultaneousGesture(DragGesture(minimumDistance: 30).onEnded { drag in
            let delta = drag.translation
            guard zoom == 1, pinch == 1, abs(delta.width) > max(60, abs(delta.height) * 1.5) else { return }
            move((delta.width < 0) != options.rightToLeft ? 1 : -1, size)
        })
    }

    private func strip(_ size: CGSize) -> some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(0..<count, id: \.self) { index in
                    ComicLeafView(page: index, pixels: 4096, fit: CGSize(width: min(1024, size.width), height: 0), load: load)
                        .id("\(index):\(options.dataSaver):\(options.highQuality == true)")
                        .id(index)
                }
            }
            .scrollTargetLayout()
            .padding(.vertical, visible ? 64 : 0)
            .frame(maxWidth: .infinity)
            .background(ComicScrollDriver(speed: rolling ? options.speed : 0, done: {
                guard rolling else { return }
                rolling = false
                if let next { next() } else { visible = true }
            }))
            .contentShape(Rectangle())
            .onTapGesture { withAnimation(motion) { visible.toggle() } }
            if let next { Button("下一话", action: next).padding(.bottom, 100) }
        }
        .scrollPosition(id: $position, anchor: .top)
        .onAppear { position = page }
        .onChange(of: position) { _, target in
            if let target, page != target, (0..<count).contains(target) { page = target }
        }
    }

    private var toolbar: some View {
        HStack(spacing: 4) {
            RoundAction(backLabel, "chevron.left") { close() }
            VStack {
                Text(title).font(.subheadline.bold()).lineLimit(1)
                if options.showClock == true {
                    TimelineView(.periodic(from: .now, by: 30)) { time in Text(time.date, style: .time).font(.caption2) }
                }
            }.frame(maxWidth: .infinity)
            if let bookmark, let marked {
                RoundAction(marked ? "删除书签" : "添加书签", marked ? "bookmark.fill" : "bookmark", action: bookmark)
            }
            if let chapters { RoundAction("漫画目录", "list.bullet", action: chapters) }
            RoundAction("漫画阅读设置", "slider.horizontal.3") { settings = true }.guideSpot(.artOptions)
        }.padding(.horizontal, 10).padding(.vertical, 6).background(.black.opacity(0.8))
    }

    private func controls(_ size: CGSize) -> some View {
        let step = options.span(size)
        return VStack(spacing: 5) {
            if previous != nil || next != nil || options.mode == .strip {
                HStack {
                    if let previous { Button("上一话", action: previous) }
                    Spacer()
                    if options.mode == .strip {
                        Button(rolling ? "暂停滚动" : "自动滚动", systemImage: rolling ? "pause.fill" : "play.fill") {
                            rolling.toggle()
                            if rolling { withAnimation(motion) { visible = false } }
                        }
                    }
                    Spacer()
                    if let next { Button("下一话", action: next) }
                }.font(.subheadline).buttonStyle(.bordered)
            }
            HStack(spacing: 4) {
                Button { move(-1, size) } label: { Image(systemName: "chevron.left").frame(width: 44, height: 44) }
                    .disabled(page == 0 && previous == nil).accessibilityLabel("上一页")
                if count > 1 {
                    Slider(value: Binding(get: { scrubbing ?? Double(page) }, set: { scrubbing = $0 }),
                        in: 0...Double(count - 1), step: 1) { editing in
                        if !editing, let scrubbing { page = Int(scrubbing.rounded()); self.scrubbing = nil }
                    }.accessibilityLabel("跳转到页码")
                } else { Spacer() }
                Text("\(Int(scrubbing ?? Double(page)) + 1) / \(count)").font(.footnote.monospacedDigit()).lineLimit(1).minimumScaleFactor(0.7)
                Button { move(1, size) } label: { Image(systemName: "chevron.right").frame(width: 44, height: 44) }
                    .disabled(page + step >= count && next == nil).accessibilityLabel("下一页")
                Button { thumbnails = true } label: { Image(systemName: "square.grid.2x2").frame(width: 44, height: 44) }
                    .accessibilityLabel("缩略图").guideSpot(.thumbnails)
            }
        }.padding(.horizontal, 9).padding(.vertical, 6).background(.black.opacity(0.8))
    }

    private var settingsBody: some View {
        NavigationStack {
            Form {
                Section("阅读方式") {
                    Picker("模式", selection: $options.mode) {
                        ForEach(ComicPreferences.Mode.allCases, id: \.self) { mode in Text(mode.rawValue).tag(mode) }
                    }.pickerStyle(.segmented)
                    if options.mode == .strip {
                        Text("每秒滚动 \(Int(options.speed)) 点")
                        Slider(value: $options.speed, in: 12...160, step: 4)
                    } else { Toggle("从右向左翻页", isOn: $options.rightToLeft) }
                    Toggle("深色背景", isOn: $options.darkPaper)
                    Toggle("显示时钟", isOn: Binding(get: { options.showClock ?? false }, set: { options.showClock = $0 }))
                    Toggle("阅读时保持亮屏", isOn: Binding(get: { options.keepAwake ?? false }, set: { options.keepAwake = $0 }))
                    if originalQuality {
                        Picker("图片画质", selection: Binding(get: { options.highQuality == true ? 2 : options.dataSaver ? 1 : 0 },
                                set: { options.dataSaver = $0 == 1; options.highQuality = $0 == 2 })) {
                            Text("省流").tag(1); Text("标准").tag(0); Text("高清原图").tag(2)
                        }
                    } else if online { Toggle("优先加载省流图片", isOn: $options.dataSaver) }
                }
                if !extraActions.isEmpty {
                    Section("当前分册") {
                        ForEach(extraActions) { action in
                            Button(action.title, systemImage: action.symbol) { settings = false; action.perform() }
                        }
                    }
                }
                Section {
                    Text("单页与双页可双击或捏合缩放。宽度不足时双页自动显示单页，窗口变宽后恢复。每本漫画单独记住阅读设置。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }.navigationTitle("漫画阅读设置").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { settings = false } } }
        }.presentationDetents([.medium, .large])
    }

    private var thumbnailsBody: some View {
        NavigationStack {
            ScrollViewReader { scroll in
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 95, maximum: 160))], spacing: 12) {
                        ForEach(0..<count, id: \.self) { number in
                            Button {
                                page = number
                                thumbnails = false
                            } label: {
                                VStack {
                                    ComicLeafView(page: number, pixels: 260, fit: CGSize(width: 96, height: 132), load: load)
                                        .clipShape(RoundedRectangle(cornerRadius: 8))
                                    Text("第 \(number + 1) 页").font(.caption)
                                }.padding(4).background(page == number ? Color.pine.opacity(0.2) : .clear, in: RoundedRectangle(cornerRadius: 10))
                            }.buttonStyle(.plain).id(number)
                        }
                    }.padding()
                }.onAppear { scroll.scrollTo(page, anchor: .center) }
            }.navigationTitle("缩略图").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { thumbnails = false } } }
        }
    }
}

struct ComicLeafView: View {
    let page: Int
    let pixels: Int
    let fit: CGSize
    let load: ComicLoader
    @State private var image: CGImage?
    @State private var text: String?
    @State private var error: String?
    @State private var retry = 0
    @State private var aspect = 0.75
    private var strip: Bool { fit.height == 0 }
    var body: some View {
        Group {
            if let image {
                Image(decorative: image, scale: 1).resizable().scaledToFit()
            } else if let text {
                ScrollView { Text(text).font(pixels < 300 ? .caption : .title3).lineSpacing(6).padding() }
            } else if let error {
                VStack {
                    Text(error).font(.footnote).multilineTextAlignment(.center)
                    Button("重试") { retry += 1 }.buttonStyle(.bordered)
                }
            } else { ProgressView() }
        }
        .frame(width: max(1, fit.width), height: max(1, strip ? fit.width / aspect : fit.height))
        .accessibilityLabel("第 \(page + 1) 页")
        .task(id: retry) {
            error = nil
            do {
                switch try await load(page) {
                case .text(let value): text = value
                case .picture(let data):
                    let result = await Task.detached(priority: .userInitiated) { ComicParser.thumbnail(data, pixels: pixels) }.value
                    try Task.checkCancellation()
                    guard let result else { throw LibraryError.invalidEPUB("图片损坏或格式不支持") }
                    aspect = max(0.01, CGFloat(result.width) / CGFloat(result.height))
                    image = result
                }
            } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
        .onDisappear { image = nil }
    }
}

private struct ComicScrollDriver: UIViewRepresentable {
    let speed: Double
    let done: () -> Void
    func makeUIView(context: Context) -> Driver { Driver() }
    func updateUIView(_ view: Driver, context: Context) { view.apply(speed: speed, done: done) }
    static func dismantleUIView(_ uiView: Driver, coordinator: ()) { uiView.stop() }

    final class Driver: UIView {
        weak var scroll: UIScrollView?
        private var timer: CADisplayLink?
        private var speed = 0.0
        private var finished: (() -> Void)?
        func apply(speed: Double, done: @escaping () -> Void) {
            self.speed = speed
            finished = done
            if speed <= 0 { stop() }
            else if timer == nil {
                let link = CADisplayLink(target: self, selector: #selector(tick))
                link.preferredFramesPerSecond = 30
                link.add(to: .main, forMode: .common)
                timer = link
            }
        }
        func stop() { timer?.invalidate(); timer = nil }
        override func didMoveToWindow() { if window == nil { stop() } }
        @objc private func tick(_ link: CADisplayLink) {
            if scroll == nil {
                var parent = superview
                while let current = parent {
                    if let candidate = current as? UIScrollView { scroll = candidate; break }
                    parent = current.superview
                }
            }
            guard let scroll, scroll.window != nil, !scroll.isTracking, !scroll.isDecelerating else { return }
            let end = scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom
            let next = scroll.contentOffset.y + speed * max(0, min(0.1, link.targetTimestamp - link.timestamp))
            if next >= end { stop(); finished?() }
            else { scroll.contentOffset.y = next }
        }
    }
}
