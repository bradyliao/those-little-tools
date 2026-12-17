# Little Tools

> **Not licensed for use.** This project is in development. The code is public to view only; you may not use, copy or redistribute it. See [LICENSE](LICENSE).

One native Mac app (Swift + SwiftUI, no third-party code) with the small tools I want on every Mac.
A sidebar of tools, plus one menu bar icon whose popup shows the tools you pick.

| Tool | What it does | Built on |
|---|---|---|
| **Menu Bar** | Choose which tools appear in the menu bar popup, and their order | SwiftUI `MenuBarExtra` |
| **File Names** | Finds names that break on Mac, Windows or Linux; edit the New Name column, then **Rename All** (undoable) | Swift rules, `FileManager` |
| **Temps & Fans** | Temperatures by part, fan speeds; set a fixed fan speed | IOKit SMC + HID sensors |
| **Battery** | Stop charging at 80%, use the battery down to 20% while plugged in, then charge again; scheduled full charge | SMC charge keys via the helper |
| **Clipboard** | Clipboard history with search and pins; skips password-manager copies | `NSPasteboard` |
| **Clean Drives** | Runs `dot_clean` on external drives, optionally removes `.DS_Store`, ejects | `/usr/sbin/dot_clean` |
| **Speed Test** | Download, upload, responsiveness; history | `/usr/bin/networkquality` |
| **Disk Space** | Interactive sunburst of what uses space; reveal or move to Trash | `FileManager` |
| **Shortcuts** | ⌘G searches Google for the selected text in any app; ⌃⌥⌘V opens the Finder selection in Visual Studio Code; add more search or open-in-app shortcuts | Carbon hot keys + Accessibility + AppleScript (Finder) |

Design follows Apple's Human Interface Guidelines — see [DESIGN.md](DESIGN.md). The plan is in [PLAN.md](PLAN.md).

---

## Build

**Requirements:** macOS 13 or later, Apple Silicon. Xcode 16+ **or** just the Command Line Tools with Swift 6 (`swift --version`). The code avoids `@State` so it builds without Xcode (see `ViewState` in `AppModel.swift`).

1. **Clone:** `git clone https://github.com/bradyliao/those-little-tools.git`
2. **Build:** `scripts/build.sh` → `build/Little Tools.app`
   - `scripts/build.sh --install` → also copies it to `/Applications`.
3. **First launch:** right-click the app → **Open** (it's ad-hoc signed, not notarized).

**No tools on the Mac?** Every push builds on GitHub Actions. Open the repo's **Actions** tab → latest **Build** run → download **Little-Tools** (a zip), then AirDrop it to the Mac.

---

## Permissions and the helper

| Feature | Needs | Where to allow |
|---|---|---|
| **Shortcuts** | Accessibility; Automation › Finder (asked the first time you open the Finder selection in an app) | System Settings › Privacy & Security › Accessibility / Automation |
| **Disk Space** (all folders) | Full Disk Access | System Settings › Privacy & Security › Full Disk Access |
| **Fans, Battery** | The root helper | **Install Helper…** button on either page (asks for your password once) |

- **Helper** → a small daemon at `/Library/PrivilegedHelperTools/local.littletools.helper`, started by launchd. It keeps the charge limit working when the app is closed.
  - **Stop or remove** → **Uninstall Helper…** on the Battery page. Charging and fans go back to normal.
  - **Log** → `/var/log/littletools-helper.log`
- **Signing** → `scripts/build.sh` signs with a self-signed certificate, "Little Tools Local", that it creates in your login keychain the first time. Because the signature stays the same, Accessibility and Automation permissions survive rebuilds. The first build asks once to let codesign use the key: enter your login password and click **Always Allow**. `LT_ADHOC=1 scripts/build.sh` uses an ad-hoc signature instead; then permissions reset after each rebuild.
- **Battery** → turn off **Optimized Battery Charging** in System Settings › Battery so the two don't fight.

---

## Known limits

- **Fans and charging** use undocumented SMC keys (the same ones TG Pro, AlDente and `batt` use). Apple can change them in a macOS update; if that happens, those two pages stop working and the rest keeps working.
- **⌘G** replaces Find Next in every app while the shortcut is on. Change it on the Shortcuts page.

---

## Development notes

- **`@State` needs Xcode** → in newer SDKs SwiftUI's `@State` is a macro whose plugin (`SwiftUIMacros`) ships only with Xcode, so a Command Line Tools build failed. The code uses `ViewState` + `@StateObject`; CI fails on any `@State` and also builds with the Command Line Tools only.
- **macOS 27 launch hang** → SwiftUI writes bindings (sidebar selection) back on every update; publishing unchanged values in `AppSettings` while the App scene observed it re-rendered forever. Settings setters ignore unchanged values; the App scene reads only `showMenuBarIcon` via `@AppStorage`.
- **`ScrollView` in the `MenuBarExtra` window** → collapses to 0 height in the self-sizing window; give it an explicit height.
- **Ad-hoc builds** (`LT_ADHOC=1`) → Accessibility must be granted again after each rebuild.
- Status, decisions and next steps: [PLAN.md](PLAN.md).
