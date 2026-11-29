import Foundation

/// Messages between the app and the root helper. One JSON object per connection.
public enum HelperInfo {
    public static let socketPath = "/var/run/local.littletools.helper.sock"
    public static let label = "local.littletools.helper"
    public static let installedBinary = "/Library/PrivilegedHelperTools/local.littletools.helper"
    public static let plistPath = "/Library/LaunchDaemons/local.littletools.helper.plist"
    public static let configPath = "/Library/Application Support/Little Tools/helper-config.json"
    public static let version = 2
}

public struct TopUpSchedule: Codable, Equatable {
    /// 0 = every day, 1 = Sunday ... 7 = Saturday (Calendar weekday numbers).
    public var weekday: Int = 0
    public var hour: Int = 7
    public var minute: Int = 0
    public var enabled: Bool = false
    public init() {}
}

public struct BatteryConfig: Codable, Equatable {
    public var enabled: Bool = false
    /// Stop charging at this level.
    public var maxPercent: Int = 80
    /// Start charging again at this level.
    public var minPercent: Int = 20
    /// While plugged in and above max, run from the battery (adapter off) until min.
    public var dischargeOnAC: Bool = true
    /// Do not charge while the Mac sleeps (charging state can't be watched while asleep).
    public var stopWhenSleeping: Bool = true
    /// Charge to 100% once at a scheduled time, then go back to the limit.
    public var topUp: TopUpSchedule = TopUpSchedule()
    public init() {}
}

/// TG Pro-style fan modes.
public enum FanMode: String, Codable {
    /// macOS controls the fans.
    case system
    /// All fans at full speed.
    case max
    /// macOS controls the fans until the chip reaches a set temperature, then full speed
    /// until it's 10 °C cooler (and at least a minute has passed).
    case autoMax
}

public struct HelperConfig: Codable, Equatable {
    public var battery = BatteryConfig()
    /// Fan index -> manual RPM. Missing = automatic.
    public var manualFans: [String: Double] = [:]
    /// nil = custom per-fan speeds (or system, if `manualFans` is empty). Optional so old configs load.
    public var fanMode: FanMode?
    /// Auto Max threshold, °C.
    public var autoMaxCelsius: Double?
    public init() {}
}

public struct HelperRequest: Codable {
    public enum Command: String, Codable {
        case status, setBattery, setFan, setFanAuto, allFansAuto, topUpNow, cancelTopUp, setFanMode
    }
    public var cmd: Command
    public var battery: BatteryConfig?
    public var fan: Int?
    public var rpm: Double?
    public var fanMode: FanMode?
    public var celsius: Double?

    public init(cmd: Command, battery: BatteryConfig? = nil, fan: Int? = nil, rpm: Double? = nil,
                fanMode: FanMode? = nil, celsius: Double? = nil) {
        self.cmd = cmd
        self.battery = battery
        self.fan = fan
        self.rpm = rpm
        self.fanMode = fanMode
        self.celsius = celsius
    }
}

public struct HelperStatus: Codable, Equatable {
    public var version: Int
    public var config: HelperConfig
    public var batteryPercent: Int
    public var pluggedIn: Bool
    public var charging: Bool
    public var chargingInhibited: Bool
    public var adapterDisabled: Bool
    public var topUpActive: Bool
    /// Human readable: "Charging to 80%", "Holding at 80%", "Discharging to 20%", ...
    public var state: String
    public var chargeKeys: String
    public var lastError: String?
    /// Auto Max is currently running the fans at full speed.
    public var fanBoosting: Bool?

    public init(version: Int, config: HelperConfig, batteryPercent: Int, pluggedIn: Bool, charging: Bool,
                chargingInhibited: Bool, adapterDisabled: Bool, topUpActive: Bool, state: String,
                chargeKeys: String, lastError: String?) {
        self.version = version
        self.config = config
        self.batteryPercent = batteryPercent
        self.pluggedIn = pluggedIn
        self.charging = charging
        self.chargingInhibited = chargingInhibited
        self.adapterDisabled = adapterDisabled
        self.topUpActive = topUpActive
        self.state = state
        self.chargeKeys = chargeKeys
        self.lastError = lastError
    }
}

public struct HelperResponse: Codable {
    public var ok: Bool
    public var message: String?
    public var status: HelperStatus?
    public init(ok: Bool, message: String? = nil, status: HelperStatus? = nil) {
        self.ok = ok
        self.message = message
        self.status = status
    }
}
