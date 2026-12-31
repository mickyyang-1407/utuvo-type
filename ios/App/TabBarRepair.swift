import OSLog
import SwiftUI

/// Keeps the system tab bar in its place when an iPhone Duo is opened or closed while the app is still starting.
///
/// Measured on iOS 27.1: the tab bar can then be laid out as large as the whole window and stay like that, with its buttons
/// in the top corner, until something makes the system place it again. Every time the window changes size this looks for
/// exactly that for two seconds. A tab bar in its normal place is never touched. No device is checked for.
struct TabBarRepair: ViewModifier {
    @State private var size = CGSize.zero
    /// How often the bar had to be put back since the app started. Zero unless the fault really happened.
    @MainActor private(set) static var repairs = 0

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
            .task(id: size) {
                var tries = 0
                // Counted in looks, not in time: a busy start must not use up the two seconds.
                for _ in 0..<120 where tries < 3 {
                    if Self.putBack() { tries += 1 }
                    do { try await Task.sleep(for: .milliseconds(16)) } catch { return }
                }
            }
    }

    /// A normal tab bar is a strip: long along one edge, and always short across it.
    nonisolated static func covers(_ bar: CGSize, _ window: CGSize) -> Bool {
        window.width > 0 && window.height > 0 && bar.width > window.width * 0.9 && bar.height > window.height * 0.9
    }

    /// True when a bar covered its window and was asked to go back.
    @MainActor private static func putBack() -> Bool {
        var found = false
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
            for window in scene.windows {
                guard let tabs = tabs(in: window.rootViewController), let view = tabs.viewIfLoaded, covers(tabs.tabBar.frame.size, view.bounds.size) else { continue }
                // Only a change of its own margins makes the controller place its bar again; one point for no time does it.
                let margins = tabs.additionalSafeAreaInsets
                tabs.additionalSafeAreaInsets.bottom += 1; view.layoutIfNeeded()
                tabs.additionalSafeAreaInsets = margins; view.layoutIfNeeded()
                found = true; repairs += 1
                Logger(subsystem: "app.utuvo.duo", category: "TabBarRepair").notice("tab bar covered the window, put back, time \(repairs, privacy: .public)")
            }
        }
        return found
    }

    @MainActor static func tabs(in controller: UIViewController?) -> UITabBarController? {
        guard let controller else { return nil }
        return (controller as? UITabBarController) ?? controller.children.lazy.compactMap { tabs(in: $0) }.first
    }
}

extension View {
    /// Goes on the app's main `TabView`.
    func keepsTabBarInPlace() -> some View { modifier(TabBarRepair()) }
}
