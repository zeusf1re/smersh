# R1 — Optional local LLM post-processing (macOS, ~1.5.0)

Status: M1–M4 implemented in the working tree (pre-release). Automated suites
(`test-postprocess.sh`, `test-model-manager.sh`, `test-text-rewrite.sh`,
`make app`, `make check`) pass locally; independent reviewer/verifier gates
and the real model/Ollama/UI checklist below remain before release. Scope is
R1 only.

## Milestone status

- **M1** — provider seam, off-by-default config, rule-based cleaner, daemon
  hook: implemented; covered by `scripts/test-postprocess.sh`.
- **M2** — bundled pinned llama.cpp `b13578` provider, packaging, validation:
  implemented; covered by `make check` and `scripts/test-postprocess.sh`.
- **M3** — GUI provider/model manager, download/progress/cancel/delete/SHA/
  free-space/8 GB warning: implemented; logic covered by
  `scripts/test-model-manager.sh`.
- **M4a** — optional loopback Ollama provider: implemented (stub curl tests in
  `scripts/test-postprocess.sh`); real Ollama check is manual.
- **M4b** — palette “Rewrite selection” action, docs and hardening:
  implemented; helper runner covered by `scripts/test-text-rewrite.sh`; real
  UI/selection checks are manual.

## Goal

After whisper recognition, optionally clean the dictated text locally: remove
unambiguous fillers, fix basic punctuation/spacing, keep the meaning unchanged.
The feature is **off by default** and never uses a cloud service.

## Fixed decisions

- **Engine:** bundle llama.cpp as a helper binary (MIT). Start with the
  one-shot CLI (`llama-completion`, equivalent to the old one-shot
  `llama-cli`) behind a provider seam; do not keep a persistent
  `llama-server` process in R1. Revisit only if M2 measurements show CLI
  latency/flags are unacceptable.
- **No SwiftPM/Xcode:** keep the current `clang`/`swiftc` build. Add a separate
  `smersh-llm` helper in `Contents/Helpers` (same packaging/rewrite/sign
  pattern as `whisper-cli`); do not link llama.cpp into the daemon or GUI.
- **Helper owns post-processing:** `smersh-llm` contains the provider seam,
  rule-based cleaner, LLM invocation, prompt construction and output
  validation. `smersh-daemon` stays the owner of dictation state, history and
  insertion and runs the helper asynchronously like `whisper-cli`.
- **Fallback order:** whisper → `clean_transcript` → replacements → empty/no
  speech guard → optional post-processing → final empty validation → history →
  debug env gates → insertion. If a provider inside the helper is missing,
  unavailable, times out or returns invalid output, the helper uses the
  rule-based cleaner and exits 0. If the helper process itself is missing,
  fails/times out/returns empty or unusable output, the daemon falls back to
  the pre-processing transcript; the palette rewrite action shows an alert
  and leaves the selection unchanged instead. Never insert empty text or lose
  the transcript.
- **Off by default:** with `post_enabled=0`, never spawn `smersh-llm`, never
  inspect models and keep existing behavior byte-for-byte.
- **History:** stores the final inserted text (processed or fallback), matching
  what the user sees; existing replacements already run before history.
- **Privacy:** local-only; logs contain only metadata (provider, model preset,
  elapsed time, char counts, fallback reason, exit code), never transcript or
  LLM input/output unless an existing explicit debug env var is set. Do not
  log raw helper stderr. No telemetry.
- **Scope:** R1 applies to the dictation pipeline and the palette “Rewrite
  selection” action. `smersh-cli transcribe`, `TranscribeView` file
  transcription and the Wi-Fi `/v1/transcribe` endpoint stay unchanged in R1.

## Config schema

New keys, missing keys keep defaults:

```ini
post_enabled=0
post_provider=rules
post_model=light
post_ollama_model=
post_timeout=15
```

- `post_provider`: `rules` | `llama` | `ollama`; default `rules`.
- `post_model`: `light` | `smart` (preset IDs, not paths).
- `post_timeout`: 1–120 seconds, default 15.

Add the keys to `smersh_config`/`config_load`, GUI `SmershConfig`/`readConfig`/
`saveConfig` template, reload log and diagnostics; old configs remain valid.
Test-only overrides (not in settings UI): `SMERSH_POST_HELPER`,
`SMERSH_LLAMA_BIN`, `SMERSH_LLM_MODEL_DIR`, `SMERSH_OLLAMA_URL`,
`SMERSH_CURL_BIN`.

## Model presets and storage

