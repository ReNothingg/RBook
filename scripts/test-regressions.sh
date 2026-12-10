#!/bin/zsh
set -euo pipefail
cd "$(dirname "$0")/.."
python3 scripts/regression-project.py
RBOOK_DEVICE_ID=${RBOOK_DEVICE_ID:-$(xcrun simctl list devices booted -j | python3 -c 'import json,sys; print(next(d["udid"] for devices in json.load(sys.stdin)["devices"].values() for d in devices if "iPad" in d["name"]))')}
xcodebuild test -project .build/Regression/RBookRegression.xcodeproj \
  -scheme RBookRegression -configuration Debug \
  -destination "platform=iOS Simulator,id=$RBOOK_DEVICE_ID" \
  -derivedDataPath .build/Regression/DerivedData \
  -parallel-testing-enabled NO \
  -resultBundlePath ".build/Regression/Results-$(date +%Y%m%d-%H%M%S).xcresult" \
  "$@"
