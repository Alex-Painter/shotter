#!/usr/bin/env bash
# Read-only check: is this instance worth driving?
# Exits non-zero with the reason when it isn't.
set -uo pipefail
source "$(dirname "$0")/common.sh"
load_instance || exit 1

ok=1
say() { printf '%-28s %s\n' "$1" "$2"; }

if kill -0 "$PID" 2>/dev/null && ps -o command= -p "$PID" | grep -q "$APP/Contents/MacOS/Shotter"; then
  say "process" "running (pid $PID, $APP)"
else
  say "process" "NOT RUNNING (pid $PID). Relaunch with cleanup.sh then launch.sh."; ok=0
fi

STATUS="$RUN_DIR/data/status-doctor.json"
if request_status "$STATUS"; then
  WANT_REV="$(cd "$REPO_ROOT" && git rev-parse --short HEAD 2>/dev/null || echo dev)"
  BUILD="$(json_get "$STATUS" build)"
  if [[ "$BUILD" == "$WANT_REV" ]]; then say "build" "$BUILD (matches HEAD)"; else say "build" "$BUILD (HEAD is $WANT_REV: rebuild)"; ok=0; fi
  if [[ "$(json_get "$STATUS" pid)" != "$PID" ]]; then say "url routing" "status came from pid $(json_get "$STATUS" pid), not $PID"; ok=0; fi
  PERM="$(json_get "$STATUS" screenRecordingPermission)"
  if [[ "$PERM" == "True" || "$PERM" == "true" ]]; then say "screen recording" "granted"
  else say "screen recording" "NOT GRANTED: System Settings → Privacy & Security → Screen & System Audio Recording → Shotter, then relaunch"; ok=0; fi
  FAILED="$(json_get "$STATUS" failedHotkeys)"
  if [[ "$FAILED" == "[]" ]]; then say "hotkeys" "all registered $(json_get "$STATUS" hotkeys)"
  else say "hotkeys" "failed: $FAILED"; ok=0; fi
  SYS="$(json_get "$STATUS" systemScreenshotShortcutsDisabled)"
  if [[ "$SYS" == "True" || "$SYS" == "true" ]]; then say "macOS ⇧⌘3/4/5" "off (Shotter owns them)"
  elif [[ "${KEYMOD:-}" == *alt* ]]; then say "macOS ⇧⌘3/4/5" "still on; this run uses ⌥⇧⌘ (--alt-keys), so OK"
  else say "macOS ⇧⌘3/4/5" "STILL ON: macOS takes the first drag of a ⇧⌘4 overlay. Turn them off, or relaunch with --alt-keys"; ok=0; fi
  say "save folder" "$(json_get "$STATUS" saveFolder)"
  say "after capture" "$(json_get "$STATUS" afterCapture)"
else
  ok=0
fi

if "$DRIVE" trusted >/dev/null 2>&1; then
  say "input driver" "ok (Accessibility granted)"
else
  say "input driver" "NO ACCESSIBILITY permission for this terminal: System Settings → Privacy & Security → Accessibility"; ok=0
fi

[[ $ok == 1 ]] && { echo "doctor: OK"; exit 0; } || { echo "doctor: NOT READY"; exit 1; }
