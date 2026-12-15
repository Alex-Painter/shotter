#!/usr/bin/env bash
# Drive the main user journeys end to end with real input and check the
# results. Run after launch.sh and a passing doctor.sh.
#
#   smoke.sh [journey ...]    default: all
#   journeys: area quickaccess ocr fullscreen previous annotate pin window
#
# Writes PASS/FAIL lines to $RUN_DIR/smoke.md and screenshots to shots/.
# Exits non-zero if any journey fails.
set -uo pipefail
source "$(dirname "$0")/common.sh"
load_instance || exit 1
EV="$(dirname "$0")/evidence.sh"
FIXTURE="$SKILL_DIR/fixtures/ocr-fixture.png"
LOG="$RUN_DIR/smoke.md"
fails=0
M="${KEYMOD:-cmd+shift}"   # cmd+shift+alt when launched with --alt-keys
RUN_START="$(date +%s)"

# With the macOS screenshot shortcuts on, ⇧⌘3/4/5 go to macOS: every journey
# fails and macOS's own overlay can be left on the user's screen. Refuse.
if [[ "$M" != *alt* ]]; then
  request_status "$RUN_DIR/data/s.json" >/dev/null
  sys="$(json_get "$RUN_DIR/data/s.json" systemScreenshotShortcutsDisabled)"
  if [[ "$sys" != "True" && "$sys" != "true" ]]; then
    echo "The macOS screenshot shortcuts are on, so ⇧⌘ keys would reach macOS, not Shotter." >&2
    echo "Turn them off (Shotter's setup window) or relaunch with launch.sh --alt-keys." >&2
    exit 2
  fi
fi

st() { request_status "$RUN_DIR/data/s.json" >/dev/null && json_get "$RUN_DIR/data/s.json" "$1"; }
pass() { echo "PASS $1: $2" | tee -a "$LOG"; }
fail() { echo "FAIL $1: $2" | tee -a "$LOG"; fails=$((fails + 1)); }
main_display() { "$DRIVE" screens | grep ' main' | sed -E 's/.*x=(-?[0-9]+) y=(-?[0-9]+) w=([0-9]+) h=([0-9]+) scale=([0-9.]+).*/\1 \2 \3 \4 \5/'; }
read -r DX DY DW DH DSCALE <<<"$(main_display)"
S="${DSCALE%.*}"   # integer scale
echo "# Smoke run $(date)  display ${DW}x${DH}@${S}x" >> "$LOG"

# Area: ⇧⌘4, drag 400×300 pt, expect a thumbnail and a 400×300 pt capture.
j_area() {
  local before d0; before="$(st quickAccessThumbnails)"; d0="$(st lastCapture.date)"
  sleep 1   # lastCapture.date has whole seconds
  "$DRIVE" move $((DX + 150)) $((DY + 150)) , key $M+4 , sleep 1200
  "$EV" screen area-overlay >/dev/null
  "$DRIVE" drag $((DX + 200)) $((DY + 200)) $((DX + 600)) $((DY + 500)) 25 , sleep 900
  "$EV" screen area-thumbnail >/dev/null
  local after w h kind
  after="$(st quickAccessThumbnails)"; w="$(st lastCapture.pixelWidth)"; h="$(st lastCapture.pixelHeight)"; kind="$(st lastCapture.kind)"
  # A full Quick Access stack drops its oldest thumbnail for the new one, so
  # on a re-run the count can stay the same: then require a new capture.
  local grew=0; [[ "$after" == "$((before + 1))" ]] && grew=1
  [[ "$before" -ge 3 && "$after" == "$before" && "$(st lastCapture.date)" != "$d0" ]] && grew=1
  if [[ "$grew" == 1 && "$kind" == "area" && "$w" == "$((400 * S))" && "$h" == "$((300 * S))" ]]; then
    pass area "thumbnail ${before}→${after}, capture ${w}×${h}px"
  else
    fail area "thumbnails ${before}→${after}, kind=$kind, size=${w}×${h} (want $((400 * S))×$((300 * S)))"
  fi
}

