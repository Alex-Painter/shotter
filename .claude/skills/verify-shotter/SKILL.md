---
name: verify-shotter
description: Build, launch and drive the Shotter macOS menu bar app (screenshot tool) with real keyboard and mouse input, then collect evidence that captures, the Quick Access thumbnail, OCR, the annotate editor and pins work. Use after any change to Shotter, before opening or merging a PR, or when asked to prove a Shotter feature works.
---

# Verify Shotter

Shotter is a native macOS menu bar app (Swift/AppKit, no Dock icon). Users
drive it with global hotkeys (⇧⌘3/4/5/6/2/8), the menu bar icon, and the
`shotter://` URL scheme. This skill drives the real app on a real Mac: it
sends genuine key and mouse events, then checks what the app produced
(thumbnails, files, clipboard, windows) through screenshots and the app's own
status report.

It only works on macOS 14+, on a logged-in desktop session. It cannot run in
a Linux container or a headless CI runner.

All helpers live in `.claude/skills/verify-shotter/scripts/` (call it
`$V` below). Run them from the repo root.

## Launch

```bash
V=.claude/skills/verify-shotter/scripts
$V/launch.sh            # builds build/Shotter.app, compiles the input driver, launches
$V/launch.sh --replace  # if the user's own Shotter is running: quit it for the run
$V/launch.sh --alt-keys # shortcuts on ⌥⇧⌘ instead of ⇧⌘ (see below)
```

If doctor reports the macOS screenshot shortcuts are still on, macOS runs its
own ⇧⌘4/⇧⌘5 selection underneath Shotter's overlay and takes the first drag
or key (and saves a screenshot to the Desktop). Until a person turns them
off, launch with `--alt-keys`; smoke.sh then sends ⌥⇧⌘ instead of ⇧⌘. Do the
same when another app owns one of the shortcuts (Loom, for example, can take
⇧⌘2). Say in the report which keys were used.

smoke.sh refuses to run on ⇧⌘ while the macOS shortcuts are on. Those keys
would start macOS's own screenshot tool, and its dimmed full-screen overlay
can stay on the user's screen even after Esc. smoke.sh and cleanup.sh stop
any macOS screenshot process started after the run began. If smoke.sh had to
stop one, it reports FAIL system-overlay.

- Builds with `scripts/build-app.sh` (signed with the first Apple Development
  identity in the keychain, else ad-hoc), then starts `build/Shotter.app` with
  saves and history redirected to a fresh run folder,
  `verify-evidence/<run-id>/`, so the user's Desktop and capture history are
  untouched.
- **Ready** means the app wrote `verify-evidence/<run-id>/data/status.json`
  after launch. `launch.sh` waits for it (10 s) and prints the pid.
- Only one Shotter can run at a time (hotkeys and the URL scheme can't be
  shared). `launch.sh` refuses to start beside an instance it didn't start
  unless given `--replace`. Never drive the user's own instance.

## Doctor

```bash
$V/doctor.sh
```

Read-only. Checks: our pid is alive and is `build/Shotter.app`; the
`shotter://status` report comes from that pid; the build matches `git HEAD`;
Screen Recording is granted; every hotkey registered; the macOS screenshot
shortcuts are off (otherwise macOS eats ⇧⌘4); this terminal has Accessibility
permission (needed to send input). Run it first, and again whenever anything
looks off. Fix what it reports before driving.

One-time permissions on a new Mac (a person must click these):

1. System Settings → Privacy & Security → **Screen & System Audio Recording**
   → enable Shotter. Then relaunch (cleanup + launch).
2. System Settings → Privacy & Security → **Accessibility** → enable the
   terminal app running the agent (Terminal, iTerm, or Claude).
3. Shotter's setup window, "Turn Off macOS Shortcuts" (or System Settings →
   Keyboard → Keyboard Shortcuts → Screenshots, untick all).

With a stable signing identity these survive rebuilds. With ad-hoc signing,
step 1 must be repeated after every build.

## Drive

`$RUN_DIR/bin/drive` (compiled by launch.sh; path is in
`verify-evidence/<run-id>/instance.env` as `$DRIVE`) posts real input events.
Coordinates are global points, origin top-left of the main display. Chain
steps with ` , `.

```bash
source "$(cat verify-evidence/current-run)/instance.env"   # sets $DRIVE, $RUN_DIR, $PID
$DRIVE screens                                  # display bounds and scale
$DRIVE window Preview                           # an app's front window bounds
$DRIVE key cmd+shift+4 , sleep 1200 , drag 200 200 600 500
$DRIVE down 200 200 , to 400 300 , hold space , to 500 400 , release space , up 500 400
$DRIVE key esc
```

