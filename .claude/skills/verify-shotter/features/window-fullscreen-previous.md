# Window, fullscreen and previous-area capture

Window capture (⇧⌘5) highlights the window under the pointer and captures it
on its own, with transparent rounded corners and an optional soft shadow,
even if other windows overlap it. Fullscreen (⇧⌘3) captures the display under
the pointer. Capture Previous Area (⇧⌘6) repeats the last area selection
exactly, for before/after shots.

## Sub-features

- WIN-1 hover highlights the window; click captures it alone (overlapping windows don't appear).
- WIN-2 window shadow on by default (Settings → Capture), transparent background outside the window.
- FULL-1 fullscreen captures the display with the pointer, at native resolution.
- PREV-1 previous area re-captures the same global rect; first use with no history shows a "No previous area yet" toast.
- HIDE-1 "Hide Desktop Icons While Capturing" (menu bar) covers icons with the wallpaper during captures.

## How to get to it (user POV)

- ⇧⌘5 / ⇧⌘3 / ⇧⌘6, the menu bar menu, or `shotter://capture-window|capture-fullscreen|capture-previous`.

## Driving it with drive

Preconditions: baseline; fixture open in Preview for WIN-*.

- WIN-1: `$DRIVE move <cx> <cy> , key cmd+shift+5 , sleep 1200` → `evidence.sh screen window-hover` (blue highlight on Preview) → `$DRIVE click <cx> <cy> , sleep 1500`. Proof: `lastCapture.kind = window`; width ≥ window width × S (shadow padding adds more).
- WIN-2: open the thumbnail in the editor (hover, ⌘E) and screenshot: checkerboard shows transparency around the shadow.
- FULL-1: `$DRIVE key cmd+shift+3 , sleep 1500` → `lastCapture.kind = fullscreen`, `pixelWidth = display width × S`.
- PREV-1: after an AREA capture of 400×300 pt, `$DRIVE key cmd+shift+6 , sleep 1500` → `kind = previous`, same pixel size.

## Gotchas

- Window capture of a window on another Space or minimized isn't possible; it must be on screen.
- Fullscreen picks the display under the pointer; move the pointer first on multi-display setups.
