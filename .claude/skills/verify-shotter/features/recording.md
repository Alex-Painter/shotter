# Screen recording

Records an area, one window or a whole display to MP4 or GIF, with optional
computer audio, microphone and mouse clicks. A floating bar controls it. The
file goes to the save folder when the recording ends.

These recipes were written with the feature and have not been run yet. Fix
whatever doesn't match when you first use them.

## Sub-features

- REC-1 area: drag, then Record (or Return) on the bar; a countdown runs first.
- REC-2 window: click a window in the same selection, or Record Window. It can move while recording.
- REC-3 fullscreen: the display with the pointer.
- REC-4 pause and resume: the paused time isn't in the file.
- REC-5 restart and discard: both ask first once 5 s are recorded.
- REC-6 GIF: silent, at most Settings → Recording → Largest width.
- REC-7 computer audio and microphone: both on gives one mixed track.
- REC-8 thumbnail: Copy puts the file on the clipboard, Show opens Finder, ✂ opens Play and Trim.
- REC-9 quitting while recording saves the file first.

## How to get to it (user POV)

- ⇧⌘9 (area or window), the menu bar icon, All-In-One → Record (R), or `shotter://record-area`, `record-window`, `record-fullscreen`, `pause-recording`, `stop-recording`.
- ⇧⌘9 again starts a recording that is ready and stops one that is running.

## Driving it with drive

Preconditions: baseline. Something on screen has to move, or the video is one still picture.

- REC-1: `$DRIVE key cmd+shift+9 , sleep 1200 , drag 200 200 840 600 , sleep 500 , key return` → status `recordingState = recording` after the countdown. Then `$DRIVE key cmd+shift+9` → `lastRecording` has 1280×800 on a 2x display, and the file is in `saves/`.
- REC-4: record 3 s, `open -g shotter://pause-recording`, wait 5 s, again, record 2 s, stop → `lastRecording.seconds` is about 5.
- REC-6: click GIF on the bar (`recordingBarFrame`) first → `lastRecording.format = gif`, width ≤ 800.
- REC-7: play a sound while recording; `ffprobe` or `afinfo` on the file shows one audio track that isn't silent.
- Without the overlay: `open -g 'shotter://record-area?x=200&y=200&width=640&height=400&start=1'`.
- Check the file, not only the status: play it, and look at a frame from the start, the middle and the end.

## Gotchas

- The bar, the dashed frame and thumbnails must not be in the video.
- Microphone needs its own permission, which a person has to click once.
- Showing clicks needs macOS 15.