`drive` refuses to send keys while a macOS permission prompt is open: the
prompt can take focus, and Return would press Allow. Only the user answers
prompts. Quitting Shotter doesn't close one. Don't click on it either.

Stable handles, not guesses:

- **Hotkeys** (defaults): ⇧⌘4 area, ⇧⌘5 window, ⇧⌘3 fullscreen, ⇧⌘6 previous
  area, ⇧⌘2 text (OCR), ⇧⌘8 self-timer.
- **URL scheme** (same code path as the hotkeys): `open -g shotter://<command>`
  with `capture-area`, `capture-window`, `capture-fullscreen`,
  `capture-previous`, `capture-text`, `self-timer?seconds=3`,
  `open-annotate?path=/abs/file.png`, `pin-last`, `history`, `settings`,
  `status?path=/abs/out.json`.
- **Positions of app windows**: `shotter://status` reports
  `quickAccessFrames`, `pinFrames` and `editorFrames` in the same top-left
  coordinates `drive` uses. Point at those instead of guessing corners.
- **Keys inside the app**: overlay (Space move, Shift square, Option center,
  arrows nudge, Return, Esc); thumbnail while hovered (⌘C, ⌘S, ⌘E, ⌘P, ⌘W);
  editor tools (V A R F E L T D M C P H K, B background), ⌘Z, ⇧⌘C copy and
  close, ⌘S save as, ⌥⌘S save to folder, ⌘D duplicate, Delete; pin (arrows,
  Esc, 1–9 opacity).

The feature map in `features/` gives a recipe per feature. Start with
`features/README.md`.

### Scripted journeys

```bash
$V/smoke.sh                 # all: area quickaccess previous fullscreen ocr window annotate pin
$V/smoke.sh area quickaccess
```

Each journey sends real input and asserts on side effects (thumbnail count,
capture pixel size, saved file, clipboard text or image, pin position). Use it
as the fast regression pass; use the feature files for anything it doesn't
cover.

## Evidence

```bash
$V/evidence.sh screen  NAME   # screenshot of what the user sees
$V/evidence.sh status  NAME   # the app's status JSON
$V/evidence.sh clipboard NAME # clipboard types + text, PNG if it holds an image
$V/evidence.sh saves   NAME   # files saved this run, with pixel sizes
$V/evidence.sh note    NAME "what you did and saw"
```

Everything lands in `verify-evidence/<run-id>/` (`shots/`, `saves/`,
`smoke.md`, `notes.md`). It is git-ignored and survives cleanup.

Proof standards:

- Drive the real user path: hotkeys, clicks and keys through `drive`. The URL
  scheme counts only for features whose user path *is* the URL scheme or the
  menu (launcher integration); say which path you used.
- Capture the action and the result: a screenshot while the overlay or editor
  is up, and the state after (status JSON, saved file, clipboard).
- Check side effects, not just pixels: the file exists with the expected pixel
  size, the clipboard holds the image or text, the thumbnail count changed.
- Retina: sizes in points × display scale. A 400×300 pt selection on a 2x
  display must produce an 800×600 px image.
- Report anything you couldn't reach (permission missing, no second display)
  as unverified, with the reason. Never report a skipped path as verified
  through another one.

## Cleanup

```bash
$V/cleanup.sh
```

Stops the pid this run started (never by name), closes the fixture window in
Preview, relaunches the user's own Shotter if `--replace` quit it, and clears
the active-run marker. Evidence stays in `verify-evidence/<run-id>/`. Run it
after every run, including failed ones.

## Helpers

| Script | Use |
| --- | --- |
| `launch.sh [--replace] [--no-build] [--after ACTION]` | build and start an isolated instance |
| `doctor.sh` | is this instance worth driving? |
| `smoke.sh [journeys…]` | scripted end-to-end journeys with assertions |
| `evidence.sh KIND NAME` | screenshots, status, clipboard, saved files, notes |
| `cleanup.sh` | stop our instance, keep evidence |
| `drive.swift` | input driver (compiled by launch.sh to `$RUN_DIR/bin/drive`) |
| `fixtures/ocr-fixture.png` | known text "SHOTTER OCR CHECK 4217", color blocks, 1 px checker |

Unit tests for the pure logic: `make test` (`swift test`).
