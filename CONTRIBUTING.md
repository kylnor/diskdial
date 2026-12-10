# Contributing to Sweepward

Issues, bug reports, and pull requests are welcome.

## Design rules

Sweepward stays focused on one job: showing what occupies storage and letting you decide what stays. Keep these boundaries intact in any PR:

- **Explain only, never auto-clean:** The "What is this?" explainer must stay read-only. Never add auto-selection, "clean all safe" buttons, or deletion recommendations based on file age.
- **Metadata only:** Never read file contents, decode images, or send paths to a cloud API. Keep `FoundationModels` isolated inside `Sweepward/Services/ModelExplainer.swift`.
- **Honest coverage:** Unreadable directories, excluded mounts, symlinks, and missing Spotlight dates must stay visible as coverage gaps, never treated as empty or unused.
- **No telemetry or bundled adware:** Keep the app offline-first with zero analytics.

## Running checks before opening a PR

```sh
# 1. Privacy and explainer boundary check
python3 scripts/check-explainer-boundaries.py

# 2. SSH worker unit tests (macOS or Linux)
python3 -m unittest discover -s tests -v

# 3. Native macOS tests (Xcode 26+)
xcodebuild -project Sweepward.xcodeproj -scheme Sweepward -destination 'platform=macOS' \
  -derivedDataPath build CODE_SIGNING_ALLOWED=NO -only-testing:SweepwardTests test

# 4. Universal release build check
scripts/build.sh
```

## Upstream license

Sweepward is MIT-licensed and preserves upstream attribution for [OpenDisk](https://github.com/137137137/OpenDisk) in [LICENSE](LICENSE), [NOTICE](NOTICE), and [docs/UPSTREAM.md](docs/UPSTREAM.md).
