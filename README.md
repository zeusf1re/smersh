# Smersh

Локальная голосовая диктовка для macOS с меню-баром и окном настроек.
**⌥⌘R** — говорите, **⌥⌘R** — текст распознан. Всё локально: whisper.cpp,
без облака, подписок и внешних сервисов.

Статус: **v1.1** (GUI + меню-бар). Один самодостаточный `Smersh.app`: его можно
скопировать на другой Mac, выдать разрешения и пользоваться. Homebrew, Python,
Raycast и интернет на машине пользователя не нужны.

![Окно Smersh](docs/screenshot.png)

## Установка для друга (готовый .app)

Другу не нужны Homebrew, Python, Xcode и интернет. Нужен Mac с **macOS 27+** и
**Apple Silicon**.

1. Откройте раздел **[Releases](../../releases/latest)** и скачайте
   `Smersh-1.1.0.dmg` (рекомендуется) или `Smersh-1.1.0.zip`.
   Рядом лежат `.sha256` для проверки.
2. **DMG:** откройте образ, перетащите `Smersh.app` на иконку Applications,
   извлеките диск (⌘E). **ZIP:** распакуйте и перетащите `.app` в Applications.
3. Снимите quarantine:
   ```sh
   xattr -dr com.apple.quarantine /Applications/Smersh.app
   ```
   Либо правый клик по `.app` → **Open**. Если macOS всё равно блокирует:
   **System Settings → Privacy & Security → Open Anyway**.
4. Запустите `Smersh.app`. Появятся окно настроек и иконка `#` в меню-баре.
   В разделе «Разрешения»:
   - **Микрофон → Запросить** (или System Settings → Privacy & Security →
     Microphone → Smersh);
   - **Accessibility** — только для автовставки. В macOS 27 это
     **Privacy & Security → Device Control and Data Access → Smersh**.
     Без него текст остаётся в буфере — нажмёте ⌘V сами.
5. В любом приложении: **⌥⌘R** → фраза → **⌥⌘R**. Режим вставки
   («Только в буфер» / «Автовставка») переключается в окне Smersh.
6. Автозапуск (необязательно): **System Settings → General → Login Items →
   “+” → Applications/Smersh.app**.

![Установка через DMG](docs/dmg.png)

Подробный текстовый гайд: [INSTALL.txt](INSTALL.txt).

**Почему DMG, а не PKG?** Smersh — самодостаточный `.app`; DMG даёт привычное
перетаскивание в Applications и не требует пароля администратора. PKG нужен
для системных компонентов, скриптов и MDM-развёртывания; для этой задачи он
избыточен и добавляет лишние предупреждения Gatekeeper.

## Что внутри

- Иконка `#` в меню-баре; окно настроек в стиле macOS.
- Глобальный хоткей ⌥⌘R (с любой Command), toggle.
- Запись 16 кГц / моно / 16 бит, WAV, лимит 120 с (настраивается).
- Локальное распознавание встроенным `whisper-cli` (whisper.cpp 1.9.5) и моделью
  `ggml-large-v3-turbo-q5_0.bin` (547 МБ), язык по умолчанию `ru`.
- Вставка через pasteboard + синтетический `Cmd+V` с полным восстановлением
  прежнего буфера; либо режим «только в буфер» (`paste=0`).
- Без облака и телеметрии.

## Требования

- **macOS 27+** и **Apple Silicon (arm64)**.
  Встроенный `whisper-cli` из Homebrew 1.9.5 собран под macOS 27.
- Для **сборки**: Command Line Tools (clang, swiftc, codesign, sips, iconutil),
  Homebrew-пакеты `whisper-cpp`, `ggml`, `libomp`. Xcode.app не нужен.
- Для **использования** готового `.app`: ничего, кроме macOS.

## Сборка

```sh
brew install whisper-cpp ggml libomp   # только для сборки
make                                    # dist/Smersh.app
```

`make` сам:

