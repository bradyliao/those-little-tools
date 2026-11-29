import SwiftUI
import AppKit
import ApplicationServices
import Carbon

/// Live status of every permission the app uses, in one place (Settings › Permissions).
@MainActor
final class PermissionCenter: ObservableObject {
    static let shared = PermissionCenter()

    enum Status: Equatable { case granted, denied, notAsked, unknown }

    @Published var accessibility: Status = .unknown
    @Published var finderAutomation: Status = .unknown
    @Published var fullDiskAccess: Status = .unknown

    func refresh() {
        accessibility = AXIsProcessTrusted() ? .granted : .denied
        fullDiskAccess = Self.hasFullDiskAccess() ? .granted : .denied
        Task.detached {
            let s = Self.finderStatus(ask: false)
            await MainActor.run { PermissionCenter.shared.finderAutomation = s }
        }
    }

    func askFinder() {
        Task.detached {
            let s = Self.finderStatus(ask: true)
            await MainActor.run { PermissionCenter.shared.finderAutomation = s }
        }
    }

    /// The TCC database can only be opened with Full Disk Access.
    nonisolated static func hasFullDiskAccess() -> Bool {
        let path = NSHomeDirectory() + "/Library/Application Support/com.apple.TCC/TCC.db"
        let fd = open(path, O_RDONLY)
        if fd >= 0 { close(fd); return true }
        return false
    }

    nonisolated static func finderStatus(ask: Bool) -> Status {
        let target = NSAppleEventDescriptor(bundleIdentifier: "com.apple.finder")
        guard let desc = target.aeDesc else { return .unknown }
        let err = AEDeterminePermissionToAutomateTarget(desc, typeWildCard, typeWildCard, ask)
        switch Int(err) {
        case Int(noErr): return .granted
        case Int(errAEEventNotPermitted): return .denied
        case -1744: return .notAsked // errAEEventWouldRequireUserConsent
        default: return .unknown      // e.g. Finder not running
        }
    }

    static func openPane(_ anchor: String) {
        if let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") {
            NSWorkspace.shared.open(u)
        }
    }
}

struct PermissionsSettings: View {
    @ObservedObject private var center = PermissionCenter.shared
    @ObservedObject private var helper = HelperClient.shared

    var body: some View {
        Form {
            Section {
                row("Accessibility", "Shortcuts read selected text; Clipboard pastes; Displays uses the brightness keys.",
                    center.accessibility) {
                    let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
                    _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
                    PermissionCenter.openPane("Privacy_Accessibility")
                }
                row("Automation › Finder", "Open-in-app shortcuts read which files are selected in Finder.",
                    center.finderAutomation) {
                    if center.finderAutomation == .notAsked || center.finderAutomation == .unknown {
                        center.askFinder()
                    } else {
                        PermissionCenter.openPane("Privacy_Automation")
                    }
                }
                row("Full Disk Access", "Disk Space can scan every folder, including Mail and other protected ones.",
                    center.fullDiskAccess) {
                    PermissionCenter.openPane("Privacy_AllFiles")
                }
                LabeledContent {
                    switch helper.state {
                    case .running: statusLabel(.granted)
                    case .outdated: Text("Needs update").foregroundStyle(.orange)
                    case .notInstalled: Text("Not installed").foregroundStyle(.secondary)
                    default: Text("Not responding").foregroundStyle(.orange)
                    }
                } label: {
                    Text("Battery & fan helper")
                    Text("Runs as root so the charge limit and fan control work with the app closed. Install it on the Battery page.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            } footer: {
                Text("After you change a permission in System Settings, come back here; the list updates by itself.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(height: 380)
        .onAppear { center.refresh(); helper.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            center.refresh(); helper.refresh()
        }
    }

    private func row(_ title: String, _ detail: String, _ status: PermissionCenter.Status, action: @escaping () -> Void) -> some View {
        LabeledContent {
            HStack {
                statusLabel(status)
                if status != .granted {
                    Button(status == .notAsked ? "Allow…" : "Open Settings", action: action).controlSize(.small)
                }
            }
        } label: {
            Text(title)
            Text(detail).font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private func statusLabel(_ s: PermissionCenter.Status) -> some View {
        switch s {
        case .granted: Label("Allowed", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
        case .denied: Label("Off", systemImage: "xmark.circle.fill").foregroundStyle(.red)
        case .notAsked: Label("Not asked yet", systemImage: "questionmark.circle").foregroundStyle(.secondary)
        case .unknown: Label("Unknown", systemImage: "questionmark.circle").foregroundStyle(.secondary)
        }
    }
}
