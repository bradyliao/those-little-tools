import SwiftUI

struct SpeedResult: Codable, Identifiable, Equatable {
    var id = UUID()
    var date = Date()
    var download: Double?      // bits per second
    var upload: Double?        // bits per second
    var responsiveness: Double? // round trips per minute (RPM)
    var baseRTT: Double?       // milliseconds
    var interface: String?
}

/// Wraps Apple's built-in /usr/bin/networkquality (macOS 12+).
@MainActor
final class NetworkTester: ObservableObject {
    static let shared = NetworkTester()

    @Published var isRunning = false
    @Published var startedAt: Date?
    @Published var last: SpeedResult?
    @Published var history: [SpeedResult] = []
    @Published var error: String?
    @Published var sequential = false {
        didSet { UserDefaults.standard.set(sequential, forKey: "net.sequential") }
    }

    private var process: Process?

    private init() {
        sequential = UserDefaults.standard.bool(forKey: "net.sequential")
        if let d = UserDefaults.standard.data(forKey: "net.history"),
           let h = try? JSONDecoder().decode([SpeedResult].self, from: d) {
            history = h
            last = h.first
        }
    }

    func start() {
        guard !isRunning else { return }
        isRunning = true
        error = nil
        startedAt = Date()
        var args = ["-c"]
        if sequential { args.append("-s") }
        Task {
            let r = await Shell.run("/usr/bin/networkquality", args) { p in
                Task { @MainActor in self.process = p }
            }
            process = nil
            isRunning = false
            startedAt = nil
            guard r.status != 15 else { return } // cancelled (SIGTERM)
            if let result = Self.parse(r.stdout) {
                last = result
                history.insert(result, at: 0)
                if history.count > 50 { history.removeLast(history.count - 50) }
                if let d = try? JSONEncoder().encode(history) { UserDefaults.standard.set(d, forKey: "net.history") }
            } else {
                let msg = r.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
                error = msg.isEmpty ? "The test didn't finish. Check that you're online." : msg
            }
        }
    }

    func cancel() {
        process?.terminate()
    }

    func clearHistory() {
        history = []
        UserDefaults.standard.removeObject(forKey: "net.history")
    }

    /// `networkquality -c` prints one JSON object.
    nonisolated static func parse(_ output: String) -> SpeedResult? {
        guard let start = output.firstIndex(of: "{"), let end = output.lastIndex(of: "}") else { return nil }
        let json = String(output[start...end])
        guard let obj = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any] else { return nil }
        func num(_ k: String) -> Double? {
            if let n = obj[k] as? NSNumber { return n.doubleValue }
            return nil
        }
        var r = SpeedResult()
        r.download = num("dl_throughput")
        r.upload = num("ul_throughput")
        r.responsiveness = num("responsiveness") ?? num("dl_responsiveness")
        r.baseRTT = num("base_rtt")
        r.interface = obj["interface_name"] as? String
        if r.download == nil && r.upload == nil {
            return nil
        }
        return r
    }
}

struct SpeedTile: View {
    let title: String
    let value: String
    let symbol: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(title, systemImage: symbol)
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(.title, design: .rounded).weight(.semibold))
                .monospacedDigit()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

struct NetworkView: View {
    @ObservedObject private var model = NetworkTester.shared

    var body: some View {
        Form {
            Section {
                HStack(alignment: .top, spacing: 24) {
                    SpeedTile(title: "Download", value: model.last?.download.map(Fmt.bitsPerSecond) ?? "—", symbol: "arrow.down.circle")
                    SpeedTile(title: "Upload", value: model.last?.upload.map(Fmt.bitsPerSecond) ?? "—", symbol: "arrow.up.circle")
                    SpeedTile(title: "Responsiveness", value: model.last?.responsiveness.map { "\(Int($0)) RPM" } ?? "—", symbol: "timer")
                }
                .padding(.vertical, 6)
                if model.isRunning, let started = model.startedAt {
                    HStack {
                        ProgressView().controlSize(.small)
                        TimelineView(.periodic(from: started, by: 1)) { ctx in
                            Text("Testing… \(Int(ctx.date.timeIntervalSince(started))) s")
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                    }
                } else if let last = model.last {
                    Text("Last test \(last.date.formatted(date: .abbreviated, time: .shortened))"
                         + (last.interface.map { " on \($0)" } ?? "")
                         + (last.baseRTT.map { " · idle latency \(Int($0)) ms" } ?? ""))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                if let e = model.error { InlineMessage(kind: .error, text: e) }
            } footer: {
                Text("Uses macOS's built-in networkquality tool against Apple's servers. Responsiveness is how many round trips per minute your connection manages while busy; higher is better.")
                    .foregroundStyle(.secondary)
            }

            Section {
                Toggle("Test download and upload one after the other", isOn: $model.sequential)
            }

            Section("History") {
                if model.history.isEmpty {
                    Text("No tests yet.").foregroundStyle(.secondary)
                }
                ForEach(model.history) { r in
                    HStack {
                        Text(r.date.formatted(date: .abbreviated, time: .shortened))
                        Spacer()
                        Text("↓ " + (r.download.map(Fmt.bitsPerSecond) ?? "—"))
                            .monospacedDigit()
                            .accessibilityLabel("Download " + (r.download.map(Fmt.bitsPerSecond) ?? "none"))
                        Text("↑ " + (r.upload.map(Fmt.bitsPerSecond) ?? "—"))
                            .monospacedDigit()
                            .frame(minWidth: 110, alignment: .trailing)
                            .accessibilityLabel("Upload " + (r.upload.map(Fmt.bitsPerSecond) ?? "none"))
                    }
                }
            }
        }
        .formStyle(.grouped)
        .toolbar {
            ToolbarItemGroup {
                Button { model.clearHistory() } label: { Label("Clear History", systemImage: "trash") }
                    .disabled(model.history.isEmpty)
                if model.isRunning {
                    Button("Stop Test") { model.cancel() }
                } else {
                    Button { model.start() } label: { Label("Run Test", systemImage: "play.fill").labelStyle(.titleAndIcon) }
                        .buttonStyle(.borderedProminent)
                }
            }
        }
    }
}

struct NetworkCompact: View {
    @ObservedObject private var model = NetworkTester.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                VStack(alignment: .leading) {
                    Text("↓ " + (model.last?.download.map(Fmt.bitsPerSecond) ?? "—"))
                    Text("↑ " + (model.last?.upload.map(Fmt.bitsPerSecond) ?? "—"))
                }
                .font(.system(.body, design: .rounded).weight(.medium))
                .monospacedDigit()
                Spacer()
                if model.isRunning {
                    ProgressView().controlSize(.small)
                    Button("Stop") { model.cancel() }.controlSize(.small)
                } else {
                    Button("Run Test") { model.start() }.controlSize(.small)
                }
            }
            if let e = model.error {
                InlineMessage(kind: .error, text: e).font(.caption)
            } else if let last = model.last, !model.isRunning {
                Text(last.date.formatted(date: .omitted, time: .shortened)
                     + (last.responsiveness.map { " · \(Int($0)) RPM" } ?? ""))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}
