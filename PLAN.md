# Little Tools — plan (draft for review)

One native macOS app (Swift + SwiftUI, no third-party packages, no Python).
Window with a sidebar of tools + one menu bar icon whose popup shows the tools you pick.

## Architecture
- **Swift Package** (`Package.swift`) + a `build.sh` that runs `swift build` and wraps the binary into `Little Tools.app`.
  Needs only Xcode *or* the free Command Line Tools. No Xcode project file to maintain.
- **Not sandboxed, not App Store.** Sandboxing blocks most of these features (SMC, other apps' files, global hotkeys).
- **Privileged helper** (`local.littletools.helper`, runs as root via a LaunchDaemon) for things that write hardware state: fan speed and charge limit. The app talks to it over a local socket. Installed once with your admin password.
- Settings stored in `UserDefaults`; clipboard history in a JSON file in `~/Library/Application Support/Little Tools`.

## Sidebar tools
| # | Tool | How (built-in / stable mechanism) | Risk |
|---|------|-----------------------------------|------|
| 0 | **Menu Bar Manager** | `MenuBarExtra` (SwiftUI). Checkbox + drag order for which tools show in the popup. | Low |
| 1 | **File Name Checker** | Pure Swift rules: Windows reserved names (CON, PRN, AUX, NUL, COM1-9, LPT1-9), illegal chars `<>:"/\|?*`, control chars, trailing dot/space, 255-byte limit; macOS `:`/`/`; Linux `/` and NUL. Table: *Current name* / *New name* (editable, pre-filled with a suggested fix) → **Apply All** (`FileManager.moveItem`). Option to scan subfolders. | Low |
| 2 | **Temps & Fans** | Read: `AppleSMC` via IOKit (fans, Intel temps); Apple Silicon temps via `IOHIDEventSystem` (private but used by every monitor app for years). Set: SMC keys `F0Md`/`F0Tg` through the helper. Modes: Auto / fixed RPM. | **High** — undocumented; Apple has changed fan keys before |
| 3 | **Battery Charging** | Helper writes SMC charge-inhibit keys (Apple Silicon `CH0B`/`CH0C`, newer firmware `CHTE`; adapter-off `CH0I` for forced discharge). Rules: stop at max (80%), resume at min (20%), optional "discharge to max while plugged in" and time schedule. Read state with IOKit `IOPSCopyPowerSourcesInfo`. | **High** — same as fans |
| 4 | **Clipboard** | Poll `NSPasteboard.changeCount` every 0.5 s. History (text, images, file URLs), search, pin, click to copy back, size limit, ignore password managers (`org.nspasteboard.ConcealedType`). | Low |
| 5 | **dot_clean** | List mounted external volumes (`FileManager.mountedVolumeURLs`), run `/usr/sbin/dot_clean -m` on the chosen one, show output; optional eject after. | Low |
| 6 | **Network Speed** | Run `/usr/bin/networkquality -c` (JSON output), show download / upload / responsiveness; history list. | Low |
| 7 | **Disk Space** | Scan folder with `FileManager` (allocated sizes), interactive sunburst drawn in SwiftUI `Canvas`, click to drill down, reveal in Finder / move to Trash. Full Disk Access needed for some folders. | Low-medium |
| 8 | **Shortcuts** | Global hotkey via Carbon `RegisterEventHotKey` (old but still the standard). Action "Search Google for selection": reads selected text via Accessibility API (`AXSelectedText`), falls back to simulated ⌘C, opens `https://www.google.com/search?q=…` in the default browser. Shortcut is configurable; more actions can be added later. | Medium — needs Accessibility permission |

## Known trade-offs
- **⌘G** is "Find Next" in almost every app; a global ⌘G overrides that everywhere. Default can be ⌘G as asked, but you can change it in the Shortcuts page.
- Fan + battery control are the only parts not built on documented APIs. Nothing documented exists for them; every app (TG Pro, AlDente, batt) uses SMC the same way. I'll keep them isolated so they can be fixed or disabled without touching the rest.
- Unsigned app: first launch needs right-click → Open (or `xattr -dr com.apple.quarantine Little Tools.app`).

## Build without internet on the Mac
- I can't compile macOS apps in this cloud session (Linux). Options:
  - **A. GitHub Actions** builds `Little Tools.app` on a macOS runner → you download the zip on your phone → AirDrop to the Mac. Needs no tools on the Mac.
  - **B. Build locally** with `./build.sh` — needs Xcode or Command Line Tools already installed.

## Build order
1. App shell, sidebar, menu bar manager
2. File Name Checker, Clipboard, dot_clean, Network Speed (low risk)
3. Disk Space, Shortcuts
4. Helper + Temps & Fans + Battery (high risk, last)
