# Security and cleanup boundaries

Report security issues privately to the repository owner.

Scans read metadata. Cleanup is a separate user-confirmed operation. The UI never sends remote paths to Finder, Quick Look, local drags or local deletion. SSH destinations are validated and passed as process arguments; paths and selection snapshots travel as JSON on stdin. Only base64-encoded bundled code enters the SSH command string. SSH uses BatchMode and strict host-key verification, without forwarding.

Remote cleanup opens each ancestor relative to a held directory descriptor with O_NOFOLLOW, stays on the scanned device, validates the complete selected subtree before deletion, and rechecks identity during recursive removal. It never invokes rm or interpolates paths into a shell. System/account roots are protected. Scans with coverage gaps, incomplete receipts or disconnected streams cannot authorize cleanup. Remote deletion is permanent, with host-name confirmation. A failed or disconnected cleanup can have removed some selected items; the app invalidates the snapshot and requires a fresh scan.

These checks reduce accidental deletion and path-substitution risk. They are not a transaction or filesystem snapshot: another process can change a file between its final identity check and unlink, and SSH disconnects can obscure the last receipt. Do not clean actively changing application data. SSH keys, the chosen server and user account remain the trust boundary. The bundled worker is not a privileged service.