Models live outside the signed bundle in
`~/.local/share/smersh/models/llm/` (the directory is marked excluded from
Time Machine/iCloud backups when created).

| Preset | Model | Size (bytes) | SHA-256 | License |
|---|---|---:|---|---|
| `light` | Qwen3.5-2B Q4_K_M (`unsloth/Qwen3.5-2B-GGUF`) | 1,280,835,840 | `aaf42c8b7c3cab2bf3d69c355048d4a0ee9973d48f16c731c0520ee914699223` | Apache-2.0 |
| `smart` | Qwen3.5-9B Q4_K_M (`unsloth/Qwen3.5-9B-GGUF`) | 5,680,522,464 | `03b74727a860a56338e042c4420bb3f04b2fec5734175f4cb9fa853daf52b7e8` | Apache-2.0 |

`smart` shows a clear 8 GB RAM warning (and disk requirement) but does not block
an informed user. No 4B preset unless the user asks. Download uses a `.part`
file, progress, cancel/cleanup, free-space check with headroom, size/SHA-256
verification (streaming), and atomic rename only after verification. Never
auto-download on toggle.

Prompting requirements: disable thinking (`enable_thinking:false` /
`reasoning_effort:none` or the pinned CLI equivalent), temperature 0, bounded
output, reject thinking/ChatML/template markers and Markdown code fences, and
reject absurdly long output.

## M2 implementation notes (llama.cpp provider)

- **Pinned engine:** llama.cpp `b13578` (version `1.2.0-dev`, commit
  `58b4833a3`), prebuilt artifact `llama-b13578-bin-macos-arm64.tar.gz`,
  SHA-256 `e12f19fb5564ddc0e198f4f75efbd11dc00b2037d3bb831ebe30f272d33e38fa`.
  `scripts/fetch-vendor.sh` verifies the tarball checksum, stages it in
  `vendor/llama/` (with `.version` set to `b13578`), `scripts/build-app.sh`
  checks `.version` and bundles `Contents/Helpers/llama-completion` plus the
  llama/ggml dylib closure and `llama.cpp-LICENSE.txt`; `scripts/check.sh`
  asserts the bundled `--version` reports build `13578` and commit `58b4833a3`.
- **One-shot invocation:** `smersh-llm` runs `llama-completion` once per
  dictation with `-no-cnv` (no interactive conversation loop), `-f <prompt>`
  (private mode-0600 file), `-n <bounded>`, `-c 8192`, `--temp 0`, `--top-k 1`,
  `--top-p 1`, `--offline` (no network access), `--no-escape` (llama.cpp
  otherwise processes backslash escapes in `-f` prompts, which corrupts
  dictated backslashes), `--no-display-prompt`, `-co off`, `-lv 0` and
  `--no-perf`. In `-no-cnv` mode `llama-completion` prints generated tokens to
  stdout and appends the EOG trailer ` [end of text]`; the helper strips
  trailing exact trailer(s) before validation. The helper builds the Qwen3.5
  ChatML prompt manually:
  `<|im_start|>system\n...<|im_end|>\n<|im_start|>user\n...` then the official
  `enable_thinking` not-true generation prefix
  `<|im_start|>assistant\n<think>\n\n</think>\n\n` (plus one extra trailing
  newline because llama.cpp `-f` pops one newline when reading the file).
- **System prompts:** chosen and verified against the official light model
  (Qwen3.5-2B Q4_K_M). The earlier generic "fix obvious fillers" wording made
  the model return the input unchanged; the prompts now name concrete filler
  words and forbid paraphrasing/shortening:
  - RU: `Ты редактор устной речи. Убери слова-паразиты (эээ, эм, ну, короче, как бы, вот, типа, значит) и повторы слов. Исправь пунктуацию. Не пересказывай и не сокращай остальной текст. Верни только исправленный текст без кавычек и пояснений.`
  - EN: `You are an editor of spoken text. Remove filler words (uh, um, like, you know, so, actually, basically) and repeated words. Fix punctuation. Do not paraphrase or shorten the rest. Return ONLY the cleaned text without quotes or explanations.`
  The prompt is selected by `--lang` (`ru`/`en`) or by Cyrillic detection
  when `--lang auto`.
