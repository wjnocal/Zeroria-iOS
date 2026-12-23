import SwiftUI

struct PlazaSearch: Identifiable {
    let id = UUID()
    let title: String
}

struct ContentView: View {
    @EnvironmentObject private var library: LibraryStore
    @State private var plazaSearch: PlazaSearch?
    @State private var tab = 0
    @AppStorage("appearance") private var appearance = 0
    var body: some View {
        ZStack {
            TabView(selection: $tab) {
                LibraryView { tab = 1 }
                    .tabItem { Label("书架", systemImage: "books.vertical.fill") }.tag(0)
                DiscoveryView(searchRequest: $plazaSearch)
                    .tabItem { Label("发现", systemImage: "safari.fill") }.tag(1)
                PlazaView { title in
                    plazaSearch = PlazaSearch(title: title)
                    tab = 1
                }
                .tabItem { Label("广场", systemImage: "square.grid.2x2.fill") }.tag(4)
                ReadingStatsView()
                    .tabItem { Label("足迹", systemImage: "chart.bar.fill") }.tag(2)
                SettingsView()
                    .tabItem { Label("我的", systemImage: "person.crop.circle.fill") }.tag(3)
            }
#if targetEnvironment(macCatalyst)
            if let bookID = library.activeReaderBookID {
                ReaderView(bookID: bookID) { library.activeReaderBookID = nil }
                    .environmentObject(library)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.black.ignoresSafeArea())
                    .zIndex(10)
            }
#endif
        }
        .preferredColorScheme(appearance == 0 ? nil : appearance == 1 ? .light : .dark)
        .tint(Color.pine)
#if targetEnvironment(macCatalyst)
        .frame(minWidth: 900, minHeight: 620)
#endif
        .onOpenURL { url in
            guard url.isFileURL else { return }
            tab = 0
            Task { await library.importBooks(from: [url]) }
        }
    }
}
