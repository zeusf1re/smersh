# Smersh 1.2.0

Smersh still starts and stops with ⌥⌘R and still keeps everything on this Mac.
This release adds file transcription, a small CLI, selection actions, an
interface language switch, and an update checker. The menu bar stays minimal.

## New

- **File transcription window.** Open it from Settings, drop one or more audio
  or video files, and get TXT and SRT next to the source (or in a chosen
  folder). Supported: wav, mp3, flac, ogg, m4a, mp4, mov. Video audio is
  extracted with the system afconvert tool, so ffmpeg is not needed.
- **`smersh-cli`.** A command-line helper inside the app bundle:
  `transcribe FILE... --lang ru --format both --out DIR`, `status`, and
  `mode clipboard|auto`. It runs without the GUI.
- **Selection actions on ⌥⌘A.** Select text in any app and read it aloud,
  clean whitespace, switch case, wrap it in a Markdown code block, or copy it
  as plain text.
- **Russian and English interface.** The language follows the system by
  default and can be changed in Settings.
- **Update checker.** Checks GitHub Releases once a day and has a manual
  Check for updates button. It opens the release page; it never downloads or
  installs anything by itself.

## Fixes

- Bundled the ggml BLAS, Metal, and CPU backend plugins. Previously whisper
  loaded them from a Homebrew installation, so a Mac without Homebrew could
  fail to transcribe.
- Added `ui_lang` and `update_check` to `~/.config/smersh/config`.

## Installation

1. Download `Smersh-1.2.0.dmg` from the assets below (recommended).
   `Smersh-1.2.0.zip` is an alternative.
2. Open the DMG, drag `Smersh.app` to Applications, and eject the image.
   For the ZIP, unzip it and move the app to Applications.
3. If Gatekeeper blocks the ad-hoc signed build, right-click the app and
   choose Open, or run:

       xattr -dr com.apple.quarantine /Applications/Smersh.app

4. Grant Microphone access. Grant Accessibility if you want automatic paste
   or selection actions.

The model is bundled, so the download is approximately 550 MB. No Homebrew,
Python, or Xcode is required on the target Mac.