1. копирует `whisper-cli` и его dylibs из Homebrew в `vendor/`;
2. копирует модель из `~/.local/share/whisper-cpp/` (или скачивает с Hugging Face);
3. собирает SwiftUI-приложение, C-движок и helper'ы;
4. переписывает install names на bundle-relative, подписывает ad-hoc.

Иконка уже лежит в `resources/AppIcon.icns`. Перегенерировать:

```sh
make icon   # scripts/make-icon.sh -> resources/AppIcon.icns
```

Отдельные команды: `make vendor`, `make model`, `make app`, `make icon`,
`make clean`.

## Установка из исходников (make install)

```sh
make install          # /Applications/Smersh.app + LaunchAgent + запуск
```

Полезные варианты:

```sh
NO_LAUNCH_AGENT=1 make install   # без автозапуска
NO_START=1 make install          # не открывать окно сразу
SMERSH_INSTALL_DIR=~/Applications make install
```

`make install` копирует `.app`, снимает quarantine (если был) и ставит
`~/Library/LaunchAgents/com.smersh.app.plist`. При входе LaunchAgent запускает
приложение в фоне (`--background`): появится только иконка `#` в меню-баре,
без окна и без иконки в Dock. После установки `make install` открывает окно
один раз.

`make run` открывает `dist/Smersh.app` с окном.

### Публикация на GitHub

В репозитории нет remote — добавьте свой и запушьте:

```sh
git remote add origin git@github.com:USER/smersh.git
git push -u origin master --tags
```

Соберите release-артефакты (`.app` с моделью внутри) и загрузите их в GitHub
Releases:

```sh
make release
# dist/Smersh-1.1.0.dmg + .dmg.sha256   (рекомендуется)
# dist/Smersh-1.1.0.zip + .zip.sha256   (альтернатива)
```

На GitHub: **Releases → Draft a new release**, тег `v1.1.0`, прикрепите
DMG, ZIP и оба `.sha256`, вставьте текст из [RELEASE_NOTES.md](RELEASE_NOTES.md).
После публикации ссылка `Releases` в README начнёт вести на готовый архив.

## Первый запуск и разрешения

Запустите `Smersh.app`. Появится окно настроек и иконка `#` в меню-баре.

1. **Микрофон.** В окне: «Разрешения → Микрофон → Запросить». Если пропустить,
   запрос появится при первой диктовке. Вручную:
   **System Settings → Privacy & Security → Microphone → Smersh**.
2. **Accessibility — только для автовставки.** Нужно для синтетического `Cmd+V`.
   В macOS 27 панель называется **Privacy & Security → Device Control and Data
   Access** (в старых версиях — Accessibility). Включите тумблер **Smersh**.
   Без этого текст остаётся в буфере обмена — это нормальный режим, если
   автовставка не нужна.

После **пересборки** ad-hoc подпись меняется (CDHash), и macOS может снова
спросить микрофон/Accessibility. Это нормально. Если в списке несколько
`Smersh` от старых сборок — удалите лишние кнопкой «−» и включите текущую.

## Использование

- **⌥⌘R** — начать запись; **⌥⌘R** — остановить и распознать.
- Или меню-бар `#` → «Начать/Остановить диктовку».
- Текст вставляется в активное приложение либо остаётся в буфере (режим
  «Только в буфер»).
- Запись останавливается сама на 120 секундах; нажатие короче 0.4 с
  игнорируется.
- Во время распознавания хоткей игнорируется (короткий сигнал ошибки).

### Dock и меню-бар

- В фоне приложение живёт только в меню-баре (`#`).
- Пока открыто окно настроек, Smersh показывается и в Dock.
- Закрыли окно — иконка из Dock исчезает, меню-бар остаётся.
- Приложение можно открыть из Finder/Spotlight — откроется окно.

## Окно настроек

