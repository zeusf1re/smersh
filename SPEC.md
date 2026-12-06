# Smersh — ТЗ v1

Системная голосовая диктовка для macOS: глобальный хоткей, локальное распознавание
(whisper.cpp), вставка текста в активное приложение. Без UI, без облака, без подписок.

## Цель

Пользователь нажимает **⌥⌘R** в любом приложении, говорит по-русски, нажимает **⌥⌘R**
ещё раз. Через ~1–3 секунды распознанный текст появляется в поле ввода того приложения,
которое было активно. Прежнее содержимое буфера обмена восстанавливается.

Приложение должно быть **самодостаточным**: один `.app`, который можно скопировать
другому человеку на Mac и запустить. Никаких Homebrew, Python, uv, Raycast и внешних
сервисов на машине друга быть не должно.

## Требования

### Функциональные

1. **Хоткей.** Глобальный, Carbon `RegisterEventHotKey`, модификаторы Option+Command,
   клавиша R (keycode 15). Toggle: первое нажатие — старт записи, второе — стоп и
   распознавание. macOS не различает левую/правую Command на уровне глобальных
   хоткеев; принимаем ⌥⌘R с любой Command.
2. **Запись.** 16 кГц, моно, 16 бит, WAV. Максимум 120 секунд (авто-стоп).
   Нажатия короче ~0.4 секунды игнорируются.
3. **Распознавание.** Локальный `whisper-cli` (whisper.cpp) с моделью
   `ggml-large-v3-turbo-q5_0.bin`. Язык по умолчанию `ru`, настраивается.
4. **Вставка.** Текст в `NSPasteboard`, затем синтетический `Cmd+V` (CGEvent) в
   активное приложение. Через 300 мс вернуть прежний буфер. Если Accessibility не
   выдан — скопировать в буфер и показать уведомление.
5. **Фидбек без UI.** Короткие звуки старта/стопа/ошибки (`/usr/bin/afplay` или
   AudioToolbox), уведомление при ошибке (`osascript`). Окон, меню-бара нет.
6. **Запуск.** `Smersh.app` с `LSUIElement=1`, запускается как фоновый агент.
   Опционально: автозапуск при логине (LaunchAgent, ставится `make install`).
7. **Конфиг.** Файл `~/.config/smersh/config` в формате `key=value`:
   `lang=ru`, `max_seconds=120`, `paste=1`, `sounds=1`. Без UI.
   Переменные окружения `SMERSH_LANG`, `SMERSH_MODEL` имеют приоритет.
8. **Логи.** `~/.local/state/smersh/smersh.log` — старт, ошибки, длительность.

### Нефункциональные

1. **Память.** В простое RSS основного процесса **≤ 10 МБ**. Это ключевое требование.
   - Не использовать AppKit / NSApplication / NSStatusItem.
   - Не линковать AVFoundation. Запись — AudioToolbox (AudioQueue) или лёгкий helper.
   - whisper и звук/уведомления — дочерние процессы, их память не считается.
   - Рекомендуемый язык основного процесса — Objective-C (clang, CLT) или C +
     CoreFoundation. Swift-рантайм сам по себе даёт ~10–15 МБ, поэтому Swift — только
     если измеренный RSS укладывается в лимит.
   - Проверка: `ps -o rss= -p $(pgrep -f 'Smersh.app/Contents/MacOS/smersh')` (RSS в КБ).
2. **Самодостаточность.** Внутри бандла: `whisper-cli`, его dylibs, модель.
   Никаких абсолютных путей на `/opt/homebrew` после сборки.
3. **Сборка без Xcode.** На машине только Command Line Tools (Swift 6.4.2, clang).
   `xcodebuild` недоступен. Сборка — Makefile + clang/swiftc + `codesign -s -`.
4. **Переносимость.** Ad-hoc подпись. README должен объяснять обход Gatekeeper
   (`xattr -dr com.apple.quarantine` или правый клик → Open).

## Архитектура (рекомендуемая)

```
Smersh.app/
  Contents/
    Info.plist                  # LSUIElement, NSMicrophoneUsageDescription, bundle id
    MacOS/smersh                # резидентный процесс: хоткей, запись, вставка
    Frameworks/                 # libwhisper.1.dylib, libggml.0.dylib, libggml-base.0.dylib
    Helpers/whisper-cli         # распознавание (запускается по требованию)
    Resources/models/ggml-large-v3-turbo-q5_0.bin
    Resources/sounds/*.aiff     # опционально
```

- Главный процесс: Carbon hotkey + CFRunLoop, AudioToolbox для записи, CoreGraphics
  для вставки, CoreFoundation/Foundation для конфига и процессов.
- По второму нажатию: остановить запись, `posix_spawn`/`NSTask` → `Helpers/whisper-cli`,
  прочитать stdout, вставить.
- `install_name_tool` для dylibs:
  - скопировать `libwhisper.1.dylib`, `libggml.0.dylib`, `libggml-base.0.dylib` (`cp -L`,
    потому что в Homebrew это симлинки);
  - `otool -L` и заменить все `/opt/homebrew/...` пути на
    `@executable_path/../Frameworks/<name>`;
  - `install_name_tool -add_rpath @executable_path/../Frameworks` для `whisper-cli`.

## Сборка и установка (ожидаемое)

```sh
make            # собрать dist/Smersh.app
make install    # скопировать в /Applications и (опционально) LaunchAgent
make run        # открыть приложение
make clean
```

`scripts/fetch-vendor.sh` — копирует `whisper-cli` и dylibs из Homebrew в `vendor/`
(в репозиторий бинарники не коммитим). Модель — `make model` копирует из
`~/.local/share/whisper-cpp/` либо скачивает с HuggingFace.

## Проверка (обязательный чек-лист)

1. `make` без ошибок, `dist/Smersh.app` запускается, в `ps` виден один процесс.
2. Idle RSS ≤ 10 МБ через 30 секунд после старта.
3. ⌥⌘R в TextEdit → фраза по-русски → ⌥⌘R → текст вставлен, старый буфер вернулся.
4. То же в Telegram, Safari и терминале (OpenCode TUI).
5. Запись >120 сек автоматически останавливается.
6. Нажатие <0.4 сек ничего не вставляет.
7. Без Accessibility — текст в буфере + уведомление, без падения.
8. `codesign -dv dist/Smersh.app` показывает ad-hoc подпись.
9. Скопировать `.app` в другую папку (имитация «друга»), снять quarantine, запустить,
   выдать микрофон/Accessibility, проверить диктовку.
10. После перезагрузки (или LaunchAgent) приложение снова слушает хоткей.

## Вне scope v1

UI/настройки, история, меню-бар, push-to-talk, различение левой/правой Command,
автообновление, нотаризация, per-app режимы, словарь терминов, несколько языков
одновременно.
