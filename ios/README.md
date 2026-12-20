# Smersh for iPhone

A separate SwiftUI app (iOS 17+) that turns an iPhone into a self-contained
dictation tool. Speech is transcribed on the iPhone with WhisperKit/Core ML;
no Mac is required. If a Mac running Smersh with the optional Wi-Fi link is
paired and reachable on the same Wi-Fi network, the app uses the Mac instead
and falls back to the iPhone automatically when the Mac is busy or
unreachable.

iOS keyboard extensions do not have reliable microphone access, so the app
uses the clipboard workflow: record in Smersh, the transcript is copied to the
clipboard automatically, then paste it into any app (or share it, for example
to Telegram).

## What the app does

- One big record button; tap to record and tap again to stop. The timer and
  input level are shown while recording, and Cancel discards the recording.
- On-device transcription with WhisperKit 1.2.0
  (`argmaxinc/argmax-oss-swift`, Core ML). Long recordings are processed with
  incremental audio loading and WhisperKit's voice-activity (VAD) chunking;
  the chunk texts are joined in order. Progress and Cancel are available while
  transcribing.
- The transcript is copied to the clipboard automatically. Copy, Share (the
  system share sheet, including Telegram), Clear, and Retry after an error.
- Local history (last 100 transcripts) with search, copy, share, swipe delete,
  and clear all.
- Speech model manager in Settings: presets Fast (~147 MB), Balanced
  (~487 MB, default), and Quality (~627 MB); download progress and Cancel;
  Delete model; a free-space check before download and the available space.
- Optional Mac link: Bonjour discovery of Macs advertising `_smersh._tcp` or
  manual URL entry. The access token is verified against `GET /v1/status`
  before saving and stored in the Keychain. Settings shows Connect Mac, paired
  Mac details, Test connection, and Unpair Mac.
- Recognition language: Russian, English, or automatic. Interface language:
  Russian, English, or system.
- Background recording while the screen is locked (`UIBackgroundModes:
  audio`). An audio interruption (for example a phone call) stops the recording
  safely and the partial recording is transcribed with a notice.
- Microphone and Local Network usage descriptions are localized for RU/EN.

## First run, models, and offline use

No pairing is required on first launch; the app starts in local iPhone mode.

- The Whisper model is not bundled in the app. The first local transcription
  (or Download model in Settings) lets you download the selected preset — Fast
  (`openai_whisper-base`, ~147 MB), Balanced (`openai_whisper-small`, ~487 MB,
  default), or Quality (`openai_whisper-large-v3-v20240930_626MB`, ~627 MB) —
  plus its tokenizer from Hugging Face (`argmaxinc/whisperkit-coreml` and the
  matching `openai/whisper-*` tokenizer repository). The download needs
  internet access once.
- If the local engine is chosen but the model is not downloaded yet, the
  recording is kept and the app offers to download the model and then
  transcribe it.
- Models and tokenizers are stored under Application Support
  (`Smersh/whisper`) and excluded from iCloud backup. A free-space check
  (download size plus 100 MB headroom) runs before every download; downloads
  can be cancelled and partial files are kept on disk. The next attempt may
  resume them through WhisperKit's Hugging Face Hub downloader (resume is
  best-effort and is not covered by unit tests). Delete model removes the
  model folder, the tokenizer files, and the Hugging Face cache metadata for
  the current preset.
- After the download the app works fully offline, including airplane mode: the
  engine loads only local model and tokenizer files and never fetches remote
  configuration.

## Mac (optional)

Transcription routing (decided before each transcription):

- No Mac paired → iPhone.
- Mac paired, its short `GET /v1/status` probe succeeds, and the Mac is idle
  → Mac.
- Mac reachable but busy → iPhone when the local model is ready, otherwise the
  Mac (the Mac server queues the request).
- Mac unreachable, probe timeout (~4 s), or invalid token (401) → iPhone when
  the local model is ready, otherwise the "model needed" state.
- If a Mac transcription fails with a recoverable error (empty response, 422
  transcription failed, 5xx server error, or connection error) and the local
  model is ready, the app retries on the iPhone. Authentication failures (401)
  are not retried locally.

To connect a Mac:

1. On the Mac open Smersh → Settings → **Wi-Fi link**, switch it on, and choose
   **Allow** in the macOS Local Network prompt. Copy the URL (for example
   `http://192.168.1.10:8787`) and the **Access token**.
2. On the iPhone make sure Wi-Fi is on and the phone is on the same network.
3. Open Smersh → Settings → **Connect Mac**. The pairing screen searches for
   Macs via Bonjour; tap the Mac in **Macs nearby** to fill the URL, or enter
   the address manually.
4. Enter or paste the access token and tap **Verify and save**.
5. If iOS asks for Local Network or Microphone permission, allow both.

The Mac must be awake, running Smersh on the same Wi-Fi network, with
**Settings → Wi-Fi link** enabled. The default port is 8787; the Mac settings
show the exact URL and token. Unpair Mac returns the app to local-only mode.

## Background and locked screen

- Recording continues while the screen is locked because the app declares the
  `audio` background mode.
- When the recording stops (or is interrupted), transcription continues in the
  background:
  - On iOS 26 and later the app submits a `BGContinuedProcessingTask`
    (`com.smersh.ios.transcription.*`), which keeps transcription running
    while the app is backgrounded and shows progress in a Live Activity
    (progress updates are coalesced to at least 5% steps). Submission is
    best-effort: if Background App Refresh is disabled or the system refuses
    the request, the UIKit background task below still protects the work.
  - On iOS 17–25 only the UIKit background task (`beginBackgroundTask`) is
    available, so the system may suspend a long locked-screen transcription
    after roughly 30 seconds.