- шапка с иконкой `#` и текущим статусом;
- «Диктовка»: горячая клавиша, язык, максимальная длительность;
- «Вставка»: «Только в буфер» / «Автовставка»;
- «Разрешения»: микрофон и Accessibility, кнопки запроса и открытия панелей;
- «Звуки»: сигналы старта/стопа;
- «Движок»: статус, перезапуск, открыть лог;
- «Модель»: файл, размер, локальное распознавание;
- «О программе».

Интерфейс монохромный (графитовый акцент), следует системной светлой/тёмной
теме. Иконка приложения — тёмный графитовый squircle с белым `#`, вписывается
в ваш режим `TintedDark`.

## Конфиг

Файл `~/.config/smersh/config`, формат `key=value`. Окно настроек читает и
пишет его же; после изменения GUI посылает движку `SIGHUP`.

```ini
lang=ru
max_seconds=120
paste=0
sounds=1
threads=4
```

- `paste=0` — только в буфер обмена, без Cmd+V (текущий режим на этой машине).
- `paste=1` — автовставка (нужен Accessibility).
- `lang` — `ru`, `en`, `auto`.
- `max_seconds` — 1…600.

Переменные окружения движка имеют приоритет:
`SMERSH_LANG`, `SMERSH_MODEL`, `SMERSH_WHISPER`, `SMERSH_CONFIG`.
GUI читает стандартный путь `~/.config/smersh/config`.

## Статус и логи

- `~/.local/state/smersh/status.json` — состояние движка (`idle`, `recording`,
  `transcribing`, `stopped`) и PID. GUI обновляет по нему меню-бар и окно.
- `~/.local/state/smersh/smersh.log` — старт, параметры, длительности,
  ошибки, пути. Текст расшифровки по умолчанию не пишется.
- Для отладки: `SMERSH_LOG_TEXT=1` (текст в лог), `SMERSH_KEEP_WAV=1`
  (сохранить WAV).

## Автозапуск

`make install` ставит LaunchAgent:

```
~/Library/LaunchAgents/com.smersh.app.plist
```

Он запускает приложение с `--background`, поэтому при входе появляется только
меню-бар. Проверить:

```sh
launchctl print gui/$(id -u)/com.smersh.app
```

Убрать автозапуск, не удаляя приложение:

```sh
launchctl bootout gui/$(id -u) ~/Library/LaunchAgents/com.smersh.app.plist
rm ~/Library/LaunchAgents/com.smersh.app.plist
```

## Удаление

```sh
make uninstall            # LaunchAgent + /Applications/Smersh.app
PURGE=1 make uninstall    # ещё конфиг и логи
```

Если ставили в другой каталог: `SMERSH_INSTALL_DIR=... make uninstall`.

## Разработка

```sh
make app      # собрать dist/Smersh.app
make run      # открыть приложение с окном
make check    # автоматическая часть чек-листа (~40 c)
make release  # DMG + ZIP + sha256 для GitHub Releases
make dmg      # только DMG-установщик
make clean
```

`make check` проверяет структуру бандла, `Info.plist`, иконку, ad-hoc подпись,
отсутствие абсолютных путей Homebrew, модель, запуск встроенного `whisper-cli`
(включая распознавание через `say`), работу из скопированного `.app`, запуск
GUI в фоне, статус движка и idle RSS движка ≤ 10 МБ. GUI-процесс в лимит
движка не входит — его RSS выводится отдельно.

Физическое нажатие ⌥⌘R и работу вставки в конкретных приложениях нужно
проверять руками (см. чек-лист в `SPEC.md`).

### Архитектура и память

```
Smersh.app/Contents/
  MacOS/Smersh                 # SwiftUI: меню-бар, окно, глобальный хоткей
  Helpers/smersh-daemon        # C-движок: запись/whisper/pasteboard, ~5 МБ
  Helpers/smersh-rec           # AudioToolbox, только на время записи
  Helpers/smersh-pb            # AppKit, только на время вставки
  Helpers/whisper-cli          # распознавание по требованию
  Frameworks/*.dylib           # whisper/ggml/libomp
  Resources/models/*.bin       # 547 МБ
  Resources/AppIcon.icns       # иконка #
```

