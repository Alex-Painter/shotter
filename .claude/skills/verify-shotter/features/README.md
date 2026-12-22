# Shotter verification map

The maintained source for verifying Shotter's user-facing behavior. Read this
index before driving the app, then use the matching feature file.

## Baseline preconditions

- `launch.sh` started `build/Shotter.app` for this run; `doctor.sh` prints `doctor: OK`.
- Saves go to `verify-evidence/<run-id>/saves`, history to `.../data`.
- After-capture action is "Show Quick Access Overlay" unless a recipe says otherwise
  (`launch.sh --after copy|save|annotate|pin`).
- `$DRIVE` is the input driver from `instance.env`. Coordinates: global points, top-left origin.
- Never drive an instance this run didn't start.

## Driving conventions

- Prefer hotkeys and clicks through `$DRIVE`; use `shotter://` only where the URL scheme is the user path.
- Locate app windows from `shotter://status` frames (`quickAccessFrames`, `pinFrames`, `editorFrames`).
- Wait for UI: ~1.2 s after a capture hotkey before dragging (the screen is snapshotted first), ~0.9 s after release.
- Restore state: close thumbnails, pins and editors you opened.

## Proof and skip reporting

- A screenshot during the action (overlay, hover, editor) and the resulting state after.
- Side effects: status JSON fields, files in `saves/` with pixel sizes, clipboard contents.
- Record the feature ID and the entry point (hotkey, menu, URL) with each artifact (`evidence.sh note`).
- Report an unreachable path with the command tried and the unmet precondition.

## Feature entry contract

Each feature file has an H1, a one-paragraph description, then four H2s:
`Sub-features`, `How to get to it (user POV)`, `Driving it with drive`, `Gotchas`.

## Features

- [Area capture and the selection overlay](./area-capture.md): drag, crosshair, magnifier, Space move, Shift/Option, nudge, click-a-window, Esc.
- [Window, fullscreen and previous-area capture](./window-fullscreen-previous.md)
- [Quick Access Overlay](./quick-access.md): thumbnail, hover buttons, ⌘C/⌘S/⌘E/⌘P/⌘W, drag-out, swipe, stacking, restore.
- [Annotate editor](./annotate.md): tools and single-key shortcuts, styles, undo, crop, background, export.
- [Text recognition (OCR)](./ocr.md): ⇧⌘2 to clipboard, QR codes, editor "Copy Text".
- [Screen recording](./recording.md): area, window, fullscreen, video and GIF, sound, pause, trim.
- [Pin](./pin.md): floating screenshot, move, resize, opacity, lock, close.
- [History, settings and setup](./history-settings.md)
