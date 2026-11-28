import SwiftUI
import AppKit

// MARK: - Tree

final class DiskNode: Identifiable {
    let id = UUID()
    let url: URL
    let name: String
    let isDirectory: Bool
    var size: Int64
    var children: [DiskNode]
    weak var parent: DiskNode?

    init(url: URL, name: String, isDirectory: Bool, size: Int64, children: [DiskNode] = []) {
        self.url = url
        self.name = name
        self.isDirectory = isDirectory
        self.size = size
        self.children = children
    }

    var path: [DiskNode] {
        var out: [DiskNode] = [self]
        var p = parent
        while let n = p { out.insert(n, at: 0); p = n.parent }
        return out
    }
}

/// Thread-safe progress shared between the scan and the UI.
final class ScanProgress: @unchecked Sendable {
    private let lock = NSLock()
    private var _files = 0
    private var _bytes: Int64 = 0
    private var _current = ""
    private var _cancelled = false
    private var _unreadable = 0

    func add(bytes: Int64, path: String) {
        lock.lock(); _files += 1; _bytes += bytes
        if _files % 500 == 0 { _current = path }
        lock.unlock()
    }
    func unreadable() { lock.lock(); _unreadable += 1; lock.unlock() }
    func cancel() { lock.lock(); _cancelled = true; lock.unlock() }
    var cancelled: Bool { lock.lock(); defer { lock.unlock() }; return _cancelled }
    var snapshot: (files: Int, bytes: Int64, current: String, unreadable: Int) {
        lock.lock(); defer { lock.unlock() }
        return (_files, _bytes, _current, _unreadable)
    }
}

enum DiskScanner {
    static let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey, .totalFileAllocatedSizeKey, .fileAllocatedSizeKey]
    /// Paths skipped when scanning the startup disk: other volumes and the system's own mounts.
    static let skipFromRoot: Set<String> = ["/Volumes", "/System/Volumes", "/dev", "/private/var/vm/sleepimage"]

    static func scan(_ url: URL, progress: ScanProgress) -> DiskNode {
        let fromRoot = url.path == "/"
        return scanDir(url, name: url.lastPathComponent.isEmpty ? url.path : url.lastPathComponent,
                       fromRoot: fromRoot, progress: progress)
    }

    private static func scanDir(_ url: URL, name: String, fromRoot: Bool, progress: ScanProgress) -> DiskNode {
        let node = DiskNode(url: url, name: name, isDirectory: true, size: 0)
        guard !progress.cancelled else { return node }
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: keys, options: []) else {
            progress.unreadable()
            return node
        }
        var total: Int64 = 0
        var kids: [DiskNode] = []
        kids.reserveCapacity(items.count)
        for item in items {
            if fromRoot && skipFromRoot.contains(item.path) { continue }
            let v = try? item.resourceValues(forKeys: Set(keys))
            if v?.isSymbolicLink == true { continue }
            if v?.isDirectory == true {
                let child = scanDir(item, name: item.lastPathComponent, fromRoot: fromRoot, progress: progress)
                child.parent = node
                total += child.size
                kids.append(child)
            } else {
                let size = Int64(v?.totalFileAllocatedSize ?? v?.fileAllocatedSize ?? 0)
                progress.add(bytes: size, path: item.path)
                total += size
                kids.append(DiskNode(url: item, name: item.lastPathComponent, isDirectory: false, size: size))
            }
        }
        for k in kids { k.parent = node }
        node.children = kids.sorted { $0.size > $1.size }
        node.size = total
        return node
    }
}

struct DiskVolume: Identifiable, Hashable {
    var id: String { url.path }
    let url: URL
    let name: String
    let total: Int64
    let free: Int64

    static func all() -> [DiskVolume] {
        let keys: [URLResourceKey] = [.volumeNameKey, .volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey]
        let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) ?? []
        return urls.compactMap { u in
            guard let v = try? u.resourceValues(forKeys: Set(keys)), let total = v.volumeTotalCapacity, total > 0 else { return nil }
            let free = v.volumeAvailableCapacityForImportantUsage ?? Int64(v.volumeAvailableCapacity ?? 0)
            return DiskVolume(url: u, name: v.volumeName ?? u.path, total: Int64(total), free: free)
        }
    }
}

