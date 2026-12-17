# Smersh 1.2.1

Fixes for the hotkeys and for Accessibility permissions after an update.

## Fixes

- **⌥⌘R is dictation again.** The new selection palette handler was
  intercepting every global hotkey, so ⌥⌘R opened the palette instead of
  starting recording. Each hotkey is now matched by its own identifier.
- **Accessibility after an update.** Because the app is ad-hoc signed, a new
  build leaves an old entry in the Accessibility list; its icon is stale and
  its toggle does nothing. The *Request* button now clears that stale entry
  first and then asks for access again.
- **Selection capture is more patient.** Smersh walks up the accessibility
  tree for web views, enables enhanced accessibility, waits for the target app
  to become active, and polls the clipboard longer for Chromium/CEF apps.

## Installation

1. Download `Smersh-1.2.1.dmg` from the assets below (recommended).
   `Smersh-1.2.1.zip` is an alternative.
2. Open the DMG, drag `Smersh.app` to Applications, and eject the image.
3. If Gatekeeper blocks the ad-hoc signed build, right-click the app and
   choose Open, or run:

       xattr -dr com.apple.quarantine /Applications/Smersh.app

4. Grant Microphone access. For automatic paste and selection actions, open
   Settings and press *Request* next to Accessibility to add the fresh build.
