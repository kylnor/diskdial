#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
TEAM="${SWEEPWARD_DEV_TEAM:?Set SWEEPWARD_DEV_TEAM to your Apple Development team ID}"
IDENTITY="${SWEEPWARD_DEV_IDENTITY:-Apple Development}"
xcodebuild -project Sweepward.xcodeproj -scheme Sweepward -configuration Debug \
  -destination 'platform=macOS' -derivedDataPath signed-ui-build \
  CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM="$TEAM" \
  CODE_SIGN_IDENTITY="$IDENTITY" \
  -only-testing:SweepwardUITests/SweepwardUITests/testWhatIsThisDoesNotSelectOrCollect \
  -parallel-testing-enabled NO -test-timeouts-enabled YES -maximum-test-execution-time-allowance 60 \
  test > /tmp/sweepward-explainer-signed-ui.log 2>&1