@MainActor
final class DiskModel: ObservableObject {
    static let shared = DiskModel()

    @Published var root: DiskNode?
    @Published var current: DiskNode?
    @Published var scanning = false
    @Published var progressText = ""
    @Published var unreadable = 0
    @Published var volumes: [DiskVolume] = DiskVolume.all()
    @Published var message: (InlineMessage.Kind, String)?

    private var progress: ScanProgress?
    private var timer: Timer?

    func refreshVolumes() { volumes = DiskVolume.all() }

    func chooseFolder() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.prompt = "Scan"
        if p.runModal() == .OK, let u = p.url { scan(u) }
    }

    func scan(_ url: URL) {
        cancel()
        let prog = ScanProgress()
        progress = prog
        scanning = true
        root = nil
        current = nil
        message = nil
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { _ in
            Task { @MainActor in
                let s = prog.snapshot
                DiskModel.shared.progressText = "\(s.files.formatted()) files · \(Fmt.bytes(s.bytes))"
            }
        }
        Task.detached(priority: .userInitiated) {
            let tree = DiskScanner.scan(url, progress: prog)
            let s = prog.snapshot
            await MainActor.run {
                let m = DiskModel.shared
                guard m.progress === prog else { return }
                m.timer?.invalidate()
                m.scanning = false
                if prog.cancelled { return }
                m.root = tree
                m.current = tree
                m.unreadable = s.unreadable
            }
        }
    }

    func cancel() {
        progress?.cancel()
        timer?.invalidate()
        scanning = false
    }

    func moveToTrash(_ node: DiskNode) {
        do {
            try FileManager.default.trashItem(at: node.url, resultingItemURL: nil)
            if let parent = node.parent {
                parent.children.removeAll { $0 === node }
                var p: DiskNode? = parent
                while let n = p { n.size -= node.size; p = n.parent }
            }
            message = (.success, "Moved “\(node.name)” to the Trash (\(Fmt.bytes(node.size))).")
            objectWillChange.send()
            refreshVolumes()
        } catch {
            message = (.error, "Couldn't move “\(node.name)” to the Trash: \(error.localizedDescription)")
        }
    }
}

// MARK: - Sunburst

struct SunburstSegment {
    let node: DiskNode
    let depth: Int        // 1 = first ring
    let start: Double     // radians
    let end: Double
    let hue: Double
}

enum Sunburst {
    static let maxDepth = 4
    static let minAngle = 0.004

    static func segments(for center: DiskNode) -> [SunburstSegment] {
        var out: [SunburstSegment] = []
        guard center.size > 0 else { return out }
        func walk(_ node: DiskNode, depth: Int, start: Double, span: Double, hue: Double?) {
            guard depth <= maxDepth, node.size > 0 else { return }
            var a = start
            for (i, child) in node.children.enumerated() {
                let s = span * Double(child.size) / Double(node.size)
                if s < minAngle { break } // children are sorted by size
                let h = hue ?? Double(i % 12) / 12.0
                out.append(SunburstSegment(node: child, depth: depth, start: a, end: a + s, hue: h))
                if child.isDirectory { walk(child, depth: depth + 1, start: a, span: s, hue: h) }
                a += s
            }
        }
        walk(center, depth: 1, start: -Double.pi / 2, span: 2 * Double.pi, hue: nil)
        return out
    }
}

struct SunburstView: View {
    let center: DiskNode
    @Binding var hovered: DiskNode?
    var onSelect: (DiskNode) -> Void
    var onUp: () -> Void

