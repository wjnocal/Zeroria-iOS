//
//  NovelReaderApp.swift
//  NovelReader
//
//  Created by wjnocal on 2026/8/10.
//

import SwiftUI
import UIKit
import Combine

extension ProcessInfo {
    var readerIsTesting: Bool {
        #if DEBUG
        arguments.contains("-ReaderUITest") || environment["XCTestConfigurationFilePath"] != nil
        #else
        false
        #endif
    }
}

final class NovelReaderAppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        OnlineDownloadManager.registerBackgroundTask()
        MangaSchedule.register()
        return true
    }

    func applicationDidEnterBackground(_ application: UIApplication) {
        OnlineDownloadManager.shared.scheduleBackgroundProcessing()
        MangaSchedule.schedule()
    }
}

/// The app phase reflects *all* connected scenes. Opening a second window
/// must not add a second cloud sync timer or restart a suspended download.
@MainActor final class ReadingActivity: ObservableObject {
    private var phase: ScenePhase?
    private var work = [Task<Void,Never>]()

    func transition(to next: ScenePhase, library:LibraryStore,
                    downloads:OnlineDownloadManager, updates:UpdateCenter) {
        guard next != phase else { return }
        if phase == nil { downloads.attach(library:library) }
        phase = next
        work.forEach { $0.cancel() }
        work.removeAll()
        library.cloud.foreground = next == .active
        switch next {
        case .active:
            downloads.foreground()
            guard !ProcessInfo.processInfo.readerIsTesting else { return }
            work = [
                Task { await updates.monitor(library) },
                Task {
                    while !Task.isCancelled {
                        if library.cloud.automatic { await library.sync(automatic:true) }
                        guard !Task.isCancelled else { break }
                        library.queueMissingCovers(library.books)
                        await MangaLibrary.shared.scheduledCheck()
                        try? await Task.sleep(for:.seconds(900))
                    }
                },
                Task {
                    await SourceCatalog.novels.refresh(automatic:true)
                    guard !Task.isCancelled else { return }
                    await SourceCatalog.comics.refresh(automatic:true)
                    guard !Task.isCancelled else { return }
                    await ComicImports.shared.refreshSubscriptions()
                }
            ]
        case .background:
            downloads.background()
            library.flush()
        default: break
        }
    }
}

@main
struct NovelReaderApp: App {
    @UIApplicationDelegateAdaptor(NovelReaderAppDelegate.self) private var appDelegate
    @Environment(\.scenePhase) private var phase
    @StateObject private var activity = ReadingActivity()
    @StateObject private var updates = UpdateCenter()
    @StateObject private var library = LibraryStore()
    @StateObject private var downloads = OnlineDownloadManager.shared

    #if DEBUG
    // Seed a writable test preference. Launch arguments in NSArgumentDomain
    // would permanently override subsequent changes made by the shelf picker.
    static let visualPreferences: UserDefaults = {
        let info = ProcessInfo.processInfo
        guard info.arguments.contains("-ReaderUITest"),
              let suite = UserDefaults(suiteName: (Bundle.main.bundleIdentifier ?? "Reader") + ".ui-test") else { return .standard }
        suite.set(info.arguments.contains("-StartComics"), forKey: "library.comics")
        return suite
    }()
    #else
    static let visualPreferences = UserDefaults.standard
    #endif

    var body: some Scene {
        WindowGroup {
            ContentView()
                #if DEBUG
                .defaultAppStorage(Self.visualPreferences)
                #endif
                .environmentObject(library)
                .environmentObject(downloads)
                .environmentObject(updates)
        }
#if targetEnvironment(macCatalyst)
        .defaultSize(width: 1180, height: 780)
        .windowResizability(.contentMinSize)
        .commands { LibraryCommands() }
#endif
        .onChange(of:phase,initial:true) { _, next in
            activity.transition(to:next,library:library,downloads:downloads,updates:updates)
        }
    }
}

struct UpdatePrompt: View {
    let offer: BookUpdate
    let library: LibraryStore
    let updates: UpdateCenter
    @State private var automatic = false
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("《\(offer.detail.title)》更新了").readingTitle(23)
            Text("\(offer.detail.source.name) · 新增 \(offer.detail.chapters.count) 章")
            Text(offer.detail.chapters.last?.title ?? "").foregroundStyle(.secondary)
            Toggle("以后自动更新本书", isOn: $automatic)
            HStack {
                Button("稍后再说") { updates.offers.removeAll { $0.id == offer.id } }.buttonStyle(.bordered)
                Spacer()
                Button("立即更新") {
                    UserDefaults.standard.set(automatic, forKey: "auto.\(offer.id)")
                    updates.accept(offer, library: library)
                }.buttonStyle(.borderedProminent)
            }
        }.padding(24).presentationDetents([.medium])
    }
}
