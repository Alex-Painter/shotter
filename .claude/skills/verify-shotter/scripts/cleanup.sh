#!/usr/bin/env bash
# Stop the instance this run started and restore the user's own Shotter.
# Evidence in verify-evidence/<run-id>/ is kept.
set -uo pipefail
source "$(dirname "$0")/common.sh"
load_instance || exit 0

if kill -0 "$PID" 2>/dev/null && ps -o command= -p "$PID" | grep -q "$APP/Contents/MacOS/Shotter"; then
  kill -TERM "$PID"
  for _ in $(seq 1 30); do kill -0 "$PID" 2>/dev/null || break; sleep 0.1; done
  kill -0 "$PID" 2>/dev/null && kill -KILL "$PID"
  echo "==> Stopped pid $PID"
fi

# A ⇧⌘ key that reached macOS can leave its screenshot overlay on screen.
RUN_EPOCH="$(stat -f %B "$RUN_DIR" 2>/dev/null || echo 0)"
stop_stray_system_screenshot "$RUN_EPOCH" || true

# Close the fixture Preview windows this run opened, if any.
if [[ -f "$RUN_DIR/opened-fixture" ]]; then
  osascript -e 'tell application "Preview" to close (every window whose name contains "ocr-fixture")' >/dev/null 2>&1 || true
fi

if [[ -n "${REPLACED_PATH:-}" && -d "$REPLACED_PATH" ]]; then
  /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$REPLACED_PATH" >/dev/null 2>&1 || true
  open "$REPLACED_PATH"
  echo "==> Relaunched your Shotter ($REPLACED_PATH)"
fi

rm -f "$RUN_DIR/instance.env" "$CURRENT_FILE"
echo "==> Evidence kept in $RUN_DIR"