    var body: some View {
        GeometryReader { geo in
            let size = min(geo.size.width, geo.size.height)
            let radius = size / 2
            let ring = radius / CGFloat(Sunburst.maxDepth + 1)
            let segs = Sunburst.segments(for: center)
            let mid = CGPoint(x: geo.size.width / 2, y: geo.size.height / 2)

            ZStack {
                Canvas { ctx, _ in
                    for s in segs {
                        let inner = ring * CGFloat(s.depth)
                        let outer = inner + ring - 1
                        var p = Path()
                        p.addArc(center: mid, radius: outer, startAngle: .radians(s.start), endAngle: .radians(s.end), clockwise: false)
                        p.addArc(center: mid, radius: inner, startAngle: .radians(s.end), endAngle: .radians(s.start), clockwise: true)
                        p.closeSubpath()
                        let isHover = hovered === s.node
                        let brightness = 0.92 - Double(s.depth) * 0.1
                        let color = s.node.isDirectory
                            ? Color(hue: s.hue, saturation: 0.55, brightness: brightness)
                            : Color(hue: s.hue, saturation: 0.18, brightness: brightness)
                        ctx.fill(p, with: .color(isHover ? color.opacity(0.65) : color))
                        ctx.stroke(p, with: .color(Color(nsColor: .windowBackgroundColor)), lineWidth: 0.75)
                    }
                    let c = Path(ellipseIn: CGRect(x: mid.x - ring + 1, y: mid.y - ring + 1, width: ring * 2 - 2, height: ring * 2 - 2))
                    ctx.fill(c, with: .color(Color(nsColor: .controlBackgroundColor)))
                }
                VStack(spacing: 2) {
                    Text((hovered ?? center).name)
                        .font(.headline)
                        .lineLimit(2)
                        .multilineTextAlignment(.center)
                    Text(Fmt.bytes((hovered ?? center).size))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                    if hovered == nil && center.parent != nil {
                        Text("Click to go up").font(.caption).foregroundStyle(.tertiary)
                    }
                }
                .frame(width: ring * 1.8)
                .allowsHitTesting(false)
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let pt): hovered = hit(pt, mid: mid, ring: ring, segs: segs)
                case .ended: hovered = nil
                }
            }
            .onTapGesture(coordinateSpace: .local) { pt in
                let dx = pt.x - mid.x, dy = pt.y - mid.y
                if sqrt(dx * dx + dy * dy) < ring {
                    onUp()
                } else if let n = hit(pt, mid: mid, ring: ring, segs: segs) {
                    onSelect(n)
                }
            }
            .accessibilityElement()
            .accessibilityLabel("Disk usage chart for \(center.name), \(Fmt.bytes(center.size)). The list beside it has the same items.")
        }
    }

    private func hit(_ pt: CGPoint, mid: CGPoint, ring: CGFloat, segs: [SunburstSegment]) -> DiskNode? {
        let dx = Double(pt.x - mid.x), dy = Double(pt.y - mid.y)
        let r = sqrt(dx * dx + dy * dy)
        let depth = Int(r / Double(ring))
        guard depth >= 1 else { return nil }
        var angle = atan2(dy, dx)
        if angle < -Double.pi / 2 { angle += 2 * Double.pi }
        return segs.first { $0.depth == depth && angle >= $0.start && angle < $0.end }?.node
    }
}

// MARK: - Views

struct DiskSpaceView: View {
    @ObservedObject private var model = DiskModel.shared
    @StateObject private var hovered = ViewState<DiskNode?>(nil)
    @StateObject private var trashTarget = ViewState<DiskNode?>(nil)

