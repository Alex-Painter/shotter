# Area capture and the selection overlay

Pressing ⇧⌘4 freezes every display and covers it with a dimmed overlay: a
dashed crosshair follows the pointer, a pixel magnifier shows coordinates and
the hex color under it, and the window under the pointer is highlighted.
Dragging draws a selection with a live "W × H" readout; releasing captures it
at full Retina resolution and hands it to the after-capture action.

## Sub-features

- AREA-1 drag a rectangle in any direction; release captures exactly that rect.
- AREA-2 size readout shows points while dragging.
- AREA-3 crosshair and magnifier (coordinates + hex color) follow the pointer; settings can hide them.
- AREA-4 hold Space while dragging moves the whole selection.
- AREA-5 Shift locks a square; Option draws from the center.
- AREA-6 arrow keys nudge the pointer 1 pt (Shift: 10 pt), also mid-drag.
- AREA-7 single click (no drag) on a highlighted window captures that window.
- AREA-8 Return captures the hovered window, or the whole display if none.
- AREA-9 Esc clears a selection in progress, a second Esc (or right-click) cancels.
- AREA-10 the screen is frozen: menus or tooltips open at the hotkey stay in the capture.
- AREA-11 works on every display; the selection is limited to the display it started on.

## How to get to it (user POV)

- ⇧⌘4 (default; rebindable in Settings → Shortcuts).
- Menu bar icon → Capture Area.
- `shotter://capture-area`.
- Self-timer (⇧⌘8) ends in the same overlay after the countdown.

## Driving it with drive

Preconditions: baseline; note display scale `S` from `$DRIVE screens`.

- AREA-1/2: `$DRIVE key cmd+shift+4 , sleep 1200 , down 200 200 , to 600 500` then `evidence.sh screen area-drag` (readout shows 400 × 300), then `$DRIVE up 600 500 , sleep 900`. Proof: `evidence.sh status` has `lastCapture.kind = area`, `pixelWidth = 400*S`, `pixelHeight = 300*S`, and `quickAccessThumbnails` went up by 1.
- AREA-3: `$DRIVE key cmd+shift+4 , sleep 1200 , move 300 300` then `evidence.sh screen magnifier`; the magnifier box sits below-right of the pointer with "300, 300  #RRGGBB". Esc twice to leave.
- AREA-4: `$DRIVE key cmd+shift+4 , sleep 1200 , down 200 200 , to 400 350 , hold space , to 600 550 , release space , up 600 550 , sleep 900`. Proof: capture is `200*S` × `150*S` px and its content comes from the moved area (check the thumbnail screenshot).
- AREA-5: as AREA-1 with `hold shift` before `to` (expect square, side = larger delta) or `hold option` (expect 2× the delta around the start point). Release the modifier after `up`.
- AREA-6: `$DRIVE key cmd+shift+4 , sleep 1200 , down 200 200 , to 300 300 , key right , key right , key shift+down , up 302 310` → capture `102*S × 110*S`.
- AREA-7: open the fixture (`open -a Preview fixtures/ocr-fixture.png`), get bounds with `$DRIVE window Preview`, `$DRIVE key cmd+shift+4 , sleep 1200 , click <center>` → `lastCapture.kind = window`.
- AREA-9: `$DRIVE key cmd+shift+4 , sleep 1200 , key esc` → `selectionOverlayActive` false, no new capture.
- AREA-10: open any app menu with a click, then `$DRIVE key cmd+shift+4` and capture over the open menu; the saved image shows the menu.

## Gotchas

- If macOS's own screenshot shortcuts are still on, ⇧⌘4 opens the macOS tool instead. `doctor.sh` checks this.
- Wait for the overlay (≈1 s on the first capture after launch, while ScreenCaptureKit warms up). Dragging too early starts a drag in the app underneath.
- Points vs pixels: compare sizes using the display scale.
- A selection smaller than 2×2 pt counts as a click (AREA-7 behavior), not an area.
