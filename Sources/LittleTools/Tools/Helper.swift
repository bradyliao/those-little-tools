import SwiftUI
import Shared

/// Talks to the root helper that writes fan speeds and charging state.
@MainActor
final class HelperClient: ObservableObject {
    static let shared = HelperClient()

    enum State: Equatable { case unknown, notInstalled, notResponding, running, outdated }

    @Published var state: State = FileManager.default.fileExists(atPath: HelperInfo.installedBinary) ? .unknown : .notInstalled
    @Published var status: HelperStatus?
    @Published var lastError: String?
    @Published var installing = false

    private var timer: Timer?
    private var watchers = 0

    /// Pages call this on appear/disappear so we only poll while someone is looking.
    func watch(_ on: Bool) {
        watchers += on ? 1 : -1
        if watchers > 0, timer == nil {
            refresh()
            timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { _ in
                Task { @MainActor in HelperClient.shared.refresh() }
            }
        } else if watchers <= 0 {
            watchers = 0
            timer?.invalidate()
            timer = nil
        }
    }

    func refresh() {
        Task { _ = await send(HelperRequest(cmd: .status)) }
    }

    /// Sends a request; updates `status` and `state`. Returns the response on success.
    @discardableResult
    func send(_ req: HelperRequest) async -> HelperResponse? {
        let result: Result<HelperResponse, Error> = await Task.detached { () -> Result<HelperResponse, Error> in
            do { return .success(try UnixSocket.send(req, to: HelperInfo.socketPath, as: HelperResponse.self)) }
            catch { return .failure(error) }
        }.value
        switch result {
        case .success(let resp):
            if let s = resp.status {
                status = s
                state = s.version < HelperInfo.version ? .outdated : .running
            }
            lastError = resp.ok ? nil : resp.message
            return resp
        case .failure(let err):
            status = nil
            let installed = FileManager.default.fileExists(atPath: HelperInfo.installedBinary)
            state = installed ? .notResponding : .notInstalled
            if req.cmd != .status { lastError = err.localizedDescription }
            return nil
        }
    }

    // MARK: Install

    private var bundledHelper: String {
        Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/LittleToolsHelper").path
    }

    private var bundledScript: String {
        Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/helper.sh").path
    }

    func install() {
        guard FileManager.default.fileExists(atPath: bundledHelper),
              FileManager.default.fileExists(atPath: bundledScript) else {
            lastError = "The helper isn't inside the app. Build the app with scripts/build.sh."
            return
        }
        run("/bin/sh \(Shell.quote(bundledScript)) install \(Shell.quote(bundledHelper))")
    }

    func uninstall() {
        guard FileManager.default.fileExists(atPath: bundledScript) else {
            lastError = "helper.sh is missing from the app bundle."
            return
        }
        run("/bin/sh \(Shell.quote(bundledScript)) uninstall")
    }

    private func run(_ cmd: String) {
        installing = true
        Task {
            let r = await Shell.runAsAdmin(cmd)
            installing = false
            if !r.ok && r.status != -128 { // -128 = user cancelled the password prompt
                lastError = r.stderr
            } else {
                lastError = nil
            }
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            refresh()
        }
    }
}

/// Card shown on pages that need the helper.
struct HelperCard: View {
    @ObservedObject var helper = HelperClient.shared
    let purpose: String

    var body: some View {
        Section {
            switch helper.state {
            case .running:
                LabeledContent("Helper") {
                    Label("Running", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                }
            case .unknown:
                LabeledContent("Helper") { ProgressView().controlSize(.small) }
            case .notInstalled, .notResponding, .outdated:
                VStack(alignment: .leading, spacing: 8) {
                    Text(title).font(.headline)
                    Text(purpose).foregroundStyle(.secondary)
                    HStack {
                        Button(helper.state == .notInstalled ? "Install Helper…" : "Reinstall Helper…") { helper.install() }
                            .buttonStyle(.borderedProminent)
                            .disabled(helper.installing)
                        if helper.installing { ProgressView().controlSize(.small) }
                    }
                }
            }
            if let e = helper.lastError { InlineMessage(kind: .error, text: e) }
        } footer: {
            if helper.state == .running {
                Button("Uninstall Helper…") { helper.uninstall() }
                    .buttonStyle(.link)
                    .disabled(helper.installing)
            }
        }
    }

    private var title: String {
        switch helper.state {
        case .notResponding: return "The helper isn't responding"
        case .outdated: return "The helper needs an update"
        default: return "Install the helper"
        }
    }
}
