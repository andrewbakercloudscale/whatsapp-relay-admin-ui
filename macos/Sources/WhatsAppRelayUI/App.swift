import AppKit
import SwiftUI

@main
struct WhatsAppRelayUIApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        MenuBarExtra {
            MenuContent(model: appDelegate.model, openWindow: { appDelegate.showWindow() })
        } label: {
            MenuBarLabel(model: appDelegate.model)
        }
        .menuBarExtraStyle(.window)
    }
}

struct MenuBarLabel: View {
    @ObservedObject var model: RelayModel

    var body: some View {
        Image(nsImage: MenuBarIcon.image(health: model.health))
            .accessibilityLabel("WhatsApp Relay UI: \(model.headline)")
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = RelayModel()
    private var window: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        model.onNeedsAttention = { [weak self] in self?.showWindow() }
        model.start()
        if CommandLine.arguments.contains("--show-window") {
            showWindow()
        }
        if CommandLine.arguments.contains("--show-about") {
            AboutWindow.show()
        }

        // First run: register as a login item so the login popup works.
        // Keyed by path: a renamed or moved app is a new login item.
        let key = "didOfferLaunchAtLogin:\(Bundle.main.bundlePath)"
        if !UserDefaults.standard.bool(forKey: key) {
            UserDefaults.standard.set(true, forKey: key)
            model.launchAtLogin = true
        }
    }

    /// Opening the app again (Finder, Spotlight, `open`) shows the window.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showWindow()
        return true
    }

    /// AppKit-managed so it can open without the menu being clicked (login popup).
    func showWindow() {
        if window == nil {
            let hosting = NSHostingController(rootView: MainWindowView(model: model))
            let newWindow = NSWindow(contentViewController: hosting)
            newWindow.title = "WhatsApp Relay UI"
            newWindow.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            newWindow.isReleasedWhenClosed = false
            newWindow.center()
            window = newWindow
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}
