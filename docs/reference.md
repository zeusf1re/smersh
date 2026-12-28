#+TITLE: Smersh
#+SUBTITLE: Local voice dictation for macOS
#+OPTIONS: toc:nil

This is the detailed reference for Smersh: configuration keys, CLI, Wi-Fi API,
iPhone app, benchmarks, troubleshooting, and development notes. See
[[file:../README.org][README.org]] for the short overview.

Smersh is a local voice dictation app for macOS. Press =⌥⌘R=, speak, press
=⌥⌘R= again. Hold =⌥⌘E= for push-to-talk, transcribe audio and video files,
or use the selection palette on =⌥⌘A=. Recognition runs on-device with
[[https://github.com/ggerganov/whisper.cpp][whisper.cpp]] — no cloud, accounts,
or subscriptions.

#+ATTR_HTML: :width 720
[[file:screenshot.png][Smersh settings window]]

* Features
- Menu bar app with a compact settings window; the Dock icon is shown only
  while the window is open.
- Configurable global hotkeys: =⌥⌘R= toggle dictation, =⌥⌘E= push-to-talk
  (hold to talk), =⌥⌘A= selection palette.
- 16 kHz mono 16-bit capture; configurable duration limit.
- Bundled whisper.cpp, the =ggml-large-v3-turbo-q5_0= model (~547 MB), and
  the ggml CPU/Metal/BLAS backend plugins.
- Automatic paste through Cmd+V or clipboard-only mode, switchable from the
  menu bar or settings window.
- Selection actions in a non-activating palette: read aloud, clean whitespace,
  change case, wrap in Markdown, copy as plain text, and rewrite selection
  (optional local post-processing), with a clipboard fallback for apps that
  do not expose their selection.
- Optional local LLM post-processing (off by default, local only): rule-based
  cleanup, a bundled pinned llama.cpp engine with downloadable light/smart
  GGUF models and a model manager, or an installed local Ollama model. No
  cloud LLM, no telemetry.
- Vocabulary prompt for whisper and post-recognition replacements.
- Local dictation history with search, copy, clear, and configurable retention
  (90 days by default, history can be disabled).
- File transcription from a separate window: drag and drop =wav=, =mp3=,
  =flac=, =ogg=, =m4a=, =mp4=, or =mov= files and get =.txt= and =.srt=.
- =smersh-cli= for file transcription (TXT, SRT, VTT, JSON, stdout, JSON
  summaries), history, last transcript, status, and insertion mode.
- Optional local Wi-Fi link: the Mac receives audio from an iPhone on the same
  network over HTTP (with an access token and Bonjour discovery), with no cloud.
- Separate iPhone app in =ios/= (SwiftUI, iOS 17+): transcribes on the iPhone
  with WhisperKit/Core ML (no Mac required), records with one big button,
  copies the transcript to the clipboard automatically, and keeps local
  history. The speech model is downloaded on first use, after which the app
  works fully offline; a paired Mac Wi-Fi link is used automatically when
  reachable. RU/EN interface.
- Russian and English interface, following the system language or a manual
  choice.
- Automatic update check with a manual button in settings; no auto-download.
- On-device only; no telemetry.

* Requirements
- macOS 27 or later on Apple Silicon.
- Prebuilt app: no external dependencies.
- Source build: Command Line Tools and the Homebrew packages =whisper-cpp=,
  =ggml=, and =libomp=.

* Installation
** Prebuilt app
1. Download =Smersh-1.5.0.dmg= from [[https://github.com/zeusf1re/smersh/releases/latest][Releases]].
2. Open the image and drag =Smersh.app= to =Applications=.
3. Eject the image.
4. If Gatekeeper rejects the ad-hoc signed build, right-click the app and
   choose *Open*, or run:
   #+begin_src sh
   xattr -dr com.apple.quarantine /Applications/Smersh.app
   #+end_src
5. Grant Microphone access. Accessibility is required for automatic paste and
   selection actions; on macOS 27 it is under *Privacy & Security → Device
   Control and Data Access*. After updating the app, open Smersh Settings and
   press *Request* next to Accessibility to clear the stale entry and add the
   fresh build.

A plain-text version of these notes is available in
[[file:../INSTALL.txt][INSTALL.txt]].

** From source
#+begin_src sh
brew install whisper-cpp ggml libomp
make
make install
#+end_src

=make= fetches the whisper binaries, fetches the pinned llama.cpp =b13578=
macOS arm64 engine (~18 MB tarball, SHA-256 verified, cached in
=vendor/cache=), copies or downloads the whisper model, builds the app, and
signs it ad-hoc. The first build needs network access if the llama.cpp cache
is missing; afterwards it works offline. No Xcode is required. The llama.cpp
MIT license notice is bundled at
=Contents/Resources/licenses/llama.cpp-LICENSE.txt= alongside the whisper
vendor files. =make install= copies the app to =/Applications= and installs a
login agent. Useful flags:

#+begin_src sh
NO_LAUNCH_AGENT=1 make install
NO_START=1 make install
SMERSH_INSTALL_DIR=~/Applications make install
#+end_src

* Usage
- =⌥⌘R= starts and stops recording. The menu bar provides the same command.
- Hold =⌥⌘E= to record while held; release to stop and transcribe. A very
  short tap (under 0.2 s) is ignored.
- Change any of the three shortcuts in *Settings → Hotkeys*: click a field,
  press a new combination (at least one of ⌘, ⌥, ⌃), or press Esc to cancel.
  Duplicate or occupied combinations are rejected with an error; *Reset*
  restores the default.
- Automatic paste inserts the transcript into the frontmost app and restores
  the previous clipboard. Clipboard-only mode leaves the text on the clipboard
  for a manual =⌘V=.
- Recordings shorter than 0.4 seconds are ignored. Recording stops
  automatically at the configured limit.
- Hotkeys are ignored while a transcription is in progress.

** Selection actions
Select text in any app and press =⌥⌘A=. A compact non-activating palette
appears at the pointer without taking focus from the app. Choose with the
mouse or number keys =1–7=:

1. Read aloud (system =say=)
2. Clean whitespace
3. UPPERCASE
4. lowercase
5. Wrap in Markdown code block
6. Copy as plain text
7. Rewrite selection (always listed; uses the same provider, model, and
   rule-based fallback when post-processing is enabled; shows a small
   non-activating progress HUD with *Cancel*; if the target app changes or
   disappears, or the selection/focused element changed or cannot be
   confirmed, the result is copied to the clipboard instead of pasting into
   the wrong app)

If action 7 is chosen while post-processing is off, Smersh shows an alert
asking to enable *Improve text after recognition* and does nothing. Starting
another action or dictation, opening the palette, or quitting cancels an
active rewrite, terminates the helper process group, and removes its temp
files; stale =smersh-rewrite-*= temp directories are also swept at app
start and before each rewrite.

=Esc= or a click outside closes the palette. The palette first reads the
accessibility selection, then tries the app's Edit → Copy menu item, then a
synthetic =⌘C=. If the selection still cannot be read, Smersh offers *Use
clipboard* to apply the action to text already on the clipboard. These actions
need Accessibility access.

** Post-processing (optional local LLM)
Post-processing is off by default. Enable *Settings → Post-processing →
Improve text after recognition* to remove fillers and fix basic punctuation
locally after whisper recognition. It never uses a cloud service or
telemetry, and the transcript is not written to logs.

Providers:
- *Rules (no model):* deterministic offline cleanup (RU/EN filler removal,
  spacing, punctuation). Always available.
- *Local model:* bundled pinned llama.cpp =b13578= one-shot helper
  (=llama-completion=, MIT) with Qwen3.5 GGUF presets:
  - Light: Qwen3.5-2B Q4_K_M, ~1.3 GB (1,280,835,840 bytes), Apache-2.0.
  - Smart: Qwen3.5-9B Q4_K_M, ~5.7 GB (5,680,522,464 bytes), Apache-2.0;
    shows an 8 GB RAM warning (the 9B model may run slowly or fail to start
    on an 8 GB Mac) but still allows an informed choice.

  Models are downloaded only from *Settings → Post-processing → Manage
  models…*, with progress, cancel, delete, free-space check (200 MB
  headroom), and streaming SHA-256 verification before atomic promotion.
  They live in =~/.local/share/smersh/models/llm/= and the directory is
  excluded from Time Machine/iCloud backups. Nothing is downloaded
  automatically.
- *Ollama:* local Ollama only at =http://127.0.0.1:11434= (loopback);
  Smersh lists installed models and never pulls, downloads, or deletes them
  (manage them with =ollama pull= / =ollama rm=). If Ollama is not running,
  the URL is not loopback, or the selected model is unavailable, rule-based
  cleanup is used as fallback.

In dictation, a provider failure inside the helper (missing or unavailable
model, invalid or empty output, or the helper's internal child timeout)
falls back to rule-based cleanup inside the helper. The default timeout is
15 seconds (=post_timeout=); the helper gives its child (llama.cpp or
Ollama/curl) about 75% of =post_timeout= and stops it at that budget, so its
rules fallback can finish and the helper exits before the daemon's timer.
Only a helper-process or daemon =post_timeout= failure is different: if the
helper process itself is missing, fails to start, exits non-zero, returns an
unusable output, or is still running after =post_timeout=, the daemon kills
it and keeps the pre-processing transcript. The daemon enforces
=post_timeout= with no extra grace. A cold first llama.cpp/Metal run may take
longer; if the helper exceeds =post_timeout=, the daemon keeps the
pre-processing transcript.

In the palette *Rewrite selection* action, a missing helper or a failed or
timed-out rewrite shows an alert and leaves the selection unchanged; helper
provider failures still return the rule-based result. Unlike the daemon, the
palette outer timeout is =post_timeout= plus 1 second of grace so the helper
can finish its rules fallback. Helper exit codes 2–5 (invalid arguments,
unreadable input, post-processing failure, output write failure) show
distinct localized alerts, and other codes keep the generic message with the
numeric code.

Privacy and scope: everything runs locally; there is no cloud LLM, no
telemetry, and no transcript text in logs (only metadata such as provider,
model, elapsed time, character counts, and fallback reason). Post-processing
applies to the dictation pipeline and the palette's *Rewrite selection*
action only; =smersh-cli transcribe=, file transcription in the app, and the
Wi-Fi =/v1/transcribe= endpoint are unchanged.

** File transcription
Open *Smersh → File transcription* from the settings window, drop one or more
files, choose TXT, SRT, or both, and press *Transcribe*. Video files are
converted to 16 kHz mono audio with the system =afconvert= tool, so ffmpeg is
not required. Results are written next to the source file unless another
folder is chosen. Files are processed one at a time and can be cancelled.

** Dictation history
Each non-empty dictation is appended to
=~/.local/share/smersh/history.jsonl= with its timestamp, language, duration,
and text. Open *Settings → History → Open history…* to search, copy, refresh,
or clear entries. Retention defaults to 90 days; choose 7/30/90/180/365 days
or keep forever, or disable *Keep dictation history* entirely. History is
local only. File transcriptions from =smersh-cli= are not added to history.

** Vocabulary and replacements
- =~/.config/smersh/vocab.txt= is passed to whisper as its initial prompt.
  List names, projects, and terms (short list; lines starting with =#= are
  comments). Edit it in *Settings → Vocabulary & replacements*.
- =~/.config/smersh/replacements= contains literal, case-sensitive replacements
  applied top to bottom after recognition, one per line as ~from=to~. Lines
  starting with =#= are ignored. In SRT/VTT only cue text is rewritten, and in
  whisper JSON only =text= values are updated.
- =smersh-cli transcribe --prompt TEXT= overrides =vocab.txt=; an empty string
  disables the prompt. Replacements are still applied.

** Command line
=smersh-cli= lives inside the app bundle and does not need the GUI:

#+begin_src sh
CLI=/Applications/Smersh.app/Contents/Helpers/smersh-cli
$CLI transcribe talk.mp4 --lang ru --format all --out ~/Documents/notes
$CLI transcribe audio.wav --lang en --format json --stdout
$CLI transcribe notes.wav --json
$CLI status --json
$CLI mode clipboard --json
$CLI last
$CLI history -n 10 --query meeting --json
#+end_src

=transcribe= accepts several files at once and prints the paths it wrote.
=--format= accepts =txt=, =srt=, =vtt=, =json=, =both= (txt+srt, default),
=all=, or a comma-separated list. =--stdout= prints one file in one format to
stdout without writing output files. =--json= prints a structured summary with
output paths or an error and code. =--out= sets the output directory.

=status= reports the engine state; =mode= reads or changes automatic paste
(=auto= or =clipboard=), and =--json= is supported for both. =last= prints the
latest dictation text; =history= lists entries newest first with =-n N=,
=--query TEXT= (case-insensitive, including Cyrillic), and =--json=.

Exit codes: 0 success, 1 failed transcription or empty history for =last=,
2 usage error. Add the helper to =PATH= with a symlink if you use it often:

#+begin_src sh
ln -s /Applications/Smersh.app/Contents/Helpers/smersh-cli /usr/local/bin/smersh-cli
#+end_src

** Wi-Fi link
Enable *Settings → Wi-Fi link* to let an iPhone on the same Wi-Fi network send
audio to the Mac. The link is optional for the iPhone app, which transcribes
on-device; when a Mac is paired and reachable, the app uses it instead and
falls back to the iPhone otherwise. On first use macOS asks for Local Network
access; choose *Allow*. The settings window shows the Mac's URL(s), an access
token, and buttons to copy or regenerate the token. The link is off by default
and advertises =_smersh._tcp= over Bonjour.

The HTTP API (default port 8787) uses raw request bodies, not multipart:

#+begin_src sh
# Public health check; no token needed
curl http://192.168.1.10:8787/health

# Authenticated status
curl -H "Authorization: Bearer TOKEN" http://192.168.1.10:8787/v1/status

# Transcribe audio/video; optional X-Filename gives the extension
curl -X POST "http://192.168.1.10:8787/v1/transcribe?lang=ru&format=txt" \
  -H "Authorization: Bearer TOKEN" \
  -H "X-Filename: voice.m4a" \
  --data-binary @voice.m4a
#+end_src

- =GET /health= returns app name and version without authentication.
- =GET /v1/status= returns ={"ok":true,"busy":bool,...}=.
- =POST /v1/transcribe= accepts =lang= (=ru=, =en=, =auto=, ... default from
  config) and =format= (=txt=, =json=, =srt=, =vtt=; default =txt=). The token
  can also be sent as =X-Smersh-Token=. =X-Filename= is optional; without it the
  extension is derived from =Content-Type= (default =m4a=). Bodies are streamed
  to a temporary file (limit 1 GiB), transcribed with the bundled
  =smersh-cli=, and deleted after the request. The Mac's vocabulary prompt and
  replacements apply.
- =txt=, =srt=, and =vtt= return the transcript/subtitles directly; =json=
  returns ={"ok":true,"text":"...","language":"..."}=.
- Errors return JSON ={"ok":false,"error":"..."}= with status 400/401/404/
  405/415/422.
- Only one transcription runs at a time on the server queue; concurrent
  requests wait their turn and =busy= is true while work is pending.

** iPhone app
The separate SwiftUI app in =ios/= turns an iPhone into a self-contained
dictation tool; no Mac or account is required. iOS keyboard extensions do not
have reliable microphone access, so the app follows the clipboard workflow:
open Smersh, tap the big record button, speak, tap again; the recording is
transcribed on the iPhone and the app copies the text to the clipboard, ready
to paste into any other app (it can also be shared, for example to Telegram).

- *Local engine:* WhisperKit 1.2.0 (Core ML) transcribes on the iPhone. Long
  recordings use incremental audio loading and WhisperKit's voice-activity
  (VAD) chunking; the chunks are joined in order. Progress and Cancel are
  shown while transcribing.
- *Speech model:* downloaded on first local use from *Settings → Speech model*
  — Fast (~147 MB download, ~1.1 GB on disk, ≈1.3 GB free-space budget),
  Balanced (~487 MB download, ~3.6 GB on disk, ≈4.0 GB free-space budget,
  default), or Quality (~627 MB download, ~4.7 GB on disk, ≈5.3 GB free-space
  budget) — and stored under Application Support, excluded from iCloud backup.
  Core ML unpacks the =.mlmodelc= bundles on disk, so the footprint is roughly
  7.5× the download size (measured decompressed footprints on disk: base
  ≈1.1 GB, small ≈3.6 GB, large-v3 ≈4.7 GB); the free-space check before a
  download requires the transient download plus a conservative on-disk budget
  (=ModelPreset.approximateOnDiskBytes=: Fast ≈1.3 GB, Balanced ≈4.0 GB,
  Quality ≈5.3 GB) plus 100 MB headroom (total required: Fast ≈1.55 GB,
  Balanced ≈4.59 GB, Quality ≈6.03 GB). The download needs internet access
  once; afterwards everything works offline, including airplane mode. Downloads
  can be cancelled and models deleted.
- *Model choice (measured on iPhone 14 Pro / A16):* Balanced
  (=openai_whisper-small=) is the default — RTF 0.058 EN / 0.088 RU, 0.55% CER
  on the Russian fixture, 401.0 MB peak RAM, thermal state nominal. Quality
  (large-v3) gives the same Russian accuracy at half the speed (RTF 0.105 EN /
  0.132 RU, 547.4 MB peak RAM) and already reports thermal state fair on a
  short run, so it is opt-in. Fast (base) is much faster (RTF 0.021 / 0.036),
  232.2 MB peak RAM, thermal state nominal, but Russian accuracy drops to
  3.30% CER.

  | Preset | Model | Download | Download time | Decompressed on disk (measured) | Free-space budget | Load | Cold EN | Warm EN | RTF EN | RTF RU | CER EN | CER RU | Peak RAM | RAM delta | Thermal |
  |--------+-------+----------+---------------+---------------------------------+-------------------+------+---------+---------+--------+--------+--------+--------+----------+-----------+---------|
  | Fast | =openai_whisper-base= | ~147 MB | 28.18 s | ~1.1 GB | ≈1.3 GB | 8.21 s | 9.16 s | 0.953 s | 0.021 | 0.036 | 0.0% | 3.30% | 232.2 MB | 62.4 MB | nominal |
  | Balanced (default) | =openai_whisper-small= | ~487 MB | not recorded | ~3.6 GB | ≈4.0 GB | 22.99 s | 25.63 s | 2.64 s | 0.058 | 0.088 | 0.0% | 0.55% | 401.0 MB | 110.0 MB | nominal |
  | Quality (opt-in) | =openai_whisper-large-v3-v20240930_626MB= | ~627 MB | 70.99 s | ~4.7 GB | ≈5.3 GB | 89.03 s | 93.81 s | 4.77 s | 0.105 | 0.132 | 0.0% | 0.55% | 547.4 MB | 42.3 MB | fair |

  Download time is the first-time Hugging Face download on the device; load is
  estimated as cold EN − warm EN; cold EN and warm EN are the first and second
  English transcription runs on the device. RTF is processing time divided by
  audio duration; CER is the normalized character error rate on the fixture;
  peak RAM is the process high-water mark and RAM delta is the resident growth
  from before the cold run until after the warm RU run; thermal is
  =ProcessInfo.thermalState= at the end of the run. "Decompressed on disk" is
  the measured footprint of the unpacked =.mlmodelc= bundles plus tokenizer;
  "free-space budget" is the conservative value used by the free-space check
  (=ModelPreset.approximateOnDiskBytes=), which covers the measured footprint
  with margin.
- *Optional Mac link:* in *Settings → Connect Mac*, discover a Mac advertising
  =_smersh._tcp= over Bonjour or enter its URL, paste the access token, and
  press *Verify and save* (verified against =GET /v1/status= and stored in the
  iOS Keychain). Before each transcription the app probes the Mac briefly and
  routes as follows:
  - No Mac paired → iPhone.
  - Mac paired, its =GET /v1/status= probe succeeds, and the Mac is idle → Mac.
  - Mac reachable but busy → iPhone when the local model is ready; otherwise
    the Mac (the Mac server queues the request).
  - Mac unreachable, probe timeout (~4 s), or invalid token (401) → iPhone when
    the local model is ready; otherwise the "model needed" state (the recording
    is kept and the app offers to download the model).
  - If a Mac transcription fails with a recoverable error (empty response, 422
    transcription failed, 5xx server error, or connection error) and the local
    model is ready, the app retries on the iPhone. Authentication failures
    (401) are not retried locally.
- *Background recording:* recording continues while the screen is locked
  (=UIBackgroundModes: audio=). Audio interruptions (for example a call) stop
  the recording safely and the partial recording is transcribed. On iOS 26+
  transcription after stop continues in the background via
  =BGContinuedProcessingTask= with progress in a Live Activity; on iOS 17–25
  only the short UIKit background task is available, so a long locked-screen
  transcription may pause.
- Recognition language (RU, EN, or auto) from the globe menu, interface
  language (RU, EN, or system), local history (search, copy, share, delete,
  clear, last 100 entries), and a *Test connection* / *Unpair Mac* section for
  the optional Mac.

1. On first launch the app opens in local mode; no pairing is required.
   Download the speech model from *Settings → Speech model* (or accept the
   download prompt after the first recording).
2. Choose the recognition language (RU, EN, or auto) from the globe menu.
3. Record. When transcription finishes, the transcript appears, is copied to
   the clipboard automatically, and is saved to local history.
4. Optional Mac link: on the Mac open *Settings → Wi-Fi link*, enable it,
   allow Local Network access, and copy the displayed URL and access token.
   On the iPhone connect to the same Wi-Fi, open *Settings → Connect Mac*, pick
   the discovered Mac (Bonjour =_smersh._tcp=) or enter the URL manually,
   paste the token, and press *Verify and save*.

Audio is transcribed on the iPhone with Core ML; no cloud speech service or
telemetry is used. When a Mac is paired, audio is sent only to that Mac over
the local Wi-Fi network using raw HTTP to its token-protected port (default
8787). The Mac must be awake and on the same Wi-Fi network when the optional
Mac path is used.

Building the iPhone app:
#+begin_src sh
brew install xcodegen           # only needed to regenerate the project
cd ios && xcodegen generate     # creates ios/Smersh.xcodeproj from project.yml
open ios/Smersh.xcodeproj        # choose your Personal Team under Signing & Capabilities
#+end_src

The project supports iOS 17 and later. With a regular Apple ID (free Personal
Team) the app can be installed on your own iPhone from Xcode; the provisioning
profile expires after 7 days, so reconnect to the Mac and press Run again to
refresh it. See [[file:../ios/README.md][ios/README.md]] for device and simulator
instructions.

Automated iOS checks (unit tests + UI tests; offline local flows use a fake
engine, and live Mac UI tests skip unless =SMERSH_TEST_URL= and
=SMERSH_TEST_TOKEN= point to a running Mac Wi-Fi link):

#+begin_src sh
make ios-test
# live UI tests against a running Mac Wi-Fi link
SMERSH_TEST_URL=http://192.168.1.10:8787 SMERSH_TEST_TOKEN=... make ios-test
#+end_src

*Benchmark harness* (opt-in, off by default so =make ios-test= stays fast):

- =SMERSH_BENCHMARK=1= — run =SmershTests/TranscriptionBenchmarkTests=.
- =SMERSH_BENCHMARK_PRESETS=fast,balanced,quality= — comma-separated presets
  to measure (default: =fast,balanced=; =quality= only when explicitly listed);
  run one preset per test process when comparing peak RAM (=residentPeakMB=
  is a per-process high-water mark).
- =SMERSH_BENCHMARK_SKIP_DOWNLOAD=1= — do not download missing models; the
  preset is reported as skipped (offline smoke run).
- =xcodebuild test= does not pass the shell environment to the test runner on
  a device: add the =TEST_RUNNER_=-prefixed copies of the same variables, and
  pass =-allowProvisioningUpdates= so Xcode can refresh the Personal Team
  provisioning profile. Reports are written to
  =<Application Support>/Smersh/benchmark/benchmark-<yyyyMMdd-HHmmss>.json=
  in the app container (the most recent 10 are kept).

#+begin_src sh
SMERSH_BENCHMARK=1 SMERSH_BENCHMARK_PRESETS=balanced \
TEST_RUNNER_SMERSH_BENCHMARK=1 TEST_RUNNER_SMERSH_BENCHMARK_PRESETS=balanced \
xcodebuild test -project ios/Smersh.xcodeproj -scheme Smersh \
  -destination 'platform=iOS,id=<device-udid>' -allowProvisioningUpdates \
  -only-testing:SmershTests/TranscriptionBenchmarkTests
#+end_src

* Configuration
The configuration file is =~/.config/smersh/config=. Settings write new keys
automatically; defaults are shown below:

#+begin_src ini
lang=ru
max_seconds=120
paste=1
sounds=1
threads=4
ui_lang=system
update_check=1
hotkey_key=15
hotkey_mods=cmd+opt
selection_key=0
selection_mods=cmd+opt
ptt_key=14
ptt_mods=cmd+opt
history=1
history_days=90
post_enabled=0
post_provider=rules
post_model=light
post_ollama_model=
post_timeout=15
net_enabled=0
net_port=8787
net_token=
#+end_src

- =paste=0= keeps transcripts on the clipboard; =paste=1= enables automatic
  paste.
- =lang= accepts =ru=, =en=, or =auto=.
- =max_seconds= is clamped to 1–600.
- =ui_lang= accepts =system=, =ru=, or =en=.
- =update_check=1= checks GitHub Releases once a day; set it to =0= to disable.
- =hotkey_*=, =selection_*=, =ptt_*= store Carbon key codes and modifiers
  (=cmd=, =opt=, =ctrl=, =shift= joined with =+=). Edit them through
  *Settings → Hotkeys*.
- =history=1= enables local history; set to =0= to stop saving new entries.
  =history_days= is the retention in days; =0= keeps entries forever.
- =post_enabled=0= keeps post-processing off (no helper is spawned); set it
  to =1= to enable it. =post_provider= is =rules=, =llama=, or =ollama=;
  =post_model= is the preset =light= or =smart=; =post_ollama_model= is the
  selected installed Ollama model name (managed by Ollama); =post_timeout=
  is clamped to 1–120 seconds and defaults to 15.
- =net_enabled=1= turns on the local Wi-Fi link; =net_port= is its TCP port
  (default 8787, clamped to 1024–65535); =net_token= is the access token
  generated by Settings when the link is first enabled. Changing the token
  restarts the listener and invalidates old clients.

Other files:
- =~/.config/smersh/vocab.txt= — whisper prompt.
- =~/.config/smersh/replacements= — post-recognition replacements.
- =~/.local/share/smersh/history.jsonl= — dictation history.
- =~/.local/share/smersh/models/llm/= — downloaded Qwen3.5 GGUF models
  (light/smart), excluded from backups.

The engine also honours =SMERSH_LANG=, =SMERSH_MODEL=, =SMERSH_WHISPER=, and
=SMERSH_CONFIG=. Test-only post-processing overrides: =SMERSH_POST_HELPER=
(helper path), =SMERSH_LLAMA_BIN= (llama.cpp binary), =SMERSH_LLM_MODEL_DIR=
(model directory), =SMERSH_OLLAMA_URL= (loopback Ollama base URL), and
=SMERSH_CURL_BIN= (curl binary).

* Autostart
For the prebuilt app, add Smersh under *System Settings → General → Login
Items*. A source installation with =make install= registers a LaunchAgent
automatically; =NO_LAUNCH_AGENT=1 make install= skips it.

* Status and logs
- =~/.local/state/smersh/status.json= reports =idle=, =recording=,
  =transcribing=, or =stopped=, together with the engine PID.
- =~/.local/state/smersh/smersh.log= records startup, configuration,
  timings, errors, and paths. Transcripts are not logged by default.

* Troubleshooting
- *No menu bar icon:* check that =Smersh= is running; launch
  =/Applications/Smersh.app=.
- *Hotkey does nothing:* verify that Smersh is running; check *Settings →
  Hotkeys* for conflicts or reassigned shortcuts. The settings window and log
  report hotkey errors.
- *Push-to-talk does nothing:* hold =⌥⌘E= for longer than a quick tap; a tap
  under ~0.2 s is ignored as too short.
- *Selection palette cannot read text:* some apps do not expose their
  selection. Copy it manually with =⌘C=, open the palette, choose an action,
  and press *Use clipboard* if offered.
- *No microphone:* grant Microphone access under *Privacy & Security*.
- *Text stays on the clipboard:* the app is in clipboard-only mode, or
  Accessibility has not been granted.
- *Permissions after a rebuild:* ad-hoc signatures change with every build, so
  macOS may ask for Microphone or Accessibility again. Press *Request* next to
  Accessibility in Settings; Smersh removes the stale entry and prompts for a
  fresh one.
- *History privacy:* disable *Keep dictation history* to stop new entries, or
  clear existing ones from the History window.
- *Wi-Fi link unreachable:* make sure the Mac and iPhone are on the same Wi-Fi
  network and macOS Local Network access is allowed for Smersh (System Settings
  → Privacy & Security → Local Network). On iOS allow Local Network access for
  Smersh too (Settings → Privacy & Security → Local Network), and make sure the
  Mac is awake with Smersh running. The settings window lists the current URLs;
  check the token matches on both sides. The iPhone app keeps working locally
  when the Mac is unreachable if a speech model is downloaded.
- *iPhone speech model missing:* the first local transcription needs a model.
  Download it in *Settings → Speech model* while online; afterwards the app
  works offline. Reinstalling the app removes the downloaded model.
- *Wi-Fi link port in use:* change =net_port= in the config (1024–65535) and
  restart Smersh.

* Uninstall
#+begin_src sh
make uninstall
PURGE=1 make uninstall
#+end_src

The second form also removes the configuration and logs. For a manual install,
remove =/Applications/Smersh.app= and the login item. Local files in
=~/.config/smersh= and =~/.local/share/smersh= can be removed manually.

* Development
#+begin_src sh
make          # build dist/Smersh.app
make run      # open the app with its window
make check    # automated checks
make release  # DMG and ZIP release assets
#+end_src

=make check= validates the bundle, icon, signature, dependencies, model,
bundled whisper and ggml backends, CLI, and localization table.

* Notes
Smersh requires macOS 27 and Apple Silicon. The app is ad-hoc signed and not
notarized: Gatekeeper may require a right-click or the quarantine command
above. The model is bundled, so the download is approximately 550 MB.
