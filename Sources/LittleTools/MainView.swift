import SwiftUI

struct MainView: View {
    @EnvironmentObject var settings: AppSettings

    var body: some View {
        NavigationSplitView {
            List(selection: Binding(
                get: { settings.selection },
                set: { if let t = $0, t != settings.selection { settings.select(t) } }
            )) {
                ForEach(settings.visibleSidebarTools) { tool in
                    Label(tool.title, systemImage: tool.symbol)
                        .tag(tool)
                        .contextMenu {
                            if tool != .menuBar {
                                Button("Hide from Sidebar") { settings.hiddenTools.insert(tool) }
                            }
                        }
                }
            }
            .navigationSplitViewColumnWidth(min: 180, ideal: 200, max: 260)
        } detail: {
            ToolPage(tool: settings.selection ?? .menuBar)
        }
    }
}

/// The page for one tool.
struct ToolPage: View {
    let tool: ToolID

    var body: some View {
        Group {
            switch tool {
            case .menuBar: MenuBarManagerView()
            case .fileNames: FileNamesView()
            case .thermals: ThermalsView()
            case .battery: BatteryView()
            case .displays: DisplaysView()
            case .clipboard: ClipboardView()
            case .dotClean: DotCleanView()
            case .network: NetworkView()
            case .disk: DiskSpaceView()
            case .shortcuts: ShortcutsView()
            }
        }
        .navigationTitle(tool.title)
    }
}

/// The compact view a tool shows in the menu bar popup.
struct ToolCompactView: View {
    let tool: ToolID

    var body: some View {
        switch tool {
        case .thermals: ThermalsCompact()
        case .battery: BatteryCompact()
        case .displays: DisplaysCompact()
        case .clipboard: ClipboardCompact()
        case .dotClean: DotCleanCompact()
        case .network: NetworkCompact()
        case .disk: DiskCompact()
        default: EmptyView()
        }
    }
}

// MARK: Shared pieces

/// Shown when a page has nothing to display yet.
struct EmptyState<Actions: View>: View {
    let symbol: String
    let title: String
    let message: String
    @ViewBuilder var actions: () -> Actions

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 40))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text(title).font(.title3.weight(.semibold))
            Text(message)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 380)
            actions().padding(.top, 4)
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Inline status line used instead of alerts.
struct InlineMessage: View {
    enum Kind { case info, success, warning, error }
    let kind: Kind
    let text: String

    var body: some View {
        Label {
            Text(text).textSelection(.enabled)
        } icon: {
            Image(systemName: symbol).foregroundStyle(color)
        }
        .font(.callout)
    }

    private var symbol: String {
        switch kind {
        case .info: return "info.circle"
        case .success: return "checkmark.circle.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .error: return "xmark.octagon.fill"
        }
    }

    private var color: Color {
        switch kind {
        case .info: return .secondary
        case .success: return .green
        case .warning: return .orange
        case .error: return .red
        }
    }
}

/// Section title used in the menu bar popup.
struct PopupSectionHeader: View {
    let tool: ToolID
    var body: some View {
        Label(tool.title, systemImage: tool.symbol)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.secondary)
    }
}
