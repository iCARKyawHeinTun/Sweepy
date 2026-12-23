#!/bin/bash
# Builds Sweepy (Release) and copies it into /Applications.
# Run from the Sweepy folder:  ./install.sh
set -euo pipefail
cd "$(dirname "$0")"

if [ ! -f Config/Secrets.xcconfig ]; then
  echo "Config/Secrets.xcconfig is missing. See the README, Install, step 3.5." >&2
  exit 1
fi
if grep -q "1234567890-abcdefg" Config/Secrets.xcconfig; then
  echo "Config/Secrets.xcconfig still has the example client ID. See the README, Install, step 3.5." >&2
  exit 1
fi
if ! command -v xcodegen >/dev/null; then
  echo "XcodeGen is not installed. Run: brew install xcodegen (README, Install, step 1)." >&2
  exit 1
fi
if ! xcodebuild -version >/dev/null 2>&1; then
  echo "Xcode is not set up. Install it from the App Store, open it once, then run:" >&2
  echo "  sudo xcode-select -s /Applications/Xcode.app" >&2
  exit 1
fi

echo "1/4 Running the rule tests..."
(cd SweepyCore && swift test 2>&1 | tail -1)

echo "2/4 Creating the Xcode project..."
xcodegen generate --quiet

echo "3/4 Building (this takes a minute)..."
xcodebuild -project Sweepy.xcodeproj -scheme Sweepy -configuration Release \
  -derivedDataPath build/DerivedData build -quiet

echo "4/4 Copying to /Applications..."
# Quit the running Sweepy and wait until it has closed (up to 10 seconds).
for _ in 1 2 3 4 5 6 7 8 9 10; do
  pgrep -x Sweepy >/dev/null || break
  osascript -e 'quit app "Sweepy"' 2>/dev/null || true
  sleep 1
done
if pgrep -x Sweepy >/dev/null; then
  echo "Sweepy is still running. Quit it from its menu bar icon, then run ./install.sh again."
  exit 1
fi
rm -rf /Applications/Sweepy.app
cp -R build/DerivedData/Build/Products/Release/Sweepy.app /Applications/
echo "Done. Open Sweepy from Launchpad, Spotlight or the Applications folder."
