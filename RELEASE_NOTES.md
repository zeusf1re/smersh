# Smersh 1.3.0

This release turns Smersh into a daily-driver dictation and transcription
utility: configurable shortcuts, push-to-talk, a redesigned selection palette,
a vocabulary and replacements, local dictation history, and a much more capable
CLI. Everything remains on-device.

## Highlights

- **Configurable hotkeys and push-to-talk.** Defaults are still ⌥⌘R (toggle),
  ⌥⌘E (hold to talk), and ⌥⌘A (selection palette). Record new combinations in
  Settings → Hotkeys; duplicates and occupied shortcuts are rejected, and Reset
  restores defaults. Existing hotkeys are suspended while a new one is being
  recorded.
- **Dictation history.** Non-empty dictations are saved locally to
  `~/.local/share/smersh/history.jsonl`. Open Settings → History to search,
  copy, refresh, or clear entries; choose retention from 7 days to forever
  (90 days by default) or disable history completely.
- **Vocabulary and replacements.** `~/.config/smersh/vocab.txt` is passed to
  whisper as an initial prompt (names, projects, terms). Post-recognition
  literal replacements live in `~/.config/smersh/replacements` as `from=to`
  lines, applied top to bottom. Both files are edited from a new window in
  Settings. TXT, SRT, VTT, and JSON text values are all updated while subtitle
  timings stay untouched.
- **Selection palette redesigned.** The palette now uses a compact,
  non-activating panel with numbered badges and no focus outline, so the target
  app keeps its selection. Use the mouse or keys 1–6; Esc closes. Capture tries
  the accessibility selection, the app's Edit → Copy menu, and Cmd+C with
  polling; if an app still refuses, a *Use clipboard* fallback applies the
  action to the clipboard.
- **CLI upgrades.** `smersh-cli transcribe` adds `vtt` and `json` formats,
  `--format LIST`, `--stdout`, `--json`, and `--prompt`. New `history` and
  `last` commands read the same local history. `status` and `mode` accept
  `--json`.

## Also changed

- All three shortcuts are registered by one hotkey manager, so changes apply immediately and conflicts are reported per action.
- History pruning runs on startup, config reload, and hourly.
- File transcription with `smersh-cli` does not write to dictation history.
- The Accessibility *Request* button continues to clear stale entries left by
  ad-hoc rebuilds.

## Installation

1. Download `Smersh-1.3.0.dmg` from the assets below (recommended).
   `Smersh-1.3.0.zip` is an alternative.
2. Open the DMG, drag `Smersh.app` to Applications, and eject the image.
3. If Gatekeeper blocks the ad-hoc signed build, right-click the app and
   choose Open, or run:

       xattr -dr com.apple.quarantine /Applications/Smersh.app

4. Grant Microphone access. For automatic paste and selection actions, open
   Settings and press *Request* next to Accessibility to add the fresh build.

The model and whisper backends are bundled; no Homebrew, Python, or Xcode is
required on the target Mac.
