# How to use DiskDial

## 1. Scan a drive or folder

Open DiskDial and pick a location from the start screen or the left sidebar:

- **Scan your startup disk** for the full picture. If macOS restricts protected directories, DiskDial prompts for Full Disk Access so you can open System Settings and relaunch cleanly.
- **Scan Home** or **Scan a Folder** to inspect a single project, Downloads, or an external drive.
- **Connect over SSH** to inspect a Linux or macOS server directly, without mounting SMB or installing any remote daemon.

Scan totals use allocated bytes on disk and deduplicate hard links. APFS snapshots, shared clone blocks, and open deleted files can still cause free space after deletion to differ from reported item sizes.

## 2. Read and scrub the DiskDial

The left pane lists files and folders largest first. The right pane renders a machined sunburst dial with 72 rotating degree ticks, a fixed 12 o'clock index pointer, and a tabular monospace hub readout.

- Two-finger scroll vertically or twist on your trackpad over the dial to scrub it smoothly. Major wedges trigger a subtle haptic tick as they cross 12 o'clock.
- Single-click a folder in the list to preview its contents on the dial, or click any folder wedge directly to open it. The wedge catches for a beat, then turns open, and heavier folders take longer.
- Click the center hub (or press `Cmd+[` / `Cmd+Up`) to unwind back up one level.
- Click the speaker at the bottom right of the dial to turn the tumbler sound on or off.
- Press `Space` to Quick Look any local file.
- The **Details** drawer under the list says what the selected item is and whether it can go, then says the same for everything inside it. Use Hide to close it.

## 3. Review "Safe to clear"

The **Safe to clear** bar sits at the bottom of the list, below Details. After a local scan it shows the caches and installers DiskDial found.

- Expand it to see items grouped into **Regenerates automatically** (app caches, Xcode `DerivedData`, Homebrew/npm/pip/Cargo caches, and `node_modules`, `.next`, `.build` or Rust `target` folders that sit beside their project file) and **Review first** (Trash, logs, Xcode `Archives`, simulators, Docker disk image, Python environments, project `build` folders, `.dmg`/`.pkg` installers in `Downloads`).
- Click any item to rotate its wedge straight to 12 o'clock on the dial.
- Use the Finder icon to inspect it, or click the Trash icon to move it to the Trash. Nothing in this list is ever deleted permanently. System-protected paths and folders that belong to installed apps or tools stay off it.
- The size on the closed bar counts only what regenerates automatically. Items to review are counted separately.

## 4. Ask "What is this?"

Every local and remote row has a `?` button. Click it to open a read-only explanation popover:

1. **Purpose and deletion impact:** Shows whether the item is a known system or tool location, an on-device AI guess, or unrecognized, plus a plain statement of what happens if you remove it.
2. **Measured facts:** Exact allocated size, observed file and subfolder counts, dominant extensions or filename prefix patterns, newest descendant file change, and latest recorded Spotlight open (local scans only).

Opening-record coverage is always shown explicitly. A missing opening record never means a file is unused. The explainer never selects items, adds them to the Collector, or deletes anything.

## 5. Collect and clean up

DiskDial never deletes automatically.

- **Local files:** Drag items into the Collector bar at the bottom right (or select them and press the collect shortcut), review the list, and move them to the Trash. The same bar also offers **Permanently Delete**, which asks first and cannot be undone.
- **Remote SSH files:** Select items, open cleanup review, inspect the exact paths, and type the SSH hostname to confirm. Remote deletion is permanent (there is no remote Trash). DiskDial validates the scanned identity of every selected descendant before deleting anything; changed files, remounted roots, or scan coverage gaps block cleanup.

## 6. Uninstall an app

Select an app and click **Uninstall…** in Details. One window lists the app and the files that belong to it, each with its size.

- **Checked:** the app, its caches, settings, logs and background helpers.
- **Not checked:** folders that might hold your own work, such as Application Support, containers, web data and app scripts. Look inside, then decide.
- **Staying on your Mac:** files that need an administrator password. DiskDial lists them and leaves them alone. If the app itself needs one, drag it to the Trash in Finder.
- If the app is open, quit it first. If another copy of the app is installed, its files stay.

Everything you keep checked goes to the Trash, so you can put it back. The app goes first: if it can't be moved, nothing else is touched.

## 7. Connect over SSH

1. Connect to the server once in Terminal so OpenSSH verifies and records its host key. DiskDial runs with `StrictHostKeyChecking=yes` and `BatchMode=yes` and never accepts unknown host keys automatically.
2. In DiskDial, click **Connect over SSH**, enter your SSH config alias or `user@hostname`, and pick a starting folder such as `~` or `/home/user`.
3. The server needs Python 3. DiskDial streams a temporary worker over stdin that returns metadata only and exits when the scan ends.

## Keyboard shortcuts

| Action | Shortcut |
|---|---|
| Go up one level | `Cmd+[` or `Cmd+Up` |
| Go forward | `Cmd+]` |
| Rescan from top | `Cmd+R` |
| Toggle sunburst inspector | `Opt+Cmd+I` |
| Undo last collect | `Cmd+Z` |
| Quick Look selected file | `Space` |
| Make text bigger / smaller / actual | `Cmd++` / `Cmd+-` / `Cmd+0` |
| Search current scan | `Cmd+F` |
