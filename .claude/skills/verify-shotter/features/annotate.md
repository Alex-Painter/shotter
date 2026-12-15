# Annotate editor

A dark editor window with a tool bar (single-key shortcuts), color swatches,
S/M/L size, a per-tool style menu, a background sidebar, and a bottom bar
with "Drag me", Rotate, Copy Text, Pin, Save and Copy. Objects stay editable:
select, move, resize with handles, bend arrows from the middle handle,
recolor, duplicate, delete, undo/redo.

## Sub-features

- ED-1 tools: V select, A arrow, R rectangle, F filled rectangle, E ellipse, L line, T text, D pencil, M highlighter, C counter, P redact, H spotlight, K crop; B background.
- ED-2 arrow styles (tapered, thin, double-headed); drag the middle handle to curve.
- ED-3 text styles (outlined, plain, label pill); double-click to edit; Esc ends editing.
- ED-4 counters number themselves 1, 2, 3 and renumber when one is deleted.
- ED-5 redact: pixelate (randomized, irreversible), blur, black out.
- ED-6 spotlight dims everything outside the rectangle(s).
- ED-7 crop with K: drag, Return (or double-click) applies; Esc cancels.
- ED-8 canvas grows when you draw past the edge; ⌘I adds an image from a file, ⇧⌘I a new screenshot, both placed below.
- ED-9 background: gradients, solids, wallpaper; padding, corner radius, shadow, aspect ratio.
- ED-10 Shift: square shapes, 45° lines/arrows, straight highlighter.
- ED-11 ⌘Z/⇧⌘Z undo/redo; ⌘D duplicate; ⌘C/⌘V copy/paste objects; Delete removes; arrows nudge (Shift: 10).
- ED-12 output: ⇧⌘C (or ⌘C with nothing selected) copies and closes; ⌘S save as; ⌥⌘S save to folder; Drag me; Pin (⌘P); Rotate (⌘R / ⇧⌘R); Copy Text (⇧⌘T).

## How to get to it (user POV)

- Thumbnail → ✎ or ⌘E or double-click; after-capture action "Open annotator"; menu bar → Open Image in Annotator…; Finder → Open With → Shotter; `shotter://open-annotate?path=…`.

## Driving it with drive

Preconditions: baseline; `open -g "shotter://open-annotate?path=$PWD/.claude/skills/verify-shotter/fixtures/ocr-fixture.png"`; editor frame from `editorFrames[-1]`; click the canvas center once to focus it.

- ED-1/2: `$DRIVE key a , drag <x1 y1> <x2 y2>` → arrow drawn and selected (handles visible). Drag the middle handle sideways → curved. `evidence.sh screen ed-arrow`.
- ED-4: `$DRIVE key c , click p1 , click p2 , click p3` → 1 2 3; `key v , click p2 , key delete` → remaining show 1 2.
- ED-5: `$DRIVE key p , drag` over the "SHOTTER OCR CHECK" line → unreadable; then editor **Copy Text** (⇧⌘T) must not return that line.
- ED-7: `$DRIVE key k , drag <rect> , key return` → info label shows the new size.
- ED-9: `$DRIVE key b` → sidebar opens with a gradient applied; info label grows by 2×padding.
- ED-11: `$DRIVE key cmd+z` removes the last object; `key cmd+shift+z` restores it.
- ED-12: `$DRIVE key cmd+shift+c , sleep 1000` → `editorsOpen = 0`, `evidence.sh clipboard` has `PNGf`. Or `key cmd+option+s` → new file in `saves/`.

## Gotchas

- Single-letter tool keys go to the canvas only when it's first responder (click it once) and no text is being edited.
- The editor makes Shotter a regular app (Dock icon, menu bar) while open; it returns to menu-bar-only when the last window closes.
- Rotate/flip flatten annotations into the image (undoable).
