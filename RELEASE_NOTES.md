# Smersh 1.5.0

This release adds optional, fully local LLM post-processing on macOS and fixes
a GUI memory growth that appeared when the Settings window stayed open. All
recognition, post-processing, and model management remain on-device.

## Highlights

- **Optional local post-processing (off by default).** Enable *Settings →
  Post-processing → Improve text after recognition* to clean fillers and fix
  basic punctuation after whisper recognition. Providers:
  - *Rules (no model)* — deterministic offline RU/EN cleanup, always available.
  - *Local model* — bundled llama.cpp `b13578` one-shot helper with Qwen3.5
    GGUF presets: Light (2B, ~1.3 GB) and Smart (9B, ~5.7 GB, with an 8 GB
    RAM warning). Models are downloaded only from the model manager, with
    progress, cancel, delete, free-space check, streaming SHA-256
    verification, and backup exclusion. They live in
    `~/.local/share/smersh/models/llm/`.
  - *Ollama* — local loopback only (`127.0.0.1:11434`), lists installed models,
    and never pulls or deletes them.
- **Model manager.** *Settings → Post-processing → Manage models…* shows
  download progress, verification, and installed state for Light and Smart
  models; no model is downloaded automatically.
- **Rewrite selection in the palette.** The selection palette gains action 7,
  *Rewrite selection*. It uses the same provider, model, and rule-based
  fallback when post-processing is enabled, shows a non-activating progress
  HUD with Cancel/Esc, and falls back to the clipboard with a localized alert
  if the target app or selection changes. It is always listed; when
  post-processing is off it shows an alert and leaves the selection unchanged.
- **Memory fix.** Smersh no longer republishes unchanged daemon state and
  permission values every 0.3 s, eliminating the GUI memory growth observed
  while the Settings window stayed open. The daemon remains small and idle
  helpers exit cleanly.

## Also changed

- Dictation fallback semantics are explicit: helper provider failures fall
  back to rule-based cleanup inside the helper; a missing or failed helper
  keeps the pre-processing transcript. The daemon enforces `post_timeout`
  with no extra grace; the palette rewrite adds one second.
- New post-processing configuration keys (`post_enabled`, `post_provider`,
  `post_model`, `post_ollama_model`, `post_timeout`) with off-by-default
  behavior; existing configs remain valid.
- Added deterministic memory soak coverage to `make check`: an isolated GUI
  Settings-window soak and a 40-cycle daemon soak that do not touch real user
  config, history, or models.
- Post-processing applies to dictation and palette rewrite only; `smersh-cli
  transcribe`, in-app file transcription, and the Wi-Fi `/v1/transcribe`
  endpoint are unchanged.

## Installation

1. Download `Smersh-1.5.0.dmg` from the assets below (recommended).
   `Smersh-1.5.0.zip` is an alternative.
2. Open the DMG, drag `Smersh.app` to Applications, and eject the image.
3. If Gatekeeper blocks the ad-hoc signed build, right-click the app and
   choose Open, or run:

       xattr -dr com.apple.quarantine /Applications/Smersh.app

4. Grant Microphone access. For automatic paste and selection actions, open
   Settings and press *Request* next to Accessibility to add the fresh build.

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