# Quick Access: hover the newest thumbnail, ⌘S saves it to the run's folder and closes it.
j_quickaccess() {
  local frames n before_files
  frames="$(st quickAccessFrames)"; n="$(st quickAccessThumbnails)"
  [[ "$n" -ge 1 ]] || { fail quickaccess "no thumbnail to act on (run 'area' first)"; return; }
  read -r X Y W H <<<"$(python3 -c 'import json,sys; f=json.loads(sys.argv[1])[-1]; print(*f)' "$frames")"
  before_files="$(find "$RUN_DIR/saves" -type f | wc -l | tr -d ' ')"
  "$DRIVE" move $((X + W / 2)) $((Y + H / 2)) , sleep 500
  "$EV" screen quickaccess-hover >/dev/null
  "$DRIVE" key cmd+s , sleep 900
  local files after; files="$(find "$RUN_DIR/saves" -type f | wc -l | tr -d ' ')"; after="$(st quickAccessThumbnails)"
  "$EV" saves quickaccess >/dev/null
  if [[ "$files" == "$((before_files + 1))" && "$after" == "$((n - 1))" ]]; then
    pass quickaccess "⌘S saved \"$(basename "$(ls -t "$RUN_DIR/saves" | head -1)")\" and closed the thumbnail"
  else
    fail quickaccess "files ${before_files}→${files}, thumbnails ${n}→${after}"
  fi
}

# OCR: open the fixture in Preview, ⇧⌘2 over its window, clipboard holds the text.
j_ocr() {
  open -a Preview "$FIXTURE"; touch "$RUN_DIR/opened-fixture"; sleep 2
  local b; b="$("$DRIVE" window Preview)" || { fail ocr "Preview window not found"; return; }
  read -r X Y W H <<<"$(echo "$b" | sed -E 's/x=(-?[0-9]+) y=(-?[0-9]+) w=([0-9]+) h=([0-9]+).*/\1 \2 \3 \4/')"
  printf '' | pbcopy
  "$DRIVE" key $M+2 , sleep 1200 , drag $((X + 10)) $((Y + 60)) $((X + W - 10)) $((Y + H - 10)) 25 , sleep 3000
  local clip; clip="$(pbpaste)"
  "$EV" clipboard ocr >/dev/null
  local recognized; recognized="$(st lastRecognizedText)"
  if echo "$clip" | grep -q "SHOTTER OCR CHECK 4217"; then pass ocr "clipboard: $(echo "$clip" | head -1)"
  elif echo "$recognized" | grep -q "SHOTTER OCR CHECK 4217"; then
    fail ocr "Shotter copied the text, but something else replaced the clipboard (another app on ⇧⌘2?): $(echo "$clip" | head -1)"
  else fail ocr "clipboard was: $(echo "$clip" | head -3 | tr '\n' ' ')"; fi
}

# Fullscreen via the URL scheme (the Raycast/launcher path).
j_fullscreen() {
  open_url "shotter://capture-fullscreen"; sleep 1.5
  local w kind; w="$(st lastCapture.pixelWidth)"; kind="$(st lastCapture.kind)"
  [[ "$kind" == "fullscreen" && "$w" -ge "$((DW * S - 1))" ]] && pass fullscreen "${w}px wide" || fail fullscreen "kind=$kind width=$w (want $((DW * S)))"
}

# Capture Previous Area (⇧⌘6) repeats the last rectangle exactly.
j_previous() {
  "$DRIVE" key $M+6 , sleep 1500
  local w h kind; w="$(st lastCapture.pixelWidth)"; h="$(st lastCapture.pixelHeight)"; kind="$(st lastCapture.kind)"
  [[ "$kind" == "previous" && "$w" == "$((400 * S))" && "$h" == "$((300 * S))" ]] && pass previous "${w}×${h}px" || fail previous "kind=$kind size=${w}×${h}"
}

