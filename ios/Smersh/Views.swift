import SwiftUI
import UIKit

enum Theme {
    static let accent = Color(red: 0.25, green: 0.42, blue: 0.92)
    static let accentDeep = Color(red: 0.16, green: 0.24, blue: 0.72)
    static let recording = Color(red: 0.93, green: 0.22, blue: 0.27)
}

extension View {
    func cardStyle(padding: CGFloat = 16) -> some View {
        self
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(.secondarySystemGroupedBackground),
                        in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.06))
            )
            .shadow(color: .black.opacity(0.05), radius: 12, x: 0, y: 4)
    }
}

struct RootView: View {
    @ObservedObject var model: AppModel
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        // Mac pairing is optional; unpaired devices transcribe locally on the iPhone.
        MainTabs(model: model)
            .onChange(of: scenePhase) { _, newPhase in
                if newPhase == .active {
                    model.refreshModelState()
                }
            }
    }
}

struct MainTabs: View {
    @ObservedObject var model: AppModel
    @State private var tab = 0

    var body: some View {
        TabView(selection: $tab) {
            DictateScreen(model: model)
                .tabItem {
                    Label(model.t("Запись"), systemImage: "mic.fill")
                }
                .tag(0)
            HistoryScreen(model: model)
                .tabItem {
                    Label(model.t("История"), systemImage: "clock.arrow.circlepath")
                }
                .tag(1)
        }
        .tint(Theme.accent)
        .sheet(isPresented: $model.showSettings) {
            SettingsScreen(model: model)
        }
    }
}

// MARK: - Pairing

struct PairingScreen: View {
    @ObservedObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @StateObject private var discovery = MacDiscovery()
    @State private var urlText = ""
    @State private var tokenText = ""
    @State private var selectedName = ""
    @FocusState private var focusedField: Field?

