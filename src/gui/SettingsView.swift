import AppKit
import Foundation
import SwiftUI

struct SettingsView: View {
    @ObservedObject var model: AppModel
    @StateObject private var recorder = HotkeyRecorder()
    @ObservedObject private var localServer = LocalServer.shared
    @ObservedObject private var llmModels = LLMModelsModel.shared
    @StateObject private var ollamaModel = OllamaSettingsModel()

    private var pasteBinding: Binding<Bool> {
        Binding(
            get: { model.config.paste != 0 },
            set: { model.config.paste = $0 ? 1 : 0 }
        )
    }

    private var soundsBinding: Binding<Bool> {
        Binding(
            get: { model.config.sounds != 0 },
            set: { model.config.sounds = $0 ? 1 : 0 }
        )
    }

    private var postEnabledBinding: Binding<Bool> {
        Binding(
            get: { model.config.postEnabled != 0 },
            set: { model.config.postEnabled = $0 ? 1 : 0 }
        )
    }

    var body: some View {
        Form {
            if model.runningFromDiskImage || model.hasQuarantine {
                Section {
                    if model.runningFromDiskImage {
                        Label(model.t("Smersh запущен из DMG. Перетащите приложение в Applications."),
                              systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.secondary)
                    }
                    if model.hasQuarantine {
                        Text(model.t("У приложения есть атрибут quarantine. Выполните:") + "\nxattr -dr com.apple.quarantine \(Bundle.main.bundleURL.path)")
                            .font(.footnote)
                            .textSelection(.enabled)
                    }
                }
            }

            Section {
                header
            }

            Section(model.t("Диктовка")) {
                Picker(model.t("Язык"), selection: $model.config.lang) {
                    Text(model.t("Русский")).tag("ru")
                    Text("English").tag("en")
                    Text(model.t("Определять автоматически")).tag("auto")
                }

                Stepper(value: $model.config.maxSeconds, in: 1...600, step: 5) {
                    Text(String(format: model.t("Максимальная длительность: %d с"),
                                model.config.maxSeconds))
                }
            }

            Section(model.t("Постобработка")) {
                Toggle(model.t("Улучшать текст после распознавания"), isOn: postEnabledBinding)
                Picker(model.t("Провайдер"), selection: $model.config.postProvider) {
                    Text(model.t("Правила (без модели)")).tag("rules")
                    Text(model.t("Локальная модель")).tag("llama")
                    Text("Ollama").tag("ollama")
                }
                .disabled(model.config.postEnabled == 0)

                if model.config.postProvider == "llama" {
                    Picker(model.t("Модель"), selection: $model.config.postModel) {
                        Text(model.t("Лёгкая (~1,3 ГБ)")).tag("light")
                        Text(model.t("Умная (~5,7 ГБ)")).tag("smart")
                    }
                    .disabled(model.config.postEnabled == 0)

                    Text(llmModels.status(for: selectedLLMPreset).settingsText(model: model))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    if model.config.postModel == "smart" &&
                        LLMModelStore.needsLowRAMWarning(physicalMemoryBytes: ProcessInfo.processInfo.physicalMemory) {
                        Label(model.t("Умная модель (9B) может работать медленно или не запуститься на Mac с 8 ГБ ОЗУ. Лёгкая модель (2B) стабильнее."),
                              systemImage: "exclamationmark.triangle")
                            .font(.footnote)
                            .foregroundStyle(.orange)
                    }
                } else if model.config.postProvider == "ollama" {
                    ollamaSettingsSection
                } else {
                    Text(model.t("Без модели: очистка по правилам убирает очевидные слова-паразиты и лишние пробелы офлайн, без загрузки моделей."))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                if model.config.postProvider != "ollama" {
                    Button(model.t("Управление моделями…")) {
                        model.showLLMModelsWindow()
                    }
                }
                Text(model.t("Опционально: убрать филлеры и лишние пробелы после распознавания. По умолчанию выключено; работает локально, без облака. Можно использовать правила без модели или скачать локальную LLM-модель."))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            Section(model.t("Горячие клавиши")) {
                hotkeyRow(slot: .toggle, title: model.t("Переключатель записи"))
                hotkeyRow(slot: .pushToTalk, title: model.t("Push-to-talk (удержание)"))
                hotkeyRow(slot: .selection, title: model.t("Палитра выделения"))
                Text(model.t("Нажмите на поле и введите новое сочетание. Нужен хотя бы один из ⌘, ⌥ или ⌃; Esc отменяет."))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Text(model.t("Push-to-talk: зажмите сочетание, чтобы говорить; отпустите — запись остановится."))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                if let error = model.hotkeyError {
                    Text(error)
                        .font(.footnote)
                        .foregroundStyle(.red)
                }
            }

            Section(model.t("Вставка")) {
                Picker(model.t("Режим"), selection: pasteBinding) {
                    Text(model.t("Только в буфер")).tag(false)
                    Text(model.t("Автовставка")).tag(true)
                }
                .pickerStyle(.segmented)

                Text(model.t(pasteBinding.wrappedValue
                     ? "Текст вставляется через Cmd+V. Нужно разрешение Accessibility."
                     : "Текст остаётся в буфере обмена — нажмите ⌘V в нужном приложении."))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            Section(model.t("Разрешения")) {
                PermissionRow(
                    title: model.t("Микрофон"),
                    status: model.micStatusText,
                    granted: model.micGranted,
                    primaryTitle: model.micAuthorization == .notDetermined ? model.t("Запросить") : nil,
                    primaryAction: { model.requestMicrophone() },
                    secondaryTitle: model.t("Настройки"),
                    secondaryAction: { model.openMicrophoneSettings() }
                )

                PermissionRow(
                    title: "Accessibility",
                    subtitle: "Device Control and Data Access",
                    status: model.axStatusText,
                    granted: model.axTrusted,
                    primaryTitle: model.axTrusted ? nil : model.t("Запросить"),
                    primaryAction: { model.requestAccessibility() },
                    secondaryTitle: model.t("Настройки"),
                    secondaryAction: { model.openAccessibilitySettings() }
                )
                if !model.axTrusted {
                    Text(model.t("После обновления нажмите «Запросить»: Smersh сам удалит устаревшую запись Accessibility и запросит доступ заново."))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }

            Section(model.t("Звуки")) {
                Toggle(model.t("Звуковые сигналы старта и стопа"), isOn: soundsBinding)
            }

            Section(model.t("Движок")) {
                HStack {
                    Image(systemName: model.daemonRunning ? "checkmark.circle" : "xmark.circle")
                        .foregroundStyle(.secondary)
                    Text(model.daemonRunning ? model.t("Запущен") : model.t("Остановлен"))
                    Spacer()
                    Button(model.t("Перезапустить")) { model.restartEngine() }
                    Button(model.t("Открыть лог")) { model.openLog() }
                }
                Button(model.t("Скопировать диагностику")) { model.copyDiagnostics() }
                    .controlSize(.small)

                if let error = model.lastError {
                    Text(error)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }

            Section(model.t("Модель")) {
                LabeledContent(model.t("Файл"), value: "ggml-large-v3-turbo-q5_0")
                LabeledContent(model.t("Размер"), value: model.t("547 МБ"))
                LabeledContent(model.t("Распознавание"), value: model.t("локально, whisper.cpp"))
            }

            Section(model.t("Интерфейс")) {
                Picker(model.t("Язык интерфейса"), selection: $model.config.uiLang) {
                    Text(model.t("Системный")).tag("system")
                    Text(model.t("Русский")).tag("ru")
                    Text("English").tag("en")
                }
            }

            Section(model.t("Файлы")) {
                Text(model.t("Транскрибируйте аудио и видео в TXT или SRT. Файлы не покидают этот Mac."))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Button(model.t("Открыть транскрипцию…")) {
                    model.showTranscribeWindow()
                }
            }

            Section(model.t("История")) {
                Toggle(model.t("Хранить историю диктовок"), isOn: Binding(
                    get: { model.config.history != 0 },
                    set: { model.config.history = $0 ? 1 : 0 }
                ))
                Picker(model.t("Срок хранения"), selection: $model.config.historyDays) {
                    Text(model.t("7 дней")).tag(7)
                    Text(model.t("30 дней")).tag(30)
                    Text(model.t("90 дней")).tag(90)
                    Text(model.t("180 дней")).tag(180)
                    Text(model.t("365 дней")).tag(365)
                    Text(model.t("Хранить всегда")).tag(0)
                }
                .disabled(model.config.history == 0)
                Text(model.t("История хранится только на этом Mac; старые записи удаляются автоматически."))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Button(model.t("Открыть историю…")) {
                    model.showHistoryWindow()
                }
            }

            Section(model.t("Словарь и замены")) {
                Text(model.t("Список терминов для подсказки whisper и правила замены после распознавания."))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Button(model.t("Открыть словарь…")) {
                    model.showVocabularyWindow()
                }
            }

            Section(model.t("Wi-Fi link")) {
                Toggle(model.t("Wi-Fi link"), isOn: Binding(
                    get: { model.config.netEnabled != 0 },
                    set: { model.setLocalLinkEnabled($0) }
                ))
                if model.config.netEnabled != 0 {
                    HStack {
                        Text(linkStatusText)
                            .foregroundStyle(.secondary)
                        Spacer()
                        if localServer.state == .starting {
                            ProgressView().controlSize(.small)
                        }
                    }
                    if localServer.state == .running {
                        if localServer.addresses.isEmpty {
                            Text(model.t("Не найден Wi-Fi-адрес. Подключите Mac к Wi-Fi и откройте настройки заново."))
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        } else {
                            VStack(alignment: .leading, spacing: 2) {
                                ForEach(localServer.addresses, id: \.self) { address in
                                    Text(address)
                                        .font(.system(.body, design: .monospaced))
                                        .textSelection(.enabled)
                                }
                            }
                        }
                        LabeledContent(model.t("Токен доступа")) {
                            HStack(spacing: 6) {
                                Text(model.config.netToken)
                                    .font(.system(.body, design: .monospaced))
                                    .textSelection(.enabled)
                                Button(model.t("Скопировать")) {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(model.config.netToken,
                                                                  forType: .string)
                                }
                                Button(model.t("Новый токен")) {
                                    model.regenerateNetToken()
                                }
                            }
                        }
                        Text(model.t("На iPhone откройте Smersh в той же Wi-Fi сети и введите этот токен. Для Shortcuts отправьте аудио POST-запросом на /v1/transcribe с заголовком Authorization: Bearer <token>."))
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                Text(model.t("Приём аудио с iPhone по Wi-Fi. Облако не используется."))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            Section(model.t("Обновления")) {
                Toggle(model.t("Проверять обновления автоматически"), isOn: Binding(
                    get: { model.config.updateCheck != 0 },
                    set: { model.config.updateCheck = $0 ? 1 : 0 }
                ))
                HStack {
                    Text(updateStatusText)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button(model.t("Проверить обновления")) {
                        model.checkForUpdates(manual: true)
                    }
                    .disabled(model.updateState == .checking)
                }
                if case let .available(info) = model.updateState {
                    Button(String(format: model.t("Открыть версию %@"), info.version)) {
                        model.openUpdatePage()
                    }
                }
            }

            Section(model.t("О программе")) {
                LabeledContent(model.t("Версия"), value: model.version)
                Text(model.t("Голос не отправляется в интернет. Всё работает на этом Mac."))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .tint(.gray)
        .onChange(of: model.config) { _, _ in
            model.applyConfig()
        }
        .onChange(of: model.config.postProvider) { _, newProvider in
            if OllamaSettingsPolicy.shouldInspect(enabled: model.config.postEnabled != 0,
                                                 provider: newProvider) {
                ollamaModel.refresh()
            } else {
                ollamaModel.cancel()
            }
        }
        .onChange(of: model.config.postEnabled) { _, newEnabled in
            if OllamaSettingsPolicy.shouldInspect(enabled: newEnabled != 0,
                                                 provider: model.config.postProvider) {
                ollamaModel.refresh()
            } else {
                ollamaModel.cancel()
            }
        }
        .onAppear {
            if let marker = ProcessInfo.processInfo.environment["SMERSH_TEST_SETTINGS_OPENED_FILE"],
               !marker.isEmpty {
                FileManager.default.createFile(atPath: marker, contents: nil)
            }
            model.requestMicrophoneIfNeeded()
            llmModels.refresh()
            if OllamaSettingsPolicy.shouldInspect(enabled: model.config.postEnabled != 0,
                                                 provider: model.config.postProvider) {
                ollamaModel.refresh()
            }
            if localServer.state == .running {
                localServer.refreshAddresses()
            }
        }
        .onDisappear {
            ollamaModel.cancel()
            recorder.cancel()
        }
        .frame(minWidth: 600, minHeight: 560)
    }

    private func hotkeyRow(slot: HotkeySlot, title: String) -> some View {
        LabeledContent(title) {
            HStack(spacing: 6) {
                Button {
                    recorder.begin(slot)
                } label: {
                    Text(recorder.recording == slot
                         ? model.t("Нажмите сочетание…")
                         : model.binding(for: slot).display)
                        .font(.system(.body, design: .rounded).weight(.semibold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)
                if model.binding(for: slot) != slot.defaultBinding {
                    Button(model.t("Сбросить")) {
                        model.resetBinding(for: slot)
                    }
                    .controlSize(.small)
                }
            }
        }
    }

    private var selectedLLMPreset: LLMModelPreset {
        LLMModelCatalog.preset(withID: model.config.postModel) ?? LLMModelCatalog.light
    }

    private var ollamaDiscoveredNames: [String] {
        if case .models(let names) = ollamaModel.status {
            return names
        }
        return []
    }

    private var ollamaModelOptions: [String] {
        OllamaModelList.options(discovered: ollamaDiscoveredNames,
                                saved: model.config.postOllamaModel)
    }

    private var ollamaSavedModelMissing: Bool {
        OllamaModelList.savedModelMissing(saved: model.config.postOllamaModel,
                                          status: ollamaModel.status)
    }

    @ViewBuilder
    private var ollamaSettingsSection: some View {
        switch ollamaModel.status {
        case .idle where model.config.postEnabled == 0:
            Text(model.t("Включите постобработку, чтобы загрузить список моделей Ollama."))
                .font(.footnote)
                .foregroundStyle(.secondary)
        case .idle, .loading:
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text(model.t("Запрашиваю модели Ollama…"))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        case .notRunning:
            Text(model.t("Ollama не запущена. Запустите Ollama на этом Mac (http://127.0.0.1:11434)."))
                .font(.footnote)
                .foregroundStyle(.secondary)
        case .noModels:
            Text(model.t("В Ollama пока нет моделей. Загрузите модель командой ollama pull <имя>."))
                .font(.footnote)
                .foregroundStyle(.secondary)
        case .malformed:
            Text(model.t("Некорректный ответ Ollama."))
                .font(.footnote)
                .foregroundStyle(.secondary)
        case .invalidURL:
            Text(model.t("Некорректный адрес Ollama: нужен локальный http://127.0.0.1:11434."))
                .font(.footnote)
                .foregroundStyle(.secondary)
        case .failed(let detail):
            Text(String(format: model.t("Не удалось получить список моделей Ollama: %@"), detail))
                .font(.footnote)
                .foregroundStyle(.secondary)
        case .models:
            EmptyView()
        }

        Picker(model.t("Модель Ollama"), selection: $model.config.postOllamaModel) {
            if model.config.postOllamaModel.isEmpty {
                Text(model.t("Выберите модель")).tag("")
            }
            ForEach(ollamaModelOptions, id: \.self) { name in
                Text(name).tag(name)
            }
        }
        .disabled(model.config.postEnabled == 0)

        if ollamaSavedModelMissing {
            Label(String(format: model.t("Модель «%@» не найдена в Ollama."),
                         model.config.postOllamaModel),
                  systemImage: "exclamationmark.triangle")
                .font(.footnote)
                .foregroundStyle(.orange)
        }

        if OllamaSettingsPolicy.usesRulesFallback(
            enabled: model.config.postEnabled != 0,
            provider: model.config.postProvider,
            savedModel: model.config.postOllamaModel,
            status: ollamaModel.status) {
            Label(model.t("Модель Ollama недоступна: будет использована очистка по правилам, пока не выбрана доступная модель Ollama."),
                  systemImage: "info.circle")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }

        Button(model.t("Обновить")) {
            ollamaModel.refresh()
        }
        .controlSize(.small)
        .disabled(model.config.postEnabled == 0 || ollamaModel.status == .loading)

        Text(model.t("Модели Ollama управляются отдельно (ollama pull / ollama rm); Smersh не скачивает и не удаляет их."))
            .font(.footnote)
            .foregroundStyle(.secondary)
    }

    private var linkStatusText: String {
        switch localServer.state {
        case .off:
            return model.t("Выключено")
        case .starting:
            return model.t("Запуск…")
        case .running:
            return localServer.busy
                ? model.t("Работает (идёт распознавание)")
                : model.t("Работает")
        case .failed(let message):
            return String(format: model.t("Ошибка: %@"), message)
        }
    }

    private var updateStatusText: String {
        switch model.updateState {
        case .idle: return model.t("Проверка ещё не выполнялась.")
        case .checking: return model.t("Проверяю…")
        case .upToDate: return model.t("Установлена последняя версия.")
        case let .available(info):
            return String(format: model.t("Доступна версия %@."), info.version)
        case let .failed(message): return message
        }
    }

    private var header: some View {
        HStack(spacing: 16) {
            if let icon = NSApp.applicationIconImage {
                Image(nsImage: icon)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 64, height: 64)
            } else {
                Image(systemName: "number")
                    .font(.system(size: 48, weight: .semibold))
                    .frame(width: 64, height: 64)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("Smersh")
                    .font(.system(size: 26, weight: .semibold))
                HStack(spacing: 6) {
                    Image(systemName: model.statusSymbol)
                    Text(model.statusText)
                }
                .font(.callout)
                .foregroundStyle(.secondary)
            }

            Spacer()
        }
        .padding(.vertical, 4)
    }
}

private struct PermissionRow: View {
    let title: String
    var subtitle: String? = nil
    let status: String
    let granted: Bool
    var primaryTitle: String? = nil
    var primaryAction: (() -> Void)? = nil
    var secondaryTitle: String? = nil
    var secondaryAction: (() -> Void)? = nil

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                if let subtitle {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Spacer()

            HStack(spacing: 5) {
                Image(systemName: granted ? "checkmark.circle" : "xmark.circle")
                Text(status)
            }
            .font(.callout)
            .foregroundStyle(.secondary)

            if let primaryTitle, let primaryAction {
                Button(primaryTitle, action: primaryAction)
                    .controlSize(.small)
            }
            if let secondaryTitle, let secondaryAction {
                Button(secondaryTitle, action: secondaryAction)
                    .controlSize(.small)
            }
        }
    }
}
