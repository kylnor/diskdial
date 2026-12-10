# Sweepward

See what fills your storage. Choose what stays.

Sweepward is a free, open-source native macOS disk-space analyzer with an interactive sunburst chart, largest-first file list, on-device "What is this?" explanations, and zero-daemon SSH remote scanning. Built on the MIT-licensed [OpenDisk](https://github.com/137137137/OpenDisk).

No subscription. No account. No telemetry. No background cleaner. Nothing gets deleted unless you select it and confirm.

Download the signed, notarized macOS release from [GitHub Releases](https://github.com/kylnor/sweepward/releases/latest) or visit [elorati.com/sweepward](https://elorati.com/sweepward/).

## What it does

- **Sunburst and largest-first list:** Scan your Mac, a mounted drive, or any folder. Click a folder to preview its breakdown in the sunburst, or double-click to drill in. Drag items into the Collector to review before moving them to Trash.
- **On-device "What is this?" explanations:** Click the `?` button on any row to see what a file or folder likely is, what created it, its size and observed contents, newest file change, latest recorded open (when Spotlight has it), and what happens if you delete it. Known macOS and Linux paths match locally first; on Apple Intelligence Macs running macOS 26+, unrecognized paths get a labeled on-device guess using metadata only. File contents never leave your Mac and are never read.
- **Zero-daemon SSH scanning:** Connect to any server with Python 3 using your existing `/usr/bin/ssh` config and keys. Sweepward streams an ephemeral metadata scanner over stdin, installs nothing on the server, and requires typing the hostname to confirm permanent remote deletion.

## Requirements

- **Running Sweepward:** macOS 15 or newer (Apple Silicon and Intel universal binary). On-device AI guesses require macOS 26+ with Apple Intelligence enabled; built-in path explanations and measured activity facts work on every supported Mac.
- **Building from source:** macOS 15+ and Xcode 26+.

## Build and test

```sh
# Build universal Release binary (unsigned)
scripts/build.sh

# Run native XCTest suite
xcodebuild -project Sweepward.xcodeproj -scheme Sweepward -destination 'platform=macOS' \
  -derivedDataPath build CODE_SIGNING_ALLOWED=NO -only-testing:SweepwardTests test

# Run SSH worker unit tests (Linux or macOS)
python3 -m unittest discover -s tests -v

# Verify explainer privacy and metadata-only boundaries
python3 scripts/check-explainer-boundaries.py
```

Optional launch arguments for scripting or testing:

```sh
open -a Sweepward --args --scan-path /path/to/folder
open -a Sweepward --args --ssh-host user@example-host --ssh-root /home/user
```

To sign, notarize, and package a local release with your own Developer ID:

```sh
SWEEPWARD_SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" \
SWEEPWARD_NOTARY_PROFILE="your-notary-profile" \
scripts/sign-and-notarize.sh
```

## Documentation

- [How to use Sweepward](docs/HOW_TO_USE.md)
- [Privacy and on-device AI boundaries](docs/PRIVACY.md)
- [Security and cleanup model](SECURITY.md)
- [Interface notes](DESIGN.md)
- [Upstream provenance](docs/UPSTREAM.md)
- [Contributing](CONTRIBUTING.md)

## License

MIT. Original upstream MIT license is preserved in [LICENSE](LICENSE) and [NOTICE](NOTICE). Built and open-sourced by [Kyle Northup](https://www.kylnor.com/) and [Elorati](https://elorati.com/).
