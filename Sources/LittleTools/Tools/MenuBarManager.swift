import SwiftUI

/// First page: choose what the single menu bar icon's popup shows.
struct MenuBarManagerView: View {
    @EnvironmentObject var settings: AppSettings
    @ObservedObject private var readout = MenuBarReadout.shared

    private var available: [ToolID] {
        ToolID.allCases.filter { $0.canShowInMenuBar }
    }

    var body: some View {
        Form {
            Section {
                Toggle("Show Little Tools in the menu bar", isOn: $settings.showMenuBarIcon)
            } footer: {
                Text("One icon. Click it to see the tools you turn on below.")
                    .foregroundStyle(.secondary)
            }

            Section {
                Toggle("Chip temperature", isOn: $readout.showChipTemp)
                Toggle("Battery percentage", isOn: $readout.showBattery)
            } header: {
                Text("Next to the Icon")
            } footer: {
                Text("Updated every 5 seconds.").foregroundStyle(.secondary)
            }

            Section("In the Popup") {
                if settings.menuBarTools.isEmpty {
                    Text("Nothing yet. Turn on a tool below.")
                        .foregroundStyle(.secondary)
                }
                ForEach(settings.menuBarTools, id: \.self) { tool in
                        HStack {
                            Label(tool.title, systemImage: tool.symbol)
                            Spacer()
                            Button {
                                move(tool, by: -1)
                            } label: { Image(systemName: "chevron.up") }
                                .buttonStyle(.borderless)
                                .disabled(settings.menuBarTools.first == tool)
                                .accessibilityLabel("Move \(tool.title) up")
                            Button {
                                move(tool, by: 1)
                            } label: { Image(systemName: "chevron.down") }
                                .buttonStyle(.borderless)
                                .disabled(settings.menuBarTools.last == tool)
                                .accessibilityLabel("Move \(tool.title) down")
                            Button {
                                settings.menuBarTools.removeAll { $0 == tool }
                            } label: { Image(systemName: "minus.circle") }
                                .buttonStyle(.borderless)
                                .accessibilityLabel("Remove \(tool.title) from popup")
                        }
                }
            }

            Section("Available Tools") {
                ForEach(available) { tool in
                    Toggle(isOn: Binding(
                        get: { settings.menuBarTools.contains(tool) },
                        set: { on in
                            if on {
                                if !settings.menuBarTools.contains(tool) { settings.menuBarTools.append(tool) }
                            } else {
                                settings.menuBarTools.removeAll { $0 == tool }
                            }
                        }
                    )) {
                        Label(tool.title, systemImage: tool.symbol)
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    private func move(_ tool: ToolID, by delta: Int) {
        guard let i = settings.menuBarTools.firstIndex(of: tool) else { return }
        let j = i + delta
        guard j >= 0, j < settings.menuBarTools.count else { return }
        settings.menuBarTools.swapAt(i, j)
    }
}
