# Little Tools: review and plan (2026-11-28)

The goal: every tool feels as smooth as the app you'd otherwise install, without copying every feature. For each tool below:
- **Reference:** the app you use now.
- **What it gets right:** the design decisions worth keeping.
- **Ours now:** how the tool works today.
- **Proposal:** what to change, with a priority.

**Priorities**
- **P1:** fixes friction you'd hit every day. Do first.
- **P2:** clearly better, but less often needed.
- **P3:** nice to have. Skip unless you want it.

**How I tested.** I tested by reading each workflow in the code and checking CI screenshots of every page. CI runs on a cloud Mac that has no battery, fans, temperature sensors, external display or VS Code, so those parts are **not tested on real hardware**. Everything marked "verified" was checked in CI.

---

## Cross-cutting

| # | Proposal | Why | Pri |
|---|---|---|---|
| X1 | **One "Permissions" checklist** on the Menu Bar page (or first launch) covering Accessibility, Automation › Finder, Full Disk Access, and the helper. Each row shows a live status and an "Open Settings" button. | Today each page discovers its own missing permission only when you use it (that's why ⌘G failed silently). | P1 |
| X2 | **Global hotkey to open the menu bar popup**, for example ⌥⌘Space. | Maccy, CopyClip and iStat Menus are all keyboard-first. The popup is the app's front door, so it should be one keystroke away. | P1 |
| X3 | **Keyboard navigation in the popup:** arrow keys move between items, Return acts, Esc closes, and typing goes to the clipboard search. | Same reason. Right now the popup is mouse-only. | P1 |
| X4 | **Status values in the menu bar icon** (opt-in): show CPU temperature or battery % next to the icon, like TG Pro and AlDente do. | Glanceable without opening anything. | P2 |
| X5 | **Launch at login on by default**, after asking once. | The charge limit lives in the helper, but the clipboard history and shortcuts need the app running. | P2 |
| X6 | ✅ **Done:** stable code signature (see "Built tonight"). | Permissions no longer reset on every rebuild. | — |

## Clipboard (reference: CopyClip 2, Maccy)

**What they get right**
- **Paste directly:** picking an item pastes it into the app you were in, so you don't need ⌘V.
- **A hotkey opens the history:** ⇧⌘C in Maccy.
- **Type-to-search:** exact matches first, then fuzzy matches.
- **Ignore apps:** password managers and similar apps are never recorded.
- **Pause, or ignore the next copy:** Maccy uses ⌥-click on its icon.

**Ours now**
- **Records:** text, files and images, with pinning, search and a history size setting.
- **Privacy:** skips password-manager types (ConcealedType and TransientType).
- **Using an item:** clicking it only *copies* it. You still have to switch back and press ⌘V.

**Proposal**
1. **P1, paste directly:** picking an item in the popup closes it, re-activates the previous app and presses ⌘V. This needs Accessibility, which is now stable. Keep plain "Copy" as the ⌥-click alternative.
2. **P1, hotkey:** ⇧⌘V opens the popup with the search field focused (uses X2 and X3).
3. **P2, ignore list:** a setting for apps to never record, pre-filled with Passwords, 1Password and Keychain Access.
4. **P2, paste as plain text:** hold ⇧ while picking.
5. **P3, image dedupe:** hash each image so copying the same screenshot twice doesn't add a new entry.

## Displays (reference: MonitorControl) ✅ built tonight, needs your monitor

**What it gets right**
- The Mac's own brightness keys control the display under the pointer, and macOS's native brightness on-screen display appears.
- One slider can sync all displays.
- It falls back to software dimming when a display doesn't answer DDC.

**Ours now (new)**
- **Sliders:** one per external display, on the page and in the popup.
- **How it sets brightness:** DDC/CI over IOAVService, the same private API MonitorControl uses. Display matching uses the vendor, product and serial numbers.
- **Fallback:** gamma dimming that never goes below 15%, with an explanation on the page.
- **Status:** builds and renders in CI. The fallback path was exercised on CI's virtual display; real DDC is **untested**.

**Proposal**
1. **P1, brightness keys:** F1/F2 adjust the display under the pointer, with a small on-screen indicator. Needs Accessibility.
2. **P2, sync:** a "Sync with built-in display" option that follows the MacBook's own brightness, using ambient light.
3. **P2, contrast and volume:** sliders for these, hidden unless the monitor reports them.
4. **P3, schedules:** for example, dim at night.

## Battery (reference: AlDente)

**What it gets right**
- **Charge limit:** set from the menu bar icon.
- **Sailing range:** the battery floats between two values, and the range is drawn visually.
- **Heat Protection:** pauses charging when the battery is hot, with hysteresis and a 5-minute minimum so it doesn't flap.
- **Top Up:** charge to 100% now.
- **Calibration mode:** for occasional full cycles.
- **Status in the icon:** battery % shown in the menu bar.

**Ours now**
- **Already has:** limit, a start-charging-at value (that's sailing), use-battery-while-plugged-in, don't-charge-while-asleep, top up on a schedule and now, and the root helper.
- **Layout:** the page is long, and the two numbers are separate steppers.

**Proposal**
1. **P1, range slider:** one two-handled control from 20% to 100%, showing the current % as a marker on it. It replaces the two steppers and is easier to read.
2. **P1, compact view:** limit on/off and the current state ("Holding at 80% · on adapter") in one line.
3. **P2, Heat Protection:** pause charging above about 35 °C battery temperature, using the same hysteresis idea.
4. **P3, Calibration:** skip unless you want it. AlDente keeps it as a Pro extra for a reason: few people need it.

## Temps & Fans (reference: TG Pro)

**What it gets right**
- **One-click fan modes:** System / Max / Auto Max.
- **Auto Boost rules:** "if CPU > 80 °C, ramp fans", with a gradual ramp.
- **Menu bar readout:** a configurable temperature in the menu bar.
- **History graphs.**

**Ours now**
- Temperatures grouped by part (Chip, Battery and so on).
- Per-fan Automatic or Manual mode with an RPM slider, plus "Set All Fans to Automatic".
- Not tested on hardware.

**Proposal**
1. **P1, mode picker:** one segmented control for all fans: Automatic / Boost (one rule: above X °C, go to Y%) / Max. Hide per-fan RPM sliders under "Custom". Most people want the three modes, not RPM numbers.
2. **P2, menu bar readout:** hottest chip temperature in the icon (uses X4).
3. **P2, chart:** a 10-minute sparkline for the chip temperature on the page.
4. **P3, full rule editor:** skip; one boost rule covers most needs.

## Disk Space (reference: DaisyDisk)

**What it gets right**
- **Fast scans:** a few seconds, from low-level disk access plus parallelism.
- **Collector:** you drag items into a staging area, see the running total, then delete once.
- **Hidden and purgeable space:** shown, so the numbers add up to what Finder says.

**Ours now**
- **Speed:** `getattrlistbulk` and parallel scanning (built yesterday). About 10–15 s on your Mac; DaisyDisk takes under 5 s.
- **View:** sunburst chart plus a list. Right-click › Move to Trash, one item at a time.

**Proposal**
1. **P1, faster scan:** stop creating an object for every small file; group them into one "Smaller files" entry per folder, which is what DaisyDisk shows. That removes most memory allocation and the final sort, which is likely where the remaining time goes. Target: under 5 s.
2. **P1, Collector:** a bottom bar where you drop items, see the total, and trash them all at once. It's safer and faster than right-clicking each one.
3. **P2, "Other / hidden" segment:** the gap between the scan total and the disk's used space, labelled "System, snapshots and purgeable", so the chart matches Finder.
4. ✅ **Done:** hide macOS's Cryptex system volumes from the disk list (they showed as 4.2 MB "disks").

## Speed Test (reference: Ookla Speedtest)

**What it gets right**
- **Live progress:** a gauge that moves while it measures. You see that it's working, and roughly how fast.
- **Results:** ping, download and upload, plus a history list.

**Ours now**
- Uses macOS's built-in `networkquality`, which shows the result only at the end, about 20 s later.
- Results are download, upload and responsiveness, with a history list.

**Proposal**
1. **P1, live progress:** run `networkquality` in verbose mode and show "Measuring download… 312 Mbps" while it runs.
2. **P2, plain labels:** show latency in ms next to "responsiveness". Ookla users know ping; RPM is unfamiliar.
3. **P3, chart:** a history chart.

## Clean Drives (reference: CleanMyDrive, BlueHarvest)

**What they get right**
- **Clean on eject:** cleaning happens automatically when you eject a drive, so you never think about it.

**Ours now**
- Manual Clean… per drive, with an "eject when done" option.
- ✅ **Done:** read-only volumes are hidden, which also removes the Cryptex system volumes.

**Proposal**
1. **P1, clean and eject:** a "Clean & Eject" button per drive, plus an optional "Clean automatically when a non-Mac drive (exFAT, FAT, NTFS) is connected".
2. **P2, popup:** in the menu bar popup, show only non-Mac-formatted drives. APFS drives don't get `._` files from Finder.

## File Names (reference: none specific; similar to OneDrive's and Synology's name checks)

**Ours now**
- Choose or drop a folder, list the names that break on Windows, Linux or Mac, show a suggested name, rename them all, and undo.
- The workflow is sound.

**Proposal**
1. **P2, Finder service:** right-click a folder › Services › Check File Names, so you don't have to open the app first.
2. **P3, rename preview:** an old → new diff before renaming. The current list already shows both names.

## Shortcuts (reference: PopClip, Alfred-style web searches)

**What they get right**
- **Search action:** searches the selected text. PopClip uses a `***` placeholder, and ⌥ wraps the text in quotes.
- **Per-app actions:** some actions only appear in certain apps.

**Ours now**
- **Search:** ⌘G searches Google for the selected text.
- **New tonight:** ⌃⌥⌘V opens the Finder selection in VS Code.
- **New tonight:** a "Last Used" line explains every failure.

**Proposal**
1. **P1, check ⌘G on your Mac:** confirm it works once Accessibility is granted to the newly signed build.
2. **P2, "Open in Terminal here":** a Finder action using the same open-in-app mechanism.
3. **P3, PopClip-style bubble:** skip. It's a whole app of its own.

## Menu bar popup (reference: iStat Menus combined mode, Stats)

**What they get right**
- **Combined item:** one menu bar item with a dropdown of sections.
- **Reorderable sections:** you can turn each one on or off.

**Ours now**
- **Same model:** one icon, a popup made of the tools you pick, which you can reorder.
- **Height bug fixed:** the tool list's scroll area had collapsed to zero height (fixed yesterday).

**Proposal:** X2 and X3 above. Also show each section collapsed to a one-line summary, with a click to expand it, so the popup stays short with five or more tools turned on.

---

## Suggested order

1. **Batch A (P1, daily friction):**
   - X1 Permissions checklist
   - X2 and X3, popup hotkey and keyboard navigation
   - Clipboard paste-directly and ⇧⌘V
   - Display brightness keys
   - Battery range slider
   - Fan mode picker
   - Disk Space speed and Collector
   - Speed Test live progress
   - Clean & Eject
2. **Batch B (P2):** whatever P2 items you pick.

I'd build Batch A on a branch so you can compare it side by side with `main`. Tell me which items to drop or add.

## Built tonight (branch `shortcuts-vscode`)

- **Signing:** stable self-signed certificate signing. Verified in CI: the signature's requirement is identical across rebuilds.
- **Displays tool:** DDC brightness with a software fallback. Builds; the fallback was exercised in CI; real DDC is untested.
- **Shortcuts:**
  - Open in VS Code (⌃⌥⌘V)
  - Open-in-any-app presets
  - "Last Used" status line
- **Cryptex volumes:** hidden from Disk Space and Clean Drives.

## Sources

- **AlDente:** [release notes](https://www.github.com/AppHouseKitchen/AlDente-Charge-Limiter/releases), [changelog](https://apphousekitchen.com/changelog/)
- **Maccy:** [App Store](https://apps.apple.com/us/app/maccy/id1527619437), [Digital Trends](https://www.digitaltrends.com/computing/i-used-a-free-app-to-fix-my-biggest-problem-with-macos/)
- **CopyClip 2:** [App Store](https://apps.apple.com/app/id1020812363), [sspai review](https://sspai.com/post/31796)
- **MonitorControl:** [README](https://github.com/MonitorControl/MonitorControl/blob/main/README.md)
- **TG Pro:** [product page](https://tunabellysoftware.com/tgpro/), [release notes](https://www.tunabellysoftware.com/tgpro/releasenotes/), [review](https://thesweetbits.com/tools/tg-pro-review/)
- **DaisyDisk:** [guide](https://daisydiskapp.com/guide/4/en/TipsAndTricks/), [specs](https://daisydiskapp.com/specs/), [MacPaw review](https://macpaw.com/reviews/daisydisk-review)
- **PopClip:** [actions guide](https://popclip.app/guide/actions)
- **iStat Menus:** [help](https://bjango.com/help/istatmenus7/menus/)
- **Stats:** [GitHub](https://github.com/exelban/stats)

---

## The user's decisions (2026-11-29)

| Item | Decision |
|---|---|
| X1 | Make it a full **Settings window for the whole app**: General, Permissions, Menu Bar, Shortcuts, plus a section for each tool. |
| X2 | Popup hotkey: still to discuss. **Later:** a Launchpad-style app launcher, to be discussed separately. |
| X3 | Popup keyboard navigation: yes. |
| X4 | Status values in the menu bar icon: **P1**. |
| X5 | Launch at login by default: **P1**. |
| Clipboard | Write the full spec first (draft below). Item 5 (dedupe) is P2 and applies to text as well as images. The rule (consecutive copies only, or anywhere in history) is still open. |
| Displays | Write the full spec first (draft below). |
| Battery 4 (Calibration) | P2. |
| Temps 1 | Fan modes are **System / Max / Auto Max**. |
| Speed Test 2 | Show **ping** (ms) instead of responsiveness. He also asked about picking the server location (see the answer in chat). |
| Clean Drives 1 | Question: why Clean & Eject? (answered in chat) |
| File Names 1 | P3. |
| Shortcuts 3 | PopClip-style bubble: probably not needed (explained in chat). |

### Clipboard: draft spec (for review)

**Capture**
- Records plain text, rich text, images, files and links.
- Skips anything an app marks as concealed or transient (password managers).
- Never records from apps on an **ignore list**, pre-filled with Passwords, 1Password and Keychain Access.
- **Pause** recording, or **ignore only the next copy**.
- History size from 50 to 1000. Pinned items don't count toward it and never expire.
- **Duplicates:** to decide, either only when the same thing is copied twice in a row, or anywhere in the history (the older copy moves to the top).

**Open and use**
- **⇧⌘V** opens the history with the search field focused. Open question: does it appear at the pointer or under the menu bar icon?
- Type to search.
- **↑ / ↓** move between items.
- **Return** pastes into the app you were in.
- **⌥Return** copies only.
- **⇧Return** pastes as plain text.
- **⌘1–⌘9** paste the first nine items.
- **⌘P** pins the selected item; **⌘⌫** deletes it.
- Hover shows a preview of long text or images.

**Manage (the page)**
- The full list, filtered by type (text, image, file) and by source app.
- Clear all except pinned items.
- **Storage:** stays on this Mac only.

**Open questions**
- Keep the original formatting when pasting, or paste plain text by default?
- Should the history open at the pointer or under the menu bar icon?
- Which duplicate rule?

### Displays: draft spec (for review)

**Control**
- A brightness slider for each external display.
- The Mac's **brightness keys** work on the display under the pointer, with an on-screen level indicator. Alternative: they control all displays.
- **Step size:** 16 steps like macOS. **⌥⇧ + key** gives fine steps, also like macOS.
- **Sync with the built-in display** (optional): external displays follow the MacBook's own brightness, which adjusts to the room light.
- **Contrast and volume** sliders, only when the monitor supports them. Optionally, the volume keys control the monitor's speakers.

**Reliability**
- Remember each display's level and restore it after sleep or reconnecting.
- **Fallback:** software dimming when a display doesn't answer DDC, plus an optional "extra dim" below the hardware minimum.

**Later**
- Schedules (dim at night).

**Open questions**
- Which monitors do you use, and how are they connected (USB-C, HDMI, a dock)?
- Should the brightness keys control the display under the pointer, or all displays?

## The user's decisions, round 2 (2026-11-29)

**Settings (X1)**
- The Settings window holds only app-wide settings: General (launch at login, Dock icon) and Permissions.
- Menu Bar and Shortcuts keep their own pages, and each tool's settings stay on its page.

**Popup hotkey (X2)**
- Not wanted. **Next round:** a Launchpad-style app launcher.

**Speed Test**
- Show **ping**.
- Show **which server** the test uses, and its location.

**Clean Drives**
- No auto-clean. The existing "Eject the drive when done" switch covers Clean & Eject.

**File Names**
- Rename preview: skip.

**New tool: window tiling (reference: Magnet)**
- Spec below, to confirm.

### Clipboard: final spec

- **Duplicates:** ignore a copy only when it's the same as the previous copy. This applies to text, images and files.
- **History size:** up to 50 items. Pinned items are extra.
- **Click an item:** it becomes the current clipboard and you paste it yourself. This is the main way the user uses it, and it's how it works today.
- **Popup keyboard:** type to search, **↑ / ↓** to move, **Return** pastes into the app you were in.
- **Hover:** shows a preview of long text or images.
- **Kept from the draft:** password-manager types are skipped, the ignore list, Pause, and storage only on this Mac.
- **Dropped:** ⌥/⇧Return variants, ⌘1–9, filters.

### Displays: final spec

- **Feels like Apple's own controls:** same 16 steps, the system-style level indicator, and ⌥⇧ for fine steps.
- **Brightness keys:** act on the display under the pointer.
- **Works on any screen:** DDC where the screen supports it; otherwise software dimming, which works on every screen, including TVs, projectors and DisplayLink docks.
- **Extra dim:** optional dimming below the hardware minimum, down to fully black, like the app the user uses now.
- **Options:**
  - Sync with the built-in display
  - Brightness keys control all displays
  - Volume keys control the monitor's speakers (DDC screens only)

### Window tiling: draft spec (reference: Magnet)

**Snap**
- Drag a window to a screen edge or corner and it snaps to the left or right half, a quarter, or full screen (the top edge maximizes).
- A preview shows where it will snap.

**Keyboard (Magnet-style defaults, changeable)**

| Action | Keys |
|---|---|
| Left or right half | ⌃⌥ ← / → |
| Top or bottom half | ⌃⌥ ↑ / ↓ |
| Quarters | ⌃⌥ U / I / J / K |
| Thirds | ⌃⌥ D / F / G |
| Two-thirds | ⌃⌥ E / T |
| Maximize | ⌃⌥ Return |
| Center | ⌃⌥ C |
| Restore | ⌃⌥ ⌫ |
| Next / previous display | ⌃⌥⌘ → / ← |

**Other**
- **Menu:** the same actions are in the menu bar popup and the Tools menu.
- **Needs:** Accessibility, which the app already has.
- **Note:** macOS 15+ already has basic tiling (drag to the edges, Fn-⌃ + arrows). Little Tools adds thirds, quarters by keyboard, custom shortcuts and next-display, and can turn off macOS's version so the two don't fight.

## The user's decisions, round 3 (2026-11-29)

- **Clipboard:** confirmed. In the popup, Return pastes into the app you were in. Clicking an item copies it, and the user pastes it themselves.
- **Window tiling:** moved to the next build.
- **New tool: file shelf (reference: Yoink).** Next build, together with window tiling. Draft spec below.

### File shelf: draft spec (reference: Yoink)

**Where it lives**
- A slim shelf on the **left edge** of the screen. It slides out only while you're dragging a file and the pointer nears that edge. Otherwise it stays hidden, with an optional thin handle.

**Park**
- Drop files or folders (from Finder or any app) onto the shelf to park them.
- The shelf keeps a **reference**, not a copy, so nothing is duplicated on disk.
- Items stay parked after restarts.
- Dropped text, links and images that don't exist as files are saved as small files in the app's own folder.

**Take out**
- Drag an item off the shelf to any folder or app.
- It **leaves the shelf** once dropped. Holding ⌥ keeps it on the shelf.

**Manage**
- Each item shows a thumbnail and its name. Hover shows the full path.
- Right-click offers Show in Finder, Quick Look and Remove.
- A Clear button empties the shelf.
- **Stacks:** several files dropped together stay as one stack that you can drag out together or expand.

**Options**
- Which edge (default: left).
- Show the shelf only while dragging, or always show the handle.

## Batch A: built (branch `batch-a`, 2026-11-29)

| Item | What changed | Checked |
|---|---|---|
| Settings | New **Permissions** tab with a live checklist: Accessibility, Automation › Finder, Full Disk Access, and the helper. General and Sidebar tabs unchanged. | Builds. In CI the Settings window didn't open for the screenshot, so the tab hasn't been seen yet. |
| Launch at login | Turned on the first time the app runs from /Applications. Turning it off in Settings sticks. | Builds. Not run on a real Mac. |
| Menu bar readouts | Menu Bar page › "Next to the Icon": chip temperature and battery %, updated every 5 s. | Page shown in CI. Values need real sensors. |
| Clipboard | **Duplicates:** the same copy twice in a row is kept once (text, images and files). **History:** up to 50 items. **Ignored apps:** list on the page. **Popup:** ↑↓, Return pastes into the previous app, clicking copies. **Hover:** preview of long text or images. | Builds. Pasting and hover not exercised in CI. |
| Displays | **Keys:** the brightness keys change the display under the pointer, with a 16-step level indicator; ⌥⇧ gives fine steps. **Extra dim:** down to black. **Options:** keys control all displays, volume keys for monitor speakers, sync with the built-in display. **Volume slider:** shown when the monitor reports volume. | Software path shown in CI. DDC, keys, sync and volume need a real monitor. |
| Fans | **Modes:** System / Max / Auto Max, run by the helper so they keep working with the app closed. Auto Max: full speed from a set temperature (default 85 °C) until it's 10° cooler and at least a minute has passed. Per-fan speeds sit under "Custom speed per fan". The popup has the mode picker. | Builds. No fans in CI. **The helper version went from 1 to 2, so reinstall the helper.** |
| Battery | One range slider (start at / stop at) with a marker for the current charge. | Shown in CI. |
| Disk Space | **Speed:** files under 1 MB are grouped per folder; warm scan 18 s → 12 s on CI's /Applications (1.04M files), totals still match `du`. **Collector:** a bar at the bottom; drag items in or right-click › Add to Collector, then Move to Trash once. | Benchmark in CI. Collector not exercised. |
| Speed Test | **Live:** speed while testing, from the network counters. **Ping:** in ms, instead of responsiveness. **Server:** city and country, from the server name (e.g. "ussjc2-…" → San Jose, United States). | Builds. The JSON field was confirmed on the CI Mac; a full test wasn't run through the app. |
| Fixes | Cryptex volumes hidden. Displays slider width. Clearer message when the brightness-key tap fails. | CI. |
