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
        "Распознаю на Mac…": "Transcribing on Mac…",
        "Ошибка": "Error",
        "Сначала подключите Mac.": "Connect your Mac first.",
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
        "Нажмите кнопку, чтобы записать речь. Аудио отправляется только на ваш Mac в той же Wi-Fi сети.":
            "Tap the button to record speech. Audio is sent only to your Mac on the same Wi-Fi network.",

        // History
        "История пуста": "History is empty",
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
        "Аудио отправляется только на ваш Mac в той же Wi-Fi сети. Облако не используется.":
            "Audio is sent only to your Mac on the same Wi-Fi network. No cloud is used.",
        "Чтобы вставить текст в другое приложение, скопируйте его и вставьте вручную.":
            "To insert text into another app, copy it and paste it manually.",
    ]
}
