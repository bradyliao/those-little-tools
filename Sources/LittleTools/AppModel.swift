import SwiftUI
import AppKit

/// Every tool in the sidebar.
enum ToolID: String, CaseIterable, Identifiable, Codable {
    case menuBar, fileNames, thermals, battery, clipboard, dotClean, network, disk, shortcuts

    var id: String { rawValue }

    var title: String {
        switch self {
        case .menuBar: return "Menu Bar"
        case .fileNames: return "File Names"
        case .thermals: return "Temps & Fans"
        case .battery: return "Battery"
        case .clipboard: return "Clipboard"
        case .dotClean: return "Clean Drives"
        case .network: return "Speed Test"
        case .disk: return "Disk Space"
        case .shortcuts: return "Shortcuts"
        }
    }

    var symbol: String {
        switch self {
        case .menuBar: return "menubar.rectangle"
        case .fileNames: return "textformat"
        case .thermals: return "thermometer.medium"
        case .battery: return "battery.100"
        case .clipboard: return "doc.on.clipboard"
        case .dotClean: return "externaldrive"
        case .network: return "speedometer"
        case .disk: return "chart.pie"
        case .shortcuts: return "command"
        }
    }

    /// Tools that have a compact view for the menu bar popup.
    var canShowInMenuBar: Bool {
        switch self {
        case .menuBar, .fileNames, .shortcuts: return false
        default: return true
        }
    }
}

/// App-wide preferences, saved in UserDefaults.
final class AppSettings: ObservableObject {
    static let shared = AppSettings()
    private let defaults = UserDefaults.standard

    /// Sidebar order. The Menu Bar manager always comes first.
    @Published var sidebarOrder: [ToolID] { didSet { save(sidebarOrder, "sidebarOrder") } }
    @Published var hiddenTools: Set<ToolID> { didSet { save(Array(hiddenTools), "hiddenTools") } }
    /// Tools shown in the menu bar popup, in order.
    @Published var menuBarTools: [ToolID] { didSet { save(menuBarTools, "menuBarTools") } }
    @Published var showMenuBarIcon: Bool { didSet { defaults.set(showMenuBarIcon, forKey: "showMenuBarIcon") } }
    @Published var showDockIcon: Bool {
        didSet {
            defaults.set(showDockIcon, forKey: "showDockIcon")
            applyDockPolicy()
        }
    }
    @Published var selection: ToolID? = .menuBar

    private init() {
        func load<T: Decodable>(_ key: String) -> T? {
            guard let d = UserDefaults.standard.data(forKey: key) else { return nil }
            return try? JSONDecoder().decode(T.self, from: d)
        }
        var order: [ToolID] = load("sidebarOrder") ?? ToolID.allCases
        // Add tools introduced after the order was saved.
        for t in ToolID.allCases where !order.contains(t) { order.append(t) }
        order.removeAll { $0 == .menuBar }
        sidebarOrder = [.menuBar] + order
        hiddenTools = Set(load("hiddenTools") ?? [ToolID]())
        menuBarTools = load("menuBarTools") ?? [.clipboard, .network]
        let ud = UserDefaults.standard
        showMenuBarIcon = ud.object(forKey: "showMenuBarIcon") as? Bool ?? true
        showDockIcon = ud.object(forKey: "showDockIcon") as? Bool ?? true
        if let raw = ud.string(forKey: "selectedTool"), let t = ToolID(rawValue: raw) { selection = t }
    }

    var visibleSidebarTools: [ToolID] {
        sidebarOrder.filter { $0 == .menuBar || !hiddenTools.contains($0) }
    }

    func select(_ tool: ToolID) {
        selection = tool
        defaults.set(tool.rawValue, forKey: "selectedTool")
    }

    func applyDockPolicy() {
        NSApp.setActivationPolicy(showDockIcon ? .regular : .accessory)
    }

    private func save<T: Encodable>(_ value: T, _ key: String) {
        if let d = try? JSONEncoder().encode(value) { defaults.set(d, forKey: key) }
    }
}

/// Where the app keeps its own files.
enum AppPaths {
    static var support: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let url = base.appendingPathComponent("Little Tools", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}

/// Formatting helpers.
enum Fmt {
    static func bytes(_ n: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: n, countStyle: .file)
    }

    static func bitsPerSecond(_ bps: Double) -> String {
        if bps >= 1_000_000_000 { return String(format: "%.2f Gbps", bps / 1_000_000_000) }
        if bps >= 1_000_000 { return String(format: "%.1f Mbps", bps / 1_000_000) }
        return String(format: "%.0f kbps", bps / 1_000)
    }
}

/// Per-view state, used instead of SwiftUI's `@State`.
/// In newer SDKs `@State` is a macro whose plugin ships only with Xcode, so it
/// doesn't build with just the Command Line Tools. Use it with `@StateObject`:
///     @StateObject private var query = ViewState<String>("")
///     TextField("Search", text: $query.value)
final class ViewState<Value>: ObservableObject {
    @Published var value: Value
    init(_ value: Value) { self.value = value }
}
