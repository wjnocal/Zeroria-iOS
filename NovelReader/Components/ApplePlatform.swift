import SwiftUI

enum ReaderIdentity {
    static let id = Bundle.main.bundleIdentifier ?? "com.wjnocal.novelreader"
    // Preserve the existing release keychain name on both Apple platforms.
    static var keychainNamespace: String {
        id.hasSuffix("com.wjnocal.novelreader") ? "com.wjnocal.novelreader" : id
    }
    // A preview may also be run from Xcode with an ad-hoc Mac signature.
    // Never let that build fall back to the live library outside a sandbox.
    static var storageRoot: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        #if targetEnvironment(macCatalyst)
        if id.hasSuffix(".appleparity"), !support.pathComponents.contains(id) {
            return support.appendingPathComponent(id, isDirectory: true)
        }
        #endif
        return support
    }
    @MainActor static var platform: String {
        #if targetEnvironment(macCatalyst)
        "macOS"
        #else
        UIDevice.current.userInterfaceIdiom == .pad ? "iPadOS" : "iOS"
        #endif
    }
}

private struct DesktopBookKey: EnvironmentKey {
    static let defaultValue: Binding<UUID?> = .constant(nil)
}
extension EnvironmentValues {
    var desktopBook: Binding<UUID?> {
        get { self[DesktopBookKey.self] }
        set { self[DesktopBookKey.self] = newValue }
    }
}

// Catalyst would present a fullScreenCover in a floating sheet. Route the
// selection to the root of this scene, never to another open window.
private struct DesktopReader: ViewModifier {
    @Environment(\.desktopBook) var selected
    @Environment(\.dismiss) var dismiss
    @Binding var route: ReaderRoute?
    var closeParent: Bool
    func body(content: Content) -> some View {
        content.onChange(of: route?.book) { _, id in
            guard let id else { return }
            route = nil
            if closeParent { dismiss() }
            selected.wrappedValue = id
        }
    }
}

extension View {
    @ViewBuilder
    func readerPresentation<Presented: View>(_ route: Binding<ReaderRoute?>, closeParent: Bool,
                                              @ViewBuilder content: @escaping (ReaderRoute) -> Presented) -> some View {
        #if targetEnvironment(macCatalyst)
        modifier(DesktopReader(route: route, closeParent: closeParent))
        #else
        fullScreenCover(item: route, content: content)
        #endif
    }
}
