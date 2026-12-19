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
  bundle id `com.smersh.ios`). Отдельное SwiftUI-приложение — запись → отправка
  на Mac по Wi-Fi link → текст автоматически в буфер обмена; история, RU/EN,
  выбор языка распознавания, пейринг по Bonjour/токену (Keychain), проверка
  связи, отвязка. Клавиатурные расширения iOS не имеют надёжного доступа к
  микрофону, поэтому выбран clipboard-сценарий.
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
