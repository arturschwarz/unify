import SwiftUI
import UIKit

/// Unify on the iPhone: the Mac app's services, playback and library under an interface of its own.
@main
struct UnifyPhoneApp: App {
    @UIApplicationDelegateAdaptor(PhoneAppDelegate.self) private var appDelegate
    private let model = AppModel.phone
    private let player = Player.shared
    @AppStorage(Preferences.appearance) private var appearance = AppearanceMode.system

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .environment(player)
                .unifyTheme()
                .preferredColorScheme(appearance.colorScheme)
                .task { await model.start() }
        }
    }
}

extension AppModel {
    /// The iPhone app's one model, shared by its window and CarPlay.
    static let phone = AppModel()
}

/// Which ways the screen may turn: upright, and also sideways while a music video fills it.
final class PhoneAppDelegate: NSObject, UIApplicationDelegate {
    nonisolated(unsafe) static var orientations: UIInterfaceOrientationMask = .portrait

    func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        Self.orientations
    }

    /// Lets the screen turn sideways, and turns it there, or brings it back upright.
    @MainActor
    static func allowLandscape(_ allowed: Bool) {
        orientations = allowed ? .allButUpsideDown : .portrait
        for scene in UIApplication.shared.connectedScenes {
            guard let scene = scene as? UIWindowScene else { continue }
            scene.windows.first?.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: allowed ? .landscapeRight : .portrait)) { _ in }
        }
    }
}

extension AppearanceMode {
    /// The colour scheme the app's windows take: nil follows the system.
    var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
}
