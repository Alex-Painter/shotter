#!/usr/bin/env bash
# Capture proof into the run folder.
#
#   evidence.sh screen NAME        full-screen PNG of what the user sees (macOS screencapture)
#   evidence.sh status NAME        app status JSON (thumbnails, pins, last capture, ...)
#   evidence.sh clipboard NAME     clipboard types + text (and PNG if it holds an image)
#   evidence.sh saves NAME         listing of files Shotter saved this run (with pixel sizes)
#   evidence.sh note NAME "text"   free-form note (what was done, what was observed)
set -euo pipefail
source "$(dirname "$0")/common.sh"
load_instance

KIND="${1:?kind}"; NAME="${2:?name}"
OUT="$RUN_DIR/shots"
STAMP="$(date +%H%M%S)"
case "$KIND" in
  screen)
    screencapture -x "$OUT/$STAMP-$NAME.png"
    echo "$OUT/$STAMP-$NAME.png" ;;
  status)
    request_status "$OUT/$STAMP-$NAME.status.json"
    cat "$OUT/$STAMP-$NAME.status.json" ;;
  clipboard)
    F="$OUT/$STAMP-$NAME.clipboard.txt"
    { echo "types:"; osascript -e 'clipboard info' 2>&1; echo; echo "text:"; pbpaste 2>/dev/null || true; } > "$F"
    if osascript -e 'clipboard info' 2>/dev/null | grep -q 'PNGf'; then
      osascript -e "set f to open for access POSIX file \"$OUT/$STAMP-$NAME.clipboard.png\" with write permission" \
                -e 'write (the clipboard as «class PNGf») to f' -e 'close access f' >/dev/null
      echo "image: $OUT/$STAMP-$NAME.clipboard.png ($(sips -g pixelWidth -g pixelHeight "$OUT/$STAMP-$NAME.clipboard.png" | awk '/pixel/{printf "%s ", $2}'))" >> "$F"
    fi
    cat "$F" ;;
  saves)
    F="$OUT/$STAMP-$NAME.saves.txt"
    : > "$F"
    find "$RUN_DIR/saves" -type f | sort | while read -r f; do
      echo "$f $(sips -g pixelWidth -g pixelHeight "$f" 2>/dev/null | awk '/pixel/{printf "%s ", $2}')" >> "$F"
    done
    cat "$F" ;;
  note)
    echo "[$(date +%H:%M:%S)] ${3:-}" >> "$RUN_DIR/notes.md"
    tail -1 "$RUN_DIR/notes.md" ;;
  *) echo "unknown kind $KIND" >&2; exit 2 ;;
esac
