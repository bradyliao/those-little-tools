import SwiftUI
import AppKit

/// The single menu bar icon's popup. Shows the tools chosen on the Menu Bar page.
struct MenuBarPopup: View {
    @EnvironmentObject var settings: AppSettings
    @Environment(\.openWindow) private var openWindow
    @StateObject private var contentHeight = ViewState<CGFloat>(0)

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Little Tools").font(.headline)
                Spacer()
                Button {
                    open(settings.selection ?? .menuBar)
                } label: {
                    Image(systemName: "macwindow")
                }
                .buttonStyle(.borderless)
                .help("Open Little Tools")
                .accessibilityLabel("Open Little Tools")

                Menu {
                    Button("Choose Menu Bar Tools…") { open(.menuBar) }
                    Button("Settings…") {
                        NSApp.activate(ignoringOtherApps: true)
                        NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
                    }
                    Divider()
                    Button("Quit Little Tools") { NSApp.terminate(nil) }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .accessibilityLabel("More")
            }
            .padding(12)

            Divider()

            let tools = settings.menuBarTools.filter { $0.canShowInMenuBar }
            if tools.isEmpty {
                VStack(spacing: 8) {
                    Text("No tools in the menu bar yet.")
                        .foregroundStyle(.secondary)
                    Button("Choose Tools…") { open(.menuBar) }
                }
                .frame(maxWidth: .infinity)
                .padding(24)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        ForEach(Array(tools.enumerated()), id: \.element) { index, tool in
                            if index > 0 { Divider() }
                            VStack(alignment: .leading, spacing: 8) {
                                HStack {
                                    PopupSectionHeader(tool: tool)
                                    Spacer()
                                    Button("Open") { open(tool) }
                                        .buttonStyle(.link)
                                        .font(.caption)
                                        .accessibilityLabel("Open \(tool.title)")
                                }
                                ToolCompactView(tool: tool)
                            }
                        }
                    }
                    .padding(12)
                    .background(GeometryReader { g in
                        Color.clear.preference(key: PopupContentHeight.self, value: g.size.height)
                    })
                }
                // The popup window sizes itself to its content, and a ScrollView has no
                // height of its own there (it collapsed to nothing). Give it the content's
                // height, up to 560 points.
                .frame(height: min(max(contentHeight.value, 1), 560))
                .onPreferenceChange(PopupContentHeight.self) { h in
                    if abs(h - contentHeight.value) > 0.5 { contentHeight.value = h }
                }
            }
        }
        .frame(width: 340)
    }

    private func open(_ tool: ToolID) {
        settings.select(tool)
        openWindow(id: "main")
        NSApp.activate(ignoringOtherApps: true)
        closePopup()
    }
}

private struct PopupContentHeight: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// Closes the menu bar popup (its window is the key window while open).
func closePopup() {
    for w in NSApp.windows where w.className.contains("MenuBarExtra") || w is NSPanel {
        if w.isVisible && w.level != .normal { w.orderOut(nil) }
    }
}
