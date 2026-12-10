#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
xcodebuild -project Sweepward.xcodeproj -scheme Sweepward -configuration Debug \
  -destination 'platform=macOS' -derivedDataPath build CODE_SIGNING_ALLOWED=NO \
  -only-testing:SweepwardUITests -parallel-testing-enabled NO \
  -resultBundlePath /tmp/sweepward-ui-review.xcresult test > /tmp/sweepward-gui-ui-test.log 2>&1
