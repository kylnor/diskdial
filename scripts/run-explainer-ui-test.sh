#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
TEAM="${DISKDIAL_DEV_TEAM:?Set DISKDIAL_DEV_TEAM to your Apple Development team ID}"
IDENTITY="${DISKDIAL_DEV_IDENTITY:-Apple Development}"
xcodebuild -project DiskDial.xcodeproj -scheme DiskDial -configuration Debug \
  -destination 'platform=macOS' -derivedDataPath signed-ui-build \
  CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM="$TEAM" \
  CODE_SIGN_IDENTITY="$IDENTITY" \
  -only-testing:DiskDialUITests/DiskDialUITests/testWhatIsThisDoesNotSelectOrCollect \
  -parallel-testing-enabled NO -test-timeouts-enabled YES -maximum-test-execution-time-allowance 60 \
  test > /tmp/diskdial-explainer-signed-ui.log 2>&1
