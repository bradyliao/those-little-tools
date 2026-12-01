import SwiftUI
import AppKit
import CSupport
import UniformTypeIdentifiers

// MARK: - Tree

/// One file or folder in a scan. Kept small: a scan can hold millions of these.
final class DiskNode: Identifiable {
    let name: String
    let isDirectory: Bool
    var size: Int64
    /// "N smaller files": all files below `DiskScanner.smallFile` in one folder, as one entry.
    var smallFileCount = 0
    var isAggregate: Bool { smallFileCount > 0 }
    var children: [DiskNode] = []
    /// Not `weak`: weak references cost an extra allocation per node. The tree is
    /// owned from the root, and DiskModel keeps a replaced tree alive one scan longer
    /// (see `retired`), so a parent always outlives the nodes the views still hold.
    unowned(unsafe) var parent: DiskNode?
    /// Full path, set on the root node only.
    private let rootPath: String?

    init(name: String, isDirectory: Bool, size: Int64, rootPath: String? = nil) {
        self.name = name
        self.isDirectory = isDirectory
        self.size = size
        self.rootPath = rootPath
    }

    var filePath: String {
        if isAggregate, let parent { return parent.filePath }
        if let parent { return (parent.filePath as NSString).appendingPathComponent(name) }
        return rootPath ?? name
    }

    var url: URL { URL(fileURLWithPath: filePath, isDirectory: isDirectory) }

    var path: [DiskNode] {
        var out: [DiskNode] = [self]
        var p = parent
        while let n = p { out.insert(n, at: 0); p = n.parent }
        return out
    }
}

/// Thread-safe progress shared between the scan and the UI. Updated once per folder.
final class ScanProgress: @unchecked Sendable {
    private let lock = NSLock()
    private var _files = 0
    private var _bytes: Int64 = 0
    private var _cancelled = false
    private var _unreadable = 0

    func add(files: Int, bytes: Int64) {
        lock.lock(); _files += files; _bytes += bytes; lock.unlock()
    }
    func unreadable() { lock.lock(); _unreadable += 1; lock.unlock() }
    func cancel() { lock.lock(); _cancelled = true; lock.unlock() }
    var cancelled: Bool { lock.lock(); defer { lock.unlock() }; return _cancelled }
    var snapshot: (files: Int, bytes: Int64, unreadable: Int) {
        lock.lock(); defer { lock.unlock() }
        return (_files, _bytes, _unreadable)
    }
}

/// Scans a folder tree with getattrlistbulk on several threads at once.
enum DiskScanner {
    /// Paths skipped when scanning the startup disk: other volumes and the system's own mounts.
    /// Files smaller than this are grouped per folder instead of getting their own entry.
    /// Most files are small, so this saves most of the work and memory (DaisyDisk does the same).
    static let smallFile: Int64 = 1 << 20 // 1 MB

    static let skipFromRoot: Set<String> = ["/Volumes", "/System/Volumes", "/dev", "/private/var/vm/sleepimage"]

    /// Collects one folder's entries (filled by the C callback).
    private final class Collector {
        let dir: DiskNode
        let dirPath: String
        let fromRoot: Bool
        var files = 0
        var bytes: Int64 = 0
        var smallCount = 0
        var smallBytes: Int64 = 0
        var subdirs: [(DiskNode, String)] = []
        var hardLinked: [(UInt64, DiskNode)] = []
        init(dir: DiskNode, dirPath: String, fromRoot: Bool) {
            self.dir = dir; self.dirPath = dirPath; self.fromRoot = fromRoot
        }
    }

    /// Folders waiting to be read, shared by the worker threads.
    private final class WorkQueue: @unchecked Sendable {
        let cond = NSCondition()
        var pending: [(DiskNode, String)] = []
        var busy = 0
        /// Files with more than one hard link are counted once.
        var seenLinks = Set<UInt64>()
    }

    static func scan(_ url: URL, progress: ScanProgress) -> DiskNode {
        let rootPath = url.path
        let name = url.lastPathComponent.isEmpty || rootPath == "/" ? (volumeName(url) ?? rootPath) : url.lastPathComponent
        let root = DiskNode(name: name, isDirectory: true, size: 0, rootPath: rootPath)
        let fromRoot = rootPath == "/"
        let q = WorkQueue()
        q.pending = [(root, rootPath)]

        let threads = max(4, ProcessInfo.processInfo.activeProcessorCount)
        DispatchQueue.concurrentPerform(iterations: threads) { _ in
            worker(q, fromRoot: fromRoot, progress: progress)
        }
        if !progress.cancelled { finish(root) }
        return root
    }

    private static func volumeName(_ url: URL) -> String? {
        try? url.resourceValues(forKeys: [.volumeNameKey]).volumeName
    }

