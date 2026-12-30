import SwiftUI

enum ReaderWidth {
    static let shelf: CGFloat = 1200
    static let list: CGFloat = 808
    static let form: CGFloat = 664
    static let split: CGFloat = 840
    static func columns(width: CGFloat, preferred: Int = 0, largeText: Bool = false) -> Int {
        if largeText { return 1 }
        let room = max(1,Int((width - 16) / 110))
        if (2...4).contains(preferred) { return min(room,preferred) }
        // Match the tablet shelf's 166 pt cover and 14 pt gap. A desktop
        // window may be narrower than the screen, including beside a sidebar.
        if width >= 600 { return Int(ceil(min(width, shelf) / 180)) }
        return max(width < 335 ? 2 : 3, Int((width - 23) / 143))
    }

    static func gridLimit(columns: Int, preferred: Int) -> CGFloat {
        if columns == 1 { return list }
        // Fixed 2/3/4-column shelves stay centered rather than filling an
        // entire iPad with two oversized covers. Preserve the saved count.
        return (2...4).contains(preferred) ? CGFloat(columns) * 180 : shelf
    }
    @MainActor static var largeDevice: Bool {
        #if targetEnvironment(macCatalyst)
        true
        #else
        UIDevice.current.userInterfaceIdiom == .pad
        #endif
    }
}

extension View {
    /// Keep text fields and rows within comfortable reach while letting a
    /// custom background or scrolling visual effect span the whole window.
    func readingSurface(_ maximum: CGFloat = ReaderWidth.list) -> some View {
        frame(maxWidth:maximum).frame(maxWidth:.infinity)
    }
    func readerListMargins(_ width:CGFloat, limit:CGFloat = ReaderWidth.list) -> some View {
        contentMargins(.horizontal,max(0,(width - limit) / 2),for:.scrollContent)
    }
}

enum AppleArea: Int, CaseIterable, Identifiable {
    case shelf = 0, find = 1, plaza = 4, stats = 2, profile = 3
    var id: Int { rawValue }
    var title: String {
        switch self {
        case .shelf: "书架"
        case .find: "发现"
        case .plaza: "广场"
        case .stats: "足迹"
        case .profile: "我的"
        }
    }
    var symbol: String {
        switch self {
        case .shelf: "books.vertical"
        case .find: "safari"
        case .plaza: "square.grid.2x2"
        case .stats: "chart.bar"
        case .profile: "person.crop.circle"
        }
    }
}

enum LibraryCommand: Equatable {
    case show(AppleArea), importFile, searchShelf, cloud, downloads, novelSearch, mangaSearch, help
    var area: AppleArea? {
        switch self {
        case .show(let area): area
        case .importFile,.searchShelf: .shelf
        case .novelSearch,.mangaSearch: .find
        case .cloud,.downloads,.help: nil
        }
    }
}

struct ReaderRequest: Identifiable, Equatable {
    let id = UUID()
    let command: LibraryCommand
}

private struct CommandHandlerKey: EnvironmentKey {
    static let defaultValue: ((LibraryCommand) -> Void)? = nil
}
private struct CurrentRequest: EnvironmentKey {
    static let defaultValue: Binding<ReaderRequest?> = .constant(nil)
}
private struct ActiveArea: EnvironmentKey { static let defaultValue = true }

extension EnvironmentValues {
    var runLibraryCommand: ((LibraryCommand) -> Void)? {
        get { self[CommandHandlerKey.self] }
        set { self[CommandHandlerKey.self] = newValue }
    }
    var readerRequest: Binding<ReaderRequest?> {
        get { self[CurrentRequest.self] }
        set { self[CurrentRequest.self] = newValue }
    }
    var areaActive: Bool {
        get { self[ActiveArea.self] }
        set { self[ActiveArea.self] = newValue }
    }
}

#if targetEnvironment(macCatalyst)
struct SceneLibraryAction {
    let enabled: Bool
    let run: (LibraryCommand) -> Void
}

private struct SceneLibraryKey: FocusedValueKey { typealias Value = SceneLibraryAction }
extension FocusedValues {
    var libraryAction: SceneLibraryAction? {
        get { self[SceneLibraryKey.self] }
        set { self[SceneLibraryKey.self] = newValue }
    }
}

