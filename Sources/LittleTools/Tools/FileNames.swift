import SwiftUI
import AppKit
import UniformTypeIdentifiers

// MARK: - Rules

/// File name rules for macOS, Windows and Linux.
enum FileNameRules {
    static let windowsReserved: Set<String> = {
        var s: Set<String> = ["CON", "PRN", "AUX", "NUL"]
        for i in 0...9 { s.insert("COM\(i)"); s.insert("LPT\(i)") }
        return s
    }()

    static let windowsIllegal: Set<Character> = ["<", ">", ":", "\"", "/", "\\", "|", "?", "*"]

    static func isControl(_ c: Character) -> Bool {
        c.unicodeScalars.contains { $0.value < 32 || $0.value == 127 }
    }

    /// Part before the first dot, as Windows sees it for reserved names.
    static func windowsStem(_ name: String) -> String {
        let stem = name.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? name
        return stem.trimmingCharacters(in: .whitespaces).uppercased()
    }

    /// Problems with a name, or [] when it works everywhere.
    static func problems(_ name: String) -> [String] {
        var out: [String] = []
        if name.isEmpty { return ["Empty name"] }
        if name == "." || name == ".." { return ["Reserved name"] }

        let bad = Set(name.filter { windowsIllegal.contains($0) })
        if !bad.isEmpty {
            out.append("Windows: can't use " + bad.sorted().map { "\($0)" }.joined(separator: " "))
        }
        if name.contains(":") { out.append("Mac: “:” shows as “/” in Finder") }
        if name.contains(where: isControl) { out.append("Control characters") }
        if windowsReserved.contains(windowsStem(name)) { out.append("Windows: reserved name \(windowsStem(name))") }
        if name.hasSuffix(" ") || name.hasSuffix(".") { out.append("Windows: ends with a space or period") }
        if name.hasPrefix(" ") { out.append("Starts with a space") }
        if name.utf8.count > 255 { out.append("Mac/Linux: longer than 255 bytes") }
        if name.utf16.count > 255 { out.append("Windows: longer than 255 characters") }
        return out
    }

    /// A name that works on all three systems.
    static func suggestion(_ name: String) -> String {
        var s = ""
        for c in name {
            if isControl(c) { continue }
            if c == ":" || c == "/" || c == "\\" || c == "|" { s.append("-") }
            else if windowsIllegal.contains(c) { s.append("_") }
            else { s.append(c) }
        }
        s = s.trimmingCharacters(in: .whitespaces)
        while s.hasSuffix(".") || s.hasSuffix(" ") { s.removeLast() }

        let ext = (s as NSString).pathExtension
        var base = ext.isEmpty ? s : (s as NSString).deletingPathExtension
        if windowsReserved.contains(windowsStem(s)) {
            // "CON.txt" -> "CON_.txt"
            if let dot = base.firstIndex(of: ".") { base.insert("_", at: dot) } else { base += "_" }
        }
        func join(_ b: String) -> String { ext.isEmpty ? b : b + "." + ext }
        while join(base).utf8.count > 255, !base.isEmpty { base.removeLast() }
        let result = join(base)
        return result.isEmpty || result == "." || result == ".." ? "untitled" : result
    }
}

// MARK: - Model

struct NameRow: Identifiable, Equatable {
    let id = UUID()
    var url: URL
    var relativeFolder: String
    var depth: Int
    var problems: [String]
    var newName: String

    var currentName: String { url.lastPathComponent }
    var willChange: Bool { newName != currentName }
    var newNameProblems: [String] { FileNameRules.problems(newName) }
}

@MainActor
final class FileNameChecker: ObservableObject {
    static let shared = FileNameChecker()

    @Published var folder: URL?
    @Published var includeSubfolders = true
    @Published var rows: [NameRow] = []
    @Published var scanning = false
    @Published var scannedCount = 0
    @Published var message: (InlineMessage.Kind, String)?
    @Published var lastRenames: [(from: URL, to: URL)] = []

    var changeCount: Int { rows.filter { $0.willChange }.count }

