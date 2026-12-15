# History, settings and setup

Capture History keeps every capture locally for up to 30 days, searchable by
the text inside it. Settings cover after-capture action, Quick Access
position/auto-close, save folder and format, Retina output, magnifier and
crosshair, window shadow, self-timer, history and every global shortcut
(recordable). First-run setup walks through Screen Recording permission,
turning off the macOS screenshot shortcuts, and launch at login.

## Sub-features

- HIST-1 every capture appears in History with relative time, size and kind; filter by kind.
- HIST-2 search by recognized text.
- HIST-3 per item: Edit, Copy, Pin, Copy Text, Show in Quick Access, Show in Finder, Delete; drag out.
- SET-1 changing the after-capture action changes what the next capture does.
- SET-2 recording a new shortcut re-registers it immediately; Delete clears; Esc cancels.
- SET-3 save folder and PNG/JPEG apply to the next save.
- SETUP-1 setup window: Grant Access, Turn Off macOS Shortcuts, Launch at login.

## How to get to it (user POV)

- Menu bar → Capture History… / Settings… (⌘,); `shotter://history`, `shotter://settings`; reopening the app from Finder opens Settings.

## Driving it with drive

Preconditions: baseline.

- HIST-1/2: take an area capture over the fixture, `open -g shotter://history`, `$DRIVE type 4217` (search field is focused on click) → one result. `evidence.sh screen history`.
- SET-1: `launch.sh --after copy` (fresh run) then an AREA capture → no thumbnail, clipboard has the image.
- SET-2: `open -g shotter://settings`, click the Shortcuts toolbar pane, click "Pin Last Capture"'s field (it has no default, so this works with `--alt-keys` too), `$DRIVE key ctrl+alt+cmd+p` → status `hotkeys.pin-last = ⌃⌥⌘P`; after a capture the same keys pin it. Restore with the field's ✕ and `defaults delete dev.shotter.Shotter Shortcut.pin-last` if it wasn't set before.

## Gotchas

- Settings changes made during a run persist in the user's defaults (the run only overrides them via launch arguments). Restore anything you change.
- Launch at login needs the app in /Applications to be meaningful; don't toggle it from a build/ copy.
