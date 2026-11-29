import SwiftUI
import Shared

/// Reads temperatures and fan speeds every 2 s while a view is watching.
@MainActor
final class ThermalMonitor: ObservableObject {
    static let shared = ThermalMonitor()

    @Published var fans: [FanInfo] = []
    @Published var sensors: [TempSensor] = []
    @Published var fahrenheit = UserDefaults.standard.bool(forKey: "thermal.fahrenheit") {
        didSet { UserDefaults.standard.set(fahrenheit, forKey: "thermal.fahrenheit") }
    }

    private var timer: Timer?
    private var watchers = 0

    func watch(_ on: Bool) {
        watchers += on ? 1 : -1
        if watchers > 0, timer == nil {
            update()
            timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { _ in
                Task { @MainActor in ThermalMonitor.shared.update() }
            }
        } else if watchers <= 0 {
            watchers = 0
            timer?.invalidate()
            timer = nil
        }
    }

    func update() {
        Task.detached(priority: .utility) {
            let f = Fans.read()
            let t = Temperatures.read()
            await MainActor.run {
                ThermalMonitor.shared.fans = f
                ThermalMonitor.shared.sensors = t
            }
        }
    }

    func format(_ c: Double) -> String {
        fahrenheit ? String(format: "%.0f °F", c * 9 / 5 + 32) : String(format: "%.0f °C", c)
    }

    /// Sensors grouped by part, hottest first.
    struct Group: Identifiable {
        var id: String { name }
        let name: String
        let sensors: [TempSensor]
        var max: Double { sensors.map(\.celsius).max() ?? 0 }
        var average: Double { sensors.isEmpty ? 0 : sensors.map(\.celsius).reduce(0, +) / Double(sensors.count) }
    }

    var groups: [Group] {
        func part(_ n: String) -> String {
            let s = n.lowercased()
            if s.contains("tdie") || s.contains("cpu") || s.contains("soc") || s.contains("pmu") { return "Chip" }
            if s.contains("battery") || s.contains("gas gauge") { return "Battery" }
            if s.contains("nand") || s.contains("ssd") { return "SSD" }
            if s.contains("gpu") { return "Graphics" }
            return "Other"
        }
        let dict = Dictionary(grouping: sensors, by: { part($0.name) })
        let order = ["Chip", "Graphics", "SSD", "Battery", "Other"]
        return order.compactMap { k in dict[k].map { Group(name: k, sensors: $0) } }
    }
}

struct TempBadge: View {
    let celsius: Double
    @ObservedObject var monitor = ThermalMonitor.shared

    var body: some View {
        Text(monitor.format(celsius))
            .monospacedDigit()
            .foregroundStyle(celsius >= 90 ? Color.red : celsius >= 75 ? Color.orange : Color.primary)
    }
}

struct ThermalsView: View {
    @ObservedObject private var monitor = ThermalMonitor.shared
    @ObservedObject private var helper = HelperClient.shared
    @StateObject private var targets = ViewState<[Int: Double]>([:])

    var body: some View {
        Form {
            Section {
                if monitor.fans.isEmpty {
                    Text("This Mac has no fans, or they couldn't be read.").foregroundStyle(.secondary)
                } else {
                    FanModePicker()
                    if fanMode == .autoMax { autoMaxThreshold }
                    ForEach(monitor.fans) { fan in
                        LabeledContent(monitor.fans.count > 1 ? "Fan \(fan.id + 1)" : "Fan") {
                            Text("\(Int(fan.current)) rpm")
                                .monospacedDigit()
                                .font(.system(.body, design: .rounded).weight(.semibold))
                        }
                    }
                    DisclosureGroup("Custom speed per fan") {
                        ForEach(monitor.fans) { fan in fanRow(fan) }
                    }
                }
            } header: {
                Text("Fans")
            } footer: {
                if !monitor.fans.isEmpty { Text(modeFooter).foregroundStyle(.secondary) }
            }

            if !monitor.fans.isEmpty {
                HelperCard(purpose: "Setting fan speed needs a small helper that runs as root. You'll be asked for your password once.")
            }

            ForEach(monitor.groups) { g in
                Section {
                    DisclosureGroup {
                        ForEach(g.sensors) { s in
                            LabeledContent(s.name) { TempBadge(celsius: s.celsius) }
                        }
                    } label: {
                        HStack {
                            Text("Hottest")
                            Spacer()
                            TempBadge(celsius: g.max)
                            Text("avg \(monitor.format(g.average))")
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                                .frame(minWidth: 80, alignment: .trailing)
                        }
                    }
                } header: {
                    Text(g.name)
                }
            }
            if monitor.sensors.isEmpty {
                Section("Temperatures") { Text("No temperature sensors found.").foregroundStyle(.secondary) }
            }
        }
        .formStyle(.grouped)
        .toolbar {
            Picker("Units", selection: $monitor.fahrenheit) {
                Text("°C").tag(false)
                Text("°F").tag(true)
            }
            .pickerStyle(.segmented)
            .help("Temperature units")
        }
        .onAppear { monitor.watch(true); helper.watch(true) }
        .onDisappear { monitor.watch(false); helper.watch(false) }
    }

