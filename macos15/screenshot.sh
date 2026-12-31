#!/usr/bin/env bash
# Opens the packaged app on a GitHub-hosted Mac and saves a picture of the screen, so a person can see how the
# window looks on that system. Run only on a fresh hosted Mac: the app uses the login session's preferences.
#
#   macos15/screenshot.sh "path/to/Strata Files.app" out.png
set -euo pipefail
app=$1 picture=$2
if [[ "${RUNNER_ENVIRONMENT:-}" != github-hosted ]]; then echo "Requires a GitHub-hosted Mac." >&2; exit 1; fi
mkdir -p "$(dirname "$picture")"
"$app/Contents/MacOS/Strata Files" -welcomeShown YES -reopenWindows NO -SUEnableAutomaticChecks NO -indexesFiles NO "$HOME" &
pid=$!
sleep 12
osascript -e 'tell application "System Events" to set frontmost of (first process whose unix id is '"$pid"') to true' || true
sleep 3
screencapture -x "$picture" || true
kill "$pid" 2>/dev/null || true
wait "$pid" 2>/dev/null || true
ls -l "$picture"
