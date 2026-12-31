#!/usr/bin/env bash
# Selects the newest released Xcode on a GitHub-hosted Mac for the steps that follow.
# The code needs the macOS 26 SDK; the runner's default Xcode can be older than its newest.
set -euo pipefail
xcode=$(ls -d /Applications/Xcode_*.app 2>/dev/null | grep -viE 'beta|candidate' | sort -V | tail -1)
if [[ -z "$xcode" ]]; then echo "No Xcode in /Applications." >&2; exit 1; fi
echo "DEVELOPER_DIR=$xcode/Contents/Developer" >> "${GITHUB_ENV:-/dev/null}"
export DEVELOPER_DIR="$xcode/Contents/Developer"
xcodebuild -version
echo "macOS SDK $(xcrun --sdk macosx --show-sdk-version)"
swift --version