# Annotate: open the fixture in the editor, draw an arrow (A), ⇧⌘C copies and closes.
j_annotate() {
  open_url "shotter://open-annotate?path=$FIXTURE"; sleep 2
  local frames; frames="$(st editorFrames)"
  [[ "$(st editorsOpen)" -ge 1 ]] || { fail annotate "editor didn't open"; return; }
  read -r X Y W H <<<"$(python3 -c 'import json,sys; f=json.loads(sys.argv[1])[-1]; print(*f)' "$frames")"
  local cx=$((X + W / 2)) cy=$((Y + H / 2))
  "$DRIVE" click $cx $cy , key a , drag $((cx - 150)) $((cy + 80)) $((cx + 50)) $((cy - 40)) 20 , sleep 300
  "$DRIVE" key r , drag $((cx - 200)) $((cy - 100)) $((cx - 60)) $((cy - 20)) 15 , sleep 300
  "$DRIVE" key c , click $((cx + 120)) $((cy + 60)) , click $((cx + 170)) $((cy + 60)) , sleep 300
  "$EV" screen annotate-editor >/dev/null
  printf '' | pbcopy
  "$DRIVE" key cmd+shift+c , sleep 1000
  "$EV" clipboard annotate >/dev/null
  local open; open="$(st editorsOpen)"
  if osascript -e 'clipboard info' | grep -q PNGf && [[ "$open" == "0" ]]; then pass annotate "drew arrow, rectangle, 2 counters; ⇧⌘C copied an image and closed the editor"
  else fail annotate "editorsOpen=$open, clipboard: $(osascript -e 'clipboard info' | head -c 120)"; fi
}

# Pin the last capture, nudge it with an arrow key, close it with Esc.
j_pin() {
  open_url "shotter://pin-last"; sleep 1
  local n f1 f2; n="$(st pins)"; f1="$(st pinFrames)"
  [[ "$n" -ge 1 ]] || { fail pin "no pin appeared"; return; }
  read -r X Y W H <<<"$(python3 -c 'import json,sys; f=json.loads(sys.argv[1])[-1]; print(*f)' "$f1")"
  "$DRIVE" click $((X + W / 2)) $((Y + H / 2)) , key shift+right , sleep 300
  f2="$(st pinFrames)"
  "$EV" screen pin >/dev/null
  "$DRIVE" key esc , sleep 500
  local after; after="$(st pins)"
  local moved; moved="$(python3 -c 'import json,sys; a=json.loads(sys.argv[1])[-1]; b=json.loads(sys.argv[2])[-1]; print(b[0]-a[0])' "$f1" "$f2")"
  [[ "$moved" == "10" && "$after" == "$((n - 1))" ]] && pass pin "pinned, moved +10 pt with ⇧→, closed with Esc" || fail pin "moved=$moved pins ${n}→${after}"
}

# Window: ⇧⌘5, click the Preview fixture window, expect a window capture.
j_window() {
  open -a Preview "$FIXTURE"; touch "$RUN_DIR/opened-fixture"; sleep 1.5
  local b; b="$("$DRIVE" window Preview)" || { fail window "Preview window not found"; return; }
  read -r X Y W H <<<"$(echo "$b" | sed -E 's/x=(-?[0-9]+) y=(-?[0-9]+) w=([0-9]+) h=([0-9]+).*/\1 \2 \3 \4/')"
  "$DRIVE" move $((X + W / 2)) $((Y + H / 2)) , key $M+5 , sleep 1200
  "$EV" screen window-hover >/dev/null
  "$DRIVE" click $((X + W / 2)) $((Y + H / 2)) , sleep 1500
  local kind w; kind="$(st lastCapture.kind)"; w="$(st lastCapture.pixelWidth)"
  [[ "$kind" == "window" && "$w" -ge "$((W * S))" ]] && pass window "${w}px wide (window ${W}pt, with shadow padding)" || fail window "kind=$kind width=$w"
}

JOURNEYS=("$@")
[[ ${#JOURNEYS[@]} -gt 0 ]] || JOURNEYS=(area quickaccess previous fullscreen ocr window annotate pin)
for j in "${JOURNEYS[@]}"; do
  declare -F "j_$j" >/dev/null || { fail "$j" "unknown journey"; continue; }
  "j_$j"
  sleep 0.5
done
# No journey may leave macOS's own screenshot overlay on screen.
if stop_stray_system_screenshot "$RUN_START"; then
  fail system-overlay "a key reached macOS and left its screenshot overlay up (stopped it)"
fi
echo "Smoke: $fails failure(s). Log: $LOG"
[[ $fails == 0 ]]