    func binding(for id: UUID) -> Binding<String> {
        Binding(
            get: { self.rows.first { $0.id == id }?.newName ?? "" },
            set: { v in
                if let i = self.rows.firstIndex(where: { $0.id == id }) { self.rows[i].newName = v }
            }
        )
    }

    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Check"
        if panel.runModal() == .OK, let url = panel.url { scan(url) }
    }

    func rescan() { if let folder { scan(folder) } }

    func scan(_ url: URL) {
        folder = url
        scanning = true
        message = nil
        rows = []
        scannedCount = 0
        let deep = includeSubfolders
        Task.detached(priority: .userInitiated) {
            let (found, total) = FileNameChecker.collect(url, deep: deep)
            await MainActor.run {
                self.rows = found
                self.scannedCount = total
                self.scanning = false
                if found.isEmpty {
                    self.message = (.success, "All \(total) names work on Mac, Windows and Linux.")
                }
            }
        }
    }

    /// Walks the folder and returns the rows with problem names, plus the number of items checked.
    nonisolated static func collect(_ url: URL, deep: Bool) -> ([NameRow], Int) {
        var found: [NameRow] = []
        var count = 0
        let base = url.standardizedFileURL.path
        let opts: FileManager.DirectoryEnumerationOptions = deep ? [] : [.skipsSubdirectoryDescendants]
        guard let e = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.isDirectoryKey], options: opts) else {
            return ([], 0)
        }
        for case let item as URL in e {
            count += 1
            let name = item.lastPathComponent
            let problems = FileNameRules.problems(name)
            guard !problems.isEmpty else { continue }
            let parent = item.deletingLastPathComponent().standardizedFileURL.path
            var rel = parent.hasPrefix(base) ? String(parent.dropFirst(base.count)) : parent
            if rel.hasPrefix("/") { rel.removeFirst() }
            found.append(NameRow(
                url: item,
                relativeFolder: rel.isEmpty ? "—" : rel,
                depth: item.pathComponents.count,
                problems: problems,
                newName: FileNameRules.suggestion(name)
            ))
        }
        return (found, count)
    }

    /// Renames every changed row. Deepest paths first so folder renames don't break child paths.
    func renameAll() {
        let fm = FileManager.default
        var done: [(from: URL, to: URL)] = []
        var failures: [String] = []
        let todo = rows.filter { $0.willChange }.sorted { $0.depth > $1.depth }
        for row in todo {
            let name = row.newName.trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty, !name.contains("/") else {
                failures.append("\(row.currentName): new name can't be empty or contain “/”")
                continue
            }
            let dest = row.url.deletingLastPathComponent().appendingPathComponent(name)
            // A case-only change on a case-insensitive disk points at the same file; that's fine.
            let caseOnly = dest.path.lowercased() == row.url.path.lowercased()
            if fm.fileExists(atPath: dest.path) && !caseOnly {
                failures.append("\(row.currentName): “\(name)” already exists")
                continue
            }
            do {
                try fm.moveItem(at: row.url, to: dest)
                done.append((row.url, dest))
            } catch {
                failures.append("\(row.currentName): \(error.localizedDescription)")
            }
        }
        lastRenames = done
        rescan()
        if failures.isEmpty {
            message = (.success, "Renamed \(done.count) item\(done.count == 1 ? "" : "s").")
        } else {
            message = (.warning, "Renamed \(done.count). Not renamed: " + failures.joined(separator: "; "))
        }
    }

    func undoLastRename() {
        let fm = FileManager.default
        var failed = 0
        for r in lastRenames.reversed() {
            do { try fm.moveItem(at: r.to, to: r.from) } catch { failed += 1 }
        }
        let n = lastRenames.count - failed
        lastRenames = []
        rescan()
        message = failed == 0 ? (.success, "Undid \(n) rename\(n == 1 ? "" : "s").")
                              : (.warning, "Undid \(n); \(failed) couldn't be undone.")
    }
}

// MARK: - View

struct FileNamesView: View {
    @StateObject private var model = FileNameChecker.shared
    @StateObject private var confirmRename = ViewState<Bool>(false)
    @StateObject private var dropTargeted = ViewState<Bool>(false)