- GUI (SwiftUI) держит Carbon-хоткей и посылает движку `SIGUSR2`.
- Движок не линкует AppKit/Carbon; после записи/распознавания/вставки его RSS
  остаётся ~5 МБ. Помощники — короткоживущие.
- GUI в фоне занимает ~80 МБ, с открытым окном — ~120 МБ (SwiftUI/AppKit).
  Это плата за графический интерфейс; лимит 10 МБ относится к движку.
- Движок завершается, если GUI закрылся (проверка родителя).

### Структура репозитория

```
src/smersh.c        C-движок: запись/распознавание/вставка, статус
src/gui/            SwiftUI-приложение: AppModel, окно, меню-бар, хоткей
src/audio.c/.h      AudioQueue → WAV (только для smersh-rec)
src/rec_main.c      smersh-rec
src/pb_helper.m     smersh-pb: AppKit pasteboard + Cmd+V
src/util.c          пути, конфиг, логи, spawn/reap
src/common.h
resources/Info.plist
resources/AppIcon.icns
scripts/            fetch-vendor, model, build-app, make-icon, install,
                    launchagent, uninstall, check
Makefile
```

## Ограничения v1.1

- macOS 27+ и arm64: встроенный whisper-cli собран под macOS 27.
- Ad-hoc подпись, без нотаризации; после пересборки TCC может сброситься.
- Модель ~547 МБ; распознавание ~1–2 с на короткую фразу на M4.
- GUI — SwiftUI-процесс с обычным потреблением памяти (десятки МБ).
- Полноценный Liquid Glass `.icon` из Icon Composer без Xcode/actool не
  собирается; используется grayscale `.icns`, который соответствует
  `TintedDark`. Меню-барная иконка — template `#`.
- Carbon-хоткей в редких приложениях, которые перехватывают все нажатия, может
  не сработать; в обычных Telegram/TextEdit/Safari/терминалах работает.
- Если хоткей занят другим приложением, GUI покажет предупреждение в окне и
  логе.

## Troubleshooting

**Нет иконки в меню-баре.**
Проверьте `pgrep -x Smersh`. Запустите `open /Applications/Smersh.app` или
`make run`. Если приложение упало — смотрите лог.

**Хоткей не реагирует.**
Убедитесь, что GUI жив (`pgrep -x Smersh`) и в окне нет предупреждения
«Хоткей занят». Комбинацию могло занять другое приложение. Само нажатие
хоткея не требует Accessibility.

**Нет микрофона.**
Разрешите в окне «Разрешения → Микрофон» или в
System Settings → Privacy & Security → Microphone. После пересборки
разрешение могло сброситься.

**Текст не вставляется.**
Проверьте режим «Вставка»: если выбран «Только в буфер», это нормально —
нажмите ⌘V. Для автовставки включите Accessibility/Device Control and Data
Access. Если в списке несколько `Smersh` от старых сборок, удалите лишние.

**Окно закрылось, приложения нет в Dock.**
Так и задумано: в фоне только меню-бар. Откройте окно из меню `#` или из
Finder/Spotlight.

**Движок не запускается.**
Посмотрите `~/.local/state/smersh/status.json` и лог. Проверьте, что
`Contents/Helpers/smersh-daemon` на месте и подписан. `make check` покажет
структуру бандла.

**Приложение не запускается у друга.**
Снимите quarantine, проверьте macOS 27+ и Apple Silicon. Лог:
`~/.local/state/smersh/smersh.log`.

## Приватность

Аудио пишется в `$TMPDIR`, распознаётся локально и удаляется после расшифровки.
Сетевых запросов во время работы нет. Текст не логируется по умолчанию.
Буфер обмена при автовставке восстанавливается полностью.
