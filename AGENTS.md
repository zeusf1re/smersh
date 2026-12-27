# Smersh — проектные заметки для агентов

## Проект

- Репозиторий: `/Users/akski/prog/smersh` — локальное macOS-приложение Smersh
  (диктовка, палитра выделения, файловая транскрипция, CLI, Wi-Fi связка).
- Документация в репозитории (README.org, INSTALL.txt, RELEASE_NOTES.md,
  комментарии в коде) — на английском. `TESTS.org` — локальный чек-лист,
  игнорируется git и в репозиторий не коммитится.
- Релизы (`make release`, теги, GitHub Releases, установка в `/Applications`)
  делать только по явной просьбе пользователя.

## Сборка и проверки macOS

- Сборка: `make app` (требует Homebrew `whisper-cpp`, `ggml`, `libomp` и
  CommandLineTools; Xcode для macOS-сборки не нужен).
- Автопроверки: `make check`.
- Установка для ручных тестов:
  `NO_LAUNCH_AGENT=1 NO_START=1 ./scripts/install.sh` затем
  `open /Applications/Smersh.app`.
- CLI: `/Applications/Smersh.app/Contents/Helpers/smersh-cli`.
- Пользовательский конфиг: `~/.config/smersh/config`; при тестах не оставлять
  в нём тестовые токены/словари/историю без необходимости.
- Wi-Fi связка Mac: `Settings → Wi-Fi link` (HTTP-сервер на `net_port`, токен
  `net_token`, Bonjour `_smersh._tcp`). API: `GET /health`,
  `GET /v1/status`, `POST /v1/transcribe?lang=...&format=txt|json|srt|vtt`,
  заголовок `Authorization: Bearer <token>` или `X-Smersh-Token`. Сервер
  запускается в GUI-процессе и вызывает `smersh-cli`; по умолчанию выключен.

## Xcode и iOS

- Xcode 27.3 установлен: `/Applications/Xcode.app`.
  `xcode-select` может указывать на CommandLineTools, поэтому для CLI задавай
  `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer`.
- Встроенный Xcode MCP (`mcpbridge`) настроен **только для этого проекта**:
  - OpenCode: `opencode.json` в корне, сервер `xcode`
    (`/Applications/Xcode.app/Contents/Developer/usr/bin/mcpbridge`,
    `DEVELOPER_DIR` в `environment`).
  - Pi: `.pi/mcp.json` в корне. Pi читает его только в доверенном проекте —
    при первом запуске `pi` в этом каталоге подтвердить trust.
  - Глобальные `~/.config/opencode/opencode.jsonc` и `~/.pi/agent/mcp.json`
    для Xcode не менять.
- Xcode MCP требует открыть `.xcodeproj`/`.xcworkspace` через
  `XcodeOpenWorkspace`; после этого доступны сборка, тесты, диагностика,
  симулятор, скриншоты и UI-интроспекция. Если MCP недоступен, резерв:
  `xcodebuild` + `xcrun simctl` с `DEVELOPER_DIR`.
- iOS-приложение: `ios/Smersh.xcodeproj` (XcodeGen `ios/project.yml`, iOS 17+,
  bundle id `com.smersh.ios`). Отдельное SwiftUI-приложение: запись → текст
  автоматически в буфер обмена → Share/Telegram; история, RU/EN, выбор языка
  распознавания, пейринг с Mac по Bonjour/токену (Keychain), проверка связи,
  отвязка. Клавиатурные расширения iOS не имеют надёжного доступа к микрофону,
  поэтому выбран clipboard-сценарий.