    private static func worker(_ q: WorkQueue, fromRoot: Bool, progress: ScanProgress) {
        let bufSize = 256 * 1024
        let buf = UnsafeMutableRawPointer.allocate(byteCount: bufSize, alignment: 16)
        defer { buf.deallocate() }
        while true {
            q.cond.lock()
            while q.pending.isEmpty && q.busy > 0 { q.cond.wait() }
            guard let (dir, dirPath) = q.pending.popLast(), !progress.cancelled else {
                q.cond.broadcast()
                q.cond.unlock()
                return
            }
            q.busy += 1
            q.cond.unlock()

            let c = Collector(dir: dir, dirPath: dirPath, fromRoot: fromRoot)
            let ctx = Unmanaged.passUnretained(c).toOpaque()
            let err = dirPath.withCString { lt_read_dir($0, ctx, entryCallback, buf, bufSize) }
            if err != 0 && dir.children.isEmpty && c.smallCount == 0 { progress.unreadable() }
            if c.smallCount > 0 {
                let agg = DiskNode(name: c.smallCount == 1 ? "1 smaller file" : "\(c.smallCount.formatted()) smaller files",
                                   isDirectory: false, size: c.smallBytes)
                agg.smallFileCount = c.smallCount
                agg.parent = dir
                dir.children.append(agg)
            }

            q.cond.lock()
            // Hard links: keep the size on the first copy seen, zero the rest.
            for (id, node) in c.hardLinked {
                if !q.seenLinks.insert(id).inserted { c.bytes -= node.size; node.size = 0 }
            }
            q.pending.append(contentsOf: c.subdirs)
            q.busy -= 1
            q.cond.broadcast()
            q.cond.unlock()
            progress.add(files: c.files, bytes: c.bytes)
        }
    }

    private static let entryCallback: lt_dirent_cb = { ctx, cName, kind, mountPoint, alloc, fileID, links in
        guard let ctx, let cName else { return }
        let c = Unmanaged<Collector>.fromOpaque(ctx).takeUnretainedValue()
        if kind == Int32(LT_KIND_LINK) { return }
        if kind == Int32(LT_KIND_DIR) {
            let name = String(cString: cName)
            if mountPoint != 0 { return } // another volume mounted inside this one
            let path = c.dirPath == "/" ? "/" + name : c.dirPath + "/" + name
            if c.fromRoot && skipFromRoot.contains(path) { return }
            let node = DiskNode(name: name, isDirectory: true, size: 0)
            node.parent = c.dir
            c.dir.children.append(node)
            c.subdirs.append((node, path))
        } else {
            c.files += 1
            if alloc < smallFile && links <= 1 {
                c.smallCount += 1
                c.smallBytes += alloc
                c.bytes += alloc
                return
            }
            let name = String(cString: cName)
            if c.fromRoot && c.dirPath == "/private/var/vm" && name == "sleepimage" { c.files -= 1; return }
            let node = DiskNode(name: name, isDirectory: false, size: alloc)
            node.parent = c.dir
            c.dir.children.append(node)
            c.bytes += alloc
            if links > 1 { c.hardLinked.append((fileID, node)) }
        }
    }

    /// Adds up folder sizes and sorts children, largest first.
    private static func finish(_ node: DiskNode) {
        var total: Int64 = 0
        for child in node.children {
            if child.isDirectory { finish(child) }
            total += child.size
        }
        node.children.sort { $0.size > $1.size }
        node.size = total
    }
}

struct DiskVolume: Identifiable, Hashable {
    var id: String { url.path }
    let url: URL
    let name: String
    let total: Int64
    let free: Int64