- Pending recordings live in the temporary directory and the pending URL is
  held in memory, so retrying a failed or interrupted transcription works
  while the app stays alive but is not guaranteed across app termination.
- If the system ends a continued-processing task (time limit or the person
  stops it from the Live Activity), the pending recording stays available for
  Retry while the app remains alive.

## Privacy

- Audio is transcribed on the iPhone with WhisperKit/Core ML. No cloud speech
  service, accounts, analytics, or telemetry are used.
- If a Mac is paired and reachable, the recording is sent over the local
  Wi-Fi network to that Mac using the configured URL and token (raw HTTP). The
  Mac link is opt-in.
- The access token is stored in the Keychain and is never written to history
  or logs.
- History is stored locally in Application Support and capped at 100 entries.

## Build and run on iPhone (free Apple ID)

1. Install Xcode from the App Store (Xcode 27+). Open it once and accept the
   components.
2. In Xcode → Settings → Accounts add your Apple ID (Personal Team).
3. Open `ios/Smersh.xcodeproj` (or regenerate it with
   `cd ios && xcodegen generate` after changing `project.yml`).
4. Select the **Smersh** target → **Signing & Capabilities** → choose your
   Personal Team. Change the bundle identifier only if Xcode asks for a unique
   one (the default is `com.smersh.ios`). The project stores the Personal Team
   (`DEVELOPMENT_TEAM = HGB6PV8PRU`, automatic signing) in `project.yml`.
5. Connect your iPhone with a cable, trust the Mac on the phone, and enable
   Developer Mode (iPhone Settings → Privacy & Security → Developer Mode).
6. Select your iPhone as the run destination and press **Run** (⌘R). On first
   launch, trust the developer certificate in iPhone Settings → General → VPN &
   Device Management if prompted.

A free Personal Team provisioning profile expires after 7 days. To refresh it,
reconnect the iPhone to the Mac and press **Run** in Xcode again. Reinstalling
the app removes its Application Support container, so a downloaded speech
model has to be downloaded again. A paid Apple Developer Program account allows
TestFlight/App Store distribution instead.

## Simulator build and automated tests

Requirements: Xcode 27+, iOS Simulator runtime (Xcode → Settings → Components),
and `xcodegen` (`brew install xcodegen`, only needed to regenerate the project).

```sh
cd ios && xcodegen generate

# Unit tests + UI tests. Live UI tests are skipped unless the two variables
# below are provided.
make ios-test

# Live UI tests against a running Mac Wi-Fi link:
SMERSH_TEST_URL=http://192.168.1.10:8787 \
SMERSH_TEST_TOKEN=<token> \
TEST_RUNNER_SMERSH_TEST_URL=http://192.168.1.10:8787 \
TEST_RUNNER_SMERSH_TEST_TOKEN=<token> \
make ios-test
```

The UI tests launch the app with `-uiTestReset`, which clears pairing,
history, settings, and the downloaded model storage. Offline local flows also
pass `-uiTestUseFakeLocalEngine`, so no WhisperKit model or network is needed.
Grant Microphone permission once in the simulator (or via
`xcrun simctl privacy booted grant microphone com.smersh.ios`). The UI tests
cover local recording without a Mac with automatic clipboard copy, cancelling
a transcription while processing, the Speech model section defaults,
language/history navigation, and — when live credentials are provided — pairing
with a wrong token, pairing and connection test, and the Mac recording flow.

Unit tests cover history storage, URL normalization, localization, HTTP
request/response and error mapping, engine selection and fallback, timeout and
cancellation handling, audio interruption transitions, WhisperKit
language/progress helpers, model storage/readiness/free space/download/delete,
AppModel routing and cancellation, and background task configuration.

Manual simulator run:

```sh
make ios-build
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
  xcrun simctl boot 'iPhone 18 Pro'
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
  xcrun simctl install booted build/ios/Build/Products/Debug-iphonesimulator/Smersh.app
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
  xcrun simctl launch booted com.smersh.ios
```

Device (unsigned compile check):

```sh
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild \
  -project ios/Smersh.xcodeproj -scheme Smersh \
  -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build
```

## Troubleshooting

- **Recognition model needed:** the local engine has no model yet. Tap
  Download model (or open Settings → Speech model) while online; after the
  download it works offline.
- **Model download failed:** check the internet connection and free space
  available on the iPhone, then try again. Partial files are kept, and the next
  attempt may resume the download (best-effort Hub resume).
- **No speech recognized:** record closer to the microphone and try again.
- **Microphone access is off:** allow Microphone for Smersh in iPhone Settings →
  Privacy & Security → Microphone.
- **Mac not listed nearby:** check that both devices are on the same Wi-Fi
  network, that Smersh is running on the Mac with Wi-Fi link enabled, and that
  Local Network access is allowed for Smersh on the iPhone. You can always
  enter the Mac URL manually. Local transcription works without a Mac.
- **Invalid token:** copy the token again from Mac Settings → Wi-Fi link; the
  token changes when **New token** is pressed on the Mac. The app falls back to
  the iPhone when the local model is ready.
- **Mac is unreachable:** the Mac must be awake and on the same network; a VPN
  or client isolation on the Wi-Fi network can block local connections. The
  app falls back to the iPhone automatically.
- **Locked-screen transcription stops (iOS 17–25):** only the short UIKit
  background task is available before iOS 26, so a long transcription may be
  suspended when the app is in the background; reopen the app and retry.
