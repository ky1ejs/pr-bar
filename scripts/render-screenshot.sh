#!/bin/bash
# Renders the README screenshot: the popover with invented pull requests, in
# light and dark, at 2x, to docs/screenshots/popover-light.png and
# popover-dark.png.
#
# It runs one unit test, ReadmeScreenshotTests in PRBarTests, which hosts the
# app's real PopoverView in an off-screen window with fake data and draws it
# into a bitmap. No token, no network and no screen capture permission are
# needed, and nothing is added to the app. Run it from the repository root:
#
#   scripts/render-screenshot.sh
#
# Derived data and the test log go to build/ (git-ignored).
set -euo pipefail

cd "$(dirname "$0")/.."
out="$PWD/docs/screenshots"
log="build/render-screenshot.log"
mkdir -p build "$out"

xcodegen generate >/dev/null

# xcodebuild passes TEST_RUNNER_<NAME> to the test process as <NAME>.
if ! TEST_RUNNER_PRBAR_SCREENSHOT_DIR="$out" xcodebuild test \
  -project PRBar.xcodeproj -scheme PRBar -destination 'platform=macOS' \
  -derivedDataPath build/DerivedData \
  -only-testing:PRBarTests/ReadmeScreenshotTests >"$log" 2>&1; then
  tail -n 40 "$log"
  echo "render-screenshot: the test failed; the full log is $log" >&2
  exit 1
fi

for name in light dark; do
  file="$out/popover-${name}.png"
  if ! grep -q "readme screenshot: wrote ${file}" "$log"; then
    echo "render-screenshot: the test passed but did not write $file; see $log" >&2
    exit 1
  fi
done
grep "readme screenshot:" "$log" | sort -u
