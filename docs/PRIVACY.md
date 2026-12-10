# Privacy and on-device AI boundaries

Sweepward is local-first software. No account, no analytics, no crash reporter, no cloud LLM, and no background network calls.

## What stays on your Mac

- **File contents are never read.** Local scans read filesystem metadata (`getattrlistbulk` and optional Spotlight last-used attributes). Remote SSH scans read `lstat` metadata only.
- **No telemetry or update checks.** The upstream auto-updater and update feed were removed.
- **Saved SSH connections store only display name, host alias, and root path** in standard macOS app preferences. Keys and authentication remain in your own SSH configuration and Keychain.

## How "What is this?" works

Clicking `?` runs a two-tier lookup that never touches file contents and never makes a network request:

1. **Tier 1 (deterministic rules):** Anchored path rules for known macOS and Linux caches, developer build folders (`DerivedData`, `CoreSimulator`, `node_modules`, `.build`, `Pods`, `.venv`, Docker containers, package caches, Mail downloads, iOS backups). Remote paths use Linux rules and never call `FileManager` on your Mac.
2. **Tier 2 (on-device Apple Intelligence):** When Tier 1 has no match and the Mac runs macOS 26+ with Apple Intelligence enabled, `ModelExplainer.swift` (the only file in the app that imports `FoundationModels`) sends a typed `ItemMetadata` struct containing only the path, kind, and owning app hint. Dates, sizes, file contents, and child listings are excluded. Output is constrained to a short purpose and creator name, always labeled as an on-device AI guess with unknown deletion consequences, and times out after 10 seconds.

On macOS 15 to 25, or when Apple Intelligence is turned off, Tier 1 rules and measured size/activity facts still work normally, and unknown paths fall back quietly to "Not recognized."

## Automated boundary enforcement

`scripts/check-explainer-boundaries.py` verifies on every check that:

- Only `Sweepward/Services/ModelExplainer.swift` imports `FoundationModels`.
- None of the explainer models, services, or views reference `collector.add`, `removeItem`, `trashItem`, `onSelect`, `URLSession`, `Data(contentsOf:)`, `String(contentsOf:)`, or `FileHandle`.
- `KnownPaths.swift` never touches `FileManager`.
