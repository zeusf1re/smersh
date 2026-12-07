# HANDOFF — Smersh

Ты продолжаешь разработку в репозитории `~/prog/smersh`. Прочитай `SPEC.md` — там
полное ТЗ. Этот файл — контекст, окружение и подводные камни, чтобы не начинать с нуля.

> **Статус:** v1.1 — GUI + меню-бар, при этом движок остался лёгким.
> Сборка — `make`, установка — `make install`, проверка — `make check`.
> Пользовательская документация — `README.md`. История коммитов отражает этапы.
>
> **Архитектура v1.1:**
> - `Contents/MacOS/Smersh` — SwiftUI-приложение: меню-бар `#`, окно настроек,
>   Carbon-хоткей ⌥⌘R (в Cocoa-контексте).
> - `Contents/Helpers/smersh-daemon` — C-движок (запись/whisper/pasteboard),
>   управляется сигналами `SIGUSR2`/`SIGHUP`/`SIGTERM`, пишет
>   `~/.local/state/smersh/status.json`.
> - `smersh-hotkey` больше нет: GUI сам держит хоткей.
> - Dock: в фоне только меню-бар; иконка в Dock появляется при открытом окне.
> - Демон ~5 МБ RSS, GUI ~80–120 МБ (SwiftUI). Лимит 10 МБ относится к движку.
> - Иконка: grayscale `.icns` с `#`; меню-бар — template `#`.

## Что уже решено

- Название продукта: **Smersh**, бандл `Smersh.app`, бинарь `smersh`.
- Глобальный хоткей **⌥⌘R**, toggle (нажал — пишу, нажал — распознай и вставь).
- Никакого UI: ни окон, ни меню-бара, ни настроек в v1.
- Всё локально и бесплатно: whisper.cpp + ggml-модель, без облака и подписок.
- Приложение должно быть **самодостаточным**: друг получает `.app` и пользуется,
  без Homebrew/Python/Raycast.
- В простое RSS ≤ 10 МБ. Это важнее красоты архитектуры.

## Окружение пользователя

- macOS 27.2.1, Apple M4, 16 ГБ RAM.
- Установлены только **Command Line Tools**, Xcode.app нет.
  - `xcodebuild` не работает (`requires Xcode`).
  - `swift 6.4.2`, `clang`, `make`, `codesign`, `iconutil`, `sips`, `plutil` — есть.
  - `metal` и `coremlc` НЕ доступны → собирать whisper.cpp с Metal из исходников
    или CoreML-модели не получится. Используем готовый Homebrew `whisper-cli`.
- Уже установлено и работает:
  - `/opt/homebrew/bin/whisper-cli` → whisper.cpp 1.9.5
  - `/opt/homebrew/opt/whisper-cpp/lib/libwhisper.1.dylib`
  - `/opt/homebrew/opt/ggml/lib/libggml.0.dylib`
  - `/opt/homebrew/opt/ggml/lib/libggml-base.0.dylib`
  - модель `~/.local/share/whisper-cpp/ggml-large-v3-turbo-q5_0.bin` (547 МБ)
- `sox` есть, но в v1 он НЕ нужен: пишем звук сами через AudioToolbox.

## Референс: что уже работает в OpenCode

В `~/.opencode/voice-plugin/tui.ts` лежит рабочий мини-плагин для OpenCode TUI.
Он делает ровно тот же пайплайн:

- `sox -q -d -c 1 -r 16000 -b 16 <wav>` — запись;
- `whisper-cli -m <model> -f <wav> -l ru -nt -np` — распознавание;
- текст вставляется в промпт.

Можно подсмотреть формат вызова whisper и обработку текста, но запись в Smersh
делай на AudioToolbox, а вставку — через CGEvent.

Проверка whisper вручную:

```sh
say -v Milena -o /tmp/t.aiff "проверка распознавания"
sox /tmp/t.aiff -c 1 -r 16000 -b 16 /tmp/t.wav
/opt/homebrew/bin/whisper-cli \
  -m ~/.local/share/whisper-cpp/ggml-large-v3-turbo-q5_0.bin \
  -f /tmp/t.wav -l ru -nt -np
```

Ожидаемый вывод: текст с пунктуацией, без таймкодов. На M4 ~1–2 сек после загрузки.

