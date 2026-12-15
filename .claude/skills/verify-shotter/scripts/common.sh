# Shared paths for the verify-shotter scripts. Source it; don't run it.
SKILL_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
REPO_ROOT="$(cd "$SKILL_DIR/../../.." && pwd)"
EVIDENCE_ROOT="${SHOTTER_EVIDENCE_ROOT:-$REPO_ROOT/verify-evidence}"
CURRENT_FILE="$EVIDENCE_ROOT/current-run"
BUNDLE_ID="dev.shotter.Shotter"

current_run_dir() {
  [[ -f "$CURRENT_FILE" ]] || { echo "No active run. Start one with launch.sh." >&2; return 1; }
  cat "$CURRENT_FILE"
}

load_instance() {
  RUN_DIR="$(current_run_dir)" || return 1
  # shellcheck disable=SC1091
  source "$RUN_DIR/instance.env"
}

# Send a shotter:// URL to the app this run launched. A bare `open URL`
# lets Launch Services pick any registered copy (say /Applications/Shotter.app)
# and start a second instance; naming the app sends it to the running one.
open_url() {
  if [[ -n "${APP:-}" && -d "${APP:-}" ]]; then open -g -a "$APP" "$1"; else open -g "$1"; fi
}

# Ask the running app to write its status JSON, and wait for a fresh one.
request_status() {
  local out="$1"
  rm -f "$out"
  open_url "shotter://status?path=$out"
  for _ in $(seq 1 50); do
    [[ -s "$out" ]] && return 0
    sleep 0.1
  done
  echo "Shotter did not write $out (is it running and handling shotter:// URLs?)" >&2
  return 1
}

json_get() { # json_get FILE KEY  (top-level key; nested with a.b)
  /usr/bin/python3 -c 'import json,sys
d=json.load(open(sys.argv[1]))
for k in sys.argv[2].split("."):
    d = d.get(k) if isinstance(d, dict) else None
print("" if d is None else (json.dumps(d) if isinstance(d,(dict,list)) else d))' "$1" "$2"
}