    private enum Field {
        case url
        case token
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    header
                    nearbyCard
                    manualCard
                    if let error = model.pairingError {
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(.red)
                            Text(error)
                                .font(.subheadline)
                                .foregroundStyle(.red)
                                .accessibilityIdentifier("pairingErrorText")
                            Spacer()
                        }
                        .cardStyle(padding: 14)
                    }
                    footnote
                }
                .padding(20)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle(model.t("Подключение к Mac"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(model.t("Отмена")) {
                        dismiss()
                    }
                    .accessibilityIdentifier("pairingCancelButton")
                }
            }
        }
        .onAppear {
            discovery.start()
        }
        .onDisappear {
            discovery.stop()
        }
        .onChange(of: model.pairedMac) { _, newValue in
            if newValue != nil {
                discovery.stop()
                dismiss()
            }
        }
    }

    private var header: some View {
        VStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .fill(LinearGradient(colors: [Theme.accent, Theme.accentDeep],
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(width: 84, height: 84)
                Image(systemName: "waveform")
                    .font(.system(size: 36, weight: .bold))
                    .foregroundStyle(.white)
            }
            .shadow(color: Theme.accent.opacity(0.35), radius: 18, x: 0, y: 8)
            Text("Smersh")
                .font(.system(size: 34, weight: .bold, design: .rounded))
            Text(model.t("Найдите Mac в той же Wi-Fi сети или введите адрес и токен вручную."))
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(.top, 8)
        .padding(.bottom, 4)
    }

    private var nearbyCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(model.t("Mac поблизости"))
                    .font(.headline)
                Spacer()
                if discovery.isSearching {
                    ProgressView().controlSize(.small)
                } else {
                    Button {
                        discovery.start()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .accessibilityLabel(model.t("Поиск"))
                }
            }
            if discovery.macs.isEmpty {
                Text(discovery.isSearching
                     ? model.t("Поиск Mac в сети…")
                     : model.t("Не удалось найти Mac. Проверьте Wi-Fi и включён ли Wi-Fi link на Mac."))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                VStack(spacing: 8) {
                    ForEach(discovery.macs) { mac in
                        Button {
                            guard let url = mac.urlString else { return }
                            urlText = url
                            selectedName = mac.name
                            discovery.stop()
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "desktopcomputer")
                                    .font(.title3)
                                    .foregroundStyle(Theme.accent)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(mac.name)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.primary)
                                    Text(mac.urlString ?? model.t("Адрес не определён"))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                if mac.urlString != nil {
                                    Image(systemName: "chevron.right")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.tertiary)
                                }
                            }
                            .padding(12)
                            .background(Color(.tertiarySystemFill),
                                        in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .disabled(mac.urlString == nil)
                        .accessibilityIdentifier("discoveredMac-\(mac.name)")
                    }
                }
            }
        }
        .cardStyle()
    }

    private var manualCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                Text(model.t("Адрес Mac"))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                TextField("http://192.168.1.10:8787", text: $urlText)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .textContentType(.URL)
                    .focused($focusedField, equals: .url)
                    .padding(12)
                    .background(Color(.tertiarySystemFill),
                                in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .accessibilityIdentifier("pairingURLField")
            }
            VStack(alignment: .leading, spacing: 6) {
                Text(model.t("Токен доступа"))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                TextField(model.t("Токен доступа"), text: $tokenText)
                    .font(.system(.body, design: .monospaced))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .textContentType(.oneTimeCode)
                    .focused($focusedField, equals: .token)
                    .padding(12)
                    .background(Color(.tertiarySystemFill),
                                in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .accessibilityIdentifier("pairingTokenField")
            }
            Button {
                focusedField = nil
                Task {
                    await model.pair(urlString: urlText, token: tokenText, name: selectedName)
                }
            } label: {
                HStack(spacing: 8) {
                    if model.pairingInProgress {
                        ProgressView()
                            .tint(.white)
                    }
                    Text(model.pairingInProgress ? model.t("Проверка…") : model.t("Проверить и сохранить"))
                        .font(.headline)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
                .foregroundStyle(.white)
                .background(
                    LinearGradient(colors: [Theme.accent, Theme.accentDeep],
                                   startPoint: .leading, endPoint: .trailing),
                    in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                )
                .opacity(canSubmit ? 1 : 0.5)
            }
            .buttonStyle(.plain)
            .disabled(!canSubmit)
            .accessibilityIdentifier("pairingSaveButton")
        }
        .cardStyle()
    }

    private var canSubmit: Bool {
        !urlText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        !tokenText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        !model.pairingInProgress
    }

    private var footnote: some View {
        Text(model.t("Включите Wi-Fi link в настройках Smersh на Mac. Адрес и токен показаны в разделе Wi-Fi link. Mac и iPhone должны быть в одной Wi-Fi сети."))
            .font(.footnote)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Dictation

struct DictateScreen: View {
    @ObservedObject var model: AppModel
    @ObservedObject private var recorder: AudioRecorder
    @ObservedObject private var modelManager: ModelManager

    init(model: AppModel) {
        self.model = model
        _recorder = ObservedObject(wrappedValue: model.recorder)
        _modelManager = ObservedObject(wrappedValue: model.modelManager)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    engineBadge
                    recordArea
                    if model.phase == .needsModel {
                        needsModelCard
                    }
                    if let error = model.lastError {
                        errorCard(error)
                    }
                    if model.phase == .done && !model.transcript.isEmpty {
                        transcriptCard
                    } else if model.phase == .idle {
                        idleHint
                    }
                }
                .padding(20)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Smersh")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        model.showSettings = true
                    } label: {
                        Image(systemName: "gearshape")
                    }
                    .accessibilityLabel(model.t("Настройки"))
                    .accessibilityIdentifier("settingsButton")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Picker(model.t("Язык распознавания"), selection: $model.transcriptionLanguage) {
                            Text(model.t("Русский")).tag("ru")
                            Text("English").tag("en")
                            Text(model.t("Определять автоматически")).tag("auto")
                        }
                    } label: {
                        Label(languageShortLabel, systemImage: "globe")
                    }
                    .accessibilityIdentifier("languageMenu")
                }
            }
        }
    }

    private var languageShortLabel: String {
        switch model.transcriptionLanguage {
        case "ru": return "RU"
        case "en": return "EN"
        default: return "AUTO"
        }
    }

    private var engineBadge: some View {
        HStack(spacing: 10) {
            Image(systemName: model.pairedMac == nil ? "iphone" : "desktopcomputer")
                .foregroundStyle(Theme.accent)
            VStack(alignment: .leading, spacing: 1) {
                Text(model.pairedMac?.name ?? model.t("Этот iPhone"))
                    .font(.subheadline.weight(.semibold))
                Text(model.pairedMac == nil ? model.t("Распознавание на устройстве") : "Wi-Fi")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .cardStyle(padding: 14)
        .accessibilityIdentifier("engineBadge")
    }

    private var recordArea: some View {
        VStack(spacing: 16) {
            Text(formatDuration(recorder.elapsed))
                .font(.system(size: 44, weight: .semibold, design: .rounded).monospacedDigit())
                .foregroundStyle(model.phase == .recording ? Theme.recording : .primary)
                .contentTransition(.numericText())
                .accessibilityIdentifier("recordingTimer")

            ZStack {
                if model.phase == .recording {
                    Circle()
                        .stroke(Theme.recording.opacity(0.22), lineWidth: 10)
                        .frame(width: 196 + CGFloat(recorder.level) * 46,
                               height: 196 + CGFloat(recorder.level) * 46)
                        .animation(.easeOut(duration: 0.12), value: recorder.level)
                }
                Button {
                    model.toggleRecording()
                } label: {
                    ZStack {
                        Circle()
                            .fill(buttonGradient)
                            .frame(width: 168, height: 168)
                            .shadow(color: buttonShadow.opacity(0.35), radius: 20, x: 0, y: 10)
                        if model.phase == .processing {
                            ProgressView()
                                .progressViewStyle(.circular)
                                .tint(.white)
                                .scaleEffect(1.5)
                        } else {
                            Image(systemName: model.phase == .recording ? "stop.fill" : "mic.fill")
                                .font(.system(size: 58, weight: .semibold))
                                .foregroundStyle(.white)
                        }
                    }
                }
                .buttonStyle(PressScaleButtonStyle())
                .disabled(model.phase == .processing || modelManager.isDownloading)
                .accessibilityLabel(model.t(model.phase == .recording ? "Остановить запись" : "Начать запись"))
                .accessibilityIdentifier("recordButton")
            }
            .frame(height: 230)

            statusView

            if model.phase == .recording {
                Button(model.t("Отмена")) {
                    model.cancelRecording()
                }
                .font(.subheadline.weight(.medium))
                .accessibilityIdentifier("cancelRecordingButton")
            }

            if model.phase == .processing {
                Button(model.t("Отмена")) {
                    model.cancelTranscription()
                }
                .font(.subheadline.weight(.medium))
                .accessibilityIdentifier("cancelTranscriptionButton")
            }

            if let notice = model.interruptionNotice, model.phase != .recording {
                Text(notice)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .accessibilityIdentifier("interruptionNotice")
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
    }

    private var buttonGradient: LinearGradient {
        switch model.phase {
        case .recording:
            return LinearGradient(colors: [Theme.recording, Color(red: 0.75, green: 0.12, blue: 0.24)],
                                  startPoint: .topLeading, endPoint: .bottomTrailing)
        case .processing:
            return LinearGradient(colors: [Color.gray.opacity(0.8), Color.gray.opacity(0.55)],
                                  startPoint: .topLeading, endPoint: .bottomTrailing)
        default:
            return LinearGradient(colors: [Theme.accent, Theme.accentDeep],
                                  startPoint: .topLeading, endPoint: .bottomTrailing)
        }
    }

    private var buttonShadow: Color {
        model.phase == .recording ? Theme.recording : Theme.accent
    }

    @ViewBuilder
    private var statusView: some View {
        switch model.phase {
        case .idle:
            Text(model.t("Нажмите, чтобы начать запись"))
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.secondary)
        case .recording:
            Text(model.t("Идёт запись… Нажмите, чтобы остановить"))
                .font(.subheadline.weight(.medium))
                .foregroundStyle(Theme.recording)
        case .processing:
            VStack(spacing: 8) {
                Text(processingProgressText)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("transcriptionProgressText")
                if let progress = model.transcriptionProgress {
                    ProgressView(value: progress)
                        .progressViewStyle(.linear)
                        .frame(maxWidth: 220)
                        .accessibilityIdentifier("transcriptionProgressBar")
                }
            }
        case .done:
            Label(model.t("Готово"), systemImage: "checkmark.circle.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.green)
        case .error:
            Label(model.t("Ошибка"), systemImage: "exclamationmark.triangle.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.red)
        case .needsModel:
            Label(model.t("Нужна модель распознавания"), systemImage: "arrow.down.circle.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Theme.accent)
        }
    }

    private var processingProgressText: String {
        if let progress = model.transcriptionProgress {
            let percent = Int((min(1, max(0, progress)) * 100).rounded())
            return String(format: model.t("Распознаю… %d%%"), percent)
        }
        return model.t("Распознаю…")
    }

    private var needsModelCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "arrow.down.circle.fill")
                    .foregroundStyle(Theme.accent)
                VStack(alignment: .leading, spacing: 4) {
                    Text(model.t("Модель распознавания не загружена"))
                        .font(.subheadline.weight(.semibold))
                        .accessibilityIdentifier("needsModelTitle")
                    Text(model.t("Запись сохранена. Скачайте модель, чтобы распознать её на этом iPhone."))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("needsModelMessage")
                }
                Spacer()
            }
            if modelManager.state == .downloading {
                ProgressView(value: modelManager.progress)
                    .accessibilityIdentifier("modelDownloadProgress")
                Text(String(format: "%.0f%%", modelManager.progress * 100))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            } else {
                HStack(spacing: 10) {
                    Button(model.t("Загрузить модель")) {
                        Task { await model.downloadModelAndTranscribe() }
                    }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("downloadModelButton")
                    Button(model.t("Очистить")) {
                        model.resetTranscript()
                    }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("clearNeedsModelButton")
                }
            }
        }
        .cardStyle()
    }

    private func errorCard(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(.primary)
                Spacer()
            }
            HStack(spacing: 10) {
                if model.canRetry {
                    Button(model.t("Повторить")) {
                        model.retryTranscription()
                    }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("retryButton")
                }
                Button(model.t("Очистить")) {
                    model.resetTranscript()
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("clearErrorButton")
            }
        }
        .cardStyle()
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(Color.red.opacity(0.25))
        )
    }

    private var transcriptCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(model.t("Результат"))
                    .font(.headline)
                Spacer()
                if model.copiedRecently {
                    Label(model.t("Скопировано в буфер обмена"), systemImage: "checkmark.circle.fill")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.green)
                        .accessibilityIdentifier("copiedBadge")
                }
            }
            Text(model.transcript)
                .font(.body)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("transcriptText")
            HStack(spacing: 10) {
                Button {
                    model.copyTranscript()
                } label: {
                    Label(model.copiedRecently ? model.t("Скопировано") : model.t("Скопировать"),
                          systemImage: model.copiedRecently ? "checkmark" : "doc.on.doc")
                }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("copyButton")

                ShareLink(item: model.transcript) {
                    Label(model.t("Поделиться"), systemImage: "square.and.arrow.up")
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("shareButton")

                Spacer()

                Button(model.t("Очистить")) {
                    model.resetTranscript()
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("clearTranscriptButton")
            }
            .font(.subheadline)
        }
        .cardStyle()
    }

    private var idleHint: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(model.t("Текст автоматически копируется в буфер обмена после распознавания."))
                .font(.footnote)
                .foregroundStyle(.secondary)
            Text(model.t("Аудио распознаётся на этом iPhone, а при доступном Mac — на нём по Wi-Fi. Облако не используется."))
                .font(.footnote)
                .foregroundStyle(.secondary)
            Text(model.t("Запись продолжается при заблокированном экране."))
                .font(.footnote)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("backgroundRecordingNote")
        }
        .cardStyle(padding: 14)
    }

    private func formatDuration(_ elapsed: TimeInterval) -> String {
        let total = Int(max(0, elapsed))
        return String(format: "%02d:%02d", total / 60, total % 60)
    }
}

