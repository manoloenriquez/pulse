import AppIntents
import SwiftUI
import UIKit

@main
struct PulseApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(delegate.model)
                .environment(delegate.model.preferences)
                .environment(delegate.model.router)
                .environment(delegate.model.watch)
        }
    }
}

/// iOS can launch Pulse in the background for a sensor or for Apple Health, without any scene.
/// The model therefore belongs to the delegate and starts here.
final class AppDelegate: NSObject, UIApplicationDelegate {
    let model = AppModel()

    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        let router = model.router
        AppDependencyManager.shared.add(dependency: router)
        model.notifications.activate(router: model.router)
        model.launch()
        return true
    }
}
