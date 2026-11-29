import SwiftUI

struct SpeedResult: Codable, Identifiable, Equatable {
    var id = UUID()
    var date = Date()
    var download: Double?      // bits per second
    var upload: Double?        // bits per second
    var responsiveness: Double? // round trips per minute (RPM)
    var baseRTT: Double?       // milliseconds (shown as ping)
    var interface: String?
    /// The Apple server used, e.g. "ussjc2-edge-fx-009.aaplimg.com".
    var endpoint: String?

    /// "San Jose, United States" from the airport code in the server name.
    var serverLocation: String? { endpoint.flatMap(ServerLocation.describe) }
}

/// Apple's speed test servers are named <country><airport><n>-…, e.g. "ussjc2-edge-…".
enum ServerLocation {
    static let airports: [String: String] = [
        // North America
        "sjc": "San Jose", "sfo": "San Francisco", "lax": "Los Angeles", "sea": "Seattle", "pdx": "Portland",
        "den": "Denver", "phx": "Phoenix", "las": "Las Vegas", "slc": "Salt Lake City", "dfw": "Dallas",
        "iah": "Houston", "hou": "Houston", "aus": "Austin", "ord": "Chicago", "chi": "Chicago", "msp": "Minneapolis",
        "atl": "Atlanta", "mia": "Miami", "tpa": "Tampa", "mco": "Orlando", "iad": "Washington", "was": "Washington",
        "nyc": "New York", "jfk": "New York", "ewr": "Newark", "lga": "New York", "bos": "Boston", "phl": "Philadelphia",
        "clt": "Charlotte", "dtw": "Detroit", "stl": "St. Louis", "mci": "Kansas City", "yyz": "Toronto", "yul": "Montreal",
        "yvr": "Vancouver", "mex": "Mexico City", "hnl": "Honolulu",
        // South America
        "gru": "São Paulo", "sao": "São Paulo", "gig": "Rio de Janeiro", "scl": "Santiago", "bog": "Bogotá",
        "lim": "Lima", "eze": "Buenos Aires", "bue": "Buenos Aires",
        // Europe
        "lhr": "London", "lon": "London", "man": "Manchester", "dub": "Dublin", "ams": "Amsterdam", "fra": "Frankfurt",
        "muc": "Munich", "ber": "Berlin", "ham": "Hamburg", "dus": "Düsseldorf", "par": "Paris", "cdg": "Paris",
        "mrs": "Marseille", "mad": "Madrid", "bcn": "Barcelona", "lis": "Lisbon", "mil": "Milan", "mxp": "Milan",
        "fco": "Rome", "rom": "Rome", "zrh": "Zurich", "vie": "Vienna", "prg": "Prague", "waw": "Warsaw",
        "bud": "Budapest", "sto": "Stockholm", "arn": "Stockholm", "cph": "Copenhagen", "osl": "Oslo",
        "hel": "Helsinki", "bru": "Brussels", "ath": "Athens", "ist": "Istanbul", "sof": "Sofia", "buh": "Bucharest",
        "otp": "Bucharest", "kbp": "Kyiv",
        // Asia & Oceania
        "nrt": "Tokyo", "hnd": "Tokyo", "tyo": "Tokyo", "kix": "Osaka", "osa": "Osaka", "icn": "Seoul", "sel": "Seoul",
        "hkg": "Hong Kong", "tpe": "Taipei", "khh": "Kaohsiung", "sin": "Singapore", "kul": "Kuala Lumpur",
        "bkk": "Bangkok", "cgk": "Jakarta", "jkt": "Jakarta", "mnl": "Manila", "sgn": "Ho Chi Minh City",
        "han": "Hanoi", "bom": "Mumbai", "del": "Delhi", "maa": "Chennai", "blr": "Bengaluru", "hyd": "Hyderabad",
        "ccu": "Kolkata", "pek": "Beijing", "bjs": "Beijing", "sha": "Shanghai", "pvg": "Shanghai", "can": "Guangzhou",
        "szx": "Shenzhen", "syd": "Sydney", "mel": "Melbourne", "bne": "Brisbane", "per": "Perth", "akl": "Auckland",
        // Middle East & Africa
        "dxb": "Dubai", "auh": "Abu Dhabi", "doh": "Doha", "tlv": "Tel Aviv", "ruh": "Riyadh", "jed": "Jeddah",
        "jnb": "Johannesburg", "cpt": "Cape Town", "los": "Lagos", "nbo": "Nairobi", "cai": "Cairo",
    ]

    static func describe(_ host: String) -> String? {
        let prefix = host.prefix { $0.isLetter }.lowercased()
        guard prefix.count >= 5 else { return nil }
        let country = String(prefix.prefix(2)).uppercased()
        let code = String(prefix.dropFirst(2).prefix(3))
        let countryName = Locale.current.localizedString(forRegionCode: country) ?? country
        if let city = airports[code] { return "\(city), \(countryName)" }
        return "\(code.uppercased()), \(countryName)"
    }
}

