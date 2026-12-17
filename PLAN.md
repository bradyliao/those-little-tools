# Little Tools — plan and progress

What the app is, how to build it and its limits: [README.md](README.md). Design rules: [DESIGN.md](DESIGN.md). Per-tool review, decisions and specs: [REVIEW.md](REVIEW.md).

---

## Status

- **2026-11-28** → all nine tools written; CI (GitHub Actions, macOS 15 runner, Swift 6.1) builds with 0 warnings and opens every page without a crash; file-name rules tested. Runs on the owner's Mac after the launch-hang fix (`a093e9d`).
- **2026-11-28** → Disk Space scan rewritten with `getattrlistbulk` + parallel threads: /Applications (1.04M files) 27–36 s cold / 18 s warm in CI (was 76–94 s), total matches `du`; 10–15 s on the owner's Mac.
- **2026-11-28** → stable self-signed signing, Displays tool, Shortcuts: open the Finder selection in VS Code; `REVIEW.md` written (per-tool review and plan).
- **2026-11-29** → Batch A scope decided over 3 rounds (`REVIEW.md`) and built: Settings Permissions tab, launch at login, menu bar readouts, Clipboard spec, Displays keys/OSD/extra dim, fan modes System/Max/Auto Max (helper v2), battery range slider, Disk Space small-file grouping + Collector, Speed Test live/ping/server.
- **2026-12-01** → Batch A approved and merged into `main` (`1f7f6ca`). Repo made public (free Actions minutes); LICENSE: all rights reserved, view only.
- **Not tested on real hardware:** most of fans, charging, Displays on a real monitor, ⌘G, dot_clean, the speed test (the CI runner is a VM with no battery, fans or sensors).

## Next steps

1. **Window tiling** (reference: Magnet) and **file shelf** (reference: Yoink, left edge) — draft specs in `REVIEW.md`.
2. Then discuss a Launchpad-style launcher.

## Decisions

| Date | Decision |
|---|---|
| 2026-11-28 | Swift + SwiftUI, native; prefer built-in tools (`networkquality`, `dot_clean`) so features don't get deprecated |
| 2026-11-28 | Apple Silicon only |
| 2026-11-28 | Build by cloning the repo and building locally (the Mac is often offline) |
| 2026-12-18 | Don't use GitHub to build: the owner's Mac does the builds; the `Build` workflow no longer runs on push or pull request, only if started by hand |
| 2026-11-28 | Keep ⌘G for Google search even though it replaces Find Next everywhere |
| 2026-11-28 | Follow Apple's HIG (the apple-design skill in `.claude/skills/apple-design/`) |
| 2026-11-28 | Each tool has a reference app (AlDente, TG Pro, CopyClip, DaisyDisk, MonitorControl…): match its smoothness, not every feature |
| 2026-11-28 | Sign builds with a self-signed certificate so permissions survive rebuilds |
| 2026-11-28 | Fans and charge limit go through a root launchd helper (SMC writes need root; the limit must work with the app closed), installed with an admin-password prompt, not SMAppService (the app isn't Developer-ID signed) — agent's design choice, not confirmed by the owner |
| 2026-11-28 | The menu bar popup is a window, not a menu: clipboard history and speed results are too rich for a menu (HIG allows this) — agent's design choice, not confirmed by the owner |
| 2026-11-29 | Settings window = app-wide only (General, Permissions); Menu Bar and Shortcuts keep their own pages; tool settings stay on their pages |
| 2026-11-29 | Clipboard: click copies; Return in the popup pastes; dedupe only consecutive copies; max 50 items |
| 2026-11-29 | Displays work on any screen (DDC where possible, software dimming otherwise); keys act on the display under the pointer |
| 2026-11-29 | No popup hotkey, no auto-clean of drives, no rename preview, no PopClip bubble |
| 2026-12-01 | Repo is public but not licensed for use while in development |

## Notes for agents

- **Crash and hang reports** → don't paste a huge one into chat (a 7.8 MB report overflowed the context); send the first ~300 lines or the file.
- **CI (manual runs only since 2026-12-18)** → screenshots each page (artifact `screenshots`); set the page with `defaults write local.littletools.app selectedTool <id>` before launch; `LT_DEBUG_POPUP=1` screenshots the popup; `LT_BENCH_SCAN=<dir>` benchmarks the disk scanner.
- **CI can't reproduce** macOS 27 problems (older SDK and OS); check fixes on the owner's Mac.

---

## Original plan (draft, 2026-11-28)

One native macOS app (Swift + SwiftUI, no third-party packages, no Python).
Window with a sidebar of tools + one menu bar icon whose popup shows the tools you pick.

### Architecture
- **Swift Package** (`Package.swift`) + a `build.sh` that runs `swift build` and wraps the binary into `Little Tools.app`.
  Needs only Xcode *or* the free Command Line Tools. No Xcode project file to maintain.
- **Not sandboxed, not App Store.** Sandboxing blocks most of these features (SMC, other apps' files, global hotkeys).
- **Privileged helper** (`local.littletools.helper`, runs as root via a LaunchDaemon) for things that write hardware state: fan speed and charge limit. The app talks to it over a local socket. Installed once with your admin password.
- Settings stored in `UserDefaults`; clipboard history in a JSON file in `~/Library/Application Support/Little Tools`.

### Sidebar tools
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

### Known trade-offs
- **⌘G** is "Find Next" in almost every app; a global ⌘G overrides that everywhere. Default can be ⌘G as asked, but you can change it in the Shortcuts page.
- Fan + battery control are the only parts not built on documented APIs. Nothing documented exists for them; every app (TG Pro, AlDente, batt) uses SMC the same way. I'll keep them isolated so they can be fixed or disabled without touching the rest.
- Unsigned app: first launch needs right-click → Open (or `xattr -dr com.apple.quarantine Little Tools.app`).

### Build without internet on the Mac
- I can't compile macOS apps in this cloud session (Linux). Options:
  - **A. GitHub Actions** builds `Little Tools.app` on a macOS runner → you download the zip on your phone → AirDrop to the Mac. Needs no tools on the Mac.
  - **B. Build locally** with `./build.sh` — needs Xcode or Command Line Tools already installed.

### Build order
1. App shell, sidebar, menu bar manager
2. File Name Checker, Clipboard, dot_clean, Network Speed (low risk)
3. Disk Space, Shortcuts
4. Helper + Temps & Fans + Battery (high risk, last)