- **Принятое направление iOS (следующая большая задача):** добавить локальный
  движок WhisperKit/Core ML на iPhone, чтобы Mac был не обязателен.
  - Режим по умолчанию: **Mac, если доступен, иначе iPhone** (короткая проверка
    доступности Mac; при недоступности/ошибке — локальный fallback).
  - Модель Whisper скачивается при первом локальном запуске (не вшивается в
    IPA), хранится в Application Support; после загрузки всё работает офлайн,
    включая airplane mode. Менеджер моделей: пресеты fast/balanced/quality,
    прогресс, отмена, удаление, контроль места.
  - Убрать обязательный пейринг с Mac на старте; Mac-связка остаётся опцией.
  - Длинные записи: фоновая запись при заблокированном экране, чанки ~30 с с
    перекрытием и склейкой, прогресс, отмена, авто-копирование и Share в
    Telegram.
  - Реальный деплой на iPhone 14 Pro (`Андрей Канаев’s iPhone`, UDID
    `00008120-001A6C3C02F3C01E`, iOS 27.2.1) агент делает сам через Xcode/
    `xcodebuild`/`xcrun devicectl`, когда телефон подключён; пользователь уже
    прошёл первичный Trust/Developer Mode. Personal Team уже настроена:
    `DEVELOPMENT_TEAM = HGB6PV8PRU`, `CODE_SIGN_STYLE = Automatic` (хранится и
    в `ios/project.yml`, чтобы `xcodegen generate` не сбрасывал подпись).
    Бесплатный Apple ID: профиль 7 дней, затем переустановка с Mac (по
    возможности сам, если телефон доступен).
  - Качество важнее скорости: обязательные unit/UI-тесты, реальные замеры
    скорости/памяти/нагрева на iPhone 14 Pro и вывод по выбору модели.
- Сборка/тесты iOS:
  - `cd ios && xcodegen generate` после изменения `project.yml` (сам
    `.xcodeproj` тоже коммитится).
  - `make ios-test` — unit-тесты + UI-тесты; live UI-тесты пропускаются без
    `SMERSH_TEST_URL` и `SMERSH_TEST_TOKEN` (Mac Wi-Fi link должен быть включён).
    Для запуска live-тестов экспортировать также `TEST_RUNNER_SMERSH_TEST_URL`
    и `TEST_RUNNER_SMERSH_TEST_TOKEN` (xcodebuild передаёт их test runner).
  - Симулятор: `DEVELOPER_DIR=... xcrun simctl boot 'iPhone 18 Pro'`, установка
    собранного `build/ios/Build/Products/Debug-iphonesimulator/Smersh.app`.
  - Устройство: открыть проект в Xcode, выбрать Personal Team в Signing &
    Capabilities, подключить iPhone; бесплатный Apple ID требует переустановки
    раз в 7 дней. Инструкции для пользователя — `ios/README.md` и README.org.
- Mac Wi-Fi endpoint для iOS: `GET /v1/status` и `POST /v1/transcribe`; формат
  `txt`, сырое тело, `Authorization: Bearer <token>`, `X-Filename`. Сервер
  фильтрует типичные галлюцинации whisper на тишине (`no speech recognized`).

## Pi: проектные субагенты и оркестрация (iOS-задача)

Проектные роли лежат в `.pi/agents/` и читаются Pi только в доверенном проекте
(при первом запуске `pi` в каталоге подтвердить trust). Xcode MCP для Pi — в
`.pi/mcp.json`. Модели builtin-ролей (lead/scout/oracle/reviewer) задаются
переопределениями в `~/.pi/agent/settings.json` (утверждено 2026-12-20).

| Роль | Агент | Модель | Доступ |
|---|---|---|---|
| TeamLid (lead-сессия) | текущая сессия | flash / max | всё |
| Разведка кода | builtin `scout` | flash / high | read-only + bash |
| Исследование доков/API | `ios-researcher` | flash / high | read-only + bash/curl |
| Архитектура, спорные решения | builtin `oracle` | flash / max | read-only |
| Единственный исполнитель | `ios-worker` | flash / high | read/grep/find/ls/bash/edit/write |
| Ревью (фокус A) | `ios-reviewer` | v4-pro / max | read-only + bash |
| Ревью (фокус B) | `ios-reviewer-flash` | flash / max | read-only + bash |
| Сборка, тесты, симулятор, iPhone | `ios-verifier` | flash / max | read-only + bash |

