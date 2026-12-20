import Foundation

enum Localizer {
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
        // Pairing
        "Подключение к Mac": "Connect to Mac",
        "Найдите Mac в той же Wi-Fi сети или введите адрес и токен вручную.":
            "Find your Mac on the same Wi-Fi network or enter the address and token manually.",
        "Поиск Mac в сети…": "Looking for Macs…",
        "Mac поблизости": "Macs nearby",
        "Адрес не определён": "Resolving address…",
        "Адрес Mac": "Mac address",
        "Токен доступа": "Access token",
        "Проверить и сохранить": "Verify and save",
        "Проверка…": "Checking…",
        "Включите Wi-Fi link в настройках Smersh на Mac. Адрес и токен показаны в разделе Wi-Fi link. Mac и iPhone должны быть в одной Wi-Fi сети.":
            "Enable Wi-Fi link in Smersh Settings on your Mac. The address and token are shown in the Wi-Fi link section. Mac and iPhone must be on the same Wi-Fi network.",
        "Не удалось найти Mac. Проверьте Wi-Fi и включён ли Wi-Fi link на Mac.":
            "No Mac found. Check Wi-Fi and make sure Wi-Fi link is enabled on your Mac.",
        "Введите адрес и токен Mac.": "Enter the Mac address and token.",
        "Некорректный адрес Mac.": "Invalid Mac address.",
        "Неверный токен. Проверьте токен в настройках Smersh на Mac.":
            "Invalid token. Check the token in Smersh Settings on your Mac.",
        "Mac недоступен. Проверьте Wi-Fi и Wi-Fi link на Mac.":
            "Mac is unreachable. Check Wi-Fi and Wi-Fi link on your Mac.",
        "Распознавание на Mac не удалось.": "Transcription failed on the Mac.",
        "Сервер Mac вернул ошибку %d.": "The Mac server returned error %d.",
        "Пустой ответ от Mac.": "Empty response from the Mac.",
        "Некорректный ответ Mac.": "Invalid response from the Mac.",
        "Соединение": "Connection",
        "Связь работает": "Connection works",

        // Dictation
        "Запись": "Dictate",
        "История": "History",
        "Настройки": "Settings",
        "Нажмите, чтобы начать запись": "Tap to start recording",
        "Идёт запись… Нажмите, чтобы остановить": "Recording… Tap to stop",
        "Распознаю…": "Transcribing…",
        "Распознаю… %d%%": "Transcribing… %d%%",
        "Запись прервана (например, входящим звонком).":
            "Recording was interrupted (for example by a phone call).",
        "Запись продолжается при заблокированном экране.":
            "Recording continues while the screen is locked.",
        "Ошибка": "Error",
        "Нет доступа к микрофону. Разрешите его в настройках iPhone.":
            "Microphone access is off. Allow it in iPhone Settings.",
        "Не удалось начать запись.": "Could not start recording.",
        "Начать запись": "Start recording",
        "Остановить запись": "Stop recording",
        "Результат": "Result",
        "Скопировано в буфер обмена": "Copied to clipboard",
        "Скопировать": "Copy",
        "Скопировано": "Copied",
        "Поделиться": "Share",
        "Повторить": "Retry",
        "Очистить": "Clear",
        "Текст автоматически копируется в буфер обмена после распознавания.":
            "The text is copied to the clipboard automatically after recognition.",
        "Язык распознавания": "Recognition language",
        "Русский": "Russian",
        "Определять автоматически": "Detect automatically",
        "Язык: %@": "Language: %@",
        "Этот iPhone": "This iPhone",
        "Распознавание на устройстве": "On-device transcription",
        "Нужна модель распознавания": "Recognition model needed",
        "Модель распознавания не загружена": "Recognition model is not downloaded",
        "Запись сохранена. Скачайте модель, чтобы распознать её на этом iPhone.":
            "Your recording is saved. Download the model to transcribe it on this iPhone.",
        "Загрузить модель": "Download model",
        "Аудио распознаётся на этом iPhone (или на вашем Mac в Wi-Fi), в облако ничего не отправляется.":
            "Audio is transcribed on this iPhone (or on your Mac over Wi-Fi); nothing is sent to the cloud.",
        "Аудио распознаётся на этом iPhone, а при доступном Mac — на нём по Wi-Fi. Облако не используется.":
            "Audio is transcribed on this iPhone, or on your Mac over Wi-Fi when available. No cloud is used.",
        "Подключить Mac": "Connect Mac",
        "Без Mac распознавание идёт на этом iPhone.":
            "Without a Mac, transcription runs on this iPhone.",
        "Модель распознавания не загружена.": "Recognition model is not downloaded.",
        "Не удалось распознать речь.": "Could not recognize speech.",
        "Модель распознавания недоступна. Загрузите её заново.":
            "The recognition model is unavailable. Download it again.",
        "Распознавание отменено.": "Transcription cancelled.",