## Подводные камни (проверено)

1. **TCC и микрофон.** Разрешение на микрофон выдаётся приложению с `Info.plist`.
   Если запускать голый бинарь из терминала, TCC привяжет доступ к терминалу, и
   «фоновый запуск по хоткею» перестанет работать. Поэтому `.app` обязателен,
   даже без UI. В `Info.plist` нужен `NSMicrophoneUsageDescription`.
2. **Accessibility.** Для синтетического Cmd+V нужно Accessibility у Smersh.
   Проверять `AXIsProcessTrustedWithOptions` при старте и открывать нужную панель
   System Settings по `x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility`.
3. **Ad-hoc подпись.** `codesign -s -` меняет CDHash при пересборке; TCC может
   попросить разрешения заново. Это нормально, предупреди в README.
4. **Gatekeeper у друга.** Без Developer ID приложение не нотаризовано. После
   скачивания/AirDrop: `xattr -dr com.apple.quarantine /Applications/Smersh.app`
   или правый клик → Open. Опиши в README.
5. **dylibs.** В Homebrew это симлинки, копируй с `cp -L`. После копирования
   `otool -L` покажет абсолютные пути `/opt/homebrew/...`; замени их через
   `install_name_tool -change` на `@executable_path/../Frameworks/...`.
   `whisper-cli` тоже нужно переподписать после правок.
6. **Модель 547 МБ.** В репозиторий не коммить. `make model` копирует из
   `~/.local/share/whisper-cpp/`; альтернативно скачивание с HuggingFace:
   `https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-large-v3-turbo-q5_0.bin`.
7. **Левая/правая Command.** Carbon этого не различает. Не трать время; в v1
   ⌥⌘R с любой Command.
8. **Память.** AppKit и AVFoundation раздувают RSS. Цель ≤ 10 МБ в простое.
   Измеряй сразу после каркаса, до навешивания логики. Если ObjC+Foundation
   не укладывается — убирай Foundation, переходи на CoreFoundation/C.
9. **LSUIElement.** `Info.plist` с `LSUIElement=1` — приложение без Dock-иконки.
   Без AppKit оно и так не покажет окно, но флаг нужен, чтобы LaunchServices
   не считал его обычным GUI-приложением.

## Milestones (делай по порядку, коммить после каждого)

1. **Каркас + сборка.** Makefile, `src/`, `resources/Info.plist`,
   `scripts/build-app.sh`, `scripts/fetch-vendor.sh`. Бинарь запускается, висит,
   RSS измерим. Коммит.
2. **Хоткей.** Carbon `RegisterEventHotKey`, toggle, лог нажатий. Проверить, что
   не требует Accessibility. Коммит.
3. **Запись.** AudioToolbox AudioQueue → WAV 16k/mono/16-bit, лимит 120 сек,
   игнор коротких. Звук старта/стопа. Коммит.
4. **Распознавание.** Запуск встроенного `whisper-cli`, чтение stdout, конфиг
   языка. Коммит.
5. **Вставка.** Pasteboard + CGEvent Cmd+V + восстановление буфера; проверка
   Accessibility, fallback. Коммит.
6. **Упаковка.** Копирование dylibs/модели в бандл, правка install names,
   ad-hoc подпись, `make install`, LaunchAgent (опционально). Коммит.
7. **Проверка по чек-листу из SPEC.md**, README, финальный коммит.

## Критерий готовности v1

- `dist/Smersh.app` запускается на чистой машине без Homebrew.
- Idle RSS ≤ 10 МБ.
- ⌥⌘R работает в Telegram/TextEdit/Safari/терминале, русский текст вставляется,
  буфер восстанавливается.
- Есть README с сборкой, установкой, разрешениями и обходом Gatekeeper.
- В git осмысленная история коммитов.

## Чего НЕ делать

- Не добавлять UI/меню-бар/настройки в v1.
- Не тянуть SPM-зависимости и сети, если можно обойтись системными фреймворками.
- Не использовать AppKit/AVFoundation в резидентном процессе без необходимости.
- Не коммитить модель и бинарники в git.
- Не менять глобальные настройки системы (раскладки, Karabiner и т.п.).
