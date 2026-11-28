import Foundation

/// `LT_BENCH_SCAN=/some/folder LittleTools` times the disk scanner against the
/// previous FileManager-based scan and prints both, then exits. Used by CI.
enum DiskScanBench {
    static func runIfRequested() {
        guard let path = ProcessInfo.processInfo.environment["LT_BENCH_SCAN"] else { return }
        let url = URL(fileURLWithPath: path)

        func fast(_ label: String) {
            let t = Date()
            let progress = ScanProgress()
            let tree = DiskScanner.scan(url, progress: progress)
            let s = progress.snapshot
            print(String(format: "getattrlistbulk scan (%@): %.2f s, %d files, %lld bytes (tree %lld), %d unreadable",
                         label, Date().timeIntervalSince(t), s.files, s.bytes, tree.size, s.unreadable))
        }
        fast("first run, cold cache")
        let t = Date()
        let legacy = legacyScan(url)
        print(String(format: "legacy FileManager scan:  %.2f s, %d files, %lld bytes",
                     Date().timeIntervalSince(t), legacy.files, legacy.bytes))
        fast("again, warm cache")
        exit(0)
    }

    /// The scan the app used before (one FileManager call per file, one thread). Counts only.
    private static func legacyScan(_ url: URL) -> (files: Int, bytes: Int64) {
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey, .totalFileAllocatedSizeKey, .fileAllocatedSizeKey]
        var files = 0
        var bytes: Int64 = 0
        func walk(_ dir: URL) {
            guard let items = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: keys, options: []) else { return }
            for item in items {
                let v = try? item.resourceValues(forKeys: Set(keys))
                if v?.isSymbolicLink == true { continue }
                if v?.isDirectory == true { walk(item) } else {
                    files += 1
                    bytes += Int64(v?.totalFileAllocatedSize ?? v?.fileAllocatedSize ?? 0)
                }
            }
        }
        walk(url)
        return (files, bytes)
    }
}
