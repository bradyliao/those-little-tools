import SwiftUI
import AppKit
import ServiceManagement

@main
struct LittleToolsApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    // Don't observe all of AppSettings here: any change would rebuild every scene
    // and the main menu. The scene only needs the menu bar icon flag.
    @AppStorage(AppSettings.menuBarIconKey) private var showMenuBarIcon = true
    private let settings = AppSettings.shared

    var body: some Scene {
        Window("Little Tools", id: "main") {
            MainView()
                .environmentObject(settings)
                .frame(minWidth: 760, minHeight: 480)
        }
        .defaultSize(width: 1000, height: 640)
        .commands {
            SidebarCommands()
            ToolCommands(settings: settings)
        }

        MenuBarExtra(isInserted: Binding(
            get: { showMenuBarIcon },
            set: { if $0 != showMenuBarIcon { settings.showMenuBarIcon = $0 } }
        )) {
            MenuBarPopup()
                .environmentObject(settings)
        } label: {
            MenuBarLabel()
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView()
                .environmentObject(settings)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var debugPopup: NSPanel?

    func applicationDidFinishLaunching(_ notification: Notification) {
        DiskScanBench.runIfRequested()
        AppSettings.shared.applyDockPolicy()
        enableLaunchAtLoginOnce()
        // Background services that must run even when their page isn't open.
        ClipboardStore.shared.start()
        ShortcutManager.shared.registerAll()
        _ = DisplayController.shared // starts the brightness-key tap
        if ProcessInfo.processInfo.environment["LT_DEBUG_POPUP"] != nil { showDebugPopup() }
        if ProcessInfo.processInfo.environment["LT_DEBUG_SETTINGS"] != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                NSApp.activate(ignoringOtherApps: true)
                NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
            }
        }
    }

    /// CI: shows the menu bar popup's content in a normal panel, sized to fit
    /// like the real popup, so it can be screenshotted.
    private func showDebugPopup() {
        let host = NSHostingController(rootView: MenuBarPopup().environmentObject(AppSettings.shared))
        host.sizingOptions = .preferredContentSize
        let panel = NSPanel(contentViewController: host)
        panel.title = "Popup (debug)"
        panel.level = .floating
        panel.hidesOnDeactivate = false
        if let screen = NSScreen.main?.visibleFrame {
            panel.setFrameTopLeftPoint(NSPoint(x: screen.maxX - panel.frame.width - 20, y: screen.maxY - 10))
        }
        panel.orderFrontRegardless()
        debugPopup = panel
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
            print("debug popup content size: \(host.view.fittingSize), panel frame: \(panel.frame)")
            fflush(stdout)
        }
    }

    /// Open at login is on by default: turned on the first time the app runs from
    /// /Applications. Turning it off in Settings sticks.
    private func enableLaunchAtLoginOnce() {
        let key = "launchAtLogin.defaultApplied"
        guard !UserDefaults.standard.bool(forKey: key),
              Bundle.main.bundlePath.hasPrefix("/Applications/") else { return }
        UserDefaults.standard.set(true, forKey: key)
        try? SMAppService.mainApp.register()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false // keep running in the menu bar
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        true
    }
}

/// The Tools menu: every page, plus the main actions, are reachable from the menu bar.
struct ToolCommands: Commands {
    @ObservedObject var settings: AppSettings
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandMenu("Tools") {
            ForEach(Array(settings.visibleSidebarTools.enumerated()), id: \.element) { index, tool in
                if index < 9 {
                    Button(tool.title) { show(tool) }
                        .keyboardShortcut(KeyEquivalent(Character(String(index + 1))), modifiers: .command)
                } else {
                    Button(tool.title) { show(tool) }
                }
            }
            Divider()
            Button("Run Speed Test") {
                show(.network)
                NetworkTester.shared.start()
            }
            Button("Clear Clipboard History…") {
                show(.clipboard)
                ClipboardStore.shared.askToClear = true
            }
        }
    }

    private func show(_ tool: ToolID) {
        settings.select(tool)
        openWindow(id: "main")
        NSApp.activate(ignoringOtherApps: true)
    }
}
