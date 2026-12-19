# Smersh for iPhone

A separate SwiftUI app (iOS 17+) that turns an iPhone into a dictation client
for the Mac Smersh Wi-Fi link. The Mac does the recognition with its bundled
whisper model; audio never leaves the local Wi-Fi network.

iOS keyboard extensions do not have reliable microphone access, so the app uses
the clipboard workflow: record in Smersh, the transcript is copied to the
clipboard automatically, then paste it into any app.

## What the app does

- One big record button; tap to record and tap again to stop.
- Sends the recording to the paired Mac over the local Wi-Fi link and shows the
  transcript. The text is copied to the clipboard automatically.
- Copy, share, retry after an error, clear result.
- Local history (last 100 transcripts) with search, copy, share, swipe delete,
  and clear all.
- Bonjour discovery of Macs advertising `_smersh._tcp` plus manual URL entry.
- Access token is verified against `GET /v1/status` before saving and stored in
  the Keychain.
- Recognition language: Russian, English, or automatic.
- Interface language: Russian, English, or system.
- Settings: paired Mac details, Test connection, Unpair Mac, history controls,
  version and privacy note.
- Microphone and Local Network permission descriptions are localized for RU/EN.

The Mac must be awake, running Smersh on the same Wi-Fi network, with
**Settings → Wi-Fi link** enabled. The default port is 8787; the Mac settings
show the exact URL and token.

## Build and run on iPhone (free Apple ID)

1. Install Xcode from the App Store (Xcode 27+). Open it once and accept the
   components.
2. In Xcode → Settings → Accounts add your Apple ID (Personal Team).
3. Open `ios/Smersh.xcodeproj` (or regenerate it with
   `cd ios && xcodegen generate` after changing `project.yml`).
4. Select the **Smersh** target → **Signing & Capabilities** → choose your
   Personal Team. Change the bundle identifier only if Xcode asks for a unique
   one (the default is `com.smersh.ios`).
5. Connect your iPhone with a cable, trust the Mac on the phone, and enable
   Developer Mode (iPhone Settings → Privacy & Security → Developer Mode).
6. Select your iPhone as the run destination and press **Run** (⌘R). On first
   launch, trust the developer certificate in iPhone Settings → General → VPN &
   Device Management if prompted.

A free Personal Team provisioning profile expires after 7 days. To refresh it,
reconnect the iPhone to the Mac and press **Run** in Xcode again. A paid Apple
Developer Program account allows TestFlight/App Store distribution instead.

## Pair with the Mac

1. On the Mac open Smersh → Settings → **Wi-Fi link**, switch it on, and choose
   **Allow** in the macOS Local Network prompt. Copy the URL (for example
   `http://192.168.1.10:8787`) and the **Access token**.
2. On the iPhone make sure Wi-Fi is on and the phone is on the same network.
3. Open Smersh. The pairing screen searches for Macs via Bonjour; tap the Mac
   in **Macs nearby** to fill the URL, or enter the address manually.
4. Enter or paste the access token and tap **Verify and save**.
5. If iOS asks for Local Network or Microphone permission, allow both.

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

The UI tests launch the app with `-uiTestReset` so pairing and history are
cleared; grant Microphone permission once in the simulator (or via
`xcrun simctl privacy booted grant microphone com.smersh.ios`). The test
suite covers pairing with a wrong token, pairing and connection test, start/stop
recording with upload, and history/settings navigation. Unit tests cover
history storage, URL normalization, localization, HTTP request/response
mapping, and error mapping.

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

- **Mac not listed nearby:** check that both devices are on the same Wi-Fi
  network, that Smersh is running on the Mac with Wi-Fi link enabled, and that
  Local Network access is allowed for Smersh on the iPhone. You can always
  enter the Mac URL manually.
- **Invalid token:** copy the token again from Mac Settings → Wi-Fi link; the
  token changes when **New token** is pressed on the Mac.
- **Mac is unreachable:** the Mac must be awake and on the same network; a VPN
  or client isolation on the Wi-Fi network can block local connections.
- **No speech recognized:** the Mac filters whisper hallucinations on silence;
  record closer to the microphone and try again.
- **Microphone access is off:** allow Microphone for Smersh in iPhone Settings →
  Privacy & Security → Microphone.