struct PressScaleButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.95 : 1.0)
            .animation(.spring(response: 0.25, dampingFraction: 0.7), value: configuration.isPressed)
    }
}

// MARK: - History

struct HistoryScreen: View {
    @ObservedObject var model: AppModel
    @State private var query = ""
    @State private var confirmClear = false

    private var filtered: [HistoryItem] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return model.history }
        return model.history.filter { $0.text.localizedCaseInsensitiveContains(needle) }
    }

    var body: some View {
        NavigationStack {
            Group {
                if filtered.isEmpty {
                    ContentUnavailableView {
                        Label(model.history.isEmpty ? model.t("История пуста") : model.t("Ничего не найдено"),
                              systemImage: "clock.arrow.circlepath")
                    } description: {
                        if model.history.isEmpty {
                            Text(model.t("Распознайте первую фразу — она появится здесь."))
                        }
                    }
                } else {
                    List {
                        ForEach(filtered) { item in
                            HistoryRow(model: model, item: item)
                                .listRowInsets(EdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 12))
                        }
                        .onDelete { offsets in
                            for index in offsets {
                                model.deleteHistory(filtered[index])
                            }
                        }
                    }
                    .listStyle(.insetGrouped)
                    .scrollContentBackground(.hidden)
                    .background(Color(.systemGroupedBackground))
                }
            }
            .navigationTitle(model.t("История"))
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query, prompt: model.t("Поиск"))
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        model.showSettings = true
                    } label: {
                        Image(systemName: "gearshape")
                    }
                    .accessibilityLabel(model.t("Настройки"))
                    .accessibilityIdentifier("historySettingsButton")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button(model.t("Очистить историю"), role: .destructive) {
                            confirmClear = true
                        }
                        .disabled(model.history.isEmpty)
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .accessibilityIdentifier("historyMenu")
                }
            }
            .alert(model.t("Очистить всю историю?"), isPresented: $confirmClear) {
                Button(model.t("Очистить"), role: .destructive) {
                    model.clearHistory()
                }
                Button(model.t("Отмена"), role: .cancel) {}
            } message: {
                Text(model.t("Это действие нельзя отменить."))
            }
        }
    }
}

