# Little Tools — design rules

Source: Apple Human Interface Guidelines, via the `apple-design` skill in `.claude/skills/apple-design/` (from dickwu/apple-design-skill, MIT). Citations are `file.md › Heading`.

| Area | Rule for Little Tools | Source |
|---|---|---|
| **Navigation** | `NavigationSplitView` sidebar, one level, SF Symbols, system accent color for icons | `sidebars.md › Best practices` |
| **Sidebar** | User can hide tools and reorder them; Show/Hide Sidebar in the View menu | `sidebars.md › Best practices` |
| **Window** | System window, resizable, no custom chrome; no critical actions in a bottom bar | `windows.md`, `layout.md › Desktop (macOS)` |
| **Actions** | Primary actions (Rename All, Run Test, Scan) go in the window toolbar, at the top | `layout.md › Desktop (macOS)` |
| **Menu bar** | Every action also in the menu bar (a Tools menu); ⌘1–⌘9 jump to tools | `designing-for-macos.md › Best practices` |
| **Menu bar extra** | SF Symbol template icon; the user decides whether it shows | `the-menu-bar.md › Menu bar extras` |
| **Popup style** | HIG prefers a menu. Clipboard history and live speed results are too rich for a menu, so a window-style popup is used (allowed: "unless … too complex for a menu") | `the-menu-bar.md › Menu bar extras` |
| **Settings** | ⌘, Settings window for app-wide options only (Dock icon, launch at login, menu bar icon). Tool options stay on each tool's page | `settings.md › Task-specific options`, `› Desktop (macOS)` |
| **Type** | System text styles only (body 13 pt, nothing under 10 pt); monospaced digits for live numbers | `typography.md`, skill Lens 1 |
| **Color** | Semantic colors only; light and dark follow the system, no app appearance switch. Fixed colors only where they mean something (temperature, battery state) and always with a text value too | `color.md`, `dark-mode.md` |
| **Accessibility** | Every icon-only button has a label; nothing conveyed by color alone; full keyboard use | `accessibility.md` |
| **Feedback** | Status shown inline, not in alerts; progress views while working | `feedback.md`, `loading.md` |
| **Destructive actions** | Rename All, Move to Trash, dot_clean ask first with Cancel as default; renames can be undone | skill Lens 4 |
| **Tables** | Column headings are title-case nouns ("Current Name", "New Name"); middle truncation for paths | `lists-and-tables.md` |
| **Labels** | Buttons say what happens: "Rename 12 Files", not "Apply" | `writing.md` |

## Deliberate exceptions
- **⌘G for Google search** → overrides the standard "Find Next" shortcut in every app (`keyboards.md › Standard keyboard shortcuts`). Kept because the user asked for it; changeable on the Shortcuts page.
