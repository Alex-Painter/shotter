#!/usr/bin/env bash
# Build Shotter and launch an instance for verification.
#
#   launch.sh [--replace] [--no-build] [--after showOverlay|copy|save|annotate|pin] [--alt-keys] [--auto-close SECONDS]
#
# --alt-keys moves this instance's capture shortcuts to ⌥⇧⌘3/4/5/6/2/8, for
# a Mac where the macOS screenshot shortcuts are still on (macOS then takes
# the first drag or key of every ⇧⌘4/⇧⌘5 overlay) or another app owns ⇧⌘2.
# smoke.sh reads the keys from instance.env.
#
# --auto-close sets the Quick Access auto-close timer (default 0 = never, so
# thumbnails stay put while other features are driven).
#
# Starts build/Shotter.app with saves and history pointed at a fresh run
# folder (verify-evidence/<run-id>/), so the user's own history and Desktop
# are not touched. Refuses to start if another Shotter is already running,
# unless --replace is given (then it quits that one and cleanup.sh relaunches
# it). Only one Shotter can run at a time: global hotkeys and the
# shotter:// URL scheme can't be shared.
set -euo pipefail
source "$(dirname "$0")/common.sh"

REPLACE=0; BUILD=1; AFTER=showOverlay; ALT=0; AUTO_CLOSE=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --replace) REPLACE=1 ;;
    --no-build) BUILD=0 ;;
    --after) AFTER="$2"; shift ;;
    --alt-keys) ALT=1 ;;
    --auto-close) AUTO_CLOSE="$2"; shift ;;
    *) echo "unknown option $1" >&2; exit 2 ;;
  esac
  shift
done

if [[ -f "$CURRENT_FILE" ]] && [[ -f "$(cat "$CURRENT_FILE")/instance.env" ]]; then
  echo "A verification run is already active: $(cat "$CURRENT_FILE"). Run cleanup.sh first." >&2
  exit 1
fi

RUNNING_PIDS="$(pgrep -f '/Shotter.app/Contents/MacOS/Shotter' || true)"
REPLACED_PATH=""
if [[ -n "$RUNNING_PIDS" ]]; then
  if [[ "$REPLACE" != 1 ]]; then
    echo "Shotter is already running (pid $RUNNING_PIDS), not started by this run." >&2
    echo "Re-run with --replace to quit it for the run (cleanup.sh relaunches it)." >&2
    exit 1
  fi
  REPLACED_PATH="$(ps -o command= -p "$(echo "$RUNNING_PIDS" | head -1)" | sed -E 's#(.*/Shotter\.app)/.*#\1#')"
  echo "==> Quitting the running Shotter ($REPLACED_PATH) for this run"
  osascript -e "tell application id \"$BUNDLE_ID\" to quit" >/dev/null 2>&1 || true
  for _ in $(seq 1 30); do pgrep -f '/Shotter.app/Contents/MacOS/Shotter' >/dev/null || break; sleep 0.2; done
fi

RUN_ID="$(date +%Y%m%d-%H%M%S)"
RUN_DIR="$EVIDENCE_ROOT/$RUN_ID"
mkdir -p "$RUN_DIR/saves" "$RUN_DIR/data" "$RUN_DIR/bin" "$RUN_DIR/shots"

cd "$REPO_ROOT"
if [[ "$BUILD" == 1 ]]; then
  scripts/build-app.sh 2>&1 | tee "$RUN_DIR/build.log"
fi
APP="$REPO_ROOT/build/Shotter.app"
[[ -d "$APP" ]] || { echo "No $APP. Build first (drop --no-build)." >&2; exit 1; }

echo "==> Compiling the input driver"
swiftc -O "$SKILL_DIR/scripts/drive.swift" -o "$RUN_DIR/bin/drive" 2>&1 | tail -5

# Make sure Launch Services routes shotter:// to this build.
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$APP" >/dev/null 2>&1 || true

# Shortcut overrides: the setting is JSON data, passed in plist "<hex>" form.
KEY_ARGS=(); MOD="cmd+shift"
if [[ "$ALT" == 1 ]]; then
  MOD="cmd+shift+alt"
  for pair in capture-fullscreen:20 capture-area:21 capture-window:23 capture-previous:22 capture-text:19 self-timer:28; do
    json="{\"keyCode\":${pair#*:},\"modifiers\":2816}"
    KEY_ARGS+=("-Shortcut.${pair%%:*}" "<$(printf '%s' "$json" | xxd -p | tr -d '\n')>")
  done
fi

LAUNCHED_AT="$(date +%s)"
open -n "$APP" --args "${KEY_ARGS[@]+"${KEY_ARGS[@]}"}" \
  -SaveFolder "$RUN_DIR/saves" \
  -DataDir "$RUN_DIR/data" \
  -AfterCapture "$AFTER" \
  -HasCompletedOnboarding YES \
  -PlaySound NO \
  -OverlayAutoCloseSeconds "$AUTO_CLOSE"

# Ready = the app wrote its launch status (after we launched it).
STATUS="$RUN_DIR/data/status.json"
for _ in $(seq 1 100); do
  if [[ -s "$STATUS" ]]; then break; fi
  sleep 0.1
done
[[ -s "$STATUS" ]] || { echo "Shotter didn't report ready within 10 s. See Console.app for 'shotter:' lines." >&2; exit 1; }
PID="$(json_get "$STATUS" pid)"

cat > "$RUN_DIR/instance.env" <<ENV
RUN_ID=$RUN_ID
RUN_DIR=$RUN_DIR
PID=$PID
APP=$APP
LAUNCHED_AT=$LAUNCHED_AT
REPLACED_PATH=$REPLACED_PATH
DRIVE=$RUN_DIR/bin/drive
KEYMOD=$MOD
ENV
echo "$RUN_DIR" > "$CURRENT_FILE"
echo "==> Shotter running: pid $PID, run $RUN_ID"
echo "    evidence: $RUN_DIR"
echo "    next: $(dirname "$0")/doctor.sh"
