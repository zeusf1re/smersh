# Smersh

Системная голосовая диктовка для macOS: **⌥⌘R** — говорите, **⌥⌘R** — текст
появляется в активном приложении. Полностью локально (whisper.cpp), без облака,
подписок и внешних сервисов.

Статус: **v1**. Один самодостаточный `Smersh.app`: его можно скопировать на другой
Mac, выдать два разрешения (микрофон и Accessibility) и пользоваться. Homebrew,
Python, Raycast и интернет на машине пользователя не нужны.

## Что внутри

- Глобальный хоткей Carbon `RegisterEventHotKey` — ⌥⌘R (с любой Command).
- Запись 16 кГц / моно / 16 бит, WAV, лимит 120 с. Запись короче 0.4 с игнорируется.
- Локальное распознавание встроенным `whisper-cli` (whisper.cpp 1.9.5) и моделью
  `ggml-large-v3-turbo-q5_0.bin` (547 МБ), язык по умолчанию `ru`.
- Вставка через pasteboard + синтетический `Cmd+V`, с полным восстановлением
  прежнего содержимого буфера через 300 мс.
- Без UI: ни окон, ни меню-бара, ни настроек. Только звуки и уведомления об ошибках.
- Резидентный процесс без AppKit/Foundation/Carbon. Глобальный хоткей живёт в
  отдельном Cocoa-helper, запись/распознавание/вставка — в короткоживущих helper'ах.
  RSS главного процесса в простое ≈ 5 МБ (лимит ТЗ — 10 МБ).

## Требования

- **macOS 27+** и **Apple Silicon (arm64)**.
  Главный процесс собран с `-mmacosx-version-min=13.0`, но встроенный
  `whisper-cli` из Homebrew 1.9.5 собран под macOS 27. На более старой системе
  распознавание не запустится. Для более широкой совместимости whisper.cpp нужно
  собирать из исходников (в v1 не делается).
- Для **сборки**: Command Line Tools (clang, codesign, afconvert) и Homebrew-пакеты
  `whisper-cpp`, `ggml`, `libomp`. Xcode.app не нужен.
- Для **использования** готового `.app`: ничего, кроме самой macOS.

## Сборка

```sh
brew install whisper-cpp ggml libomp   # только для сборки
make                                    # получится dist/Smersh.app
```

`make` сам:

1. копирует `whisper-cli` и его dylibs из Homebrew в `vendor/`
   (`scripts/fetch-vendor.sh`);
2. копирует модель из `~/.local/share/whisper-cpp/` в `vendor/models/`,
   а если её нет — скачивает с Hugging Face (`scripts/model.sh`);
3. собирает бинарники и `.app`, правит install names на
   `@executable_path/../Frameworks/...`, подписывает ad-hoc (`scripts/build-app.sh`).

Модель и бинарники не хранятся в git (`vendor/`, `dist/` в `.gitignore`).
Отдельные команды: `make vendor`, `make model`, `make app`, `make clean`.

## Установка

```sh
make install          # /Applications/Smersh.app + LaunchAgent + запуск
```

Полезные варианты:

```sh
NO_LAUNCH_AGENT=1 make install       # без автозапуска
NO_START=1 make install              # не открывать приложение сразу
SMERSH_INSTALL_DIR=~/Applications make install
```

`make install` копирует `.app` через `ditto`, снимает quarantine (если был) и
ставит `~/Library/LaunchAgents/com.smersh.app.plist`. LaunchAgent запускает
приложение через `open -g -a`, чтобы TCC по-прежнему привязывал разрешения к
`Smersh.app`, а не к `launchd`.

Если `/Applications` недоступен для записи, скопируйте вручную:

```sh
sudo ditto dist/Smersh.app /Applications/Smersh.app
scripts/install-launchagent.sh /Applications/Smersh.app
```

### Передача другому человеку

Скопируйте `dist/Smersh.app` (можно zip-архивом). На его Mac:

```sh
xattr -dr com.apple.quarantine /Applications/Smersh.app
open /Applications/Smersh.app
```

Либо правый клик по `.app` → **Open**, либо
**System Settings → Privacy & Security → Open Anyway**. Приложение подписано
ad-hoc и не нотаризовано, поэтому Gatekeeper будет ругаться — это ожидаемо.

## Первый запуск и разрешения

Приложение фоновое (`LSUIElement=1`), иконки в Dock нет. Нужны два разрешения:

1. **Микрофон.** Запрос появится при первой записи (⌥⌘R). Если пропустить:
   **System Settings → Privacy & Security → Microphone → Smersh**.
2. **Accessibility.** Нужно для синтетического `Cmd+V`. В macOS 27 эта панель
   называется **Privacy & Security → Device Control and Data Access**
   (в более старых версиях — Accessibility). При старте Smersh проверяет доступ,
   показывает системный запрос «Smersh would like to control this Mac» и
   открывает нужную панель. Включите тумблер **Smersh**.
   Без этого текст не вставляется, но копируется в буфер и появляется
   уведомление — можно нажать ⌘V вручную.

