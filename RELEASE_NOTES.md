# Smersh 1.1.1

Maintenance release with an insertion-mode toggle in the menu bar, a CPU
fallback for transcription, and better diagnostics for installation problems.

## Fixes and improvements

- Added a menu bar toggle for automatic paste / clipboard-only mode.
- If whisper fails on the default (Metal) backend, Smersh retries on CPU.
- Added a **Copy diagnostics** action to the settings window and menu bar.
- The app now warns when it is started from a disk image and when the bundle
  still has a quarantine attribute.
- The settings window requests microphone access when opened for the first time.
- The DMG installer background is now in English.

## Installation

1. Download `Smersh-1.1.1.dmg` from the assets below (recommended).
   `Smersh-1.1.1.zip` is an alternative.
2. Open the DMG, drag `Smersh.app` to Applications, and eject the image.
   For the ZIP, unzip it and move the app to Applications.
3. If Gatekeeper blocks the ad-hoc signed build, right-click the app and
   choose Open, or run:
   ```sh
   xattr -dr com.apple.quarantine /Applications/Smersh.app
   ```
4. Launch the app and grant Microphone access. Accessibility is required only
   for automatic paste; on macOS 27 it is under Device Control and Data Access.
5. Press ⌥⌘R to start and stop dictation.

Requires macOS 27 or later on Apple Silicon. There are no external
dependencies: whisper.cpp and the model are bundled in the app.

See [INSTALL.txt](INSTALL.txt) for details.

## Verified

- macOS 27.2.1 on Apple Silicon.
- Microphone, whisper, clipboard, automatic paste, and the menu bar toggle.
- `make check` passes.
