#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
xcodebuild -project DiskDial.xcodeproj -scheme DiskDial -configuration Debug \
  -destination 'platform=macOS' -derivedDataPath build CODE_SIGNING_ALLOWED=NO \
  -only-testing:DiskDialUITests -parallel-testing-enabled NO \
  -resultBundlePath /tmp/diskdial-ui-review.xcresult test > /tmp/diskdial-gui-ui-test.log 2>&1
