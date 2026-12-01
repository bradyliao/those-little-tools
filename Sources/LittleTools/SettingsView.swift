import SwiftUI
import ServiceManagement

/// ⌘, Settings window: app-wide options only. Tool options live on each tool's page.
struct SettingsView: View {
    /// CI opens a tab directly with LT_DEBUG_SETTINGS=<tab>.
    @StateObject private var tab = ViewState<String>(ProcessInfo.processInfo.environment["LT_DEBUG_SETTINGS"] ?? "general")

    var body: some View {
        TabView(selection: $tab.value) {
            GeneralSettings()
                .tabItem { Label("General", systemImage: "gearshape") }
                .tag("general")
            PermissionsSettings()
                .tabItem { Label("Permissions", systemImage: "lock.shield") }
                .tag("permissions")
            SidebarSettings()
                .tabItem { Label("Sidebar", systemImage: "sidebar.left") }
                .tag("sidebar")
        }
        .frame(width: 520)
    }
}

struct GeneralSettings: View {
    @EnvironmentObject var settings: AppSettings
    @StateObject private var launchAtLogin = ViewState<Bool>(SMAppService.mainApp.status == .enabled)
    @StateObject private var loginError = ViewState<String?>(nil)

    var body: some View {
        Form {
            Toggle("Show icon in menu bar", isOn: $settings.showMenuBarIcon)
            Toggle("Show icon in Dock", isOn: $settings.showDockIcon)
                .disabled(!settings.showMenuBarIcon && settings.showDockIcon)
            if !settings.showMenuBarIcon && !settings.showDockIcon {
                InlineMessage(kind: .warning, text: "Turn on the menu bar or Dock icon so you can reach the app.")
            }
            Toggle("Open at login", isOn: $launchAtLogin.value)
                .onChange(of: launchAtLogin.value) { on in
                    do {
                        if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                        loginError.value = nil
                    } catch {
                        loginError.value = "Couldn't change login item: \(error.localizedDescription). Move the app to Applications and try again."
                    }
                }
            if let message = loginError.value { InlineMessage(kind: .error, text: message) }
        }
        .formStyle(.grouped)
        .frame(height: 220)
    }
}

/// Lets people choose which tools the sidebar shows, and in what order.
struct SidebarSettings: View {
    @EnvironmentObject var settings: AppSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Drag to reorder. Menu Bar always stays first.")
                .font(.callout)
                .foregroundStyle(.secondary)
            List {
                ForEach(settings.sidebarOrder.filter { $0 != .menuBar }) { tool in
                    Toggle(isOn: Binding(
                        get: { !settings.hiddenTools.contains(tool) },
                        set: { show in
                            if show { settings.hiddenTools.remove(tool) } else { settings.hiddenTools.insert(tool) }
                        }
                    )) {
                        Label(tool.title, systemImage: tool.symbol)
                    }
                }
                .onMove { from, to in
                    var rest = settings.sidebarOrder.filter { $0 != .menuBar }
                    rest.move(fromOffsets: from, toOffset: to)
                    settings.sidebarOrder = [.menuBar] + rest
                }
            }
            .frame(height: 280)
        }
        .padding()
    }
}