/// Live throughput from the network interfaces' byte counters (what Activity Monitor shows),
/// sampled while a test runs, since networkquality only reports at the end.
enum InterfaceCounters {
    static func totals() -> (rx: UInt64, tx: UInt64) {
        var rx: UInt64 = 0, tx: UInt64 = 0
        var addrs: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&addrs) == 0, let first = addrs else { return (0, 0) }
        defer { freeifaddrs(addrs) }
        var p: UnsafeMutablePointer<ifaddrs>? = first
        while let a = p {
            let name = String(cString: a.pointee.ifa_name)
            if a.pointee.ifa_addr?.pointee.sa_family == UInt8(AF_LINK), !name.hasPrefix("lo"),
               let data = a.pointee.ifa_data?.assumingMemoryBound(to: if_data.self) {
                rx += UInt64(data.pointee.ifi_ibytes)
                tx += UInt64(data.pointee.ifi_obytes)
            }
            p = a.pointee.ifa_next
        }
        return (rx, tx)
    }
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
    /// Live speeds while a test runs, bits per second.
    @Published var liveDown: Double = 0
    @Published var liveUp: Double = 0
    private var liveTimer: Timer?
    private var lastCounters: (rx: UInt64, tx: UInt64, at: Date)?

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
        startLive()
        Task {
            let r = await Shell.run("/usr/bin/networkquality", args) { p in
                Task { @MainActor in self.process = p }
            }
            process = nil
            stopLive()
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

    private func startLive() {
        liveDown = 0; liveUp = 0
        let c = InterfaceCounters.totals()
        lastCounters = (c.rx, c.tx, Date())
        liveTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { _ in
            Task { @MainActor in NetworkTester.shared.sampleLive() }
        }
    }

    private func sampleLive() {
        let c = InterfaceCounters.totals(), now = Date()
        if let last = lastCounters {
            let dt = now.timeIntervalSince(last.at)
            if dt > 0, c.rx >= last.rx, c.tx >= last.tx {
                // Smooth a little so the numbers don't jump around.
                liveDown = 0.6 * liveDown + 0.4 * Double(c.rx - last.rx) * 8 / dt
                liveUp = 0.6 * liveUp + 0.4 * Double(c.tx - last.tx) * 8 / dt
            }
        }
        lastCounters = (c.rx, c.tx, now)
    }

    private func stopLive() {
        liveTimer?.invalidate()
        liveTimer = nil
        lastCounters = nil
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
        r.endpoint = obj["test_endpoint"] as? String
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
                    SpeedTile(title: "Download",
                              value: model.isRunning ? Fmt.bitsPerSecond(model.liveDown) : model.last?.download.map(Fmt.bitsPerSecond) ?? "—",
                              symbol: "arrow.down.circle")
                    SpeedTile(title: "Upload",
                              value: model.isRunning ? Fmt.bitsPerSecond(model.liveUp) : model.last?.upload.map(Fmt.bitsPerSecond) ?? "—",
                              symbol: "arrow.up.circle")
                    SpeedTile(title: "Ping", value: model.isRunning ? "…" : model.last?.baseRTT.map { "\(Int($0.rounded())) ms" } ?? "—", symbol: "timer")
                }
                .padding(.vertical, 6)
                if model.isRunning, let started = model.startedAt {
                    HStack {
                        ProgressView().controlSize(.small)
                        TimelineView(.periodic(from: started, by: 1)) { ctx in
                            Text("Testing… \(Int(ctx.date.timeIntervalSince(started))) s · live speed of this Mac's network traffic")
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                    }
                } else if let last = model.last {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Last test \(last.date.formatted(date: .abbreviated, time: .shortened))"
                             + (last.interface.map { " on \($0)" } ?? ""))
                        if let place = last.serverLocation {
                            Text("Server: \(place)").help(last.endpoint ?? "")
                        }
                    }
                    .font(.callout)
                    .foregroundStyle(.secondary)
                }
                if let e = model.error { InlineMessage(kind: .error, text: e) }
            } footer: {
                Text("Uses macOS's built-in networkquality tool against Apple's nearest server. Ping is the round-trip time when the line is idle; lower is better.")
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
                        VStack(alignment: .leading, spacing: 1) {
                            Text(r.date.formatted(date: .abbreviated, time: .shortened))
                            if let place = r.serverLocation { Text(place).font(.caption).foregroundStyle(.secondary) }
                        }
                        Spacer()
                        Text(r.baseRTT.map { "\(Int($0.rounded())) ms" } ?? "")
                            .monospacedDigit().foregroundStyle(.secondary)
                            .frame(minWidth: 60, alignment: .trailing)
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
                    Text("↓ " + (model.isRunning ? Fmt.bitsPerSecond(model.liveDown) : model.last?.download.map(Fmt.bitsPerSecond) ?? "—"))
                    Text("↑ " + (model.isRunning ? Fmt.bitsPerSecond(model.liveUp) : model.last?.upload.map(Fmt.bitsPerSecond) ?? "—"))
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
                     + (last.baseRTT.map { " · ping \(Int($0.rounded())) ms" } ?? "")
                     + (last.serverLocation.map { " · \($0)" } ?? ""))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}