- **Bounds and validation:** LLM input is capped at 8000 bytes (longer input
  falls back to rules); `n_predict` is clamped to 256–4096 so allowed input
  cannot hit the output-token cap. Output is rejected (rules fallback) when it
  is empty/whitespace (trailing exact ` [end of text]` trailer(s) are stripped
  first, re-trimming trailing whitespace after each strip, then outer
  whitespace is trimmed; trailer-only output yields `empty_output`), invalid
  UTF-8 or contains NUL, has no ASCII alphanumeric or Latin/Greek/Cyrillic
  letter (underscore `_` alone yields `invalid_output`), contains thinking tags
  (`<think`, `</think`, `<thinking`, `</thinking`), ChatML/template markers
  (`<|`, `|>`) or Markdown code fences (`` ``` ``), exceeds
  `input_len*2 + 128` bytes, or for inputs of at least 64 bytes is shorter than
  `input_len/4` bytes (truncation/refusal guard). Other model-added Markdown
  formatting (for example `**bold**` or `# headings`) is not fully sanitized.
- **Metadata sidecar:** for `llama`/`ollama` providers the helper writes a
  private mode-0600 `<output>.meta` file with fixed lines only
  (`result=<rules|llama|ollama>` and, on rules fallback,
  `fallback=<fixed_reason_token>` such as `model_missing`, `bin_missing`,
  `spawn_failed`, `timeout`, `exit_nonzero`, `empty_output`, `invalid_output`,
  `artifact`, `too_long`, `too_short`, `input_too_long`). It never contains
  transcript text. The daemon reads the bounded sidecar after helper exit 0,
  logs `post-processing finished (... result=llama)` or `post-processing rules
  fallback (provider=..., reason=...)`, and unlinks `<output>.meta` with the
  other post-processing temp files. The `rules` provider does not write a
  sidecar.
- **Model presets:** `light` = `Qwen3.5-2B-Q4_K_M.gguf` (`unsloth/Qwen3.5-2B-GGUF`),
  `smart` = `Qwen3.5-9B-Q4_K_M.gguf` (`unsloth/Qwen3.5-9B-GGUF`), stored in
  `~/.local/share/smersh/models/llm/` (test overrides `SMERSH_LLM_MODEL_DIR`,
  `SMERSH_LLAMA_BIN`, `SMERSH_POST_HELPER`). `LLMModelStore.ensureModelDirectory`
  marks the model directory excluded from Time Machine/iCloud backups (best
  effort on filesystems that support the resource value).

## M4 implementation notes (Ollama + palette rewrite + hardening)

### Ollama provider (M4a)

- **Loopback only:** `SMERSH_OLLAMA_URL` (test-only) or the default
  `http://127.0.0.1:11434` must be `http://` with host `127.0.0.1`,
  `localhost`, or bracketed `[::1]`, optional port 1–65535, and no
  path/query/fragment/userinfo/whitespace/control bytes; bare/unbracketed
  IPv6 (including `::1`) is rejected with `ollama_url_rejected`. The same
  validation exists in Swift (`OllamaEndpoint.validateBaseURL`) for the
  Settings picker.
- **Installed models only:** `GET /api/tags` is read-only; Smersh never pulls
  or deletes Ollama models and tells the user to manage them with `ollama
  pull` / `ollama rm`. Model names are trimmed and validated (non-empty,
  <=128 UTF-8 bytes, no control characters). The helper posts to
  `/api/chat` with `stream:false`, `think:false`, `temperature:0`, bounded
  `num_predict`, and the same RU/EN system prompts and output validation as
  the llama provider.
- **curl invocation hardening:** curl is spawned directly (no shell) with
  `-q` as **argv[1]** so a user `~/.curlrc` cannot add URLs/options and leak
  the transcript; also `--silent --show-error --fail --max-redirs 0
  --noproxy * --proto =http --connect-timeout 3 --max-time <75% budget>`.
  Request/response temp files are private (0600) and unlinked.
- **Fallback reasons:** Ollama failures map to fixed `ollama_*` tokens
  (`ollama_model_missing`, `ollama_model_invalid`, `ollama_url_rejected`,
  `ollama_curl_missing`, `ollama_curl_failed`, `ollama_spawn_failed`,
  `ollama_waitpid_failed`, `ollama_timeout`, `ollama_invalid_input`,
  `ollama_input_too_long`, `ollama_request_write_failed`,
  `ollama_response_create_failed`, `ollama_response_too_large`,
  `ollama_response_invalid`, `ollama_response_error`, `ollama_empty_output`,
  `ollama_invalid_output`, `ollama_artifact`, `ollama_too_long`,
  `ollama_too_short`, `ollama_out_of_memory`, `ollama_path_too_long`). The
  daemon validates the `<output>.meta` reason whitelist independently.

### Palette rewrite action (M4b)

- `SelectionAction.rewrite` is appended as palette action **7** (“Переписать
  выделенное” / “Rewrite selection”); actions 1–6 keep their order and
  numbers. Action 7 is always listed. When `post_enabled=0`, choosing it shows
  a localized alert asking to enable “Improve text after recognition” and
  does nothing. `PalettePanel.keyDown` accepts number keys up to 9 and the
  panel's key handler still bounds by the action count.
- **Cancellation and quit cleanup:** every new `SelectionService.perform`
  (including `.rewrite`), opening the palette (`SelectionPalette.show`), and
  starting dictation (`AppModel.toggle`, PTT start) synchronously cancels any
  active rewrite token/HUD and calls `TextRewrite.cancelActiveRuns()`. That
  marks active runs cancelled, waits for the background runner to terminate
  the helper process group and remove its temp directory (with a SIGKILL
  fallback), and is also called from `AppModel.shutdown()` before daemon
  stop. App start (`AppModel.start()` via `TextRewrite.sweepStaleTempDirs()`)
  and every rewrite start best-effort sweep stale `smersh-rewrite-*`
  directories under `TMPDIR` owned by the current user (skipping active
  runs), so a crashed run cannot leave transcript files behind.
- **Runner:** `src/gui/TextRewrite.swift` (Foundation-only) snapshots
  `TextRewriteConfig(enabled, provider, model, lang, ollamaModel,
  timeoutSeconds)` and runs the bundled `smersh-llm` helper on a background
  queue. Helper resolution order: explicit injected path, `SMERSH_POST_HELPER`,
  then `Bundle.main.bundleURL/Contents/Helpers/smersh-llm`; a missing or
  non-executable helper is `.helperMissing` (palette alerts and leaves the
  selection unchanged; the daemon instead falls back to the pre-processing
  transcript). Temp files live in a unique 0700 directory under TMPDIR with
  0600 `input.txt`/`output.txt`, and the whole directory is removed on every
  exit path. Arguments are passed directly (no shell): `--provider`,
  `--model`, `--lang`, `--ollama-model`, `--timeout`, `--input`, `--output`.
  Outer timeout is `timeoutSeconds + 1` grace (palette only; the daemon
  enforces `post_timeout` with no extra grace) so the helper's internal 75%
  fallback can finish. On timeout or cancellation the helper process group is
  signalled (SIGTERM, then SIGKILL after 0.5 s) and waited for; in finish
  paths the group is also sent SIGKILL after `waitUntilExit()` when the
  helper is a process-group leader, removing grandchildren that ignored
  SIGTERM even if the helper exited normally. Nonzero exit, timeout,
  unreadable output, empty/whitespace output map to typed `TextRewriteError`
  cases. Helper exit codes 2–5 (bad arguments, input unreadable,
  post-processing failure, output write failure) map to distinct localized
  alerts; other codes keep the generic message with the numeric code. Only
  provider failures inside the helper fall back to rules; a failed or missing
  helper leaves the palette selection unchanged.
- **Selection safety:** at selection read the service captures the target PID
  and source (Accessibility vs menu Copy / synthetic Cmd+C), plus the focused
  AX element/window when available. Before replacing, `finishRewrite`
  verifies the target app is still running and frontmost; for Accessibility
  captures it re-reads the focused/selected text (and focused element/window)
  and requires the original selection to still match; for menu/Cmd+C
  captures it requires the captured focused AX element/window to still match.
  If the selection changed or cannot be confirmed, the result is copied to
  the clipboard with a localized selection-changed-or-unconfirmed alert
  instead of pasting.
  If the target app changed or disappeared, the target-changed clipboard
  fallback applies. `replaceSelection` re-checks the frontmost PID
  immediately before sending Cmd+V (TOCTOU); mismatch copies to the clipboard
  with the target-changed alert instead of pasting into the wrong app.
- **UI:** a small borderless non-activating progress HUD (“Переписываю…” /
  “Rewriting…”) with spinner and Cancel does not become key and does not
  steal target-app focus; Cancel, Esc, or closing cancels the token and
  synchronously terminates the helper. If the rewritten text equals the
  original, the selection is left untouched (no clipboard churn).
  Clipboard-only mode copies the result and shows the existing alert.
  Failures/timeout show a localized non-destructive alert that says the
  selection was not changed (including helper missing, temp-dir and launch
  failures); user cancellation closes the HUD silently.
- **L10n:** all new RU/EN strings are in `src/gui/L10n.swift`; `check.sh`
  rejects duplicate keys.

## Test suites and manual verification

Automated (all use temp HOME/TMPDIR/stubs; no large downloads or network):

- `scripts/test-postprocess.sh` — rule cleaner, llama/ollama stub providers,
  fallback metadata/reasons, `-q` argv[1], 128/129-byte Ollama model names,
  daemon integration, timeout/shutdown process-group kills.
- `scripts/test-model-manager.sh` — catalog, model directory resolution,
  installed-size checks, streaming SHA-256, free-space math, cancellation.
- `scripts/test-text-rewrite.sh` — rewrite helper args/temp files/0600 modes/
  cleanup, explicit vs environment helper resolution, disabled/missing/helper
  nonzero (exit-code 2–5 mapping)/empty/whitespace errors, pre-cancelled token,
  stale temp-dir sweep on rewrite start and via the static app-start sweep,
  timeout/cancel kill+cleanup including grandchildren that ignore SIGTERM,
  grandchild killed after helper exit, synchronous `cancelActiveRuns` clean-up.
- `make app`, `make check` (bundle, licenses, llama `b13578` version, smoke
  recognition, idle process, all focused suites).

Manual verification checklist before release (requires human/real resources):

- [ ] Download the light model (~1.3 GB) in *Settings → Post-processing →
      Manage models…*: progress, free-space check, SHA verification, cancel,
      delete, and directory exclusion from backups; no automatic download.
- [ ] Smart model (9B) shows the 8 GB RAM warning; real smart-model behaviour
      on an 8 GB Mac is observed (may be slow/fail, rules fallback applies).
- [ ] Dictation with provider=llama/light, RU and EN: cleaned text, cold
      Metal start note, timeout/fallback with a missing model, no transcript
      in logs.
- [ ] Real Ollama running at 127.0.0.1:11434 with an installed model:
      Settings model list, dictation post-processing, then stop Ollama /
      remove model and confirm rules fallback and reason in diagnostics/log.
- [ ] Palette action 7 with post-processing off shows the enable alert and
      does nothing; enabled: HUD appears, Cancel/Esc aborts silently, success
      replaces selection in the same app, clipboard-only copies, switching
      apps during rewrite or changing/obscuring the selection copies to
      clipboard with the matching alert, starting another action/dictation
      or opening the palette cancels an active rewrite, quitting mid-rewrite
      leaves no helper processes or temp files, errors (including exit codes
      2–5) leave selection unchanged; actions 1–6 unchanged.
- [ ] Privacy/log check: no transcript or LLM input/output in logs/argv
      unless an explicit debug env gate is set.

## Milestones

1. **M1 — provider seam + config off by default + rule-based cleaner.**
   New `smersh-llm` helper/source and `postprocess` provider abstraction; config
   keys round-trip; minimal Settings toggle "Улучшать текст после распознавания"
   off by default with RU/EN L10n; async daemon hook with timeout/cleanup/fallback;
   conservative RU/EN rule cleaner; deterministic tests; `make app`/`make check`
   green with feature disabled.
2. **M2 — llama.cpp provider + packaging + validation.**
   Bundle pinned llama.cpp helper binary/dylib closure, rewrite/sign/check;
   one-shot chat prompt (thinking off, temp 0), output validation; missing
   model/timeout/crash fallback; stub provider and smoke tests.
3. **M3 — GUI provider/model manager.**
   Provider/preset picker in Settings, model manager window with download/
   progress/cancel/delete/free space/SHA/8 GB warning, RU/EN L10n, diagnostics,
   tests/seams.
4. **M4 — optional Ollama + optional palette rewrite + docs/hardening.**
   Only after M1–M3 gates: optional localhost Ollama provider (detect
   `/api/version`/`/api/tags`, user models only), palette rewrite if ready,
   README/config/privacy/scope docs, full `make check`, reviewer ×2 + verifier.

## Test strategy

Add focused shell tests (for example `scripts/test-postprocess.sh`), invoked by
`make check`: helper rules cases (RU/EN, punctuation, empty/only fillers,
UTF-8), stub helper success/failure/timeout/empty/garbage/missing, daemon
integration with fake recorder/whisper/pasteboard via existing `SMERSH_*` env
hooks (disabled default does not spawn; enabled fallback inserts and records
once), config round-trip, duplicate L10n check, model-manager logic with tiny
local fixtures (no 1–6 GB download). Always isolate with temp `HOME` /
`SMERSH_CONFIG`; never touch real `~/.config/smersh` or history.