struct HistoryRow: View {
    @ObservedObject var model: AppModel
    let item: HistoryItem

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(item.text)
                .font(.body)
                .textSelection(.enabled)
            HStack(spacing: 8) {
                Text(item.date.formatted(date: .abbreviated, time: .shortened))
                if !item.language.isEmpty {
                    Text(languageLabel(item.language))
                }
                if let macName = item.macName, !macName.isEmpty {
                    Text(macName)
                        .lineLimit(1)
                }
                Spacer()
                Button {
                    model.copyHistoryItem(item)
                } label: {
                    Image(systemName: model.copiedHistoryID == item.id ? "checkmark" : "doc.on.doc")
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(model.t(model.copiedHistoryID == item.id ? "Скопировано" : "Скопировать"))
                ShareLink(item: item.text) {
                    Image(systemName: "square.and.arrow.up")
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(model.t("Поделиться"))
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
    }

    private func languageLabel(_ code: String) -> String {
        switch code {
        case "ru": return "RU"
        case "en": return "EN"
        case "auto": return "AUTO"
        default: return code.uppercased()
        }
    }
}

// MARK: - Settings

struct SettingsScreen: View {
    @ObservedObject var model: AppModel
    @ObservedObject private var modelManager: ModelManager
    @Environment(\.dismiss) private var dismiss
    @State private var confirmUnpair = false
    @State private var confirmClearHistory = false
    @State private var confirmDeleteModel = false
    @State private var showPairing = false

    init(model: AppModel) {
        self.model = model
        _modelManager = ObservedObject(wrappedValue: model.modelManager)
    }

    private var presetBinding: Binding<ModelPreset> {
        Binding(get: { modelManager.preset },
                set: { modelManager.select(preset: $0) })
    }

    private var modelStatusColor: Color {
        switch modelManager.state {
        case .ready:
            return .green
        case .failed:
            return .red
        default:
            return .secondary
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker(model.t("Пресет"), selection: presetBinding) {
                        ForEach(ModelPreset.allCases) { preset in
                            Text(modelManager.presetLabel(preset)).tag(preset)
                        }
                    }
                    .pickerStyle(.menu)
                    .disabled(modelManager.isDownloading)
                    .accessibilityIdentifier("modelPresetPicker")
                    .accessibilityValue(modelManager.presetLabel(modelManager.preset))

                    Text(modelManager.statusText)
                        .font(.subheadline)
                        .foregroundStyle(modelStatusColor)
                        .accessibilityIdentifier("modelStatusText")

                    if modelManager.state == .failed, let message = modelManager.errorMessage {
                        Text(message)
                            .font(.footnote)
                            .foregroundStyle(.red)
                            .accessibilityIdentifier("modelErrorText")
                    }

                    if modelManager.isDownloading {
                        ProgressView(value: modelManager.progress)
                            .accessibilityIdentifier("modelDownloadProgress")
                        Button(role: .cancel) {
                            modelManager.cancel()
                        } label: {
                            Label(model.t("Отменить загрузку"), systemImage: "xmark.circle")
                        }
                        .accessibilityIdentifier("modelCancelButton")
                    } else if modelManager.state == .ready {
                        Button(role: .destructive) {
                            confirmDeleteModel = true
                        } label: {
                            Label(model.t("Удалить модель"), systemImage: "trash")
                        }
                        .accessibilityIdentifier("modelDeleteButton")
                    } else {
                        Button {
                            let preset = modelManager.preset
                            Task { await modelManager.download(preset) }
                        } label: {
                            Label(model.t("Загрузить модель"), systemImage: "arrow.down.circle")
                        }
                        .accessibilityIdentifier("modelDownloadButton")
                    }

                    Text(modelManager.availableFreeSpaceText)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("modelFreeSpaceText")
                } header: {
                    Text(model.t("Модель распознавания"))
                        .accessibilityIdentifier("modelSection")
                } footer: {
                    Text(model.t("Модель скачивается один раз и после этого работает офлайн."))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                if let mac = model.pairedMac {
                    Section(model.t("Mac")) {
                        LabeledContent(model.t("Имя"), value: mac.name)
                        LabeledContent(model.t("Адрес")) {
                            Text(mac.baseURL.absoluteString)
                                .font(.system(.footnote, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.trailing)
                        }
                        Button {
                            model.testConnection()
                        } label: {
                            HStack {
                                Text(model.t("Проверить связь"))
                                Spacer()
                                if model.connectionTestInProgress {
                                    ProgressView().controlSize(.small)
                                }
                            }
                        }
                        .disabled(model.connectionTestInProgress)
                        .accessibilityIdentifier("testConnectionButton")
                        if let message = model.connectionTestMessage {
                            Text(message)
                                .font(.footnote)
                                .foregroundStyle(model.connectionTestOK ? .green : .red)
                                .accessibilityIdentifier("connectionStatusText")
                        }
                        Button(model.t("Отключить Mac"), role: .destructive) {
                            confirmUnpair = true
                        }
                        .accessibilityIdentifier("unpairButton")
                    }
                } else {
                    Section(model.t("Mac")) {
                        Button {
                            showPairing = true
                        } label: {
                            Label(model.t("Подключить Mac"), systemImage: "desktopcomputer")
                        }
                        .accessibilityIdentifier("connectMacButton")
                        Text(model.t("Без Mac распознавание идёт на этом iPhone."))
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }

                Section(model.t("Язык")) {
                    Picker(model.t("Язык распознавания"), selection: $model.transcriptionLanguage) {
                        Text(model.t("Русский")).tag("ru")
                        Text("English").tag("en")
                        Text(model.t("Определять автоматически")).tag("auto")
                    }
                    .accessibilityIdentifier("transcriptionLanguagePicker")
                    Picker(model.t("Язык интерфейса"), selection: $model.uiLanguage) {
                        Text(model.t("Системный")).tag("system")
                        Text(model.t("Русский")).tag("ru")
                        Text("English").tag("en")
                    }
                    .accessibilityIdentifier("uiLanguagePicker")
                }

                Section(model.t("История")) {
                    Text(String(format: model.t("Записей: %d"), model.history.count))
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("historyCountText")
                    Text(model.t("Хранятся последние 100 расшифровок."))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Button(model.t("Очистить историю"), role: .destructive) {
                        confirmClearHistory = true
                    }
                    .disabled(model.history.isEmpty)
                    .accessibilityIdentifier("clearHistoryButton")
                }

                Section(model.t("О приложении")) {
                    LabeledContent(model.t("Версия"), value: model.appVersion)
                    Text(model.t("Аудио распознаётся на этом iPhone, а при доступном Mac — на нём по Wi-Fi. Облако не используется."))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Text(model.t("Чтобы вставить текст в другое приложение, скопируйте его и вставьте вручную."))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .onAppear {
                modelManager.refreshState()
            }
            .navigationTitle(model.t("Настройки"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(model.t("Готово")) {
                        dismiss()
                    }
                    .accessibilityIdentifier("settingsDoneButton")
                }
            }
            .alert(model.t("Отключить подключение к Mac?"), isPresented: $confirmUnpair) {
                Button(model.t("Отключить Mac"), role: .destructive) {
                    model.unpair()
                    dismiss()
                }
                Button(model.t("Отмена"), role: .cancel) {}
            } message: {
                Text(model.t("Это действие нельзя отменить."))
            }
            .alert(model.t("Очистить всю историю?"), isPresented: $confirmClearHistory) {
                Button(model.t("Очистить"), role: .destructive) {
                    model.clearHistory()
                }
                Button(model.t("Отмена"), role: .cancel) {}
            } message: {
                Text(model.t("Это действие нельзя отменить."))
            }
            .alert(model.t("Удалить модель?"), isPresented: $confirmDeleteModel) {
                Button(model.t("Удалить"), role: .destructive) {
                    modelManager.delete()
                }
                Button(model.t("Отмена"), role: .cancel) {}
            } message: {
                Text(model.t("Модель будет удалена с устройства. Её можно скачать снова."))
            }
            .sheet(isPresented: $showPairing) {
                PairingScreen(model: model)
            }
        }
    }
}