struct LibraryCommands: Commands {
    @FocusedValue(\.libraryAction) private var action
    var body: some Commands {
        CommandMenu("阅读") {
            Group {
                Button("书架") { action?.run(.show(.shelf)) }.keyboardShortcut("1")
                Button("发现") { action?.run(.show(.find)) }.keyboardShortcut("2")
                Button("广场") { action?.run(.show(.plaza)) }.keyboardShortcut("3")
                Button("足迹") { action?.run(.show(.stats)) }.keyboardShortcut("4")
                Button("我的") { action?.run(.show(.profile)) }.keyboardShortcut("5")
                Divider()
                Button("导入书籍…") { action?.run(.importFile) }.keyboardShortcut("i",modifiers:[.command,.shift])
                Button("在书架中查找") { action?.run(.searchShelf) }.keyboardShortcut("f")
                Button("在线搜书") { action?.run(.novelSearch) }.keyboardShortcut("6")
                Button("搜漫画") { action?.run(.mangaSearch) }.keyboardShortcut("7")
            }.disabled(action?.enabled != true)
            Group {
                Divider()
                Button("云端书架") { action?.run(.cloud) }.keyboardShortcut("k",modifiers:[.command,.shift])
                Button("下载管理") { action?.run(.downloads) }.keyboardShortcut("j",modifiers:[.command,.shift])
                Button("阅读指南") { action?.run(.help) }.keyboardShortcut("h",modifiers:[.command,.shift])
            }.disabled(action?.enabled != true)
        }
    }
}

/// The system updates columnVisibility when it automatically collapses the
/// split. Do not replace a wide window's sidebar preference with that value.
struct DesktopSidebar {
    struct Presentation: Equatable {
        let isWide: Bool
        let visibility: NavigationSplitViewVisibility
    }

    private var wide = NavigationSplitViewVisibility.all
    private var compact = NavigationSplitViewVisibility.detailOnly
    subscript(isWide: Bool) -> NavigationSplitViewVisibility {
        get { isWide ? wide : compact }
        set { if isWide { wide = newValue } else { compact = newValue } }
    }
}

struct DesktopLibrary<Content: View>: View {
    @Binding var tab: Int
    let open: (LibraryCommand) -> Void
    @ViewBuilder var content: (AppleArea) -> Content
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var columns = DesktopSidebar()
    @State private var visibility = NavigationSplitViewVisibility.all
    @State private var laidOutWide: Bool?

    init(tab:Binding<Int>,open:@escaping (LibraryCommand) -> Void,@ViewBuilder content:@escaping (AppleArea) -> Content) {
        _tab = tab
        self.open = open
        self.content = content
    }

    var body: some View {
        GeometryReader { bounds in
            let current = DesktopSidebar.Presentation(isWide:bounds.size.width >= ReaderWidth.split,
                                                      visibility:visibility)
            split.onChange(of:current) { previous, next in
                // UIKit updates its binding before the new bounds arrive.
                // Compare both in one layout pass so an automatic collapse
                // cannot overwrite the user's previous choice.
                if previous.isWide == next.isWide, laidOutWide == next.isWide {
                    columns[next.isWide] = next.visibility
                }
            }
            .task(id:current.isWide) {
                laidOutWide = nil
                await Task.yield()
                guard !Task.isCancelled else { return }
                visibility = columns[current.isWide]
                laidOutWide = current.isWide
            }
        }
    }

    private var split: some View {
        NavigationSplitView(columnVisibility:$visibility) {
            List(selection:Binding<Int?>(get:{ tab },set:{ value in
                if let value { tab = value }
            })) {
                Section("Zeroria") {
                    ForEach(AppleArea.allCases) { area in
                        Label(area.title,systemImage:area.symbol).tag(area.id)
                            .accessibilityIdentifier("nav." + String(area.id))
                    }
                }
                Section("书库") {
                    sidebar("导入书籍","plus",.importFile)
                    sidebar("云端书架","icloud",.cloud)
                    sidebar("下载管理","arrow.down.circle",.downloads)
                }
            }
            .listStyle(.sidebar)
            .safeAreaInset(edge:.bottom) {
                Button("阅读指南",systemImage:"questionmark.circle") { open(.help) }
                    .frame(maxWidth:.infinity,alignment:.leading).padding().buttonStyle(.plain)
            }
            .navigationSplitViewColumnWidth(min:162,ideal:200,max:260)
        } detail: {
            // Each tab owns its navigation preferences. Merely hiding the
            // previous stack lets its title and toolbar leak into the next tab.
            TabView(selection:$tab) {
                ForEach(AppleArea.allCases) { area in
                    content(area)
                        .environment(\.areaActive,area.id == tab)
                        .toolbar(.hidden,for:.tabBar)
                        .tag(area.id)
                }
            }.frame(maxWidth:.infinity,maxHeight:.infinity).background(Color.paper)
                .navigationTitle(AppleArea(rawValue:tab)?.title ?? "")
                .navigationBarTitleDisplayMode(.inline)
                .animation(reduced ? nil : .easeOut(duration:0.15),value:tab)
        }.navigationSplitViewStyle(.balanced)
    }
    private func sidebar(_ title: String, _ icon:String,_ action:LibraryCommand) -> some View {
        Button(title,systemImage:icon) { open(action) }.buttonStyle(.plain)
    }
}
#endif
