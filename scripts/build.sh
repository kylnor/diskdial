#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
xcodebuild -project Sweepward.xcodeproj -scheme Sweepward -configuration Release \
  -destination 'generic/platform=macOS' -derivedDataPath build \
  ARCHS='arm64 x86_64' ONLY_ACTIVE_ARCH=NO CODE_SIGNING_ALLOWED=NO build
