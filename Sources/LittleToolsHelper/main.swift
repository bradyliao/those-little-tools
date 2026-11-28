import Foundation
import IOKit
import IOKit.pwr_mgt
import Shared

// Little Tools helper: a small root daemon started by launchd
// (/Library/LaunchDaemons/local.littletools.helper.plist).

setvbuf(stdout, nil, _IOLBF, 0)
signal(SIGPIPE, SIG_IGN)

guard getuid() == 0 else {
    print("littletools-helper must run as root (it is started by launchd).")
    exit(1)
}

let controller = Controller()
controller.queue.sync { controller.applyOnStart() }

// Socket: readable and writable by admin users (group "admin").
let fd: Int32
do {
    fd = try UnixSocket.listen(at: HelperInfo.socketPath, mode: 0o660)
    chown(HelperInfo.socketPath, 0, 80) // gid 80 = admin
} catch {
    print("littletools-helper: \(error)")
    exit(1)
}

Thread.detachNewThread {
    UnixSocket.serve(fd: fd) { data in
        controller.queue.sync { controller.handle(data) }
    }
}

// Periodic check every 10 seconds.
let timer = DispatchSource.makeTimerSource(queue: controller.queue)
timer.schedule(deadline: .now() + 10, repeating: 10)
timer.setEventHandler { controller.tick() }
timer.resume()

// Restore defaults on stop (launchctl bootout / uninstall).
var signalSources: [DispatchSourceSignal] = []
for sig in [SIGTERM, SIGINT] {
    signal(sig, SIG_IGN)
    let src = DispatchSource.makeSignalSource(signal: sig, queue: controller.queue)
    src.setEventHandler {
        controller.restoreDefaults()
        unlink(HelperInfo.socketPath)
        exit(0)
    }
    src.resume()
    signalSources.append(src)
}

// Sleep / wake.
var rootPort: io_connect_t = 0
var notifier: io_object_t = 0
var notifyPort: IONotificationPortRef?

// iokit_common_msg(...) values; the C macros aren't visible to Swift.
let msgCanSystemSleep: UInt32 = 0xE000_0270
let msgSystemWillSleep: UInt32 = 0xE000_0280
let msgSystemHasPoweredOn: UInt32 = 0xE000_0300

let powerCallback: IOServiceInterestCallback = { _, _, messageType, messageArgument in
    let arg = Int(bitPattern: messageArgument)
    switch messageType {
    case msgCanSystemSleep:
        IOAllowPowerChange(rootPort, arg)
    case msgSystemWillSleep:
        controller.queue.sync { controller.willSleep() }
        IOAllowPowerChange(rootPort, arg)
    case msgSystemHasPoweredOn:
        controller.queue.async { controller.tick() }
    default:
        break
    }
}

rootPort = IORegisterForSystemPower(nil, &notifyPort, powerCallback, &notifier)
if rootPort != 0, let port = notifyPort {
    CFRunLoopAddSource(CFRunLoopGetMain(), IONotificationPortGetRunLoopSource(port).takeUnretainedValue(), .defaultMode)
} else {
    print("littletools-helper: couldn't register for sleep notifications")
}

print("littletools-helper v\(HelperInfo.version) running")
CFRunLoopRun()