        // Model download and settings
        "Модель распознавания": "Speech model",
        "Пресет": "Preset",
        "Быстрая": "Fast",
        "Сбалансированная": "Balanced",
        "Качественная": "Quality",
        "~%lld МБ": "~%lld MB",
        "Модель не скачана": "Model not downloaded",
        "Загрузка… %ld%%": "Downloading… %ld%%",
        "Модель загружена и готова": "Model downloaded and ready",
        "Ошибка загрузки модели": "Model download failed",
        "Отменить загрузку": "Cancel download",
        "Удалить модель": "Delete model",
        "Удалить модель?": "Delete model?",
        "Модель будет удалена с устройства. Её можно скачать снова.":
            "The model will be removed from this iPhone. You can download it again.",
        "Доступно: %@": "Available: %@",
        "ГБ": "GB",
        "МБ": "MB",
        "Не удалось определить": "Unavailable",
        "Модель скачивается один раз и после этого работает офлайн.":
            "The model is downloaded once and then works offline.",
        "Не удалось удалить модель.": "Could not delete the model.",
        "Не удалось подготовить хранилище для модели.": "Could not prepare storage for the model.",
        "Не удалось проверить свободное место на устройстве.": "Could not check free space on the device.",
        "Недостаточно свободного места для загрузки модели: нужно ~%lld МБ, доступно ~%lld МБ.":
            "Not enough free space to download the model: need ~%lld MB, available ~%lld MB.",
        "Загрузка модели не завершилась. Попробуйте ещё раз.":
            "The model download did not complete. Try again.",
        "Не удалось загрузить модель. Проверьте подключение к интернету и свободное место.":
            "Could not download the model. Check your internet connection and free space.",

        // History
        "История пуста": "History is empty",
        "Ничего не найдено": "Nothing found",
        "Распознайте первую фразу — она появится здесь.":
            "Transcribe your first phrase and it will appear here.",
        "Поиск": "Search",
        "Удалить": "Delete",
        "Очистить историю": "Clear history",
        "Очистить всю историю?": "Clear all history?",
        "Это действие нельзя отменить.": "This action cannot be undone.",
        "Отмена": "Cancel",

        // Settings
        "Готово": "Done",
        "Mac": "Mac",
        "Имя": "Name",
        "Адрес": "Address",
        "Проверить связь": "Test connection",
        "Связь": "Connection",
        "Отключить Mac": "Unpair Mac",
        "Отключить подключение к Mac?": "Disconnect from this Mac?",
        "Язык": "Language",
        "Язык интерфейса": "Interface language",
        "Системный": "System",
        "Записей: %d": "Entries: %d",
        "Хранятся последние 100 расшифровок.": "The last 100 transcripts are kept.",
        "О приложении": "About",
        "Версия": "Version",
        "Чтобы вставить текст в другое приложение, скопируйте его и вставьте вручную.":
            "To insert text into another app, copy it and paste it manually.",
    ]
}
