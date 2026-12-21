import Foundation

enum L10n {
    static func resolved(_ setting: String) -> String {
        if setting == "ru" || setting == "en" {
            return setting
        }
        let preferred = Locale.preferredLanguages.first ?? "en"
        return preferred.lowercased().hasPrefix("ru") ? "ru" : "en"
    }

    static func t(_ russian: String, _ setting: String) -> String {
        if resolved(setting) == "ru" {
            return russian
        }
        return english[russian] ?? russian
    }

    static let english: [String: String] = [
        "Системный": "System",
        "Переместите Smersh в Applications": "Move Smersh to Applications",
        "Интерфейс": "Interface",
        "Язык интерфейса": "Interface language",

        "Smersh запущен из DMG. Перетащите приложение в Applications.":
            "Smersh is running from a disk image. Move it to Applications.",
        "У приложения есть атрибут quarantine. Выполните:":
            "The app has a quarantine attribute. Run:",

        "Диктовка": "Dictation",
        "Горячая клавиша": "Hotkey",
        "Горячие клавиши": "Hotkeys",
        "Переключатель записи": "Recording toggle",
        "Push-to-talk (удержание)": "Push-to-talk (hold)",
        "Палитра выделения": "Selection palette",
        "Нажмите сочетание…": "Press shortcut…",
        "Нажмите на поле и введите новое сочетание. Нужен хотя бы один из ⌘, ⌥ или ⌃; Esc отменяет.":
            "Click a field and press a new shortcut. At least one of ⌘, ⌥, or ⌃ is required; Esc cancels.",
        "Push-to-talk: зажмите сочетание, чтобы говорить; отпустите — запись остановится.":
            "Push-to-talk: hold the shortcut to talk; release to stop recording.",
        "Сочетание %@ уже используется другим действием.":
            "The %@ shortcut is already used by another action.",
        "Хоткей %@ занят другим приложением (%d)":
            "The %@ hotkey is taken by another app (%d)",
        "Нужен хотя бы один из ⌘, ⌥ или ⌃.": "Use at least one of ⌘, ⌥, or ⌃.",
        "Язык": "Language",
        "Русский": "Russian",
        "Определять автоматически": "Detect automatically",
        "Максимальная длительность: %d с": "Maximum duration: %d s",

        "Вставка": "Insertion",
        "Режим": "Mode",
        "Только в буфер": "Clipboard only",
        "Автовставка": "Automatic paste",
        "Текст вставляется через Cmd+V. Нужно разрешение Accessibility.":
            "Text is inserted with Cmd+V. Accessibility permission is required.",
        "Текст остаётся в буфере обмена — нажмите ⌘V в нужном приложении.":
            "Text stays on the clipboard. Press ⌘V in the target app.",

        "Постобработка": "Post-processing",
        "Улучшать текст после распознавания": "Improve text after recognition",
        "Опционально: убрать филлеры и лишние пробелы в распознанном тексте. Работает локально, без облака; по умолчанию выключено.":
            "Optional: clean fillers and extra whitespace after recognition. Runs locally with no cloud; off by default.",

        "Разрешения": "Permissions",
        "Микрофон": "Microphone",
        "Запросить": "Request",
        "Настройки": "Settings",
        "Звуки": "Sounds",
        "Звуковые сигналы старта и стопа": "Start and stop sounds",

        "Движок": "Engine",
        "Запущен": "Running",
        "Остановлен": "Stopped",
        "Перезапустить": "Restart",
        "Открыть лог": "Open log",
        "Скопировать диагностику": "Copy diagnostics",

        "Модель": "Model",
        "Файл": "File",
        "Размер": "Size",
        "547 МБ": "547 MB",
        "Распознавание": "Recognition",
        "локально, whisper.cpp": "local, whisper.cpp",

        "Файлы": "Files",
        "Транскрибируйте аудио и видео в TXT или SRT. Файлы не покидают этот Mac.":
            "Transcribe audio and video into TXT or SRT. Files never leave this Mac.",
        "Открыть транскрипцию…": "Open transcription…",
        "Транскрипция файлов": "File transcription",
        "Аудио и видео обрабатываются локально: wav, mp3, flac, ogg, m4a, mp4, mov.":
            "Audio and video are processed locally: wav, mp3, flac, ogg, m4a, mp4, mov.",
        "Перетащите файлы сюда": "Drop files here",
        "Выбрать файлы…": "Choose files…",
        "Формат": "Format",
        "TXT и SRT": "TXT and SRT",
        "Рядом с файлом": "Next to the file",
        "Сбросить": "Reset",
        "Отменить": "Cancel",
        "Транскрибировать": "Transcribe",
        "Очистить готовые": "Clear finished",
        "Показать": "Show",
        "Не найден smersh-cli в бандле.": "smersh-cli is missing from the bundle.",

        "История": "History",
        "Хранить историю диктовок": "Keep dictation history",
        "Срок хранения": "Retention",
        "7 дней": "7 days",
        "30 дней": "30 days",
        "90 дней": "90 days",
        "180 дней": "180 days",
        "365 дней": "365 days",
        "Хранить всегда": "Keep forever",
        "История хранится только на этом Mac; старые записи удаляются автоматически.":
            "History stays on this Mac only; old entries are removed automatically.",
        "Открыть историю…": "Open history…",
        "История диктовок": "Dictation history",
        "Обновить": "Refresh",
        "Поиск по истории": "Search history",
        "История пуста.": "History is empty.",
        "Ничего не найдено.": "Nothing found.",
        "Скопировать": "Copy",
        "Скопировано": "Copied",
        "Записей: %d": "Entries: %d",
        "Очистить историю": "Clear history",
        "Очистить всю историю?": "Clear all history?",
        "Очистить": "Clear",
        "Это действие нельзя отменить.": "This cannot be undone.",
        "Хранится локально: ~/.local/share/smersh/history.jsonl":
            "Stored locally: ~/.local/share/smersh/history.jsonl",

        "Словарь и замены": "Vocabulary & replacements",
        "Список терминов для подсказки whisper и правила замены после распознавания.":
            "Term list for the whisper prompt and replacement rules applied after recognition.",
        "Открыть словарь…": "Open vocabulary…",
        "Подсказка помогает whisper правильно писать имена, проекты и термины.":
            "The prompt helps whisper spell names, projects, and terms correctly.",
        "Подсказка для whisper": "Whisper prompt",
        "Замены после распознавания": "Post-recognition replacements",
        "Применяются по порядку сверху вниз; регистр учитывается.":
            "Applied top to bottom; case-sensitive.",
        "Было": "From",
        "Стало": "To",
        "Добавить замену": "Add replacement",
        "Удалить": "Remove",
        "Сохранено": "Saved",
        "Файлы: ~/.config/smersh/vocab.txt и ~/.config/smersh/replacements":
            "Files: ~/.config/smersh/vocab.txt and ~/.config/smersh/replacements",
        "Не удалось сохранить словарь: %@": "Could not save the vocabulary: %@",

        "Wi-Fi link": "Wi-Fi link",
        "Приём аудио с iPhone по Wi-Fi. Облако не используется.":
            "Receive audio from your iPhone over Wi-Fi. No cloud is involved.",
        "Выключено": "Off",
        "Запуск…": "Starting…",
        "Работает": "Running",
        "Работает (идёт распознавание)": "Running (transcribing)",
        "Ошибка: %@": "Error: %@",
        "Не найден Wi-Fi-адрес. Подключите Mac к Wi-Fi и откройте настройки заново.":
            "No Wi-Fi address found. Connect the Mac to Wi-Fi and reopen Settings.",
        "Токен доступа": "Access token",
        "Новый токен": "New token",
        "На iPhone откройте Smersh в той же Wi-Fi сети и введите этот токен. Для Shortcuts отправьте аудио POST-запросом на /v1/transcribe с заголовком Authorization: Bearer <token>.":
            "Open Smersh on your iPhone on the same Wi-Fi network and enter this token. For Shortcuts, POST audio to /v1/transcribe with header Authorization: Bearer <token>.",

        "Обновления": "Updates",
        "Проверять обновления автоматически": "Check for updates automatically",
        "Проверить обновления": "Check for updates",
        "Проверка ещё не выполнялась.": "No check has run yet.",
        "Проверяю…": "Checking…",
        "Установлена последняя версия.": "You are running the latest version.",
        "Доступна версия %@.": "Version %@ is available.",
        "Открыть версию %@": "Open version %@",
        "Не удалось проверить обновления.": "Could not check for updates.",

        "О программе": "About",
        "Версия": "Version",
        "Голос не отправляется в интернет. Всё работает на этом Mac.":
            "Audio never leaves this Mac.",

        "Готов": "Ready",
        "Идёт запись…": "Recording…",
        "Распознаю…": "Transcribing…",
        "Движок остановлен": "Engine stopped",

        "Разрешён": "Allowed",
        "Запрещён": "Denied",
        "Ограничен": "Restricted",
        "Не запрошен": "Not requested",
        "Неизвестно": "Unknown",
        "Не выдан": "Not granted",

        "Не удалось сохранить конфиг: %@": "Could not save config: %@",
        "Не найден движок: %@": "Engine not found: %@",
        "Не удалось запустить движок: %@": "Could not start engine: %@",
        "Движок не запущен": "Engine is not running",
        "Не удалось открыть лог: %@": "Could not open log: %@",
        "Диагностика скопирована в буфер обмена.": "Diagnostics copied to the clipboard.",

        "Не удалось установить обработчик хоткея (%d)":
            "Could not install hotkey handler (%d)",
        "Хоткей ⌥⌘R занят другим приложением (%d)":
            "The ⌥⌘R hotkey is taken by another app (%d)",

        "Прочитать вслух": "Read aloud",
        "Убрать лишние пробелы": "Clean whitespace",
        "ВЕРХНИЙ РЕГИСТР": "UPPERCASE",
        "нижний регистр": "lowercase",
        "Обернуть в Markdown": "Wrap in Markdown",
        "Скопировать как текст": "Copy as plain text",
        "Не удалось запустить озвучивание.": "Could not start speech output.",
        "Нет выделенного текста.": "No text is selected.",
        "Нет выделенного текста или приложение не передало его.":
            "No text is selected or the app did not expose it.",
        "Не удалось прочитать выделенный текст.": "Could not read the selected text.",
        "Приложение не передало выделение. Скопируйте его через ⌘C и повторите или примените действие к буферу обмена.":
            "The app did not expose the selection. Copy it with ⌘C and try again, or apply the action to the clipboard.",
        "Использовать буфер": "Use clipboard",
        "Результат скопирован в буфер обмена.": "The result was copied to the clipboard.",
        "Для действий с выделением нужен Accessibility.": "Selection actions require Accessibility access.",
        "Открыть настройки": "Open Settings",
        "После обновления нажмите «Запросить»: Smersh сам удалит устаревшую запись Accessibility и запросит доступ заново.":
            "After an update press Request: Smersh removes the stale Accessibility entry and asks for access again.",
        "Отмена": "Cancel",

        "Остановить диктовку": "Stop dictation",
        "Начать диктовку": "Start dictation",
        "Открыть Smersh": "Open Smersh",
        "Выход": "Quit",
    ]
}
