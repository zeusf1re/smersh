# R1 — Optional local LLM post-processing (macOS, ~1.5.0)

Status: architecture reviewed (oracle, 2026-12-21). Scope is R1 only.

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
  debug env gates → insertion. If the LLM provider is missing, unavailable,
  times out or returns invalid output, use the rule-based cleaner; if the helper
  process itself fails/times out/returns empty, fall back to the pre-processing
  transcript. Never insert empty text or lose the transcript.
- **Off by default:** with `post_enabled=0`, never spawn `smersh-llm`, never
  inspect models and keep existing behavior byte-for-byte.
- **History:** stores the final inserted text (processed or fallback), matching
  what the user sees; existing replacements already run before history.
- **Privacy:** local-only; logs contain only metadata (provider, model preset,
  elapsed time, char counts, fallback reason, exit code), never transcript or
  LLM input/output unless an existing explicit debug env var is set. Do not
  log raw helper stderr. No telemetry.
- **Scope:** R1 applies to the dictation pipeline only. `smersh-cli transcribe`,
  `TranscribeView` file transcription and the Wi-Fi `/v1/transcribe` endpoint
  stay unchanged in R1. Optional Ollama and the palette "rewrite selection"
  action are last (M4), after the core M1–M3 gates.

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
`SMERSH_LLAMA_BIN`, `SMERSH_LLM_MODEL_DIR`.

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
  `SMERSH_LLAMA_BIN`, `SMERSH_POST_HELPER`).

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
