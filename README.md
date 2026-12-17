# DiskDial

See what fills your storage. Choose what stays.

DiskDial is a free, open-source native macOS disk-space analyzer with a machined precision sunburst dial, mass-weighted motion, an automatic "Safe to clear" quick-reclaim list, on-device Apple Intelligence "What is this?" explanations, and zero-daemon SSH remote scanning. Built on the MIT-licensed [OpenDisk](https://github.com/137137137/OpenDisk).

No subscription. No account. No telemetry. No silent background cleaner. Nothing gets trashed unless you click it.

Download the signed, notarized macOS release from [GitHub Releases](https://github.com/kylnor/diskdial/releases/latest) or visit [elorati.com/diskdial](https://elorati.com/diskdial/).

## What it does

- **Machined sunburst dial with mass-weighted inertia:** Scan your Mac, a mounted drive, or any folder. A folder catches for a beat when you click it, then breaks loose and turns, and a heavy folder takes longer than a light one. Going back unwinds the same way. Scrub or twist the dial on your trackpad, or drag its rim, with haptic clicks as major wedges pass the 12 o'clock index pointer. Tumbler sound is optional.
- **Automatic "Safe to clear" quick-reclaim list:** As soon as a scan finishes, DiskDial surfaces high-confidence reclaimable caches, Xcode `DerivedData` / `Archives` / simulators, project `node_modules` and build output, and `Downloads` `.dmg`/`.pkg` installers, separated into **Regenerates automatically** and **Review first**. Click any row to rotate that wedge straight to 12 o'clock on the dial, reveal it in Finder, or move it to the Trash. Copies that ship inside apps or installed tools are never listed.
- **Uninstall an app with its files:** Select an app to see everything that belongs to it, with sizes. Caches, settings, logs and background helpers are checked; folders that might hold your own work are listed but left for you to decide. Everything goes to the Trash.
- **On-device "What is this?" explanations:** Click the `?` button on any row to see what a file or folder likely is, what created it, its size and observed contents, newest file change, latest recorded open (when Spotlight has it), and what happens if you delete it. Known macOS and Linux paths match locally first; on Apple Intelligence Macs running macOS 26+, unrecognized paths get a labeled on-device guess using metadata only. Explanations never read what is inside your files, and nothing leaves your Mac.
- **Zero-daemon SSH scanning:** Connect to any server with Python 3 using your existing `/usr/bin/ssh` config and keys. DiskDial streams an ephemeral metadata scanner over stdin, installs nothing on the server, and requires typing the hostname to confirm permanent remote deletion.

## Requirements

- **Running DiskDial:** macOS 15 or newer (Apple Silicon and Intel universal binary). On-device AI guesses require macOS 26+ with Apple Intelligence enabled; built-in path explanations, "Safe to clear", and measured activity facts work on every supported Mac.
- **Building from source:** macOS 15+ and Xcode 26+.

## Build and test

```sh
# Build universal Release binary (unsigned)
scripts/build.sh

# Run native XCTest suite
xcodebuild -project DiskDial.xcodeproj -scheme DiskDial -destination 'platform=macOS' \
  -derivedDataPath build CODE_SIGNING_ALLOWED=NO -only-testing:DiskDialTests test

# Run SSH worker unit tests (Linux or macOS)
python3 -m unittest discover -s tests -v

# Verify explainer privacy and metadata-only boundaries
python3 scripts/check-explainer-boundaries.py
```

Optional launch arguments for scripting or testing:

```sh
open -a DiskDial --args --scan-path /path/to/folder
open -a DiskDial --args --ssh-host user@example-host --ssh-root /home/user
```

To sign, notarize, and package a local release with your own Developer ID:

```sh
DISKDIAL_SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" \
DISKDIAL_NOTARY_PROFILE="your-notary-profile" \
scripts/sign-and-notarize.sh
```

## Documentation

- [How to use DiskDial](docs/HOW_TO_USE.md)
- [Privacy and on-device AI boundaries](docs/PRIVACY.md)
- [Security and cleanup model](SECURITY.md)
- [Interface notes](DESIGN.md)
- [Upstream provenance](docs/UPSTREAM.md)
- [Contributing](CONTRIBUTING.md)

## License

MIT. Original upstream MIT license is preserved in [LICENSE](LICENSE) and [NOTICE](NOTICE). Built and open-sourced by [Kyle Northup](https://www.kylnor.com/) and [Elorati](https://elorati.com/).
