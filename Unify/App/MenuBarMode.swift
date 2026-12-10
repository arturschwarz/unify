import AppKit

/// Unify keeps running in the menu bar when its windows are closed: the Dock icon goes away with the
/// last window and comes back with the next one. Quit from the Dock closes the windows the same way;
/// ⌘Q, Quit in the menu bar player, logging out and shutting down quit.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var closeObserver: NSObjectProtocol?

    func applicationDidFinishLaunching(_ notification: Notification) {
        closeObserver = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) { _ in
            // The window is still listed while it closes, so the count is taken after.
            DispatchQueue.main.async { MainActor.assumeIsolated { MenuBarMode.followWindows() } }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard QuitRequest.current == .dock else { return .terminateNow }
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
        NSApp.windows.filter { ($0.isVisible || $0.isMiniaturized) && $0.canBecomeMain && !($0 is NSPanel) }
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
