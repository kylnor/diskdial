# How to use Sweepward

## 1. Scan a drive or folder

Open Sweepward and pick a location from the start screen or the left sidebar:

- **Scan your startup disk** for the full picture. If macOS restricts protected directories, Sweepward prompts for Full Disk Access so you can open System Settings and relaunch cleanly.
- **Scan Home** or **Scan a Folder** to inspect a single project, Downloads, or an external drive.
- **Connect over SSH** to inspect a Linux or macOS server directly, without mounting SMB or installing any remote daemon.

Scan totals use allocated bytes on disk and deduplicate hard links. APFS snapshots, shared clone blocks, and open deleted files can still cause free space after deletion to differ from reported item sizes.

## 2. Read the sunburst and file list

The left pane lists files and folders largest first. The right pane draws a proportional sunburst chart of the current location.

- Single-click a folder to preview its contents inside the sunburst without leaving your current folder.
- Double-click a folder (or click a ring segment) to drill into it.
- Click the center of the sunburst (or press `Cmd+[` / `Cmd+Up`) to move up one level.
- Press `Space` to Quick Look any local file.

## 3. Ask "What is this?"

Every local and remote row has a `?` button. Click it to open a read-only explanation popover:

1. **Purpose and deletion impact:** Shows whether the item is a known system or tool location, an on-device AI guess, or unrecognized, plus a plain statement of what happens if you remove it.
2. **Measured facts:** Exact allocated size, observed file and subfolder counts, dominant extensions or filename prefix patterns, newest descendant file change, and latest recorded Spotlight open (local scans only).

Opening-record coverage is always shown explicitly. A missing opening record never means a file is unused. The explainer never selects items, adds them to the Collector, or deletes anything.

## 4. Collect and clean up

Sweepward never deletes automatically.

- **Local files:** Drag items into the Collector bar at the bottom right (or select them and press the collect shortcut), review the list, and move them to Trash.
- **Remote SSH files:** Select items, open cleanup review, inspect the exact paths, and type the SSH hostname to confirm. Remote deletion is permanent (there is no remote Trash). Sweepward validates the scanned identity of every selected descendant before deleting anything; changed files, remounted roots, or scan coverage gaps block cleanup.

## 5. Connect over SSH

1. Connect to the server once in Terminal so OpenSSH verifies and records its host key. Sweepward runs with `StrictHostKeyChecking=yes` and `BatchMode=yes` and never accepts unknown host keys automatically.
2. In Sweepward, click **Connect over SSH**, enter your SSH config alias or `user@hostname`, and pick a starting folder such as `~` or `/home/user`.
3. The server needs Python 3. Sweepward streams a temporary worker over stdin that returns metadata only and exits when the scan ends.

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
