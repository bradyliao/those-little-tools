import SwiftUI
import Shared

struct BatteryView: View {
    @ObservedObject private var helper = HelperClient.shared
    @State private var draft = BatteryConfig()
    @State private var loaded = false
    @State private var pending: Task<Void, Never>?
    @State private var local = BatteryReader.read()

    private let weekdays = ["Every Day", "Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"]

    var body: some View {
        Form {
            statusSection
            HelperCard(purpose: "Pausing charging and running from the battery needs a small helper that runs as root, so the limit works even when Little Tools is closed. You'll be asked for your password once.")

            Section {
                Toggle("Limit charging", isOn: $draft.enabled)
                Stepper(value: $draft.maxPercent, in: 50...100, step: 5) {
                    LabeledContent("Stop charging at", value: "\(draft.maxPercent)%")
                }
                Stepper(value: $draft.minPercent, in: 10...max(10, draft.maxPercent - 5), step: 5) {
                    LabeledContent("Start charging at", value: "\(draft.minPercent)%")
                }
                Toggle("Use the battery while plugged in", isOn: $draft.dischargeOnAC)
                Toggle("Don't charge while asleep", isOn: $draft.stopWhenSleeping)
            } header: {
                Text("Charge Limit")
            } footer: {
                Text(draft.dischargeOnAC
                     ? "At \(draft.maxPercent)% the Mac switches to battery power, even when plugged in, until it reaches \(draft.minPercent)%, then charges back to \(draft.maxPercent)%."
                     : "At \(draft.maxPercent)% charging pauses and the Mac runs from the charger. Charging starts again below \(draft.minPercent)%.")
                    .foregroundStyle(.secondary)
            }
            .disabled(helper.state != .running)

            Section {
                Toggle("Charge to 100% on a schedule", isOn: $draft.topUp.enabled)
                Picker("Day", selection: $draft.topUp.weekday) {
                    ForEach(0..<weekdays.count, id: \.self) { Text(weekdays[$0]).tag($0) }
                }
                .disabled(!draft.topUp.enabled)
                DatePicker("Time", selection: timeBinding, displayedComponents: .hourAndMinute)
                    .disabled(!draft.topUp.enabled)
                HStack {
                    if helper.status?.topUpActive == true {
                        Button("Stop Charging to 100%") { Task { await helper.send(.init(cmd: .cancelTopUp)) } }
                    } else {
                        Button("Charge to 100% Now") { Task { await helper.send(.init(cmd: .topUpNow)) } }
                    }
                }
            } header: {
                Text("Full Charge")
            } footer: {
                Text("Handy before a trip. The limit comes back once the battery is full.")
                    .foregroundStyle(.secondary)
            }
            .disabled(helper.state != .running || !draft.enabled)

            Section {
                InlineMessage(kind: .info, text: "Turn off Optimized Battery Charging in System Settings › Battery so macOS doesn't fight the limit.")
            }
        }
        .formStyle(.grouped)
        .onAppear {
            helper.watch(true)
            local = BatteryReader.read()
        }
        .onDisappear { helper.watch(false) }
        .onReceive(helper.$status) { s in
            local = BatteryReader.read()
            if let s, !loaded {
                draft = s.config.battery
                loaded = true
            }
        }
        .onChange(of: draft) { newValue in
            guard loaded else { return }
            pending?.cancel()
            pending = Task {
                try? await Task.sleep(nanoseconds: 600_000_000)
                guard !Task.isCancelled else { return }
                await helper.send(.init(cmd: .setBattery, battery: newValue))
            }
        }
    }

    private var statusSection: some View {
        Section {
            if !local.hasBattery && helper.status == nil {
                LabeledContent("Battery") {
                    Text("This Mac has no battery").foregroundStyle(.secondary)
                }
            } else {
                HStack(alignment: .center, spacing: 16) {
                    let pct = helper.status?.batteryPercent ?? local.percent
                    BatteryGlyph(percent: pct, charging: helper.status?.charging ?? local.charging)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(pct)%")
                            .font(.system(size: 28, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                        Text(helper.status?.state ?? (local.pluggedIn ? "Plugged in" : "On battery"))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if let s = helper.status {
                        VStack(alignment: .trailing, spacing: 2) {
                            Text(s.pluggedIn ? "Charger connected" : "Charger not connected")
                            Text(s.adapterDisabled ? "Running from battery" : s.chargingInhibited ? "Charging paused" : s.charging ? "Charging" : "Not charging")
                                .foregroundStyle(.secondary)
                        }
                        .font(.callout)
                    }
                }
                .padding(.vertical, 4)
            }
            if let e = helper.status?.lastError { InlineMessage(kind: .warning, text: e) }
        }
    }

    private var timeBinding: Binding<Date> {
        Binding(
            get: {
                Calendar.current.date(bySettingHour: draft.topUp.hour, minute: draft.topUp.minute, second: 0, of: Date()) ?? Date()
            },
            set: { d in
                let c = Calendar.current.dateComponents([.hour, .minute], from: d)
                draft.topUp.hour = c.hour ?? 7
                draft.topUp.minute = c.minute ?? 0
            }
        )
    }
}

struct BatteryGlyph: View {
    let percent: Int
    let charging: Bool
    var size: CGFloat = 34

    var body: some View {
        let name: String = {
            switch percent {
            case ..<13: return "battery.0"
            case ..<38: return "battery.25"
            case ..<63: return "battery.50"
            case ..<88: return "battery.75"
            default: return "battery.100"
            }
        }()
        Image(systemName: charging ? "battery.100.bolt" : name)
            .font(.system(size: size))
            .foregroundStyle(percent <= 15 && !charging ? Color.red : Color.primary)
            .accessibilityLabel("Battery \(percent) percent\(charging ? ", charging" : "")")
    }
}

struct BatteryCompact: View {
    @ObservedObject private var helper = HelperClient.shared
    @State private var local = BatteryReader.read()

    var body: some View {
        HStack {
            let pct = helper.status?.batteryPercent ?? local.percent
            if !local.hasBattery && helper.status == nil {
                Text("No battery").foregroundStyle(.secondary)
            } else {
                BatteryGlyph(percent: pct, charging: helper.status?.charging ?? local.charging, size: 18)
                Text("\(pct)%").monospacedDigit()
                Spacer()
                Text(helper.status?.state ?? (helper.state == .running ? "" : "Limit not active"))
                    .foregroundStyle(.secondary)
                    .font(.callout)
                    .lineLimit(1)
            }
        }
        .onAppear { helper.watch(true); local = BatteryReader.read() }
        .onDisappear { helper.watch(false) }
    }
}
