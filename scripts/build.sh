#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
xcodebuild -project DiskDial.xcodeproj -scheme DiskDial -configuration Release \
  -destination 'generic/platform=macOS' -derivedDataPath build \
  ARCHS='arm64 x86_64' ONLY_ACTIVE_ARCH=NO CODE_SIGNING_ALLOWED=NO build
