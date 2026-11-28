import Foundation
import IOKit.ps

public struct BatteryReading: Equatable {
    public var percent: Int
    public var pluggedIn: Bool
    public var charging: Bool
    public var hasBattery: Bool
}

/// Reads the internal battery with the public IOKit power-source API.
public enum BatteryReader {
    public static func read() -> BatteryReading {
        var b = BatteryReading(percent: 0, pluggedIn: false, charging: false, hasBattery: false)
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return b }
        for ps in list {
            guard let d = IOPSGetPowerSourceDescription(info, ps)?.takeUnretainedValue() as? [String: Any] else { continue }
            if let type = d[kIOPSTypeKey] as? String, type != kIOPSInternalBatteryType { continue }
            let cur = d[kIOPSCurrentCapacityKey] as? Int ?? 0
            let max = d[kIOPSMaxCapacityKey] as? Int ?? 100
            b.percent = max > 0 ? Int((Double(cur) / Double(max) * 100).rounded()) : cur
            b.charging = d[kIOPSIsChargingKey] as? Bool ?? false
            b.hasBattery = true
        }
        // The adapter still counts as connected when the helper switches it off to discharge.
        b.pluggedIn = IOPSCopyExternalPowerAdapterDetails() != nil
        return b
    }
}