После **пересборки** ad-hoc подпись меняется (CDHash), и macOS может снова
спросить микрофон/Accessibility. Это нормально: включите Smersh заново.
Готовый `.app` без пересборки разрешения не теряет.

## Использование

1. В любом приложении (Telegram, TextEdit, Safari, терминал) нажмите **⌥⌘R**.
   Прозвучит короткий сигнал, начнётся запись.
2. Скажите фразу по-русски.
3. Нажмите **⌥⌘R** ещё раз. Через ~1–3 секунды текст появится в поле ввода,
   прежнее содержимое буфера вернётся.

Особенности:

- Запись останавливается сама на 120 секундах (настраивается).
- Нажатие короче 0.4 с ничего не вставляет.
- Если Accessibility не выдан: текст остаётся в буфере + уведомление.
- Если `paste=0` в конфиге: текст только копируется в буфер.
- Во время распознавания хоткей игнорируется (короткий сигнал ошибки).

## Конфиг

Файл `~/.config/smersh/config`, формат `key=value`, комментарии — `#`.
Применяется при старте; перезапустите приложение после правки.

```ini
lang=ru
max_seconds=120
paste=1
sounds=1

# необязательные
threads=4
# model=/полный/путь/к/ggml-large-v3-turbo-q5_0.bin
# whisper=/полный/путь/к/whisper-cli
```

Переменные окружения имеют приоритет:

| Переменная | Значение |
| --- | --- |
| `SMERSH_LANG` | язык whisper (`ru`, `en`, `auto`, …) |
| `SMERSH_MODEL` | путь к ggml-модели |
| `SMERSH_WHISPER` | путь к `whisper-cli` |
| `SMERSH_CONFIG` | путь к другому файлу конфига |

Значения по умолчанию: `lang=ru`, `max_seconds=120`, `paste=1`, `sounds=1`,
`threads=4`.

## Логи

`~/.local/state/smersh/smersh.log` — старт, параметры, длительности записи и
распознавания, ошибки, пути. Текст расшифровки по умолчанию **не** пишется в лог.
Для отладки можно запустить с `SMERSH_LOG_TEXT=1` (текст попадёт в лог) или
`SMERSH_KEEP_WAV=1` (сохранить WAV).

```sh
tail -f ~/.local/state/smersh/smersh.log
```

## Автозапуск

`make install` ставит LaunchAgent:

```
~/Library/LaunchAgents/com.smersh.app.plist
```

Проверить и перезапустить:

```sh
launchctl print gui/$(id -u)/com.smersh.app
launchctl kickstart -k gui/$(id -u)/com.smersh.app
```

Убрать автозапуск, не удаляя приложение:

```sh
launchctl bootout gui/$(id -u) ~/Library/LaunchAgents/com.smersh.app.plist
rm ~/Library/LaunchAgents/com.smersh.app.plist
```

## Обновление и пересборка

```sh
git pull
make            # пересобрать dist/Smersh.app
make install
```

После переустановки проверьте микрофон и Accessibility: подпись изменилась,
TCC может попросить разрешения заново. Модель в `vendor/models/` не
перекачивается, если уже есть.

## Удаление

```sh
make uninstall            # LaunchAgent + /Applications/Smersh.app
PURGE=1 make uninstall    # ещё конфиг и логи
```

Если ставили в другой каталог: `SMERSH_INSTALL_DIR=... make uninstall`.
Конфиг (`~/.config/smersh`) и логи (`~/.local/state/smersh`) по умолчанию
сохраняются.

## Разработка

```sh
make app      # собрать dist/Smersh.app
make run      # открыть приложение
make check    # автоматическая часть чек-листа SPEC.md (~40 c)
make clean
```

`make check` проверяет структуру бандла, `Info.plist`, ad-hoc подпись,
отсутствие абсолютных путей Homebrew, наличие модели, запуск встроенного
`whisper-cli` (включая тест распознавания через `say`), работу из скопированного
`.app`, запущенный Cocoa-helper хоткея и idle RSS ≤ 10 МБ через 30 секунд.

Ручной чек-лист из `SPEC.md` (то, что нельзя проверить скриптом):

1. ⌥⌘R в TextEdit/Telegram/Safari/терминале → русская фраза → ⌥⌘R → текст вставлен,
   прежний буфер вернулся.
2. Запись >120 с останавливается сама.
3. Нажатие <0.4 с ничего не вставляет.
4. Без Accessibility — текст в буфере + уведомление, без падения.
5. После перезагрузки/входа приложение снова слушает хоткей.

Полезные env-переменные для отладки: `SMERSH_LOG_TEXT=1`, `SMERSH_KEEP_WAV=1`,
`SMERSH_NO_AX_PROMPT=1` (не показывать запрос Accessibility при старте),
`SMERSH_STDERR=1` (дублировать лог в stderr).

### Структура репозитория