Правила:
- Исходники/конфиги/тесты меняет **только `ios-worker`**. Reviewer, verifier,
  researcher и oracle не редактируют репозиторий и не делают коммиты.
- `ios-worker` не коммитит и не пушит сам; изменения остаются в рабочем дереве
  для ревью/проверки. Коммиты и релиз делает lead после прохождения гейтов.
- Каждый milestone: бриф воркеру (цель, файлы, ограничения, критерии приёмки,
  что не трогать) → реализация → свежие `ios-reviewer` + `ios-reviewer-flash`
  параллельно с разными фокусами (корректность/edge cases и UX/приватность/ресурсы) →
  исправления воркером → повторный свежий reviewer до отсутствия P0/P1 →
  `ios-verifier` (build/unit/UI/simulator/device) → приёмка lead.
- `oracle` вызывается до начала крупной реализации и при каждом спорном
  архитектурном/продуктовом решении (движок, чанкинг, авто-fallback, модели,
  фоновый режим, лимиты памяти/батареи). Он не правит код.
- `ios-researcher` проверяет только первоисточники (GitHub теги/исходники,
  Apple docs, лицензии); запрещено выдумывать API, размеры моделей и бенчмарки;
  в отчёте — ссылки, версии и раздельно факт/интерпретация/рекомендация.
- `ios-verifier` не принимает «готово» без реально выполненных команд и
  артефактов: результаты тестов, exit code, скриншот/hierarchy, логи без
  токенов. Требуемые человеком действия (говорить в микрофон, OS-диалоги,
  Apple ID) явно перечисляет как BLOCKED, а не обходит.
- Не считать задачу выполненной без прохождения гейтов reviewer + verifier.
  Не расширять scope молча; недостающее решение — через `contact_supervisor`
  (`reason: "need_decision"`) или вопрос пользователю.

Порядок большой задачи (локальный движок iPhone):
1. `scout` + `ios-researcher` параллельно (кодовая база/контракт Mac API и
   актуальные WhisperKit/CoreML/AVAudioSession/фоновые ограничения iOS).
2. `oracle` проверяет архитектуру и план; lead фиксирует решения.
3. `ios-worker` реализует milestones: движок/авто-выбор → WhisperKit + модели +
   аудио/чанки/фон → UI без обязательного Mac + Share/Telegram → тесты/доки.
4. После каждого milestone — `ios-reviewer` + `ios-reviewer-flash` (2 параллельных
   фокуса), исправления, `ios-verifier`.
5. `ios-verifier` (или lead) ставит сборку на iPhone 14 Pro и проверяет:
   airplane mode/без Mac, длинную русскую запись 1–5 минут, скачивание модели,
   отмену/повтор, clipboard/Share в Telegram, RU/EN, историю и регресс
   Mac-fallback. Замеряет скорость/память/нагрев и сообщает вывод по модели.
6. Финальный oracle при наличии риска/спора; lead коммитит и отчитывается.

Живые UI-тесты iOS требуют запущенного Mac Wi-Fi link:
`SMERSH_TEST_URL`, `SMERSH_TEST_TOKEN` и (для xcodebuild test runner)
`TEST_RUNNER_SMERSH_TEST_URL`, `TEST_RUNNER_SMERSH_TEST_TOKEN`.
Без них UI-тесты пропускаются (`XCTSkip`), unit-тесты всё равно идут.

## Pi: проектные субагенты и оркестрация (macOS-релизы R1–R4)

Для macOS-релизов из `ROADMAP.md` (R1–R4; R5 — личное, не публиковать)
используются отдельные проектные роли в `.pi/agents/`. Роли `ios-*` остаются
для iOS-задач и не переиспользуются для macOS-релизов. Модели builtin-ролей
(`scout`, `oracle`) задаются переопределениями в `~/.pi/agent/settings.json`.