    static func all() -> [DiskVolume] {
        let keys: [URLResourceKey] = [.volumeNameKey, .volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey, .volumeIsReadOnlyKey]
        let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) ?? []
        return urls.compactMap { u in
            guard let v = try? u.resourceValues(forKeys: Set(keys)), let total = v.volumeTotalCapacity, total > 0 else { return nil }
            // Hide macOS's small read-only system volumes (Cryptexes) that show up as mounted disks.
            let name = v.volumeName ?? u.lastPathComponent
            if name.contains("Cryptex") || (v.volumeIsReadOnly == true && total < 1_000_000_000) { return nil }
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
    /// The previous tree, kept alive one scan longer (nodes hold unowned parents).
    private var retired: DiskNode?
    @Published var lastScanSeconds: Double?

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
        collected = []
        if let r = root { retired = r }
        root = nil
        current = nil
        message = nil
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { _ in
            Task { @MainActor in
                let s = prog.snapshot
                DiskModel.shared.progressText = "\(s.files.formatted()) files · \(Fmt.bytes(s.bytes))"
            }
        }
        let started = Date()
        Task.detached(priority: .userInitiated) {
            let tree = DiskScanner.scan(url, progress: prog)
            let seconds = Date().timeIntervalSince(started)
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
                m.lastScanSeconds = seconds
                m.progressText = "\(s.files.formatted()) files · \(Fmt.bytes(s.bytes))"
            }
        }
    }

    func showAllDisks() {
        collected = []
        retired = root
        root = nil
        current = nil
        refreshVolumes()
    }

    func cancel() {
        progress?.cancel()
        timer?.invalidate()
        scanning = false
    }

    // MARK: Collector (DaisyDisk-style staging area)

    @Published var collected: [DiskNode] = []
    var collectedSize: Int64 { collected.reduce(0) { $0 + $1.size } }

    /// Adds an item unless it, or a folder it's in, is already collected.
    /// Collecting a folder drops anything collected inside it.
    func collect(_ node: DiskNode) {
        guard !node.isAggregate, node.parent != nil else { return }
        if node.path.contains(where: { n in collected.contains { $0 === n } }) { return }
        collected.removeAll { c in c.path.contains { $0 === node } }
        collected.append(node)
    }

    /// Adds files dropped from Finder (or the list) if they're inside the scanned tree.
    func collect(urls: [URL]) {
        guard let root else { return }
        for u in urls {
            if let n = find(u.standardizedFileURL.path, in: root) { collect(n) }
        }
    }

    private func find(_ path: String, in root: DiskNode) -> DiskNode? {
        let rootPath = root.filePath
        guard path.hasPrefix(rootPath) else { return nil }
        var node = root
        let rest = path.dropFirst(rootPath.count).split(separator: "/")
        for part in rest {
            guard let next = node.children.first(where: { $0.name == part }) else { return nil }
            node = next
        }
        return node === root ? nil : node
    }

    func uncollect(_ node: DiskNode) { collected.removeAll { $0 === node } }

    func trashCollected() {
        let items = collected
        collected = []
        var failed: [String] = []
        var freed: Int64 = 0
        for n in items {
            do {
                try FileManager.default.trashItem(at: n.url, resultingItemURL: nil)
                freed += n.size
                detach(n)
            } catch {
                failed.append(n.name)
            }
        }
        if failed.isEmpty {
            message = (.success, "Moved \(items.count) item\(items.count == 1 ? "" : "s") to the Trash (\(Fmt.bytes(freed))).")
        } else {
            message = (.warning, "Moved \(Fmt.bytes(freed)) to the Trash. Couldn't move: \(failed.joined(separator: ", ")).")
        }
        objectWillChange.send()
        refreshVolumes()
    }

    private func detach(_ node: DiskNode) {
        guard let parent = node.parent else { return }
        parent.children.removeAll { $0 === node }
        var p: DiskNode? = parent
        while let n = p { n.size -= node.size; p = n.parent }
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
    @StateObject private var askTrashAll = ViewState<Bool>(false)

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
                    Divider()
                    CollectorBar(askTrash: $askTrashAll.value)
                }
            } else {
                volumePicker
            }
        }
        .toolbar {
            ToolbarItemGroup {
                if model.root != nil {
                    Button { model.showAllDisks() } label: {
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
        .confirmationDialog("Move \(model.collected.count) item\(model.collected.count == 1 ? "" : "s") to the Trash?",
                            isPresented: $askTrashAll.value) {
            Button("Move to Trash", role: .destructive) { model.trashCollected() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("\(Fmt.bytes(model.collectedSize)). You can put them back from the Trash.")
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
                    Image(systemName: child.isDirectory ? "folder" : child.isAggregate ? "square.stack" : "doc")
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
                .onDrag { child.isAggregate ? NSItemProvider() : NSItemProvider(object: child.url as NSURL) }
                .contextMenu {
                    if child.isDirectory { Button("Open") { model.current = child } }
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([child.url]) }
                    if !child.isAggregate {
                        Divider()
                        Button("Add to Collector") { model.collect(child) }
                        Button("Move to Trash…", role: .destructive) { trashTarget.value = child }
                    }
                }
            }
        }
    }
}

/// Drop items here (from the list or Finder), check the total, then trash them all at once.
struct CollectorBar: View {
    @ObservedObject private var model = DiskModel.shared
    @Binding var askTrash: Bool
    @StateObject private var targeted = ViewState<Bool>(false)

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "tray.and.arrow.down").foregroundStyle(.secondary).accessibilityHidden(true)
            if model.collected.isEmpty {
                Text("Drag items here, or right-click › Add to Collector, to delete several at once.")
                    .foregroundStyle(.secondary)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(model.collected) { n in
                            HStack(spacing: 4) {
                                Image(systemName: n.isDirectory ? "folder" : "doc").font(.caption)
                                Text(n.name).lineLimit(1).font(.callout)
                                Text(Fmt.bytes(n.size)).font(.caption).foregroundStyle(.secondary)
                                Button { model.uncollect(n) } label: { Image(systemName: "xmark.circle.fill") }
                                    .buttonStyle(.borderless)
                                    .accessibilityLabel("Remove \(n.name) from the Collector")
                            }
                            .padding(.horizontal, 8).padding(.vertical, 3)
                            .background(Color.secondary.opacity(0.12), in: Capsule())
                        }
                    }
                }
                Text(Fmt.bytes(model.collectedSize)).monospacedDigit().font(.headline)
                Button("Clear") { model.collected = [] }
                Button("Move to Trash…", role: .destructive) { askTrash = true }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .frame(minHeight: 44)
        .background(targeted.value ? Color.accentColor.opacity(0.15) : Color.clear)
        .onDrop(of: [.fileURL], isTargeted: $targeted.value) { providers in
            for p in providers {
                _ = p.loadObject(ofClass: NSURL.self) { obj, _ in
                    if let u = obj as? URL {
                        Task { @MainActor in DiskModel.shared.collect(urls: [u]) }
                    }
                }
            }
            return true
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
