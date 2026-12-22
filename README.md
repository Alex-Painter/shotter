# Shotter

A fast, native macOS screenshot tool that lives in the menu bar. Capture an
area, window or screen, and the result floats in a corner where you can copy,
save, annotate, pin or drag it into any app. Everything stays on your Mac.

It records the screen too, to video or GIF. No accounts, no cloud.

## Install

Requires macOS 14 or later and Xcode (or the Command Line Tools) for `swift`.

```bash
git clone https://github.com/Alex-Painter/shotter && cd shotter
make install
```

`make install` builds `Shotter.app`, signs it, copies it to /Applications and
launches it. On first launch a setup window asks for Screen Recording
permission, offers to turn off the macOS screenshot shortcuts so Shotter can
use ⇧⌘3/4/5, and can add Shotter to Login Items.

**Signing.** macOS ties Screen Recording permission to the app's signature.
The build script signs with your first "Apple Development" (or "Developer ID
Application") certificate, so permission survives rebuilds. Pick one
explicitly with:

```bash
SHOTTER_SIGN_IDENTITY="Apple Development: Your Name (TEAMID)" make install
```

Without a certificate it signs ad-hoc and macOS asks again after each build.

Other targets: `make run` (build and launch from ./build), `make test`,
`make uninstall`, `make clean`.

## Using it

| Shortcut | Action |
| --- | --- |
| ⇧⌘4 | Capture area (click a window instead of dragging to capture the window) |
| ⇧⌘5 | Capture window |
| ⇧⌘3 | Capture fullscreen (or every display: Settings → Screenshots) |
| ⇧⌘6 | Capture previous area |
| ⇧⌘7 | Scrolling capture: select, Start, scroll (or let it auto-scroll), Done |
| ⇧⌘2 | Capture text (OCR) to the clipboard |
| ⇧⌘8 | Self-timer, then select an area |
| ⇧⌘9 | Record an area or window; press it again to stop |
| none | Record Window, Record Fullscreen, Pause, Stop |
| none | All-In-One: one adjustable selection, then Capture, Scrolling, Text or Record |

All shortcuts can be changed in Settings → Shortcuts, and every command is in
the menu bar menu.

**While selecting:** Space switches between area and window (hold it while
dragging to move the selection), Shift for a square, Option to draw from the
center, arrow keys to nudge a point (Shift: 10), Tab to move to the next
display, Return to capture the window under the pointer (or the screen), Esc
to cancel. In All-In-One, drag the handles or type a size, then press Return
(or C), S for scrolling, T for text, R to
record.

**After capture:** any mix of Quick Access overlay, copy, save, annotate and
pin (Settings → General).

**Screen recording:** pick an area (or click a window, or use Record
Fullscreen), choose Video or GIF, computer sound, microphone and mouse
clicks on the bar, then Record. While it runs the bar has the time, Pause,
Restart, Discard and Stop; the menu bar icon shows the time as well. The bar
and Shotter's other windows are never in the recording. Recordings are saved
to your folder when they end, and the thumbnail offers Copy, Show in Finder
and, for video, Play and Trim (which can also make a GIF). Frame rate,
countdown and GIF size are in Settings → Recording. Showing mouse clicks
needs macOS 15. The first time you use the microphone macOS asks for access.

**Quick Access thumbnail:** hover for Copy / Save / Annotate / Pin, or use
⌘C ⌘S ⌘E ⌘P ⌘W. Drag it into any app. Swipe it toward the edge to dismiss.
Right-click for more.

**Annotate:** V select · A arrow · R rectangle · F filled · E ellipse · L line ·
T text · D pencil · M highlighter · C counter · P redact · H spotlight · K crop ·
B background. ⇧⌘C copies and closes, ⌘S saves, ⌥⌘S saves to your folder,
⌘Z undo, ⌘D duplicate. Drag the middle handle of an arrow to curve it.
"Drag me" drags the result into any app.

- Each tool has styles: arrow heads and curves, text styles, pixelate, blur
  or black-out redaction, counter numbering (1, 2, 3 · A, B, C · I, II, III)
  with a start number, and S / M / L line widths.
- Colors: eight swatches, any color from the color well, an eyedropper that
  picks from the screenshot, and favorites (☆) kept between sessions.
- Crop (K) with free, original or fixed ratios; double-click or Return to
  apply. Image menu: rotate, flip and Resize Image… (⌥⌘R).
- Background (B): solid colors, 16 gradients, a custom color or your own
  image; padding, corner radius, shadow, aspect ratio and a 3×3 alignment
  grid. Auto Balance centers the content. Save backgrounds as presets and
  pick one to use for every window capture.
- ⌘I / ⇧⌘I add another image to the right or below. Zoom with ⌘+ / ⌘− /
  ⌘0 or pinch.
- Save as a `.shotter` project to keep annotations editable; open it again
  later from Finder or the menu bar's Open Image….

**Pin:** keeps a screenshot on top. An area capture pins exactly where it was
taken. Drag to move, scroll to resize, 1–9 for opacity, arrows to nudge,
double-click to annotate, right-click → Lock to click through. Unlock
Pinned Screenshots (menu bar, a shortcut or `shotter://unlock-pins`) makes
locked pins clickable again.

**History:** menu bar → Capture History. Search finds text inside your
screenshots.

**URL scheme** for Raycast, Alfred or scripts: `shotter://all-in-one`,
`capture-area`, `capture-window`, `capture-fullscreen`, `capture-previous`,
`capture-text`, `capture-scrolling`, `self-timer?seconds=3`,
`open-annotate?path=/path/to/image.png`, `open-clipboard`, `pin-last`,
`unlock-pins`, `record-area`, `record-window`, `record-fullscreen`,
`pause-recording`, `stop-recording`, `restore-recent`, `toggle-desktop-icons`, `history`, `settings`.

Area, text and scrolling captures take a rectangle (points from the top-left
of the display; `display=2` for the next one) and skip the selection:
`shotter://capture-area?x=100&y=100&width=640&height=400`.
`capture-scrolling?…&autoscroll=1` starts scrolling straight away, and
`record-area?…&start=1` starts recording without the bar or countdown.
Any capture takes `action=copy,save,annotate,pin,overlay` to override the
after-capture actions once.

## Development

- `Sources/ShotterCore`: pure logic (geometry, naming, commands, shortcuts), unit tested.
- `Sources/Shotter`: the app (AppKit, ScreenCaptureKit, AVFoundation, Vision).
- `.claude/skills/verify-shotter`: drives the real app with real input and
  collects evidence. See its `SKILL.md`.