| Роль | Агент | Модель | Доступ |
|---|---|---|---|
| TeamLid (lead-сессия) | текущая сессия | kimi-k3.1-pro / max | всё |
| Разведка кода | builtin `scout` | flash / high | read-only + bash |
| Исследование доков/API | `mac-researcher` | flash / high | read-only + bash/curl |
| Архитектура, спорные решения | builtin `oracle` | kimi-k3.1-pro / max | read-only |
| Единственный исполнитель | `mac-worker` | flash / high | read/grep/find/ls/bash/edit/write |
| Ревью (фокус A: корректность/edge cases) | `mac-reviewer` | v4-pro / max | read-only + bash |
| Ревью (фокус B: UX/приватность/ресурсы/тесты) | `mac-reviewer-flash` | flash / max | read-only + bash |
| Сборка, тесты, проверка | `mac-verifier` | flash / max | read-only + bash |

Правила:
- Исходники/конфиги/тесты macOS-приложения меняет **только `mac-worker`**.
  `mac-reviewer`, `mac-reviewer-flash`, `mac-verifier`, `mac-researcher`, `oracle`
  и `scout` не редактируют репозиторий и не делают коммиты.
- `mac-worker` не коммитит и не пушит сам; изменения остаются в рабочем дереве
  для ревью/проверки. Коммиты и релиз делает lead после прохождения гейтов.
  Пуш, теги, `make release` и установка в `/Applications` — только по явной
  просьбе пользователя.
- Каждый milestone: бриф воркеру (цель, файлы, ограничения, критерии приёмки,
  что не трогать) → реализация → свежие `mac-reviewer` + `mac-reviewer-flash`
  параллельно с разными фокусами → исправления воркером → повторный свежий
  reviewer до отсутствия P0/P1 → `mac-verifier` (сборка/тесты/реальные
  проверки) → приёмка lead.
- `oracle` вызывается до начала крупной реализации и при каждом спорном
  архитектурном/продуктовом решении (движок LLM, формат моделей, менеджер
  моделей, интеграция в пайплайн, лимиты RAM, fallback, приватность). Он не
  правит код.
- `mac-researcher` проверяет только первоисточники (GitHub теги/исходники,
  официальные доки, лицензии, model cards); запрещено выдумывать API, размеры,
  SHA256 и бенчмарки; в отчёте — ссылки, версии и раздельно
  факт/интерпретация/рекомендация.
- `mac-verifier` не принимает «готово» без реально выполненных команд и
  артефактов: результаты `make app` / `make check` или адресных тестов, exit
  code, логи без токенов. Действия, требующие человека (говорить в микрофон,
  выдавать OS-разрешения, визуально проверять UI, скачивать большую модель
  без разрешения), явно перечисляет как BLOCKED, а не обходит. Учитывает, что
  `make check` убивает запущенные копии `Smersh.app`, и не оставляет тестовые
  данные в `~/.config/smersh/config` и истории.
- Не считать задачу выполненной без прохождения гейтов reviewer + verifier.
  Не расширять scope молча; недостающее решение — через `contact_supervisor`
  (`reason: "need_decision"`) или вопрос пользователю.
- Scope текущего релиза — только R1 (`ROADMAP.md`): опциональная локальная
  постобработка LLM на macOS, off by default, без облачных LLM, без R2–R5.

Команды macOS:
- Сборка: `make app` (vendor/модель должны быть на месте; Homebrew
  `whisper-cpp`, `ggml`, `libomp`, CommandLineTools; Xcode не нужен).
- Автопроверки: `make check` (пересобирает app и проверяет bundle, smoke
  распознавания, idle daemon; убивает запущенные `Smersh.app`).
- Ручная установка для тестов: `NO_LAUNCH_AGENT=1 NO_START=1 ./scripts/install.sh`
  затем `open /Applications/Smersh.app`.
- Для изолированных тестов использовать `SMERSH_CONFIG=<temp>` и временные
  каталоги, не засоряя реальный `~/.config/smersh/config`.
