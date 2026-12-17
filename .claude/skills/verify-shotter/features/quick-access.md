# Quick Access Overlay

After each capture a thumbnail slides into a screen corner (bottom left by
default) without taking focus from the app you were in. Hovering shows Copy
and Save buttons plus close, annotate, pin and more in the corners, and
enables keyboard shortcuts. The thumbnail can be dragged straight into any app
as a PNG file. Several captures stack.

## Sub-features

- QA-1 thumbnail appears after a capture and doesn't steal focus.
- QA-2 hover buttons: Copy, Save, ✕ close, ✎ annotate, 📌 pin, ⋯ menu.
- QA-3 keys while hovered: ⌘C copy+close, ⌘S save+close, ⇧⌘S save as, ⌘E annotate, ⌘P pin, ⌘W/Esc close.
- QA-4 drag the thumbnail out as a file (Finder, Mail, Slack, browsers); it closes after a drop.
- QA-5 stacking: newest closest to the corner; up to 6.
- QA-6 swipe toward the screen edge with two fingers hides it.
- QA-7 right-click menu: Copy, Save, Save As, Annotate, Pin, Show in Finder, Move to Trash, Close All, Save All.
- QA-8 menu bar → Restore Recently Closed brings back the last closed thumbnail.
- QA-9 auto-close after N seconds (Settings → Overlay → Auto-close; default 10 s, or Never), paused while hovered, slides out toward the edge. Changing the setting re-arms thumbnails already on screen.
- QA-10 double-click opens the annotator.

## How to get to it (user POV)

- Any capture with after-capture action "Show Quick Access Overlay" (the default).

## Driving it with drive

Preconditions: baseline; one AREA capture done; read the newest frame from `evidence.sh status` → `quickAccessFrames[-1]` as X Y W H.

- QA-1: before capturing, click into TextEdit; after the capture `$DRIVE type hello` still types into TextEdit.
- QA-2: `$DRIVE move <X+W/2> <Y+H/2> , sleep 500` → `evidence.sh screen qa-hover` shows the buttons.
- QA-3 (save): hover, then `$DRIVE key cmd+s , sleep 900` → `evidence.sh saves` lists one new PNG with the capture's pixel size; thumbnails −1.
- QA-3 (copy): hover, `$DRIVE key cmd+c , sleep 600` → `evidence.sh clipboard` shows `PNGf` with the capture's size.
- QA-4: `open "$RUN_DIR/saves"` (Finder window), then `$DRIVE drag <thumb center> <finder window center> 30 , sleep 1000` → a new `Shotter … .png` appears in that folder; thumbnail closed.
- QA-5: take 3 area captures → `quickAccessThumbnails = 3`, frames stacked vertically 12 pt apart.
- QA-9: `launch.sh --replace --auto-close 3`, one area capture, pointer kept away from the corner → `sleep 4` → `evidence.sh status` shows `quickAccessThumbnails = 0`. Repeat with the pointer parked on the thumbnail for 5 s → still 1; move away, wait 4 s → 0.
- QA-8: close a thumbnail (⌘W), click the menu bar icon → Restore Recently Closed → count back up.

## Gotchas

- Keyboard shortcuts only work while the pointer is over the thumbnail (it takes key focus on hover).
- `drive scroll` can't generate trackpad swipe phases, so QA-6 needs a real trackpad; report it as unverified when driving headless.
- Thumbnails don't appear when the after-capture action is copy/save/annotate/pin.
