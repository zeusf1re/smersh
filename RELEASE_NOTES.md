# Smersh 1.1.0

The first GUI release: a menu bar app, a settings window, the `#` icon,
automatic paste, and clipboard-only mode.

## Installation

1. Download `Smersh-1.1.0.dmg` from the assets below (recommended).
   `Smersh-1.1.0.zip` is an alternative.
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

## Highlights

- SwiftUI app with a menu bar item and a native settings window.
- Dock icon only while the settings window is open.
- Global ⌥⌘R hotkey implemented in the Cocoa app.
- The engine runs in `smersh-daemon` and stays around 5 MB idle.
- Graphite app icon with a white `#`; a template `#` in the menu bar.
- Automatic paste or clipboard-only mode.
- `make check` validates the bundle, model, whisper, icon, signature, and
  engine memory.

## Verified

- macOS 27.2.1 on Apple Silicon.
- Microphone, whisper, clipboard, and automatic paste.
- `make check` passes.