```
src/smersh.c        резидентный процесс: состояние, конфиг, процессы
src/hotkey_main.m   smersh-hotkey: Cocoa-helper глобального хоткея
src/audio.c/.h      AudioQueue → WAV (используется только helper'ом)
src/rec_main.c      smersh-rec: запись в отдельном процессе
src/pb_helper.m     smersh-pb: AppKit-помощник pasteboard + Cmd+V
src/util.c          пути, конфиг, логи, spawn/reap
src/common.h
resources/Info.plist
scripts/            fetch-vendor, model, build-app, install, launchagent,
                    uninstall, check
Makefile
```

### Архитектура и память

```
Smersh.app/Contents/
  MacOS/smersh                 # ~5 МБ RSS в простое, только CoreFoundation
  Helpers/smersh-hotkey        # Cocoa/Carbon: глобальный ⌥⌘R, резидентный
  Helpers/smersh-rec           # AudioToolbox, живёт только во время записи
  Helpers/smersh-pb            # AppKit, живёт только во время вставки
  Helpers/whisper-cli          # распознавание по требованию
  Frameworks/*.dylib           # whisper/ggml/libomp, пути переписаны
  Resources/models/*.bin       # 547 МБ
```

Главный процесс не линкует AppKit/AVFoundation/Carbon и не грузит AudioToolbox;
ApplicationServices (Accessibility/CGEvent) тоже живёт только в `smersh-pb`.
Глобальный хоткей вынесен в `smersh-hotkey`: на macOS 27 Carbon-хоткей,
зарегистрированный из «голого» CoreFoundation-процесса, не доставляется —
нужен контекст Cocoa/NSApplication. Helper получает нажатие и шлёт родителю
`SIGUSR2`; память helper'а не входит в RSS главного процесса.
Запись, распознавание и работа с pasteboard — короткоживущие дочерние процессы.
Поэтому лимит 10 МБ соблюдается и после нескольких диктовок.

## Ограничения v1

- Нет UI, меню-бара, истории, настроек и per-app режимов — только конфиг.
- Один язык за раз (`lang`), по умолчанию русский.
- Нет push-to-talk и различения левой/правой Command.
- Ad-hoc подпись, без нотаризации; после пересборки TCC может сброситься.
- Модель large-v3-turbo q5_0: ~547 МБ в бандле и ~1–2 с на распознавание
  короткой фразы на M4.
- Carbon-хоткей не срабатывает в редких приложениях, которые перехватывают
  вообще все нажатия (некоторые саморисуемые редакторы/терминалы). В обычных
  Telegram/TextEdit/Safari/терминалах работает.
- Рядом с главным процессом постоянно работает `smersh-hotkey` (Cocoa): на
  macOS 27 Carbon-хоткей не доставляется из «голого» CoreFoundation-процесса.
  Это второй процесс, его память не входит в RSS-лимит главного. Если хоткей
  занят другим приложением, helper пишет `RegisterEventHotKey failed` и
  завершается, а Smersh перезапускает его каждые 5 секунд.

## Troubleshooting

**Хоткей не реагирует.**
Проверьте, что живы оба процесса: `pgrep -x smersh` и `pgrep -x smersh-hotkey`.
Посмотрите лог: там должно быть `hotkey helper ready`. Если helper пишет
`RegisterEventHotKey failed`, комбинацию заняло другое приложение — закройте его.
Само по себе нажатие хоткея не требует Accessibility.

**Нет записи / тишина.**
Проверьте микрофон в System Settings → Privacy & Security → Microphone.
После пересборки разрешение могло сброситься. В логе будет
`AudioQueueStart failed` или `capture failed`.

**Текст не вставляется, но уведомление есть.**
Не выдан Accessibility. В macOS 27 включите Smersh в
Privacy & Security → Device Control and Data Access (в старых версиях —
Accessibility), перезапустите приложение. Пока доступа нет, текст остаётся
в буфере.

**Вставляется не туда.**
Текст уходит в приложение, которое было активным в момент вставки. Не
переключайте окна, пока идёт распознавание (~1–3 с). Во время распознавания
хоткей игнорируется.

**Пустая расшифровка.**
Говорите после стартового сигнала. Проверьте уровень микрофона. Тишина и музыка
могут давать hallucinations — Smersh отфильтровывает типовые
`[BLANK_AUDIO]`/«Субтитры создавал DimaTorzok».

**Приложение не запускается у друга.**
Снимите quarantine (`xattr -dr com.apple.quarantine ...`), проверьте macOS 27+
и Apple Silicon. Лог: `~/.local/state/smersh/smersh.log`.

**Больше 10 МБ RSS.**
В простое проверьте: `ps -o rss= -p $(pgrep -x smersh)`. Если рядом висят
`smersh-rec`/`smersh-pb`/`whisper-cli` — это дочерние процессы, их память не
считается и они завершаются сами. Резидентный процесс не должен превышать 10 МБ.

## Приватность

Аудио пишется в `$TMPDIR`, распознаётся локально и удаляется после расшифровки.
Никаких сетевых запросов во время работы нет. Текст не логируется по умолчанию.
Буфер обмена восстанавливается полностью (все элементы и типы).