    var body: some View {
        Group {
            if model.scanning {
                VStack(spacing: 12) {
                    ProgressView()
                    Text("Scanning…").font(.headline)
                    Text(model.progressText).monospacedDigit().foregroundStyle(.secondary)
                    Button("Stop") { model.cancel() }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let current = model.current {
                VStack(spacing: 0) {
                    breadcrumb(current)
                    Divider()
                    HSplitView {
                        SunburstView(center: current, hovered: $hovered.value,
                                     onSelect: { n in
                                         if n.isDirectory { model.current = n } else { NSWorkspace.shared.activateFileViewerSelecting([n.url]) }
                                     },
                                     onUp: { if let p = current.parent { model.current = p } })
                            .padding()
                            .frame(minWidth: 320)
                        childList(current).frame(minWidth: 260, idealWidth: 320)
                    }
                }
            } else {
                volumePicker
            }
        }
        .toolbar {
            ToolbarItemGroup {
                if model.root != nil {
                    Button { model.root = nil; model.current = nil; model.refreshVolumes() } label: {
                        Label("All Disks", systemImage: "internaldrive")
                    }
                    Button { if let r = model.root { model.scan(r.url) } } label: {
                        Label("Scan Again", systemImage: "arrow.clockwise")
                    }
                    .disabled(model.scanning)
                }
                Button { model.chooseFolder() } label: { Label("Scan Folder…", systemImage: "folder") }
                    .disabled(model.scanning)
            }
        }
        .confirmationDialog("Move “\(trashTarget.value?.name ?? "")” to the Trash?",
                            isPresented: Binding(get: { trashTarget.value != nil }, set: { if !$0 { trashTarget.value = nil } }),
                            presenting: trashTarget.value) { n in
            Button("Move to Trash", role: .destructive) { model.moveToTrash(n) }
            Button("Cancel", role: .cancel) {}
        } message: { n in
            Text("\(Fmt.bytes(n.size)). You can put it back from the Trash.")
        }
    }

    private var volumePicker: some View {
        Form {
            Section("Disks") {
                ForEach(model.volumes) { v in
                    HStack(spacing: 12) {
                        Image(systemName: v.url.path == "/" ? "internaldrive" : "externaldrive")
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(v.name)
                            ProgressView(value: Double(v.total - v.free), total: Double(v.total))
                                .accessibilityLabel("\(v.name) used space")
                            Text("\(Fmt.bytes(v.free)) free of \(Fmt.bytes(v.total))")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Button("Scan") { model.scan(v.url) }
                    }
                    .padding(.vertical, 2)
                }
            }
            Section {
                InlineMessage(kind: .info, text: "To see everything, give Little Tools Full Disk Access. Without it, some folders are skipped.")
                Button("Open Full Disk Access Settings") {
                    if let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
                        NSWorkspace.shared.open(u)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .onAppear { model.refreshVolumes() }
    }

    private func breadcrumb(_ node: DiskNode) -> some View {
        HStack(spacing: 4) {
            ForEach(node.path) { n in
                if n !== node.path.first { Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary) }
                Button(n.name) { model.current = n }
                    .buttonStyle(.link)
                    .disabled(n === node)
            }
            Spacer()
            if model.unreadable > 0 {
                Text("\(model.unreadable) folders couldn't be read")
                    .font(.caption).foregroundStyle(.secondary)
                    .help("Give Little Tools Full Disk Access to include them")
            }
        }
        .lineLimit(1)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    private func childList(_ node: DiskNode) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if let m = model.message {
                InlineMessage(kind: m.0, text: m.1).padding(8)
                Divider()
            }
            List(node.children.prefix(300)) { child in
                HStack {
                    Image(systemName: child.isDirectory ? "folder" : "doc")
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(child.name).lineLimit(1).truncationMode(.middle)
                        ProgressView(value: Double(child.size), total: Double(max(node.size, 1)))
                            .controlSize(.small)
                            .accessibilityHidden(true)
                    }
                    Text(Fmt.bytes(child.size)).monospacedDigit().foregroundStyle(.secondary)
                        .frame(minWidth: 70, alignment: .trailing)
                }
                .contentShape(Rectangle())
                .onTapGesture(count: 2) { if child.isDirectory { model.current = child } }
                .onHover { inside in hovered.value = inside ? child : nil }
                .contextMenu {
                    if child.isDirectory { Button("Open") { model.current = child } }
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([child.url]) }
                    Divider()
                    Button("Move to Trash…", role: .destructive) { trashTarget.value = child }
                }
            }
        }
    }
}

struct DiskCompact: View {
    @StateObject private var volumes = ViewState<[DiskVolume]>(DiskVolume.all())

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(volumes.value) { v in
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text(v.name).lineLimit(1)
                        Spacer()
                        Text("\(Fmt.bytes(v.free)) free").foregroundStyle(.secondary).monospacedDigit()
                    }
                    ProgressView(value: Double(v.total - v.free), total: Double(v.total))
                        .accessibilityLabel("\(v.name) used space")
                }
            }
        }
        .onAppear { volumes.value = DiskVolume.all() }
    }
}
