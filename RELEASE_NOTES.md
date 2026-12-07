# Smersh 1.1.0

Первая GUI-версия Smersh: меню-бар, окно настроек, иконка `#`, автовставка и
режим «только в буфер».

## Установка

1. Скачайте `Smersh-1.1.0.dmg` из Assets ниже (рекомендуется).
   Альтернатива — `Smersh-1.1.0.zip`.
2. DMG: откройте, перетащите `Smersh.app` на Applications, извлеките диск.
   ZIP: распакуйте и перенесите `.app` в `/Applications`.
3. Снимите quarantine:
   ```sh
   xattr -dr com.apple.quarantine /Applications/Smersh.app
   ```
   или откройте через правый клик → Open.
4. Запустите приложение и разрешите микрофон. Для автовставки включите
   Accessibility (в macOS 27 — Device Control and Data Access).
5. ⌥⌘R — начать/остановить диктовку.

Требования: macOS 27+, Apple Silicon. Никаких зависимостей на машине
пользователя нет — модель и whisper-cli уже внутри .app.

Assets: `Smersh-1.1.0.dmg`, `Smersh-1.1.0.zip` и файлы `.sha256`. DMG —
рекомендуемый вариант с перетаскиванием в Applications.

Подробно: [INSTALL.txt](INSTALL.txt).

## Что нового

- SwiftUI-приложение с меню-баром `#` и окном настроек.
- Dock-иконка только при открытом окне; в фоне — только меню-бар.
- Глобальный хоткей ⌥⌘R перенесён в GUI (Cocoa/Carbon).
- Движок вынесен в `smersh-daemon`, idle RSS ~5 МБ.
- Иконка приложения — графитовый squircle с белым `#`.
- Режимы вставки: буфер / автовставка.
- `make check` проверяет бандл, модель, whisper, иконку, подпись и память.

## Проверено

- macOS 27.2.1, Apple Silicon.
- Микрофон, whisper, буфер и автовставка работают.
- `make check` — PASS.
