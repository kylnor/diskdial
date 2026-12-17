# DiskDial

A focused native Mac utility: see what occupies storage, choose what stays, reclaim space deliberately. Local and SSH locations share the sunburst and largest-first list. No performance booster, AI cleaner, background scheduler, or automatic deletion.

## Interface

Keep the upstream native split view and spatial chart. Use system typography with tabular numbers for byte counts. Adaptive native window and control surfaces; accent teal #157F8A, chart cyan #299EBC, blue #487DD1, plum #9A6AAD, orange #D68B38, green #5BA586 and rose #CC6B82. The sunburst carries the color, the shell stays quiet. Left-aligned labels, explicit sizes, full paths available, standard focus and keyboard behavior.

SSH scans display a server badge, host, and root path alongside live progress, coverage warnings, and a cancel button. Remote paths stay strictly out of Finder, Quick Look, and local cleanup. When you clean up remote items, DiskDial lists the host and exact paths and asks you to type the hostname. Local cleanup moves items to Trash by default. Remote deletion is always permanent and states that plainly.

Scan errors and exclusions are coverage gaps, never evidence that a directory is empty. Cancelled/disconnected scans remain visibly incomplete and cannot authorize remote cleanup.

A single selected folder previews its contents in the chart without navigating the file list. Opening the folder still navigates. Multi-selection stays available for cleanup; the chart returns to the current location when there is no single selected folder.

Two drawers sit under the file list. Details names the selected item, or the folder on screen, says what it is and whether it can go, then lists what is inside with a plain meaning for each row. Its height follows the window, never the text. Safe to clear has its own bar below and is always present, also while scanning and when there is nothing to clear. The two use one header height, so opening, selecting or scanning never shifts the dial. A row in Details selects that item in the list. Details never calls an unrecognized folder safe.

Uninstall opens from Details for a selected app, in one sheet of fixed size. The full list stays visible up to the button, and the button names the size that will move. Folders that might hold personal work sit in their own section, unchecked. Files that need an administrator password are listed as staying. A notice that the app is open replaces the subtitle, so nothing shifts. The sheet only ever moves items to the Trash.
