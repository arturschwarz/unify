import AppKit

/// Unify keeps running in the menu bar when its windows are closed: the Dock icon goes away with the
/// last window and comes back with the next one. Quit from the Dock closes the windows the same way;
/// ⌘Q, Quit in the menu bar player, logging out and shutting down quit. With that turned off in
/// Settings, closing the last window quits, and so does the Dock.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var closeObserver: NSObjectProtocol?

    func applicationDidFinishLaunching(_ notification: Notification) {
        closeObserver = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) { note in
            // Asked before it is closed: a window that is not on screen cannot become main.
            let isMain = MainActor.assumeIsolated { (note.object as? NSWindow).map(MenuBarMode.isMain) ?? false }
            // The window is still listed while it closes, so the count is taken after.
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    MenuBarMode.followWindows()
                    if isMain { MenuBarMode.quitIfDone() }
                }
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard MenuBarMode.runsInBackground, QuitRequest.current == .dock else { return .terminateNow }
        MenuBarMode.closeWindows()
        return .terminateCancel
    }

    /// Opening Unify again (from Finder, Spotlight or the Dock) brings back the Dock icon; SwiftUI then
    /// opens the window if none is open.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        MenuBarMode.showInDock()
        return true
    }
}

@MainActor
enum MenuBarMode {
    /// The main window's scene. A single window, so opening it again brings the open one forward.
    nonisolated static let mainWindow = "main"

    /// The windows that keep Unify in the Dock: the main window and the sign-in windows, not the menu
    /// bar player's panel or the status item.
    static var windows: [NSWindow] {
        NSApp.windows.filter { ($0.isVisible || $0.isMiniaturized) && isMain($0) }
    }

    static func isMain(_ window: NSWindow) -> Bool { window.canBecomeMain && !(window is NSPanel) }

    /// Whether Unify stays without a window, as chosen in Settings.
    nonisolated static var runsInBackground: Bool {
        UserDefaults.standard.object(forKey: Preferences.runsInBackground) as? Bool ?? true
    }

    /// Quits once the last window is closed, unless Unify runs in the background. A hidden app's windows
    /// are not visible either, but they are not closed.
    static func quitIfDone() {
        if !runsInBackground, !NSApp.isHidden, windows.isEmpty { NSApp.terminate(nil) }
    }

    static func showInDock() {
        if NSApp.activationPolicy() != .regular { NSApp.setActivationPolicy(.regular) }
    }

    /// In the Dock while a window is open, only in the menu bar once none is.
    static func followWindows() {
        if windows.isEmpty {
            if NSApp.activationPolicy() != .accessory { NSApp.setActivationPolicy(.accessory) }
        } else {
            showInDock()
        }
    }

    static func closeWindows() {
        for window in windows { window.close() }
        followWindows()
    }
}

/// Who asked Unify to quit. Only the Dock's Quit is turned into closing the windows.
enum QuitRequest: Equatable {
    /// ⌘Q or a Quit menu item: no Apple event.
    case menu
    case dock
    /// Logging out, restarting or shutting down (the event gives a reason).
    case system
    /// Another app, such as `osascript -e 'quit app "Unify"'`.
    case otherApp

    static let dockBundleID = "com.apple.dock"

    /// Sorts a request from the Apple event being handled, if any.
    static func classify(isQuitEvent: Bool, hasReason: Bool, senderBundleID: String?) -> QuitRequest {
        guard isQuitEvent else { return .menu }
        if hasReason { return .system }
        return senderBundleID == dockBundleID ? .dock : .otherApp
    }

    /// The request being handled now. A quit from the Dock reaches `applicationShouldTerminate` while
    /// its Apple event is still the current one.
    @MainActor
    static var current: QuitRequest {
        guard let event = NSAppleEventManager.shared().currentAppleEvent else { return .menu }
        let isQuit = event.eventClass == AEEventClass(kCoreEventClass) && event.eventID == AEEventID(kAEQuitApplication)
        let hasReason = event.attributeDescriptor(forKeyword: AEKeyword(kAEQuitReason)) != nil
        let sender = event.attributeDescriptor(forKeyword: AEKeyword(keySenderPIDAttr))
            .flatMap { NSRunningApplication(processIdentifier: $0.int32Value) }?.bundleIdentifier
        return classify(isQuitEvent: isQuit, hasReason: hasReason, senderBundleID: sender)
    }
}