    var body: some View {
        VStack(spacing: 0) {
            if let folder = model.folder {
                header(folder)
                Divider()
                if model.scanning {
                    ProgressView("Checking names…").frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if model.rows.isEmpty {
                    EmptyState(symbol: "checkmark.seal", title: "No Problems Found",
                               message: model.message?.1 ?? "Every name works on Mac, Windows and Linux.") {
                        Button("Choose Another Folder…") { model.chooseFolder() }
                    }
                } else {
                    table
                }
            } else {
                EmptyState(symbol: "folder.badge.questionmark", title: "Check File Names",
                           message: "Find names that won't work on Mac, Windows or Linux, then fix them all at once. Choose a folder or drop one here.") {
                    Button("Choose Folder…") { model.chooseFolder() }
                        .buttonStyle(.borderedProminent)
                }
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $dropTargeted.value) { providers in
            guard let p = providers.first else { return false }
            _ = p.loadObject(ofClass: URL.self) { url, _ in
                guard let url else { return }
                var isDir: ObjCBool = false
                if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
                    Task { @MainActor in model.scan(url) }
                }
            }
            return true
        }
        .overlay {
            if dropTargeted.value {
                RoundedRectangle(cornerRadius: 8).strokeBorder(Color.accentColor, lineWidth: 3).padding(4)
            }
        }
        .toolbar {
            ToolbarItemGroup {
                Toggle("Include Subfolders", isOn: $model.includeSubfolders)
                    .onChange(of: model.includeSubfolders) { _ in model.rescan() }
                    .help("Also check everything inside subfolders")
                Button { model.chooseFolder() } label: { Label("Choose Folder…", systemImage: "folder") }
                Button { model.undoLastRename() } label: { Label("Undo Rename", systemImage: "arrow.uturn.backward") }
                    .disabled(model.lastRenames.isEmpty)
                    .help("Put the last renamed items back")
                Button {
                    confirmRename.value = true
                } label: {
                    Label("Rename \(model.changeCount) Item\(model.changeCount == 1 ? "" : "s")", systemImage: "pencil")
                        .labelStyle(.titleAndIcon)
                }
                .buttonStyle(.borderedProminent)
                .disabled(model.changeCount == 0 || model.scanning)
            }
        }
        .confirmationDialog("Rename \(model.changeCount) item\(model.changeCount == 1 ? "" : "s")?",
                            isPresented: $confirmRename.value) {
            Button("Rename") { model.renameAll() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Each item gets the name in the New Name column. You can undo this right after.")
        }
    }

    private func header(_ folder: URL) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Image(systemName: "folder").foregroundStyle(.secondary).accessibilityHidden(true)
                Text(folder.path).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                Spacer()
                if !model.scanning && !model.rows.isEmpty {
                    Text("\(model.rows.count) problem name\(model.rows.count == 1 ? "" : "s") in \(model.scannedCount) items")
                        .foregroundStyle(.secondary)
                }
            }
            if let m = model.message, !model.rows.isEmpty || m.0 != .success {
                InlineMessage(kind: m.0, text: m.1)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private var table: some View {
        Table(model.rows) {
            TableColumn("Current Name") { row in
                Text(row.currentName)
                    .lineLimit(1).truncationMode(.middle)
                    .help(row.url.path)
            }
            .width(min: 160, ideal: 240)

            TableColumn("New Name") { row in
                HStack(spacing: 4) {
                    TextField("New name", text: model.binding(for: row.id))
                        .textFieldStyle(.roundedBorder)
                        .accessibilityLabel("New name for \(row.currentName)")
                    if !row.newNameProblems.isEmpty {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                            .help(row.newNameProblems.joined(separator: "\n"))
                            .accessibilityLabel("Still a problem: " + row.newNameProblems.joined(separator: ", "))
                    }
                }
            }
            .width(min: 180, ideal: 260)

            TableColumn("Problem") { row in
                Text(row.problems.joined(separator: " · "))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .help(row.problems.joined(separator: "\n"))
            }
            .width(min: 160, ideal: 240)

            TableColumn("Folder") { row in
                Text(row.relativeFolder)
                    .foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle)
            }
            .width(min: 80, ideal: 140)
        }
    }
}
