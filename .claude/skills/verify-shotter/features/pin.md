# Pin

A screenshot floating above all windows, for reference while you work. Drag
to move, scroll or pinch to resize, arrow keys to nudge, number keys for
opacity, and Lock makes clicks pass through to the app underneath.

## Sub-features

- PIN-1 pin from the thumbnail (📌 or ⌘P), editor (Pin / ⌘P), history, or `shotter://pin-last`. An area or previous-area capture pins exactly over the spot it came from.
- PIN-2 drag anywhere to move; arrows nudge 1 pt (Shift: 10).
- PIN-3 scroll/pinch resizes keeping aspect; ⌘0 actual size; ⌘= / ⌘- zoom.
- PIN-4 opacity: keys 1–9, or right-click → Opacity.
- PIN-5 right-click → Lock (Click Through); unlock from the menu bar icon, the Unlock Pinned Screenshots shortcut or `shotter://unlock-pins`.
- PIN-6 Esc or ✕ closes; double-click opens the annotator.

## How to get to it (user POV)

- See PIN-1.

## Driving it with drive

Preconditions: baseline; at least one capture taken.

- PIN-1 (in place): AREA-capture a known rect, then `shotter://pin-last` → `pinFrames[-1]` equals that rect.
- PIN-2 (drag): `$DRIVE drag <center> <center+200,+45>` → the frame moves by the same amount.
- PIN-1/2: `open -g shotter://pin-last ; sleep 1` → `pins = 1`; frame from `pinFrames[-1]`; `$DRIVE click <center> , key shift+right` → frame x +10.
- PIN-3: `$DRIVE move <center> , scroll 0 -200` → width changes, aspect kept.
- PIN-4: `$DRIVE key 5` → status `pinOpacities = [0.5]`; `evidence.sh screen` shows it half transparent.
- PIN-5: `$DRIVE rightclick <center>` then choose Lock; `pinsLocked = 1`; clicking the pin's area now hits the window below. `open -g shotter://unlock-pins` → `pinsLocked = 0`.
- PIN-6: `$DRIVE click <center> , key esc` → `pins = 0`.

## Gotchas

- Pins don't take focus from your app until clicked; keyboard steps need a click first.
