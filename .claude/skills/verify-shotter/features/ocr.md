# Text recognition (OCR)

⇧⌘2 opens the selection overlay; whatever text is in the selected area goes
to the clipboard, recognized on-device with Vision (automatic language
detection, reading order kept). QR codes and barcodes in the area are read
too. A toast confirms with a preview.

## Sub-features

- OCR-1 area to clipboard text, lines in reading order.
- OCR-2 QR/barcode payloads appended.
- OCR-3 "No text found" toast for an empty area.
- OCR-4 the editor's Copy Text (⇧⌘T) runs on the edited image (redactions hide text).
- OCR-5 history indexes text in the background so History search finds it.

## How to get to it (user POV)

- ⇧⌘2, menu bar → Capture Text (OCR), `shotter://capture-text`, editor → Copy Text.

## Driving it with drive

Preconditions: baseline; `open -a Preview .claude/skills/verify-shotter/fixtures/ocr-fixture.png`; bounds from `$DRIVE window Preview`.

- OCR-1: `printf '' | pbcopy ; $DRIVE key cmd+shift+2 , sleep 1200 , drag <x+10> <y+60> <x+w-10> <y+h-10> , sleep 3000` → `pbpaste` contains `SHOTTER OCR CHECK 4217` and the fox sentence on its own lines. `evidence.sh clipboard ocr`.
- OCR-3: same over a blank desktop area → clipboard unchanged, toast visible in `evidence.sh screen`.
- OCR-5: open History (`open -g shotter://history`), type `4217` in the search field → the fixture capture is listed.

## Gotchas

- Recognition takes 0.5–3 s; wait before reading the clipboard.
- No QR fixture is bundled; for OCR-2 display any QR code (e.g. `qrencode -o /tmp/q.png hello` if installed) and report as unverified if none is available.
