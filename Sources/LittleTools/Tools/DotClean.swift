import SwiftUI
import AppKit

struct ExternalVolume: Identifiable, Equatable {
    var id: String { url.path }
    let url: URL
    let name: String
    let format: String
    let total: Int64
    let free: Int64
}

/// Runs the built-in /usr/sbin/dot_clean on external drives.
@MainActor
final class DotCleaner: ObservableObject {
    static let shared = DotCleaner()

    @Published var volumes: [ExternalVolume] = []
    @Published var running: String?
    @Published var removeDSStore = true
    @Published var ejectAfter = false
    @Published var results: [String: (InlineMessage.Kind, String)] = [:]

    private var observers: [NSObjectProtocol] = []

    private init() {
        refresh()
        let nc = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification, NSWorkspace.didRenameVolumeNotification] {
            observers.append(nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.refresh() }
            })
        }
    }

    func refresh() {
        let keys: [URLResourceKey] = [.volumeNameKey, .volumeIsInternalKey, .volumeIsRootFileSystemKey,
                                      .volumeLocalizedFormatDescriptionKey, .volumeTotalCapacityKey,
                                      .volumeAvailableCapacityKey, .volumeIsBrowsableKey, .volumeIsReadOnlyKey]
        let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) ?? []
        volumes = urls.compactMap { url in
            guard let v = try? url.resourceValues(forKeys: Set(keys)) else { return nil }
            if v.volumeIsRootFileSystem == true || v.volumeIsInternal == true { return nil }
            if v.volumeIsBrowsable == false { return nil }
            // Read-only volumes can't be cleaned (this also hides macOS's own Cryptex volumes).
            if v.volumeIsReadOnly == true { return nil }
            guard url.path.hasPrefix("/Volumes/") else { return nil }
            return ExternalVolume(url: url, name: v.volumeName ?? url.lastPathComponent,
                                  format: v.volumeLocalizedFormatDescription ?? "",
                                  total: Int64(v.volumeTotalCapacity ?? 0),
                                  free: Int64(v.volumeAvailableCapacity ?? 0))
        }
    }

    func clean(_ vol: ExternalVolume) {
        guard running == nil else { return }
        running = vol.id
        results[vol.id] = nil
        let removeDS = removeDSStore
        let eject = ejectAfter
        Task {
            // -m: always delete ._ files after merging their data back.
            let r = await Shell.run("/usr/sbin/dot_clean", ["-m", vol.url.path])
            var dsCount = 0
            if removeDS {
                dsCount = await Task.detached { Self.deleteDSStore(in: vol.url) }.value
            }
            var kind: InlineMessage.Kind = r.ok ? .success : .error
            var text: String
            if r.ok {
                text = "Cleaned ._ files" + (removeDS ? " and \(dsCount) .DS_Store file\(dsCount == 1 ? "" : "s")" : "") + "."
            } else {
                text = "dot_clean failed: " + (r.stderr.isEmpty ? "exit \(r.status)" : r.stderr.trimmingCharacters(in: .whitespacesAndNewlines))
            }
            if r.ok && eject {
                do {
                    try NSWorkspace.shared.unmountAndEjectDevice(at: vol.url)
                    text += " Ejected."
                } catch {
                    kind = .warning
                    text += " Couldn't eject: \(error.localizedDescription)"
                }
            }
            results[vol.id] = (kind, text)
            running = nil
            refresh()
        }
    }

    nonisolated static func deleteDSStore(in root: URL) -> Int {
        var count = 0
        let fm = FileManager.default
        guard let e = fm.enumerator(at: root, includingPropertiesForKeys: nil, options: [.skipsPackageDescendants]) else { return 0 }
        for case let url as URL in e {
            let name = url.lastPathComponent
            // Leave the system folders on the drive alone.
            if name == ".Spotlight-V100" || name == ".fseventsd" || name == ".Trashes" || name == ".TemporaryItems" {
                e.skipDescendants()
                continue
            }
            if name == ".DS_Store", (try? fm.removeItem(at: url)) != nil { count += 1 }
        }
        return count
    }
}

struct DotCleanView: View {
    @StateObject private var model = DotCleaner.shared
    @StateObject private var confirm = ViewState<ExternalVolume?>(nil)

    var body: some View {
        Form {
            Section {
                Toggle("Also remove .DS_Store files", isOn: $model.removeDSStore)
                Toggle("Eject the drive when done", isOn: $model.ejectAfter)
            } footer: {
                Text("dot_clean merges the hidden “._” files macOS writes on non-Mac drives (exFAT, FAT32, NTFS, network shares) back into each file, then deletes them.")
                    .foregroundStyle(.secondary)
            }

            Section("External Drives") {
                if model.volumes.isEmpty {
                    Text("No external drives connected.").foregroundStyle(.secondary)
                }
                ForEach(model.volumes) { vol in
                    VolumeRow(vol: vol, model: model) { confirm.value = vol }
                }
            }
        }
        .formStyle(.grouped)
        .toolbar {
            Button { model.refresh() } label: { Label("Refresh", systemImage: "arrow.clockwise") }
        }
        .confirmationDialog("Clean “\(confirm.value?.name ?? "")”?",
                            isPresented: Binding(get: { confirm.value != nil }, set: { if !$0 { confirm.value = nil } }),
                            presenting: confirm.value) { vol in
            Button("Clean") { model.clean(vol) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text(model.removeDSStore
                 ? "Removes ._ and .DS_Store files from the whole drive. Finder folder view settings on this drive reset."
                 : "Removes ._ files from the whole drive.")
        }
    }
}

/// One external drive on the Clean Drives page.
struct VolumeRow: View {
    let vol: ExternalVolume
    @ObservedObject var model: DotCleaner
    let onClean: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Image(systemName: "externaldrive.fill")
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                VStack(alignment: .leading) {
                    Text(vol.name)
                    Text(detail).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                status
            }
            if let r = model.results[vol.id] { InlineMessage(kind: r.0, text: r.1) }
        }
    }

    private var detail: String {
        let free = Fmt.bytes(vol.free)
        let total = Fmt.bytes(vol.total)
        return "\(vol.format) · \(free) free of \(total)"
    }

    @ViewBuilder private var status: some View {
        let isRunning: Bool = model.running == vol.id
        if isRunning {
            ProgressView().controlSize(.small)
            Text("Cleaning…").foregroundStyle(.secondary)
        } else {
            Button("Clean…", action: onClean)
                .disabled(model.running != nil)
        }
    }
}

struct DotCleanCompact: View {
    @ObservedObject private var model = DotCleaner.shared

    var body: some View {
        if model.volumes.isEmpty {
            Text("No external drives.").foregroundStyle(.secondary).font(.callout)
        }
        ForEach(model.volumes) { vol in
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(vol.name).lineLimit(1)
                    Spacer()
                    if model.running == vol.id {
                        ProgressView().controlSize(.small)
                    } else {
                        Button("Clean") { model.clean(vol) }
                            .controlSize(.small)
                            .disabled(model.running != nil)
                            .help("Run dot_clean on \(vol.name) with the options from the Clean Drives page")
                    }
                }
                if let r = model.results[vol.id] { InlineMessage(kind: r.0, text: r.1).font(.caption) }
            }
        }
    }
}