    private var manualFans: [String: Double] { helper.status?.config.manualFans ?? [:] }
    private var fanMode: FanMode? { helper.status?.config.fanMode ?? (manualFans.isEmpty ? .system : nil) }

    private var modeFooter: String {
        let t = monitor.format(helper.status?.config.autoMaxCelsius ?? 85)
        switch fanMode {
        case .system: return "macOS controls the fans."
        case .max: return "All fans run at full speed."
        case .autoMax:
            let now = helper.status?.fanBoosting == true ? " Running at full speed now." : ""
            return "macOS controls the fans until the chip reaches \(t), then full speed until it's 10° cooler.\(now)"
        case nil: return "Custom speeds are set below."
        }
    }

    private var autoMaxThreshold: some View {
        let current = helper.status?.config.autoMaxCelsius ?? 85
        return Stepper(value: Binding(get: { current }, set: { c in
            Task { await helper.send(.init(cmd: .setFanMode, fanMode: .autoMax, celsius: c)) }
        }), in: 50...105, step: 5) {
            LabeledContent("Full speed from") { Text(monitor.format(current)).monospacedDigit() }
        }
        .disabled(helper.state != .running)
    }

    @ViewBuilder
    private func fanRow(_ fan: FanInfo) -> some View {
        let isManual = manualFans[String(fan.id)] != nil
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(monitor.fans.count > 1 ? "Fan \(fan.id + 1)" : "Fan")
                Spacer()
                Text("\(Int(fan.current)) rpm")
                    .monospacedDigit()
                    .font(.system(.body, design: .rounded).weight(.semibold))
            }
            Picker("Mode", selection: Binding(
                get: { isManual },
                set: { manual in
                    Task {
                        if manual {
                            let rpm = targets.value[fan.id] ?? max(fan.minimum, fan.current)
                            await helper.send(.init(cmd: .setFan, fan: fan.id, rpm: rpm))
                        } else {
                            await helper.send(.init(cmd: .setFanAuto, fan: fan.id))
                        }
                    }
                }
            )) {
                Text("Automatic").tag(false)
                Text("Fixed Speed").tag(true)
            }
            .pickerStyle(.segmented)
            .disabled(helper.state != .running || fan.maximum <= fan.minimum)

            if isManual {
                let value = targets.value[fan.id] ?? manualFans[String(fan.id)] ?? fan.minimum
                HStack {
                    Text("\(Int(fan.minimum))").font(.caption).foregroundStyle(.secondary).monospacedDigit()
                    Slider(value: Binding(get: { value }, set: { targets.value[fan.id] = $0 }),
                           in: fan.minimum...max(fan.minimum + 1, fan.maximum), step: 100,
                           onEditingChanged: { editing in
                        if !editing, let rpm = targets.value[fan.id] {
                            Task { await helper.send(.init(cmd: .setFan, fan: fan.id, rpm: rpm)) }
                        }
                    })
                    .accessibilityLabel("Fan speed")
                    .accessibilityValue("\(Int(value)) rpm")
                    Text("\(Int(fan.maximum))").font(.caption).foregroundStyle(.secondary).monospacedDigit()
                    Text("\(Int(value)) rpm").monospacedDigit().frame(minWidth: 72, alignment: .trailing)
                }
            } else {
                Text("Range \(Int(fan.minimum))–\(Int(fan.maximum)) rpm, controlled by macOS.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
    }
}

/// System / Max / Auto Max, like TG Pro's one-click modes.
struct FanModePicker: View {
    @ObservedObject private var helper = HelperClient.shared

    var body: some View {
        let manual = helper.status?.config.manualFans ?? [:]
        let mode = helper.status?.config.fanMode ?? (manual.isEmpty ? .system : nil)
        Picker("Fan mode", selection: Binding<FanMode?>(
            get: { mode },
            set: { new in
                guard let new else { return }
                Task { await helper.send(.init(cmd: .setFanMode, fanMode: new)) }
            }
        )) {
            Text("System").tag(FanMode?.some(.system))
            Text("Max").tag(FanMode?.some(.max))
            Text("Auto Max").tag(FanMode?.some(.autoMax))
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .disabled(helper.state != .running)
        .help(helper.state == .running ? "Fan mode" : "Install the helper on the Battery page to control the fans")
    }
}

struct ThermalsCompact: View {
    @ObservedObject private var monitor = ThermalMonitor.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(monitor.groups.prefix(4)) { g in
                HStack {
                    Text(g.name)
                    Spacer()
                    TempBadge(celsius: g.max)
                }
            }
            if !monitor.fans.isEmpty { FanModePicker().controlSize(.small) }
            ForEach(monitor.fans) { f in
                HStack {
                    Text(monitor.fans.count > 1 ? "Fan \(f.id + 1)" : "Fan")
                    Spacer()
                    Text("\(Int(f.current)) rpm" + (f.manual ? " · fixed" : "")).monospacedDigit()
                }
            }
            if monitor.sensors.isEmpty && monitor.fans.isEmpty {
                Text("Reading sensors…").foregroundStyle(.secondary).font(.callout)
            }
        }
        .onAppear { monitor.watch(true); HelperClient.shared.watch(true) }
        .onDisappear { monitor.watch(false); HelperClient.shared.watch(false) }
    }
}
